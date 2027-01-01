---
status: building
verified: 2027-01-01
governs:
  - PrinceDevToolsCore/Sources/SessionRestore/**
  - PrinceDevTools/PrinceDevTools/SessionRestoreMonitor.swift
  - PrinceDevTools/PrinceDevTools/SessionsView.swift
  - PrinceDevTools/PrinceDevTools/SessionsSettingsPane.swift
---

# PrinceDevTools: Session Restore design

The seventh tool in PrinceDevTools: snapshots running coding-agent sessions (**Claude Code**,
**Kiro CLI**, and **Antigravity / `agy`**) across **Orca** and **Herdr.app**, and restores them
into their own tabs after a restart with one click.

## Goals

- **Three agent CLIs:** Claude Code (`claude`), Kiro CLI (`kiro-cli`), and Antigravity (`agy`).
- **Two terminals at launch:** Orca (`orca` CLI) and Herdr.app (`hc` / `herdr-app` CLI).
- **Zero subprocesses during discovery and snapshotting:** all background scans use only `libproc`,
  `sysctl` (`KERN_PROC_RUID`, `KERN_PROCARGS2`), and read-only local file/SQLite reads, keeping idle
  CPU and wakeups inside the app's budget.
- **Never clobber a saved snapshot after reboot:** automatic snapshots preserve the last non-empty
  capture when zero live sessions are running, and after a reboot (`kern.bootsessionuuid`) merge
  live sessions into the saved snapshot until every prior-boot session has been seen live or the
  user explicitly runs **Save Now** or **Clear Snapshot**.
- **One-click restore, safe by default:** restore runs only on explicit user click (**Restore N**
  or per-session **Restore**), skips any session whose `(agent, sessionId)` is already live,
  validates session IDs and directories before running, and invokes terminal CLIs directly by
  executable and argument list (never through a shell string).
- **Zero new runtime dependencies and zero new entitlements:** native `SessionRestore` target in
  `PrinceDevToolsCore` using Foundation, Darwin (`libproc`), and the existing `CCloudLoginsSQLite`
  SQLite bridge.

## Non-goals

- Automatic restore on login without user action.
- Terminal.app, iTerm2, Ghostty, or remote/SSH sessions in v1 (may be added as additional terminal
  adapters later).
- Detecting whether an agent is waiting for user input (tracked separately as an enhancement).
- Raising menu bar attention or posting macOS notifications for saved sessions; the card stays calm.

## Discovery (zero subprocesses)

Each snapshot reads the current user's processes and their command names in one
read of the process table (`sysctl(KERN_PROC_RUID)`) and keeps those whose name could be an agent's, since looking up every
process's path took about 40 % of a scan's CPU time. For each candidate it reads the executable path
(`proc_pidpath`), working directory (`PROC_PIDVNODEPATHINFO`), parent PID (`PROC_PIDTBSDINFO`), and
argv + environment (`KERN_PROCARGS2`).

### Terminal attribution

- **Orca:** detected when `ORCA_TERMINAL_HANDLE` is present in the agent process's environment.
- **Herdr.app:** detected when `HC_TERMINAL_ID` is present in the agent process's environment.
  Reads `~/.local/state/herdr-core/default/terminals.json` (read-only) to map `address ==
  HC_TERMINAL_ID` to its human-readable tab/space label (`labels.where`), space ID
  (`labels["herdr.space"]`), tab ID (`labels["herdr.tab"]`), and live/idle shell state.
- Processes with neither `ORCA_TERMINAL_HANDLE` nor `HC_TERMINAL_ID` are ignored in v1.

### Agent session resolution

- **Claude Code:**
  - Matches processes whose executable name is `claude` or a semantic-version binary (`X.Y.Z`), or
    `node` processes whose `argv` references `claude`, and whose PID appears in
    `<configDir>/sessions/<pid>.json`, where `configDir` is `CLAUDE_CONFIG_DIR` from the process
    environment (or `~/.claude` by default). When a custom `CLAUDE_CONFIG_DIR` is set and
    `<configDir>/sessions/<pid>.json` is missing, discovery falls back to
    `~/.claude/sessions/<pid>.json`.
  - Reads `sessionId` and `cwd` from the session JSON.
  - Detects Claude worktrees when `cwd` contains `/.claude/worktrees/<name>`, storing the repository
    root and worktree name so restore runs `claude --worktree <name> --resume <sessionId>` from the
    repository root.
  - Records `claudeConfigDir` from the directory the session file was actually read from (preserving
    the custom `CLAUDE_CONFIG_DIR` when read there, or `nil` for the default `~/.claude` when read
    from the default location or via the fallback).
- **Kiro CLI:**
  - Matches `kiro-cli` / `kiro-cli-chat` processes.
  - Resolves `sessionId` from `~/.kiro/session-leases/<sessionId>.lease` (matching `pid` or
    `parentPid` against the process or its immediate parent), falling back to `--resume-id <id>` in
    the process's `KERN_PROCARGS2` argv when no lease file is present.
  - Reads optional session title from `~/.kiro/sessions/<dir-hash>/<sessionId>/session.json`.
  - Preserves `--trust-all-tools` only when it was present in the captured process's argv.
- **Antigravity (`agy`):**
  - Matches `agy` processes, and `agy.<number>.old`, the name agy's updater gives the binary of a
    session that is still running.
  - Resolves the conversation UUID from `--conversation` / `--resume` / `-r` in `KERN_PROCARGS2`
    argv, or by inspecting the process's open file descriptors (`PROC_PIDLISTFDS` +
    `PROC_PIDFDVNODEPATHINFO`) for `~/.gemini/antigravity-cli/presence/<uuid>.lock` (or
    `~/.gemini/antigravity-cli/brain/<uuid>`).
  - Reads optional conversation title read-only from
    `~/.gemini/antigravity-cli/conversation_summaries.db` (`SELECT title FROM
    conversation_summaries WHERE conversation_id = ?`, `SQLITE_OPEN_READONLY`,
    `SQLITE_DBCONFIG_DEFENSIVE` failing closed, 250 ms busy timeout).

## Snapshotting and persistence

- Stored at `~/Library/Application Support/PrinceDevTools/session-snapshot.json` via atomic write
  with `0600` permissions.
- **Triggers:**
  1. Low-frequency background timer while auto-snapshot is enabled (default 5 min, configurable
     1–30 min in Settings, 10 % tolerance, paused on sleep and resumed on wake).
  2. Immediate snapshot, while auto-snapshot is enabled, at launch, on system `willSleep` and on
     app `applicationWillTerminate`.
  3. Immediate snapshot on manual **Save Now** in `SessionsView`.
- **Empty-scan and post-reboot merge protection:** automatic snapshots (timer, launch, sleep, quit)
  never overwrite an existing non-empty snapshot when the scan finds zero live sessions. Each saved
  snapshot records the macOS boot session UUID (`kern.bootsessionuuid`, read directly via
  `sysctlbyname` with zero subprocesses). When an automatic snapshot runs on a different boot (or
  upgrades a legacy snapshot without a boot ID), it tracks the prior snapshot's session IDs as
  pending and merges live sessions into the saved list (keyed by `(agent, sessionID)`), updating
  restored sessions' metadata while keeping unrestored prior-boot sessions intact and still
  dropping newly opened same-boot sessions once closed. Merge mode exits automatically once every
  pending prior-boot session has been seen live, or immediately on explicit **Save Now** (replaces
  for the current boot) or **Clear Snapshot** (removes the file).
- **Live status:** opening the panel or `SessionsView` performs a fast subprocess-free live scan to
  classify each saved session as **Live** (already running) or **Restorable** (not running and its
  folder exists) or **Missing folder** (directory no longer exists on disk).

## Restore mechanics (user-initiated only)

Before restoring, a fresh live scan filters out any session whose `(agent, sessionId)` is currently
running. Each remaining session is validated (UUID format for Claude/Antigravity, `[A-Za-z0-9_-]+`
for Kiro; existing directory on disk) and restored sequentially:

- **Resume command:**
  - Claude Code: `cd <quoted-root> && [CLAUDE_CONFIG_DIR=<quoted-dir> ]claude [--worktree <quoted-name>] --resume <id>`
  - Kiro CLI: `cd <quoted-cwd> && kiro-cli chat [--trust-all-tools ]--resume-id <id>`
  - Antigravity: `cd <quoted-cwd> && agy --conversation <id>`
- **Orca:** invokes `orca` directly by executable path with arguments
  `["terminal", "create", "--worktree", "path:<root>", "--title", "<title>", "--command", "<resumeCommand>"]`.
- **Herdr.app:**
  - **In-place restore (preferred after reboot):** reads `terminals.json`; if the saved
    `HC_TERMINAL_ID` terminal is still `state == "live"` and idle (`foreground == nil ||
    foreground.pid == pid`), invokes `hc` directly with `["send", "<address>", "<resumeCommand>"]`
    and `HC_TERMINAL_ID` stripped from the child environment (so `hc send` never wraps the text in
    `<hc from=…>`).
  - **New tab fallback:** if the saved terminal is gone or busy, invokes `herdr-app` directly with
    `["do", "tab.new", "<json>"]` containing `name`, optional `space`, `folder`, `argv`, and
    `focus: false`.

CLI executables (`orca`, `hc`, `herdr-app`) are resolved from optional user overrides in Settings,
then standard locations (`~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, `/usr/bin`) and
the process `PATH`, rejecting directories.

## UI

- **First page (`CONTROLS` column, below `Logins`):** tactile **Sessions** card showing:
  - When restorable sessions exist (e.g., after a reboot): `"N to restore"` with an inline
    **Restore N** button (hidden while a restore runs).
  - Otherwise when live sessions exist: `"N live"` and the last snapshot's age (`"Not snapshotted
    yet"` without one).
  - Otherwise: `"N saved"` when a snapshot holds sessions, else `"None saved"`.
  - While a restore runs: `"Restoring…"`.
  - Clicking the card opens `SessionsView`.
- **Second view (`SessionsView`):**
  - Header with Back, `"Sessions"`, **Save Now**, and **Restore N** (when restorable sessions
    exist).
  - List of saved sessions showing agent label, title (or folder name), terminal + tab/space name,
    folder path, live/restorable/missing status, and per-row **Restore** button.
  - Footer row with last saved timestamp and **Clear Snapshot** button.
- **Settings (`Settings → Sessions`):**
  - Toggle for automatic snapshots and interval stepper/picker (1–30 min, default 5 min).
  - Optional executable path overrides for `orca`, `hc`, and `herdr-app`.

## Testing

- Unit tests in `SessionRestoreTests`:
  - `KERN_PROCARGS2` argv and environment parsing (`ORCA_TERMINAL_HANDLE`, `HC_TERMINAL_ID`,
    `CLAUDE_CONFIG_DIR`, `--resume-id`, `--conversation`, `--trust-all-tools`).
  - Which command names could be an agent, including one the kernel cut short.
  - Claude session JSON parsing and `.claude/worktrees/<name>` detection.
  - Kiro lease file matching (pid + parentPid), argv fallback, and `session.json` title reading.
  - Antigravity `presence/<uuid>.lock` path parsing and `conversation_summaries.db` SQLite title
    lookup.
  - Herdr `terminals.json` parsing (space/tab labels, live/idle detection).
  - Snapshot store persistence, atomic save, empty-scan protection, `kern.bootsessionuuid`
    post-reboot merge (partial restore, fresh sessions, same-boot close without unbounded growth,
    back-to-back reboots, legacy JSON upgrade, and **Save Now** / **Clear Snapshot** exits).
  - Restore planner: skipping already-live sessions, session ID validation, missing-folder guard,
    shell quoting, Orca argv construction, and Herdr in-place (`hc send`) vs new-tab
    (`herdr-app do tab.new`) routing.
  - Card and list wording (`SessionRestoreText`).
