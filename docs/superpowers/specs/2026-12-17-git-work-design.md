---
status: building
verified: 2026-12-18
governs:
  - PrinceDevToolsCore/Sources/GitWork/**
  - PrinceDevTools/PrinceDevTools/GitWorkMonitor.swift
  - PrinceDevTools/PrinceDevTools/GitWorkView.swift
  - PrinceDevTools/PrinceDevTools/GitWorkSettingsPane.swift
---

# PrinceDevTools: Git Work design

The ninth tool in PrinceDevTools: inspects local Git repositories under user-configured folders to
surface **unpushed commits**, **branches without an upstream**, **dirty working trees**, **stashes**,
and **linked Git worktrees** (including clean leftover worktrees created by coding agents), with
one-click Reveal in Finder, Copy Path, and confirmed removal of clean linked worktrees.

## Goals

- **Zero idle CPU, zero idle wakeups, zero network:** `/usr/bin/git` runs only while the popover is
  open (once on open, on manual Refresh, or after a worktree removal), never on a background timer
  and never invoking `git fetch`.
- **Never contend with editors or coding agents:** every read invocation passes
  `--no-optional-locks` (avoiding `.git/index.lock` races), `-c core.fsmonitor=false` (blocking
  untrusted repo config helpers), and `GIT_TERMINAL_PROMPT=0` (preventing interactive hangs).
- **Calm in the menu bar:** Git Work never raises a menu bar attention message (matching Localhost
  Servers and Containers), avoiding constant yellow tinting during normal development.
- **High-signal detail view:** hides completely clean single-worktree repositories so the list shows
  only repositories and linked worktrees that have uncommitted work, unpushed commits, stashes, or
  extra worktrees to review or clean up.
- **Safe cleanup:** one-click **Remove Worktree…** is enabled only on clean, unlocked linked
  worktrees, requires confirmation, and runs `git worktree remove` without `--force`.
- **Zero new runtime dependencies and zero new entitlements:** native `GitWork` target in
  `PrinceDevToolsCore` using Apple system frameworks only (no AppKit).

## Non-goals

- Running `git fetch`, `git pull`, `git push`, or any network/credential operation.
- Staging, committing, stashing, or discarding working-tree changes from the panel.
- Force-removing dirty worktrees or worktrees with initialized submodules (`--force` is never
  passed).
- Deleting Git branches from the panel.
- Highlighting the menu bar icon or posting macOS notifications for dirty or unpushed work.
- Scanning the home directory or default folders automatically before the user chooses root folders
  in Settings (avoids surprise disk I/O and macOS TCC prompts).

## Alternatives considered

- **Pure Swift `.git/` parser (no subprocesses):** reading `HEAD`, `refs/`, `packed-refs`, and
  `.git/worktrees/` directly could list branches and worktrees, but cannot reliably determine dirty
  or untracked working-tree status without reimplementing `.gitignore` rules, Git index v2–v4,
  sparse-checkout, and smudge/clean filters. Rejected because accurate dirty-tree detection is a
  core requirement.
- **`libgit2` / `SwiftGit2`:** adds a third-party C/Swift runtime dependency, violating
  PrinceDevTools' Sparkle-only runtime dependency constraint. Rejected.
- **Standalone Git GUI clients or menu bar apps:** full GUI clients (Fork, Tower, GitUp) are heavy
  workspaces rather than a glanceable panel, and notification apps (Gitify) track remote GitHub
  notifications rather than local working trees and worktrees. Rejected as replacements.
- **Native `GitWork` module invoking `/usr/bin/git` only on panel open (chosen):** exact Git
  semantics, zero idle cost, zero new dependencies, and bounded concurrency with cancellation.

## Repository discovery

- **Configured root folders:** stored in Settings (`rootFolders: [String]`, default `[]`). Missing
  or unreadable roots are skipped without failing the scan.
- **Bounded directory walk:** walks each configured root up to `maxDepth` (configurable `1...5`,
  clamped to `1...5` on read, default `3`) with `FileManager`:
  - Checks depth 0 (the configured root folder itself) for `.git` first; if present, records that
    root as a repository without descending further.
  - Skips symbolic links (`isSymbolicLinkKey == true`) to prevent cycles and out-of-root escapes.
  - Skips common non-repository build/dependency directories: `.git`, `node_modules`, `.build`,
    `DerivedData`, `target`, `.venv`, `venv`, `vendor`, `Pods`, `dist`, `build`, `.next`, `.cache`,
    `.Trash`.
  - When a directory contains a `.git` entry (either a directory for a main repository or a regular
    file for a linked worktree/submodule), records that directory and does not descend further into
    it.
- **Worktree resolution and deduplication:**
  - Linked worktrees (including ones nested inside `.claude/worktrees/` or outside the configured
    root folder) are discovered via `git worktree list --porcelain` on their main repository.
  - All discovered paths are canonicalized via `URL.resolvingSymlinksInPath().standardizedFileURL.path`
    so a linked worktree found during the folder walk is merged into its parent repository rather
    than listed twice.
  - If a folder walk encounters a linked worktree whose main repository is outside the configured
    roots, `git worktree list --porcelain` still resolves its owning main repository and worktree
    list cleanly without duplicating entries.

## Git inspection and efficiency

All Git commands invoke `/usr/bin/git` directly by executable path and argument list (never through
a shell string), with environment `GIT_TERMINAL_PROMPT=0` and `LC_ALL=C`.

The runner and the discovery have a second user, Build Folders
(`2026-12-24-disk-space-design.md`), which gives the runner an environment of its own to start from.

Every read command passes `--no-optional-locks` and `-c core.fsmonitor=false`:

1. **Worktrees (once per main repository):**
   ```
   /usr/bin/git -C <repoPath> --no-optional-locks -c core.fsmonitor=false worktree list --porcelain
   ```
   Parses `worktree <path>`, `HEAD <oid>`, `branch refs/heads/<name>` or `detached`, `bare`,
   `locked` (with optional reason), and `prunable` (with optional reason). The first entry is the
   main working tree (or bare repository); subsequent entries are linked worktrees.

2. **Working tree, branch, ahead/behind, and stash (once per non-bare, non-prunable worktree):**
   ```
   /usr/bin/git -C <worktreePath> --no-optional-locks -c core.fsmonitor=false status --porcelain=v2 --branch --show-stash --untracked-files=normal
   ```
   Parses:
   - `# branch.oid <oid>` (`(initial)` for an unborn branch with zero commits; when no
     `# branch.upstream` is present, `upstream == nil` classifies it as `no upstream` and
     actionable, whereas a freshly cloned empty repository with `# branch.upstream` set is neither
     `no upstream` nor `upstreamGone`)
   - `# branch.head <name>` (`(detached)` when detached)
   - `# branch.upstream <upstream>` (absent when the branch has no upstream)
   - `# branch.ab +<ahead> -<behind>` (present only when an upstream is configured and its ref
     exists locally; when `# branch.oid != "(initial)"`, `# branch.upstream` is present, and
     `# branch.ab` is absent, sets `upstreamGone = true`)
   - `# stash <count>` — `refs/stash` is repository-wide across all worktrees, so `stashCount` is
     stored once at the repository level (taken from the main working tree when its `status`
     inspection succeeds, otherwise from the first linked worktree whose `status` inspection
     succeeds) and never summed across worktrees
   - Tracked changed lines (`1 `, `2 `, `u `) counted as `modifiedCount`; untracked lines (`? `)
     counted as `untrackedCount`.

3. **Other local branches (once per main repository, when `checkOtherBranches` is enabled):**
   ```
   /usr/bin/git -C <repoPath> --no-optional-locks -c core.fsmonitor=false for-each-ref --format=%(refname)%09%(upstream:short)%09%(upstream:track) refs/heads
   ```
   Uses full `%(refname)` (`refs/heads/<name>`) rather than `%(refname:short)` so a tag sharing a
   branch name cannot break checked-out branch exclusion against `worktree list --porcelain`.
   Excludes branches already checked out in any worktree of that repository, and counts remaining
   local branches that have an empty upstream, `[ahead N]` / `[ahead N, behind M]`, or `[gone]`
   (upstream deleted on remote).

### Scheduling, concurrency, and cancellation

- **When it scans:** once each time the popover opens, when the user clicks **Refresh** in
  `GitWorkView`, when `GitWork` settings change while the panel is open, and immediately after a
  worktree is removed while the panel is open. No 2 s polling timer while open and no background
  timer while closed.
- **Concurrency, pipe draining, and timeout:** scans run in a `.background` priority task with a
  concurrency limit of 4 repositories at a time and a 5 s timeout per `git` invocation. Every
  subprocess drains stdout and stderr asynchronously through non-blocking `DispatchSourceRead`
  sources (`PipeReader`, bounded to 64 KiB per read pass and a 16 MiB buffer cap, closing each read
  `FileHandle` in its cancel handler) so large `git status` outputs never deadlock on the 64 KB
  pipe buffer and a noisy descendant cannot block cleanup or grow memory unboundedly. On timeout,
  the runner sends `SIGTERM` (`Process.terminate()`), escalates to `SIGKILL` after 1 s if the child
  is still running, and as soon as the child exits, closes the pipe read ends and resumes with the
  timed-out result without waiting for pipe EOF (so a lingering descendant holding stdout or stderr
  open cannot hang the call or pin a concurrency slot). A timed-out or failing repository or
  worktree records an inspection error without blocking other repositories.
- **Cancellation:** closing the popover or starting a newer scan cancels the in-flight scan task,
  terminates active scan `git` child processes (`Process.terminate()`, escalating to `SIGKILL` after
  1 s if needed), and once the child exits, closes the pipe read ends and throws
  `CancellationError` without waiting for pipe EOF. Closing the popover never cancels an in-flight
  user-initiated `git worktree remove`, avoiding half-removed worktrees or stale locks.

## Classification and sorting

For a worktree whose `status` inspection succeeded (non-bare, non-prunable, `error == nil`): it is
**dirty** when `modifiedCount + untrackedCount > 0`, and when not detached it has **unpushed work**
when `aheadCount > 0`, `upstream == nil`, or `upstreamGone == true`.

A repository is **actionable** (shown in `GitWorkView`) when any of the following holds:

- Repository-level or any worktree-level inspection failed or timed out (`error != nil`).
- Its main working tree is dirty, has unpushed work, or is in detached HEAD.
- Its repository-level `stashCount > 0`.
- It has at least one linked worktree (including clean linked worktrees, so leftover worktrees are
  visible for cleanup).
- It has at least one other local branch with unpushed commits, no upstream, or a `[gone]` upstream.

Completely clean single-worktree repositories whose inspection succeeded with zero stashes and zero
other unpushed branches are hidden from the list and summarized in the footer count.

**Sort order:**

1. Repositories with dirty work, unpushed work, detached HEAD (in the main or any linked worktree),
   or inspection errors first, then repositories with stashes, other unpushed branches, or prunable
   linked worktrees, then repositories with clean linked worktrees only; tie-broken by repository
   name ascending (case-insensitive), then canonical path ascending.
2. Within a repository, the main working tree appears first, followed by linked worktrees ordered
   by error/dirty/unpushed/detached → prunable → clean, tie-broken by canonical path ascending.

## One-click actions (user-initiated only)

- **Click row / Show in Finder:** reveals the repository or worktree folder in Finder via
  `NSWorkspace.shared.activateFileViewerSelecting`.
- **Context menu:** **Show in Finder**, **Copy Path**, and **Copy Branch Name** (when on a named
  branch).
- **Remove Worktree…** (inline button and context menu):
  - Enabled **only** on linked worktrees (`!isMain`) whose `status` inspection succeeded
    (`error == nil`) and that are **clean** (`modifiedCount == 0 && untrackedCount == 0`), **not
    bare**, **not locked**, and **not prunable**.
  - Prompts with a confirmation dialog (`.confirmationDialog`, keeping the popover open) showing the
    worktree path and branch name (or commit OID when detached), noting that the worktree directory
    (including any gitignored files such as `.env` or build artifacts) will be deleted. If the worktree is in detached HEAD state, the
    confirmation explicitly warns that removing the worktree deletes its per-worktree `HEAD` reflog
    as well, leaving any commits not on a branch unreachable (subject to `git gc`); if on a branch
    with unpushed commits, notes that the branch itself is kept in the main repository.
  - Disables **Remove Worktree…** for that worktree while removal is in flight.
  - Invokes `/usr/bin/git` directly (never through a shell, never `--force`, generous 60 s timeout
    so large gitignored directories such as `node_modules` finish cleanly without leaving a
    half-removed worktree):
    ```
    /usr/bin/git -C <mainRepoPath> -c core.fsmonitor=false worktree remove -- <worktreePath>
    ```
  - On failure (for example, initialized submodules, a file dirtied after the scan, or a newly
    locked worktree), displays Git's error message inline in `GitWorkView`.
  - On success, immediately triggers a fresh scan if the popover is still open.

## UI

- **First page (`MONITORS` column in `PanelView`, below `Agents`):** `ToolRowView` titled
  **Git Work** (`arrow.triangle.branch` SF Symbol), always `.info` (or `.notKnown` while the first
  scan is running):
  - No folders configured: value `"Not configured"`, detail `"Add folders in Settings"`.
  - First scan in flight: value `"Scanning…"`.
  - Actionable items present: concise value (e.g., `"3 repos · 2 worktrees"`, `"2 worktrees"`,
    `"4 repos"`) and detail summarizing active counts (e.g., `"2 dirty · 1 unpushed · 1 stash · 1 error"`).
  - No repositories discovered under configured folders: value `"No repositories"`, detail
    `"Check folders in Settings"`.
  - All discovered repositories (`N > 0`) clean with no linked worktrees and no inspection errors:
    value `"All clean"`, detail `"N repositories"` (singular `"1 repository"`).
  - Clicking the row opens `GitWorkView`.
- **Menu bar icon:** never emits a `PanelMessage` (always calm).
- **Second view (`GitWorkView`):**
  - Header with Back, `"Git Work"`, and a manual **Refresh** button (showing a small progress
    spinner while scanning).
  - Empty states:
    - No folders configured: short explanation and an **Add Folders…** button opening
      **Settings → Git Work**.
    - First scan in flight (folders configured, no completed scan yet): progress indicator with
      `"Scanning repositories…"`.
    - Folders configured, no repositories found: `"No Git repositories found under your configured
      folders."`
    - All repositories clean: `"All N repositories are clean."` (singular `"1 repository is clean."`).
  - Actionable list: grouped by repository with indented linked-worktree rows, concise status pills
    (`N dirty`, `ahead N`, `no upstream`, `upstream gone`, `N stashes` at the repository level,
    `clean worktree`, `detached`, `locked`, `prunable`, `+N branches`, `error` / `timed out`),
    one-click Finder reveal, context menu copy actions, and **Remove Worktree…** on eligible clean
    linked worktrees, plus a muted footer count when clean single-worktree repositories are hidden
    (e.g., `"12 clean repositories hidden"`, singular `"1 clean repository hidden"`).
  - Optional inline error banner when a worktree removal fails.
- **Settings (`Settings → Git Work`):**
  - Folder list with **Add Folder…** (`NSOpenPanel` choosing directories) and remove (`-`) buttons.
  - Stepper for **Max scan depth** (`1`–`5`, default `3`).
  - Toggle: **Check other local branches** (default `true`).

## Repo docs to update with implementation

When implementing `GitWork`, update in the same PR:

- `AGENTS.md`: add `GitWork` (`/usr/bin/git` only while the panel is open or on explicit
  user-initiated worktree removal) to the subprocess exception list.
- `docs/superpowers/specs/2026-11-24-princedevtools-design.md`: add `GitWork` to the
  `PrinceDevToolsCore` targets list, `MONITORS` rows, and Efficiency section.
- `README.md`: add **Git work** to the tools list and **What it does** section.

## Testing

Unit tests in `GitWorkTests`:

- `status --porcelain=v2 --branch --show-stash` parser: clean, modified/staged/unmerged counts,
  untracked count, ahead/behind, missing upstream, `[gone]` upstream (`branch.upstream` without
  `branch.ab`), unborn branch (`(initial)`), detached HEAD, stash count, malformed lines.
- `worktree list --porcelain` parser: main + linked worktrees, detached, bare, locked (with and
  without reason), prunable (with and without reason).
- `for-each-ref` parser: `[ahead N]`, `[ahead N, behind M]`, `[behind N]` (ignored), up-to-date
  (ignored), empty upstream, `[gone]`, skipping branches checked out in any worktree using full
  `refs/heads/<name>` even when a tag shares a branch name.
- Repository discovery and deduplication: depth-0 repo root, max depth enforcement and clamping,
  symlink skipping, excluded directory skipping, linked worktree inside configured root merged into
  parent repository, repository-level `stashCount` not summed across worktrees.
- Actionability classification (including errored/timed-out repos), repository/worktree sorting,
  and deterministic tie-breaking.
- `WorktreeRemovalPlanner`: eligibility checks (rejects main tree, errored/timed-out worktrees,
  dirty, bare, locked, prunable) and exact `/usr/bin/git` argument list construction (with
  `-c core.fsmonitor=false`, `--`, and without `--force`).
- `GitWorkText`: card summary/detail wording for unconfigured, scanning, clean, empty, and mixed
  actionable states.
- Live integration test against a temporary `git init` repository + linked worktree verifying real
  `/usr/bin/git --no-optional-locks -c core.fsmonitor=false` execution and clean worktree removal.
- `LiveGitCommandRunner`: >64 KB stdout draining without deadlocking, timeout and cancellation
  returning promptly even when a grandchild keeps stdout/stderr open (both when the child times out
  and when it exits before the grandchild closes pipes), bounded-memory prompt timeout against a
  continuously writing grandchild, and `SIGKILL` escalation when a timed-out child ignores
  `SIGTERM`.
