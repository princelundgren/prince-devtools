---
status: building
verified: 2027-01-01
governs:
  - PrinceDevTools/**
  - PrinceDevToolsCore/**
  - .github/workflows/release.yml
  - .github/workflows/ci.yml
  - .github/workflows/codeql.yml
  - .github/workflows/ai-review.yml
  - .github/dependabot.yml
---

# PrinceDevTools: design

A public, open-source macOS menu bar app that gathers a developer's everyday status and one-click
actions in one panel, in place of separate apps. This design covers the app itself and its first
tool, **system health**; each later tool gets its own design.

## Why

Developers who run many coding agents at once see them eat RAM, disk and CPU. One glance at the
menu bar should say the system is fine; when it isn't, the panel should say what is wrong and which
process is behind it. Separate menu bar apps for each job are annoying to run side by side, and a
single app must not become overwhelming (owner).

## Goals

- **One menu bar icon** that changes only when something needs attention.
- **A compact bento panel**, separating read-only system health from direct controls and grouped
  monitors, with alerts and quick actions surfaced inline on the affected surface.
- **System health:** memory pressure, CPU averaged over minutes for the whole Mac and each of the
  user's processes minute by minute, free disk space, and process count against the macOS limit,
  each against a threshold the user can change.
- **When red:** the affected surface names the problem and the process most responsible, with an
  inline **Activity Monitor** link (owner).
- **Very cheap to run** (owner): no idle CPU, a wakeup budget measured before each release, low
  RAM, no leaks. See "Efficiency".
- Public, MIT, notarized, updates through Sparkle.
- **For later tools** (owner): a tool belongs if you glance at it or act on it with one click;
  tools arrive one at a time, easiest first, each made well.

## Non-goals

- History, graphs or trends.
- Notifications for System Health, LocalServers and Containers: the icon and the panel are the
  signal. The exceptions are Cloud Logins (owner, 2026-12-06; `2026-12-06-cloud-logins-design.md`),
  Keep Awake (owner, 2026-12-07; `2026-12-07-keep-awake-design.md`) and System Health's low disk
  space (owner, 2026-12-24; `2026-12-24-disk-space-design.md`).
- Stopping or killing processes from the panel (owner): Activity Monitor does that. The server
  list is the one exception (owner, 2026-11-27), since Activity Monitor can't be opened with a
  process selected: see `2026-11-26-localhost-servers-design.md`.
- Grouping an agent with its helper processes; the culprit is one process by name.
- Typed or pasted tools (JSON, Base64, JWT): they belong in a web tool, not a menu bar panel
  (owner).
- The later tools; the shell only has to make adding one a new monitor row or control card,
  message source, Settings pane and module, and for a tool with a list or detail screen, the
  panel's second view. A tool that needs more of the shell says so in its own design.
- Watching other users' processes: the process meter counts the current user's, which is the
  limit their agents hit.

## Anti-goals

- **A monitor that costs what it monitors**: any idle CPU, a wakeup rate above the budget, RAM that
  grows over time.
- **Crying wolf**: red on a CPU spike well under a minute, on Apple's yellow memory pressure, on a
  partial CPU window, or a message that flickers at a threshold.
- **A crowded panel**: text walls, many colours, controls nobody uses.

## Constraints

- macOS 26.0 or later, Swift 6.2 tools, as prince-clockin (`PrinceClockIn/project.yml`,
  `PrinceClockInCore/Package.swift`).
- No third-party runtime dependency but Sparkle.
- Developer ID distribution, not the App Store: the `KeepAwake` tool ships a privileged
  `KeepAwakeHelper` daemon (`SMAppService.daemon`), which the App Store sandbox can't run
  (prince-sleepless design).
- Public repository: no personal machines, accounts or private infrastructure in code, docs or
  commits.

## Approaches

1. **prince-clockin's template, a module per tool.** One repo, an XcodeGen app target and one
   `PrinceDevToolsCore` Swift package with a library target per tool. **Chosen** (owner,
   2026-11-24): the smallest thing built right, on a release pipeline that already works. A tool's
   module can move to its own package later if a standalone app ever needs it.
2. **A package and repo per tool, the app assembling them.** Shareable from day one, but several
   repos and coordinated releases before a second tool exists. Rejected for now.
3. **Fork exelban/stats (MIT).** It already reads RAM, CPU and disk, but it puts one menu bar
   item per metric and has its own look, against one icon and cards, and a fork tracks a large
   upstream forever. Rejected; its code may be read for reference, with credit for anything taken.

## The app

### Repository and build

- `princelundgren/prince-devtools`, public, MIT, laid out as prince-clockin:
  `PrinceDevTools/project.yml` (XcodeGen) and `PrinceDevToolsCore/` (SwiftPM).
- The app icon's source is `docs/app-icon.svg`. Each PNG in `AppIcon.appiconset` is it rendered at
  `px` pixels with sharp, `sharp(svg, {density: 72 * px / 1024}).resize(px, px).png()`, and
  `menu-bar-icon.svg` repeats its lines and dot in black. A change to one updates all.
- `PrinceDevToolsCore` targets: `SystemHealth` (readings, averaging, threshold evaluation, no
  AppKit), `PanelKit` (the tones and colour tokens; the health strip `HealthMetricsView`, the
  monitor list's `ToolGroupView`, `ToolRowView` and `ToolGroupDivider`, and `PanelSectionHeader`;
  the menu bar label; the update row's wording; the Settings text for launch at login and the
  version; and `CardGrid`, `CardView`, `MessageArea` and `PanelFooter`, which the app no longer
  places), `LocalServers` (the
  localhost servers tool's list from libproc, its wording and its scans, no AppKit; its own
  design is `2026-11-26-localhost-servers-design.md`), `Containers` (the containers tool's reads
  of the Docker Engine API over each runtime's Unix socket, its wording and its scans, no AppKit;
  its own design is `2026-11-27-containers-design.md`), `CloudLogins` (cloud CLI login expiry,
  discovery, watchers, live checks and sequential login queue, no AppKit; its own design is
  `2026-12-06-cloud-logins-design.md`), `KeepAwake` (closed-lid keep-awake state machine,
  schedule, timers, auto-off rules, battery spacing, boot check and XPC protocol, no AppKit; its
  own design is `2026-12-07-keep-awake-design.md`, plus `print-keepawake-requirement` for release
  verification), `AIUsage` (Claude, Kiro and Gemini/Antigravity quota fetching, multi-account
  settings, threshold evaluation and wording, no AppKit; its own design is
  `2026-12-08-ai-usage-design.md`), `SessionRestore` (subprocess-free live discovery and
  snapshotting of Claude Code, Kiro CLI and Antigravity sessions across Orca and Herdr.app, plus
  user-initiated restore via terminal CLIs, no AppKit; its own design is
  `2026-12-08-session-restore-design.md`), `AgentWatcher` (subprocess-free live status monitoring
  of coding-agent sessions in Herdr.app and standalone Claude Code, yellow menu bar attention when
  waiting for input/approval, and user-initiated focus via `herdr-app`, no AppKit; its own design
  is `2026-12-16-agent-watcher-design.md`), `GitWork` (panel-open-only local Git repository and
  linked worktree inspection plus confirmed clean linked worktree removal via `/usr/bin/git`, no
  AppKit; its own design is `2026-12-17-git-work-design.md`), `PullRequests` (GitHub.com open pull
  request tracking via `gh api --hostname github.com graphql`, deduplication, urgency sorting,
  menu bar attention messages, and scheduling/backoff engine, no AppKit; its own design is
  `2026-12-17-pull-requests-design.md`), `BuildFolders` (Rust `target` and Xcode DerivedData
  folders by size, and a confirmed, guarded deletion, no AppKit; its design is
  `2026-12-24-disk-space-design.md`), plus the internal `TextSanitizing` target (`DisplayText`,
  shared by `Containers`, `LocalServers`, and `SystemHealth` without adding cross-tool dependencies).
  Tests per tool target (`DisplayText` is covered in `ContainersTests`, `LocalServersTests`, and
  `SystemHealthTests`).
- CI, CodeQL, Dependabot and `release.yml` adapted from
  prince-clockin. CI and the release's test job run on the maintainer's self-hosted pool
  `prince-devtools-macos`, a fresh macOS VM per job, as prince-clockin's do (owner,
  2026-11-27): GitHub's Free plan runs 5 macOS jobs at a time for an account, and jobs waited up to
  42 minutes for one. A fork's pull request gets no macOS run, since the pool refuses
  its job. No macOS job is moved back to a GitHub-hosted runner once it has left. The release's macOS archive/sign/notarize job also runs in the pool (owner, 2026-12-17,
  since GitHub's hosted `xcode-27` pool repeatedly failed to acquire runners); its S3 upload and
  GitHub release jobs run on `ubuntu-24.04`. CodeQL's Swift scan runs on the pool
  `prince-devtools-codeql`, with Xcode 26.5, and its workflow scan on `ubuntu-24.04`.
- The AI review workflow (`.github/workflows/ai-review.yml`) triggers on `pull_request`
  (`opened`, `synchronize`, `reopened`, `ready_for_review`), never gates a merge, and calls
  `princelundgren/prince-ai-review-workflow/.github/workflows/ai-review.yml@v1` at its
  moving `v1` tag (since only that repository's maintainer can move its `v*` tags). Non-maintainer
  events (checked by the maintainer's public GitHub user id) run in a separate concurrency group and
  are skipped by the called workflow.
- **Entitlements:** `com.apple.security.automation.apple-events` only, for Cloud Logins' custom
  Terminal commands (owner, 2026-12-06; `2026-12-06-cloud-logins-design.md`). The release signs
  `KeepAwakeHelper` first, strips Sparkle's `XPCServices` before re-signing, and verifies the
  signature, hardened runtime, exact canonical entitlement equality
  (`{"com.apple.security.automation.apple-events":true}`) on the app bundle, the helper's
  `NSXPCListener` code-signing requirement against the app, and zero entitlements on
  `KeepAwakeHelper` and all remaining nested executables and bundles under `Contents/Frameworks`.
- **Releases:** Developer ID signing, `notarytool`, Sparkle feed at
  `https://updates.princelundgren.com/princedevtools/appcast.xml` (the host's prefixes carry no
  hyphen). Sparkle settings as prince-clockin's `Info.plist`: signed feed required, verification
  before extraction, daily automatic checks, no system profiling. Sparkle's pin is bumped by hand
  from its GitHub releases, since Dependabot doesn't see it.
- **Signing, notarization and Sparkle keys are reused** from the maintainer's existing release
  setup and read at release time through a short-lived OIDC credential; none is stored in this
  repository, unless that route isn't ready for the first release, when they are set as `release`
  environment secrets, as prince-clockin's are today.
- **The update upload** uses an OIDC role of its own, confined to the `princedevtools/` prefix,
  this repository's `release` environment and `v*` tags, so one app's CI can't overwrite another's
  appcast.
- **Release gates before any secret**, as prince-sleepless: the `release` environment deploys
  only from `v*` tags, a ruleset limits `v*` tags to the admin, and outside contributors' pull
  requests wait for approval. The `KeepAwake` tool ships the root `KeepAwakeHelper` daemon behind
  these updates.

### Menu bar icon

- `NSStatusItem` with an `NSPopover` hosting SwiftUI, as prince-clockin's
  `StatusItemController.swift` and `AppDelegate.swift`, so its macOS 27 popover fixes carry over.
- Two states: **normal** (the app's mark, three lines meeting in a dot, as a template image) and
  **attention** (a different symbol, red while any red message is active, yellow while only yellow
  messages are active) while `panelMessages` holds any message. Messages, not metrics, define
  attention, so every later tool raises it the same way. The symbol differs, not only the colour.
  The status item's accessibility label names the first message. No text in the menu bar.
- Opening the app while it runs opens the panel, so a menu bar that hides the icon doesn't lose
  it.
- **Right-click menu:** offers **Turn Keep Awake On** / **Off**, **Log In to N Due** (or
  **Log In** when `N == 1`, while at least one due login is not currently running or queued),
  **Install Update <version>…** (when waiting and not postponed), Settings…, Check for Updates…
  and Quit.

### Panel

```
┌──────────────────────────────────────────────────────────────┐
│ CONTROLS                    MONITORS                         │
│ ┌─────────────────────────┐ ┌──────────────────────────────┐ │
│ │ ☕ Keep Awake      ( ○ )│ │ 🌐 Servers    3 listening  › │ │  Left: tactile
│ │    Until turned off   › │ ├──────────────────────────────┤ │  direct actions
│ └─────────────────────────┘ │ 📦 Containers    2 running › │ │
│ ┌─────────────────────────┐ ├──────────────────────────────┤ │  Right: 1 grouped
│ │ !  Logins      1 exp  › │ │ ✨ AI Usage      100 % max › │ │  list (hairlines,
│ │    user@example.com     │ │    Provider · Weekly         │ │  no per-row boxes)
│ │    [ Log In ]           │ ├──────────────────────────────┤ │
│ └─────────────────────────┘ │ … Agents / Git / Build / PRs │ │
│ ┌─────────────────────────┐ └──────────────────────────────┘ │
│ │ 🗂 Sessions    6 live › │                                  │
│ └─────────────────────────┘                                  │
│                                                              │
│ SYSTEM                                     Activity Monitor ↗│  when applicable
│ ┌──────────────┬───────────────┬──────────────┬────────────┐ │
│ │ Memory       │ CPU           │ Disk         │ Processes  │ │  1×4 recessed strip
│ │ Green        │ ! 91 %        │ 70 GB free   │ 755/4 000  │ │  at the bottom
│ │ Swap 8.3 GB  │ node · 98 %   │              │ ▬▬───────  │ │  (colour only on
│ └──────────────┴───────────────┴──────────────┴────────────┘ │   yellow/red)
└──────────────────────────────────────────────────────────────┘
```

- **Uniform 520 pt bento layout, actions on top** (owner, 2026-12-08; reordered 2026-12-17): the
  first page matches the 520 pt width of the list views so navigating into a tool's detail view
  never resizes the popover, and uses horizontal space instead of stacking every tool vertically.
  **Controls** and **Monitors** sit at the top right under the menu bar arrow for a short mouse
  move to interactive actions, while the passive 1×4 **System** strip sits at the bottom.
- **Inline alerts and actions, no duplicate top banner** (owner, 2026-12-08): `panelMessages`
  continues to drive the menu bar attention icon and its accessibility label, while on the first
  page each alert and its quick action live directly on the affected surface — **Activity Monitor ↗**
  in the `SYSTEM` header (with a compact inline note under the health strip for thermal warnings or
  top-process culprits not already shown inside a cell), **Log In** / **Log In to N Due** inside the
  Logins control card, and **Register Helper** / **Open Login Items…** inside the Keep Awake card.
- **Alert wording and busy-process CPU cell**: `panelMessages` (used for the status item's
  accessibility label and inline notes) words alerts as: disk `"28 GB free on the startup disk"`,
  processes `"3,300 of 4,000 processes in use"`, and a busy process `"node has used 98 % of a core
  for 1 min"`. When a busy process turns the CPU cell red, the cell keeps the whole-machine average
  as its value and names the process on its second line (`"node · 98 %"`) in place of the window
  (owner, 2026-11-26; shortened 2026-12-05 so it fits the cell while VoiceOver keeps the full
  wording).
- **Three affordances separated by visual weight** (owner, 2026-12-08):
  - **System (`HealthMetricsView`)**: one quiet, recessed 1×4 horizontal strip with hairline
    vertical dividers and no hover chrome. Healthy metrics use neutral typography without green
    badges so warning (yellow) and critical (red) cells stand out immediately with their distinct
    symbol and subtle tint.
  - **Controls (left column)**: tactile cards for direct actions — **Keep Awake**
    (`KeepAwakeCardView`) with a native macOS switch and a disclosure row for timers, **Logins**
    (`LoginsControlCard`) with status, account detail, disclosure, and inline **Log In** button when
    due, and **Sessions** (`SessionsControlCard`) with live/restorable counts, disclosure, and
    inline **Restore** button when saved sessions are not currently running.
  - **Monitors (right column)**: one calm grouped surface (`ToolGroupView`) with hairline dividers
    and borderless hover rows (`ToolRowView`) for **Servers**, **Containers**, **AI Usage**,
    **Agents**, **Git Work**, **Build Folders**, and **Pull Requests**.
  States use distinct symbols as well as colour (yellow, red, and active accents), with Increase
  Contrast variants, and each element exposes a concise VoiceOver label and hint.
- **A tool that opens a second view** (Keep Awake, `2026-12-07-keep-awake-design.md`,
  Servers, `2026-11-26-localhost-servers-design.md`, Containers,
  `2026-11-27-containers-design.md`, Logins, `2026-12-06-cloud-logins-design.md`, AI Usage,
  `2026-12-08-ai-usage-design.md`, Sessions, `2026-12-08-session-restore-design.md`, Agents,
  `2026-12-16-agent-watcher-design.md`, Git Work, `2026-12-17-git-work-design.md`, Build Folders,
  `2026-12-24-disk-space-design.md`, and Pull
  Requests, `2026-12-17-pull-requests-design.md`): a click shows the panel's second view in place of the bento
  grid, under a header with Back and the tool's title. The update banner (when ready) stays, the
  panel keeps its 520 pt width, and it opens on the main page each time (except when a Cloud Logins,
  Keep Awake or low-disk notification opens it directly on that tool's view).
- **The process card** shows the count over the limit with a thin linear gauge under it (owner:
  "a meter").
- **No permanent footer** (owner, 2026-12-08): Settings, Check for Updates, and Quit live in the
  menu bar icon's right-click menu, keeping the popover free of bottom chrome. Sparkle's "update
  ready" banner still appears at the bottom only while an update is ready.
- **Settings in a window**, not inside the popover: thresholds for several tools won't fit a
  popover. A sidebar grouped into **App** (General — launch at login through `SMAppService.mainApp`,
  off by default — and About — the version and Check for Updates) and **Tools** (one sidebar row per
  tool that has settings; tools with multiple sub-sections use an internal segmented tab bar).
- **Units:** disk in decimal GB as Finder counts (`ByteCountFormatStyle` `.file`), memory and swap in
  `.memory` style, each formatted for the user's locale.

## System health

### Metrics

| Card | Reading | Source | Red when (default) |
|---|---|---|---|
| Memory | Apple's memory pressure; swap used as the second line | `kern.memorystatus_vm_pressure_level`, read when an event below arrives and on the 60 s tick; `DispatchSource.makeMemoryPressureSource` as the trigger; swap from `sysctlbyname("vm.swapusage")` → `xsw_usage.xsu_used` (bytes) | pressure is critical (owner: fine unless at max) |
| CPU | average CPU % over the window, all cores; and each of the user's processes as a share of one core | cumulative ticks from `host_statistics(HOST_CPU_LOAD_INFO)`; each process's `pti_total_user + pti_total_system` from `PROC_PIDTASKINFO` | average over 1 min above 80 %, or one of the user's processes above 90 % of a core in every minute of the window |
| Disk | real free space on the startup volume | `statfs("/")`: `f_bavail × f_bsize` | below 30 GB (owner: red when close to 30 GB) |
| Processes | the user's processes against the per-user limit | `proc_listpids(PROC_RUID_ONLY, getuid())`; limit the smaller of the `getrlimit(RLIMIT_NPROC)` soft limit and `kern.maxprocperuid`, a soft limit of 0 or unlimited deferring to the latter | above 80 % of the limit |

- **Memory level** (owner, 2026-11-24): the app reads `kern.memorystatus_vm_pressure_level` at
  launch, after each wake, whenever the dispatch source fires, and on the 60 s tick, and the
  value read decides the level; the event's own bits are not used. The source reports changes
  only (a test on 2026-11-24 got no event on activation), the kernel delays and smooths its
  events, and one event can carry several level bits. The sysctl is not in the SDK; the kernel
  (xnu `kern_memorystatus_notify.c`) reports it on the dispatch scale, 1 normal, 2 warning
  (which includes the kernel's "urgent"), 4 critical. It is read in one function; any other value
  leaves the card on "Not known yet".
- **Memory, yellow:** shown on the card as Apple's middle state, never red and never a message:
  Apple's guide says yellow means the Mac "might eventually need more RAM", red that it "needs
  more RAM". Warning and critical match Activity Monitor's yellow and red: under
  `memory_pressure -S` on macOS 27.2.1 (26B131), 2026-11-25, the sysctl read 2 while the graph
  was yellow and 4 while it was red.
- **Disk** (owner, 2026-11-24): real free space, matching `df` and `diskutil`, not Apple's
  "important usage" figure, which counts purgeable caches and snapshots (169 GB against 70 GB on
  one Mac) and costs 6 to 37 ms of CPU a read. The card can go red while macOS could still purge
  space; that is accepted, since a build writing to the disk sees the real free space.
- **CPU average:** the counters are machine-wide totals over all cores, 32-bit, and wrap after
  weeks of uptime (about 41 days on 12 cores), so each field's delta is `new &- old` on `UInt32`.
  Each sample stores a monotonic timestamp (`ContinuousClock`). The average uses the newest sample
  at least one window old, less the tick's 10 s tolerance, and divides by the ticks elapsed between
  the two samples, which track the real span, so a late or skipped timer fire doesn't skew it. The
  10 s of slack is there because a repeating timer keeps its schedule: a fire up to 10 s late is
  followed by a gap up to 10 s short, which still counts as a whole minute. The ring holds 17
  samples, so a window change applies at once: with the slack, 15 gaps fill the longest window,
  and the 16th covers a fire or scan more than 10 s late.
- **CPU before the window fills:** "Not known yet" until two samples exist, then "avg N min" with
  the real span, never red until the span covers the whole window, less the slack. After a wake
  the samples are dropped, and with them any CPU message.
- **CPU window:** 1 to 15 min, default 1 (owner, 2026-11-26), for a figure that follows the
  Mac closely. One minute is the 60 s tick's shortest window. A burst that holds the average over
  the threshold for a tick's gap can turn the card red, and each time the CPU message appears the
  culprit search runs, so a build alternating busy and quiet minutes can run it each minute. A busy
  process turns the card red about two to three minutes after it starts on an otherwise idle Mac,
  sooner on a busy one: a busy minute opens its
  scan, the first scan is only a baseline, and the next tick's interval fills the window.
- **One busy process** (owner, 2026-11-26): the whole-machine average can't see a runaway
  process, since one pegged core is about 8 % of a 12-core Mac. So the CPU card also turns red when
  one of the user's processes uses more than 90 % of a core in every minute of the CPU window.
  - **Per minute, not averaged:** each 60 s tick compares each process's CPU time with the
    previous tick's, over the measured span (`ContinuousClock`). Red once a run of minutes in a
    row over the threshold spans the window, less the same 10 s of slack; a quieter minute starts
    the run over, so a burst never adds up to red.
  - **Clearing:** red until a minute falls 5 points below the threshold (85 % by default), the
    process exits, or sleep or wake drops what is kept. A pid whose CPU time fell is a reused pid
    and starts over.
  - **The busiest one:** the message names the process with the highest share in the last minute;
    ties go to the first name in sort order.
  - **Scanned only when it can matter:** the tick already has the machine's busy ticks for the
    last minute. Below the clearing share of one core no process can be at it, so the tick skips
    the scan and drops what is kept. An idle Mac never scans. A raised threshold raises the gate
    too, so the minutes it drops are gone if the threshold is lowered again.
  - **The user's processes only,** as `proc_listpids(PROC_RUID_ONLY, getuid())`, since
    `PROC_PIDTASKINFO` can't read root's. The scan reads only CPU time; a name is read with
    `proc_pidpath` only for a process that is red. CPU time is in Mach absolute units, converted
    with `mach_timebase_info` as for the culprit. A scan no later than the last one recorded is
    ignored, so a scan delayed past the next tick can't count a minute twice. Kept: each pid's CPU
    time at the last scan, and each process's last 16 minutes, so a changed threshold is judged at
    once against them; the 16th covers a scan delayed more than 10 s, since the scan is a
    background task. A minute below 45 %, the clearing share of the lowest threshold Settings
    allows, forgets the process.
- **Hysteresis** for the polled metrics: CPU, disk and processes turn red past their threshold
  and clear only once back past it by a margin (5 CPU points, 2 GB, 5 % of the limit), so a value
  sitting at the line doesn't flicker. Changing a metric's own threshold drops its red first, so
  the new line is judged at once. Memory and thermal follow the kernel's own levels.
- **Thermal state:** not a card. `ProcessInfo.processInfo.thermalState` is read at launch and
  after wake, before registering for `thermalStateDidChangeNotification` (the header requires the
  property to be read first, and posts the notification on a global queue, so the handler hops to
  the main actor). `.serious` shows "Mac is running hot", `.critical` "Mac is slowing down from
  heat", with no culprit. This design's call: it costs nothing and explains slowness the four cards
  can't.

### Culprit

Found when a message appears or the panel opens while one is shown, never on the idle tick, and
once per panel opening. Until it is found, the message shows without its culprit line.

- **Only the user's own processes can be read:** `proc_pid_rusage` on root's and other users'
  processes (`kernel_task`, `WindowServer`, `mds_stores`) fails with `EPERM`. The line says so:
  "Top of your processes: …".
- **Memory:** the process with the largest `ri_phys_footprint` (`proc_pid_rusage`), the figure
  `top` shows as MEM, with its size.
- **CPU:** two readings of each process's CPU time about 2 s apart; the largest delta, over the
  span measured between them. The times
  are Mach absolute units, converted with `mach_timebase_info`. Shown as a share of one core, as
  Activity Monitor shows it, so "340 %" can sit next to the card's whole-machine figure and the
  user finds the same number there. If the user's processes account for under half of the
  machine's busy ticks over those 2 s, the line says "Mostly system processes" instead.
- **Processes:** the executable name with the most instances ("node × 312").
- **Ties** go to the first name in sort order, so repeated scans show the same process.
- **Names** come from the last component of `proc_pidpath`, not `proc_name`, which cuts names at
  32 characters. Every process name rendered in CPU cards, alert messages, VoiceOver labels, and
  culprit lines passes through `DisplayText.sanitized` (replacing control, bidi-control,
  line-separator, and paragraph-separator scalars with U+FFFD and capping at 1,024 UTF-8 bytes).
- **Disk:** no culprit and no button; the message says how much is free. macOS documents no way
  to open Storage settings. A note under the health strip names the largest build folder and opens
  Build Folders (`2026-12-24-disk-space-design.md`, "Panel").

### Settings

The System health pane holds the low-space notification's switch, on by default, and every
threshold (owner), each threshold with a range, clamped when read from
`UserDefaults` as prince-sleepless does: the memory level for red (critical, or warning for a
stricter user), CPU 50 to 100 % and its window (1 to 15 min), one process's share of a core 50 to
400 % (default 90 %), free disk 5 to 500 GB, the process share 50 to 95 %. A change is evaluated
at once, not at the next tick; a new per-process threshold applies to the minutes already kept.

## Efficiency

Owner's requirement: no idle CPU, few idle wakeups, low RAM, no leaks.

- **Event-driven first.** Memory pressure and thermal state arrive as system events. Sleep and
  wake come from IOKit's `IORegisterForSystemPower`, not `NSWorkspace` (its observers drew AppKit's
  power-queue deliveries, extra wakeups while idle); sleep pauses the timer, wake takes every
  reading at once and re-arms it.
- **At launch and wake,** every card is read once at once, then the timer is armed.
- **One timer for the rest:** every 60 s with about 10 s tolerance, so the system can coalesce it,
  reading the CPU counters, the process count, the disk free space, swap and the memory-pressure
  sysctl. Each read is a syscall or two, apart from the busy-process scan below; the reviewers
  measured `statfs` at 0.004 to 0.012 ms. No other System Health timer while the panel is closed;
  Cloud Logins arms one deadline timer while it tracks logins (`2026-12-06-cloud-logins-design.md`).
- **No App Nap assertion for System Health:** a late sample is harmless once samples carry their
  timestamp. Cloud Logins holds `.userInitiatedAllowingIdleSystemSleep` while any tracked login
  has a deadline — which with timed logins tracked is nearly always (matching `PrinceClockIn`,
  still allowing idle sleep; owner, 2026-12-06) — and never when zero logins are tracked. Keep
  Awake holds `.userInitiatedAllowingIdleSystemSleep` only while Keep Awake is active so its
  auto-off timers fire on time (`2026-12-07-keep-awake-design.md`).
- **While the panel is open:** a 2 s timer (tolerance at least 0.2 s) re-reads process count, disk,
  swap and memory pressure for the cards, and the panel takes the same reading as it opens. It
  never writes the CPU ring, and scans processes only when a message appears or the panel opens
  on one (see Culprit); it stops when the panel closes. The 60 s tick, and its busy-process scan,
  keep running beside it. The servers tool scans once as the panel opens and every 2 s while its
  list is shown (`2026-11-26-localhost-servers-design.md`, "When it scans"), and the containers
  tool reads the runtimes' sockets on the same occasions, but never runs two scans at once
  (`2026-11-27-containers-design.md`, "When it scans"). Build Folders walks its folders as the
  panel opens, on Refresh, after a deletion and on a drop in free disk space, at `.background`
  priority and with no timer (`2026-12-24-disk-space-design.md`, "When it scans").
- **No subprocesses in System Health, LocalServers, Containers, AIUsage, SessionRestore's
  discovery/snapshotting, or AgentWatcher's discovery/watching**; Cloud Logins runs the cloud
  CLIs directly by executable and argument list (never through a shell string) for user-initiated
  logins and event-triggered validity checks, plus a fixed login-shell invocation (`zsh`/`bash`,
  with a 5 s timeout, cached once it succeeds) on the first CLI invocation to resolve `PATH`
  (`2026-12-06-cloud-logins-design.md`), `KeepAwakeHelper` (an `SMAppService.daemon`
  registered only on user action) runs `/usr/bin/pmset` directly by executable and argument list
  (`-a disablesleep 0|1`), never through a shell string (`2026-12-07-keep-awake-design.md`),
  `SessionRestore` spawns `orca`, `hc`, or `herdr-app` directly by executable and argument list
  only on explicit user-initiated restore, passing Orca (`--command`) and in-place Herdr (`hc send`)
  a POSIX-quoted restore command string built through `shellQuote`
  (`2026-12-08-session-restore-design.md`),
  `AgentWatcher` invokes `herdr-app` directly by executable and argument list only on explicit
  user-initiated focus (`2026-12-16-agent-watcher-design.md`), `GitWork` invokes `/usr/bin/git`
  directly by executable and argument list (never through a shell string, with `--no-optional-locks`
  on reads and `-c core.fsmonitor=false` on every call) only while the panel is open or on explicit
  user-confirmed clean linked worktree removal (`2026-12-17-git-work-design.md`), `BuildFolders`
  runs `git rev-parse` and `git ls-files` through `GitWork`'s runner only when the user confirms
  deleting a Cargo target folder (`2026-12-24-disk-space-design.md`), and
  `PullRequests` invokes `gh` (`gh api --hostname github.com graphql`) directly by executable and
  argument list (never through a shell string) for low-frequency background polling while active
  (2–30 min, default 5 min, 10 % tolerance, paused on sleep or when inactive/unconfigured) plus
  debounced panel-open and manual refreshes (`2026-12-17-pull-requests-design.md`). While
  the panel is closed, no polling of other apps and
  no per-process scan except the busy-process one (which the tick runs only while the machine is
  busy enough for a process to be at its clearing share; see "One busy process") and
  `SessionRestore`'s low-frequency background snapshot timer (1–30 min, default 5 min, 10 %
  tolerance, paused on sleep, disabled when auto-snapshot is off). A scan of the
  user's 820 processes' CPU time, at the background priority it runs at, measured about 4 ms of CPU
  on a 12-core Mac, 2026-12-25, about 0.07 ms/s at one a minute; reading every path as well would
  add about 9 ms.
- **Low priority** (owner, 2026-11-26): every process scan, the busy-process one and the
  culprit's, runs as a `.background` priority task, so the system schedules it behind other apps'
  work and lowers its CPU and I/O priority. The result is applied when it arrives; nothing in the
  app awaits it, since awaiting would raise its priority to the waiter's.
- **The Metal timer:** once SwiftUI has drawn, the GPU driver wakes the app every 3 s for life,
  measured in prince-clockin and seen in Siri and other system apps too. This design accepts it, as
  prince-clockin did, and the budget below holds it to that.

### Budgets, measured before each release

Measured by the maintainer at the keyboard, since `powermetrics` needs root:
`sudo powermetrics --samplers tasks --show-process-energy -i 60000 -n 10`, the app launched with
`open -g` and given 20 s to settle first, as prince-clockin was measured.

| Measure | Budget |
|---|---|
| CPU, panel never opened | under 0.05 ms/s |
| CPU, panel never opened, one `yes > /dev/null` running throughout | under 0.15 ms/s (Prince, 2026-12-25), since the busy-process scan alone takes about 0.07 |
| CPU, panel never opened, timed Cloud Logins tracked (no check due) | under 0.05 ms/s |
| Interrupt wakeups (`powermetrics` Intr), panel never opened | about 1 a minute (prince-clockin: 0.4) |
| Interrupt wakeups (`powermetrics` Intr), panel never opened, timed Cloud Logins tracked | about 1 a minute |
| Interrupt wakeups, 10 min after the panel was opened once and closed | the Metal timer's ~20 a minute plus 1 |
| Interrupt wakeups, 10 min after the panel was opened once and closed, timed Cloud Logins tracked | the Metal timer's ~20 a minute plus 1 |
| Memory footprint (`footprint`, `top` MEM) after 20 panel openings | under 51 MB (prince-clockin's, measured 2026-11-24), and within about 1 MB of the figure after 5 openings |
| Memory footprint after 20 panel openings, timed Cloud Logins tracked | under 51 MB, and within about 1 MB of the figure after 5 openings |
| Leaks after 50 panel open/close cycles | none, by `leaks <pid>` on a Debug build |
| Leaks after 50 panel open/close cycles and one cancelled batch, timed Cloud Logins tracked | none, by `leaks <pid>` on a Debug build |

A measurement past its budget blocks the release.

Idle CPU, panel never opened, Release build, 2026-11-25, before the busy-process scan existed: 0.013 ms/s on average over ten 60 s
samples (0.01 to 0.02 each).

Idle wakeups on macOS 27.2.1, 2026-11-25: 1.5 a minute by this method and 1.22 over the next 30
minutes, which the owner counts as within "about 1". `powermetrics` reads Intr to 0.01 a second,
so the 60 s tick alone shows as 1.2 a minute.

## Testing

- **`SystemHealth` unit tests** with fake readings: the CPU average across a counter wrap, with
  uneven sample spacing, before the window fills, a span up to 10 s short of it, after wake and
  after a window change; the
  hysteresis margins for CPU, disk and processes; the sysctl's known and unknown values; Settings
  clamping; the low-space notification's drops and switch; the message order; a message clearing
  when its cause ends; the Mach-time conversion for the culprit; a busy process turning red only
  after a full window of minutes over the threshold, a quieter minute resetting it, its clearing
  margin, a reused pid, the scan skipped below the gate, a name read only for a red process, the
  Mach-time conversion for it, a scan older than the last one ignored.
- **Manual checks on a real Mac:**
  - Memory handling with `sudo memory_pressure -S -l warn` and `-l critical` (simulated; it
    needs root). The simulated level moves Activity Monitor's graph too, so the real
    `memory_pressure -l`, which allocates memory and can make the system kill idle processes, is
    not needed.
  - CPU held high by a busy loop for longer than the window, and a short spike that must not turn
    red; one single-threaded loop (`yes > /dev/null`) longer than the window turning the card red
    with its name while the whole-machine average stays low.
  - Disk and process thresholds set past the current value; Activity Monitor opening from the
    button; VoiceOver reading each card; the budgets above.

## Left to the builder

- The SF Symbol for the attention state and the card layout's exact sizes, in the Prince popover look.
- How the culprit's percentage and size are rounded and worded.
