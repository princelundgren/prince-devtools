---
status: building
verified: 2026-12-16
governs:
  - PrinceDevToolsCore/Sources/AgentWatcher/**
  - PrinceDevTools/PrinceDevTools/AgentWatcherMonitor.swift
  - PrinceDevTools/PrinceDevTools/AgentsView.swift
  - PrinceDevTools/PrinceDevTools/AgentsSettingsPane.swift
---

# PrinceDevTools: Agent Watcher design

The eighth tool in PrinceDevTools: monitors live coding-agent sessions across **Herdr.app** and
standalone **Claude Code**, highlights sessions waiting for user input or approval in the panel and
menu bar, and focuses waiting Herdr sessions with one click.

## Goals

- **Zero hooks and zero background subprocesses:** read authoritative local state directly from
  Herdr's `terminals.json` and Claude Code's per-PID session files (`~/.claude/sessions/<pid>.json`)
  without modifying any agent's hook configuration or spawning background processes.
- **Zero idle CPU and zero idle wakeups:** react to filesystem and process-exit events (debounced)
  plus a fresh scan on panel open and system wake; no background polling timer.
- **Calm until you are needed:** the menu bar icon raises yellow attention only when at least one
  live agent session is waiting for input or approval (configurable in Settings), with no macOS
  notifications in v1.
- **One-click focus:** clicking a Herdr session focuses its terminal via `herdr-app` (invoked
  directly by executable and argument list only on explicit user click); clicking a standalone
  Claude Code session copies its working directory, with a context menu to copy its session ID or
  reveal the folder in Finder.
- **Zero new runtime dependencies and zero new entitlements:** native `AgentWatcher` target in
  `PrinceDevToolsCore` using Foundation and Darwin (`SystemHealth` for live PID enumeration).

## Non-goals

- Installing or managing Claude Code, Kiro, or Codex hooks to detect state in arbitrary terminals
  (Terminal.app, iTerm2, Ghostty, Orca) in v1.
- Inferring agent state by parsing JSONL transcript tails or child process trees (brittle proxies
  replaced by native status fields).
- Approving tool calls or typing replies from the menu bar panel; the panel focuses the terminal so
  the user acts in context.
- Posting macOS user notifications (may be revisited as an opt-in setting later).

## Alternatives considered

Before designing a native module, existing macOS coding-agent menu bar monitors were evaluated:

- **`aryanpappu/ClaudeMenuBar` (MIT), `gmr/claude-status`, `DabuSoft-pl/tendbar`,
  `haoyangzhang99/CodingAgentStatusBar`, `wxtsky/CodeIsland`:** standalone menu bar or notch apps
  that monitor Claude Code (and in some cases Codex/OpenCode) via agent hooks or session probes.
  Rejected as dependencies or replacements because:
  1. Each adds a separate menu bar icon, directly against PrinceDevTools' single-panel goal.
  2. Most rely on installing agent-specific hooks into CLI configs, and none read Herdr's
     `terminals.json` or cover Herdr-hosted Antigravity (`agy`), Kiro CLI, and Claude Code together.
- **Native `AgentWatcher` module (chosen):** reuses PrinceDevTools' panel, `SystemHealth` PID
  enumeration, and kernel filesystem/process-exit watching with zero new dependencies.

## Discovery and state classification (subprocess-free)

### 1. Herdr.app (`~/.local/state/herdr-core/default/terminals.json`)

Reads `terminals.json` via regular-file safe I/O (`O_NOFOLLOW`, 4 MiB cap) and inspects each entry
with `state == "live"` and a non-null `status` object:

| `status.state` | `AgentState` | Attention |
| --- | --- | --- |
| `"permission"`, `"blocked"`, `"waiting"`, `"asking"`, `"needs_input"` | `.waiting` | Yellow (when enabled) |
| `"error"` | `.error` | Panel warning only |
| `"working"` | `.working` | Calm |
| `"done"` | `.done` | Calm |
| `"idle"` | `.idle` | Calm |
| other / missing | ignored | — |

Extracted fields per Herdr terminal:

- `address`: terminal address (e.g., `t7`), used for one-click focus.
- `status.app`: agent identifier (e.g., `"antigravity"`, `"claude-code"`, `"kiro"`), mapped to a
  clean display label (`Antigravity`, `Claude Code`, `Kiro`, or capitalized fallback).
- `status.msg`: optional short status or prompt message.
- `status_ms`: optional millisecond timestamp of the last status change.
- `labels.where`: human-readable `"space / tab"` location label (falling back to `name` or folder
  basename).
- `foreground.pid` and `foreground.cwd` (falling back to `last_cwd` / `cwd`): used for folder
  display and deduplication against standalone Claude Code probes.

### 2. Standalone Claude Code (`<configDir>/sessions/<pid>.json`)

Scans `~/.claude/sessions/` (plus any extra `CLAUDE_CONFIG_DIR` paths configured in Settings,
standardized and deduplicated) via regular-file safe I/O (`O_NOFOLLOW`, 1 MiB cap), matching files
named `<pid>.json` whose `pid` is currently alive in `SystemReader.ownPIDs()` (so stale files left
after a crash are ignored) and deduplicating parsed Claude probes by `pid`.

| `status` | `AgentState` | Attention |
| --- | --- | --- |
| `"waiting"` | `.waiting` | Yellow (when enabled) |
| `"busy"`, `"shell"` | `.working` | Calm |
| `"idle"` | `.idle` | Calm |
| missing / other | ignored | — |

Additional rules verified against Claude Code v2.1.119+:

- Entries carrying a non-empty string `parkedJobId` are skipped: they represent the frozen front-end
  of a backgrounded session while the background job's own probe (`kind: "bg"`) is authoritative.
- Reads `sessionId`, `cwd`, `name` (optional session title), `waitingFor` (optional reason shown
  when `.waiting`, e.g. `"approve Bash"`), and `statusUpdatedAt` (falling back to `updatedAt`).

### 3. Deduplication and enrichment

When a live Claude Code session's `pid` matches a live Herdr terminal's `foreground.pid` — or,
among remaining unmatched records, exactly one Herdr terminal (`status.app == "claude-code"`) and
exactly one Claude Code session share the same non-empty standardized `cwd` — the two records merge
into the Herdr session so it is listed once:

- Keeps Herdr's `address` and `labels.where` so one-click Focus works.
- Uses Claude's `name` when present; uses Claude's non-empty `waitingFor` when Claude is `.waiting`
  and either Herdr is not `.waiting` or Herdr's `status.msg` is empty.
- Merges `AgentState` by higher urgency (`.waiting` > `.error` > `.working` > `.done` > `.idle`)
  and `statusUpdatedAt` by taking the more recent timestamp.

## Watching and efficiency

- **Event-driven watching (filesystem + process exit):** `AgentWatcherMonitor` watches
  `~/.local/state/herdr-core/default` and each existing Claude `sessions/` directory along with
  discovered target files (`terminals.json` and active `<pid>.json` files) — or uses
  `FSEventStreamCreate` (`kFSEventStreamCreateFlagFileEvents`) — so both atomic renames and
  in-place updates trigger a 250 ms debounced rescan, and re-attaches both directory and
  target-file watchers on `.rename`/`.delete` (or inode change). For every live PID discovered from
  `<configDir>/sessions/<pid>.json` (before deduplication), it also attaches
  `DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit)` (reconciled per scan) so
  crashed sessions clear immediately even when `<pid>.json` remains on disk.
- **No background timer:** when no files change and no watched processes exit, idle CPU and idle
  wakeups are zero.
- **Lifecycle refreshes:** opening the popover or receiving `NSWorkspace.didWakeNotification` runs
  a fresh scan and re-attaches watchers if a previously missing directory now exists.

## One-click actions (user-initiated only)

- **Herdr sessions:** clicking a row invokes `herdr-app` directly by executable path and argument
  list (never through a shell string, 5 s timeout):
  `["do", "agent.focus", "--terminal", address]`
  after validating `address` matches `^[A-Za-z0-9._][A-Za-z0-9._-]*$` (non-empty, no leading `-`).
  Executable resolution checks the optional Settings override, then `~/.local/bin`,
  `/opt/homebrew/bin`, `/usr/local/bin`, `/usr/bin`, and `PATH`.
- **Standalone Claude Code sessions:** clicking a row copies `cwd` to `NSPasteboard` with brief
  `"Copied"` feedback. Context menu actions offer **Copy Folder Path**, **Copy Session ID**, and
  **Show in Finder** (`NSWorkspace.shared.activateFileViewerSelecting`).

## UI

- **First page (`MONITORS` column in `PanelView`, below `AI Usage`):** `ToolRowView` titled
  **Agents** (`bubble.left.and.exclamationmark.bubble.right` or `cpu` / `sparkles` SF Symbol):
  - When `waitingCount > 0`: `"N waiting"` with `.warning` tone (yellow), detail naming the first
    waiting session (or `"N working"` alongside).
  - Else when `errorCount > 0`: `"1 error"` / `"N errors"` with `.warning` tone.
  - Else when `workingCount > 0`: `"N working"` with `.info` (calm) tone, detail showing total
    sessions when more than `workingCount` are running.
  - Else when sessions exist (`done` / `idle`): `"N idle"` or `"N running"` with `.info` tone.
  - Else: `"None running"` with `.info` tone.
  - Clicking the row opens `AgentsView`.
- **Menu bar icon attention:** when `settings.showMenuBarAttention` is enabled (default `true`) and
  `waitingCount > 0`, `AgentWatcherMonitor` emits one `.warning` `PanelMessage` (e.g., `"1 agent
  waiting for input"` / `"N agents waiting for input"`), tinting the shared menu bar icon yellow.
- **Second view (`AgentsView`):**
  - Header with Back, `"Agents"`, and a manual **Refresh** button.
  - Sessions sorted by urgency: `.waiting` → `.error` → `.working` → `.done` → `.idle`, tie-broken
    by most recent `statusUpdatedAt` descending, then title ascending, then a stable session ID
    (Herdr `address` or Claude `pid` / `sessionId`) ascending.
  - Each row shows: colored status dot, session title (or folder basename), agent pill, location
    (`space / tab` for Herdr or shortened folder path), optional status/waiting message, relative
    elapsed time, and a one-click **Focus** (Herdr) or **Copy** (standalone) action.
  - Empty state explains which sources are watched (`Herdr.app` and `Claude Code`).
- **Settings (`Settings → Agents`):**
  - Toggle: **Highlight menu bar icon when an agent is waiting** (default `true`).
  - Optional `herdr-app` executable path override (shared with or mirroring `SessionsSettingsPane`).
  - Optional extra `CLAUDE_CONFIG_DIR` paths (updating the list re-attaches watchers and rescans).

## Repo docs to update with implementation

When implementing `AgentWatcher`, update in the same PR:

- `AGENTS.md`: add `AgentWatcher` (focus action only) to the subprocess exception list.
- `docs/superpowers/specs/2026-11-24-princedevtools-design.md`: add `AgentWatcher` to the
  `PrinceDevToolsCore` targets list and `MONITORS` row list.
- `README.md`: add **Agent watcher** to the tools list and **What it does** section.

## Testing

Unit tests in `AgentWatcherTests`:

- Herdr `terminals.json` parsing: all state mappings (`permission`, `blocked`, `waiting`, `asking`,
  `needs_input`, `error`, `working`, `done`, `idle`), dead/non-live terminals skipped,
  missing/malformed JSON handled safely, oversized/symlink files rejected.
- Claude Code session JSON parsing: `waiting` (with `waitingFor`), `busy`, `shell`, `idle`,
  missing `status` dropped, non-empty `parkedJobId` dropped (`""` and `null` kept), dead PID
  dropped via injected `ownPIDs`.
- Deduplication and enrichment: matching PID and strict 1-to-1 standardized `cwd` fallback merge
  into Herdr row (ambiguous multi-session `cwd` stays separate), preserves Herdr `address`,
  enriches `waitingFor` and `name`, merges state by urgency and `statusUpdatedAt` by recency.
- Urgency sorting and deterministic tie-breaking.
- `AgentWatcherText`: card summary/detail/tone for every state combination and menu bar attention
  message gating.
- `AgentFocusPlanner`: address validation (valid addresses accepted; empty, leading `-`, spaces,
  shell metacharacters rejected) and exact `herdr-app` argument list construction.
