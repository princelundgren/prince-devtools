---
status: building
verified: 2027-01-02
governs:
  - PrinceDevToolsCore/Sources/KeepAwake/**
  - PrinceDevToolsCore/Sources/print-keepawake-requirement/**
  - PrinceDevToolsCore/Tests/KeepAwakeTests/**
  - PrinceDevTools/KeepAwakeHelper/**
  - PrinceDevTools/PrinceDevTools/KeepAwake*.swift
  - PrinceDevTools/PrinceDevTools/LaunchDaemons/com.princelundgren.princedevtools.keepawake.helper.plist
  - .github/workflows/release.yml
---

# PrinceDevTools: keep awake

PrinceDevTools' fifth tool: keeps a MacBook awake with the lid closed, on battery and with no
external display, so long-running work such as coding agents keeps going, and lets the Mac sleep
again on a timer, a weekday schedule, a battery floor or Low Power Mode.

The app's design (`2026-11-24-princedevtools-design.md`) covers the shell; this design governs the
`KeepAwake` core module, its privileged `SMAppService.daemon` helper, its main-panel row and
second view, its Settings pane, its notifications, and its narrow exceptions to the shell's
no-subprocess and no-notification rules.

## Why

With the lid closed, on battery and with no external display, a MacBook sleeps even while an app
holds a sleep assertion (`caffeinate`). The one setting that overrides the lid is
`pmset -a disablesleep 1`, which sets `SleepDisabled` on the IORegistry's `IOPMrootDomain` and
needs root. It is undocumented (`man pmset` doesn't list it) and persisted in
`/Library/Preferences/com.apple.PowerManagement.plist`, so it survives a restart unless cleared.

Folding keep-awake into PrinceDevTools lets a developer flip one switch in the same menu bar panel
they already run, without maintaining a separate app, sudoers drop-in, or polling loop.

## Goals

- **Control card plus second view** (Prince, 2026-12-08): the **Keep Awake** card
  (`KeepAwakeCardView`, top of the CONTROLS column in `PanelView`) has two rows: a header with a
  trailing switch that toggles On/Off, and a status line with `›`. The header and the status line
  open the Keep Awake second view (timers, countdown, status and helper approval); an inline button
  below registers or approves the helper when needed. Never nests a button inside a button.
- **Full feature set** (owner, 2026-12-07):
  - **Auto-off timer:** until turned off (`∞`), `30m`, `1h`, `2h`, `4h`, or until a time of day
    (`DatePicker`), using a row of buttons (never a SwiftUI `Menu`, avoiding macOS 27's popover
    activation bug), with a live 1 s countdown while the panel is open.
  - **Weekday schedule:** one start/end window (cross-midnight supported) and weekdays, acting
    either **Automatic** or **Notify me** (with Turn On / Turn Off notification actions), with
    DST-safe once-per-boundary tracking, wake/launch catch-up, and manual/auto-off override holds
    until the next window start.
  - **Battery floor** (default 20 %, on battery): always switches off and refuses a switch-on.
    **Low Power Mode** (default on, on battery): switches off when enabled during a run; a manual
    switch-on while already in Low Power Mode works and stays on; a schedule start does not switch
    on while in Low Power Mode. After either auto-off, it stays off when the charger returns or Low
    Power Mode ends, and posts a notification explaining why.
  - **Adopt external flag:** if `SleepDisabled` is already `1` (set by `pmset` or another tool) and
    the helper is approved, Keep Awake adopts it as On with crash safety and auto-off rules armed.
  - **Crash safety:** a privileged helper (`SMAppService.daemon`) guards active XPC connections and
    restores `disablesleep 0` when the last guarding connection ends (quit, crash, `kill -9`) or on
    `SIGTERM`.
  - **Safe restarts:** the helper clears `SleepDisabled` at every new boot (detected by
    `kern.bootsessionuuid`). Optional **Stay on after a restart** (off by default, requires Launch
    at login) switches Keep Awake back on at login after a power-off/restart (never after a plain
    logout) and resumes any remaining timer.
  - **Passive menu bar icon** (owner, 2026-12-07): keeping the Mac awake is normal operation, so
    the shared menu bar icon stays normal while Awake. Attention is raised only when user action is
    needed (e.g., Login Items approval required while On, or `Couldn't change sleep`).
  - **Zero cost and never registered when unused:** the helper is never registered until the user
    turns Keep Awake on (or turns off an adopted flag). On a Mac that never uses Keep Awake
    (including desktop Macs that intentionally keep `SleepDisabled=1`), the helper is never
    registered, never runs at boot, and Keep Awake holds no timers, power observers or App Nap
    assertions.
  - **Sparkle relaunch deferral:** shares `Updater`'s `shouldPostponeRelaunchForUpdate` with Cloud
    Logins so an installed update waits while either a login batch runs or Keep Awake is active.

## Non-goals

- Keeping the display awake or simulating user activity.
- A sudoers drop-in or shell string for `pmset`.
- An App Store build (the sandbox cannot register a privileged `SMAppService.daemon`).
- Limiting Keep Awake to admin accounts once approved (any local user account can use the helper
  after an admin approves it in System Settings → Login Items).
- A watchdog in the helper for a hung app.

## Architecture

### Targets and identifiers

- **`PrinceDevToolsCore` targets:**
  - `KeepAwake`: pure Swift 6 library (no AppKit, no ServiceManagement) holding the state machine
    (`Controller`), schedule (`Schedule`), timer durations (`KeepAwakeDuration`), auto-off rules
    (`AutoOff`), battery-check spacing (`BatteryCheck`), guard count (`GuardBook`), boot-session
    check (`BootCheck`, `BootFile`, `BootSession`), IORegistry `SleepDisabled` reader
    (`SleepFlagReader`), `pmset` command builder (`PmsetCommand`), XPC protocol
    (`KeepAwakeHelperProtocol`), helper service (`HelperService`), listener code-signing
    requirement (`ListenerRequirement`), serial call queue (`SerialCallQueue`), and
    presentation/wording helpers (`KeepAwakeText`).
  - `print-keepawake-requirement`: tiny executable in `PrinceDevToolsCore` used by `release.yml` to
    print the exact code-signing requirement the helper compiles, so CI verifies the signed app
    against the same string.
  - `KeepAwakeTests`: unit tests for all `KeepAwake` logic.
- **`PrinceDevTools` app & helper targets (`PrinceDevTools/project.yml`):**
  - `KeepAwakeHelper`: macOS command-line tool target, `PRODUCT_NAME` and
    `PRODUCT_BUNDLE_IDENTIFIER` `com.princelundgren.princedevtools.keepawake.helper`, embedded
    `Info.plist` (`CREATE_INFOPLIST_SECTION_IN_BINARY: YES`), copied into `Contents/MacOS/` of
    `PrinceDevTools.app`, carrying **zero entitlements** and hardened runtime.
  - LaunchDaemon plist at
    `Contents/Library/LaunchDaemons/com.princelundgren.princedevtools.keepawake.helper.plist`
    with `Label`, `BundleProgram` (`Contents/MacOS/com.princelundgren.princedevtools.keepawake.helper`),
    `MachServices`, and `RunAtLoad: true`.

### Privileged helper (`KeepAwakeHelper`)

- **XPC code-signing requirement:** `NSXPCListener.setConnectionCodeSigningRequirement(_:)` binds
  accepted clients to `identifier "com.princelundgren.princedevtools"`, `anchor apple generic`,
  and the helper's own signing team (`SecCodeCopySelf` + `SecCodeCopySigningInformation`); Release
  builds also require Developer ID leaf/intermediate OIDs (`1.2.840.113635.100.6.2.6` and
  `1.2.840.113635.100.6.1.13`). Refuses to resume if unsigned or without a team.
- **Process execution:** runs `/usr/bin/pmset` directly by path and argument array (`["-a",
  "disablesleep", "1"|"0"]`), never via a shell.
- **Read-back confirmation with bounded retry:** after `pmset` exits 0, `IOPMrootDomain`'s
  `SleepDisabled` property can lag by up to ~0.4 ms before reflecting the write. The helper polls
  `SleepFlagReader.read()` in short bounded steps (up to 50 ms) before reporting failure.
- **Signal handling (Swift 6 isolation safe):** `signal(SIGTERM, SIG_IGN)` at startup, and
  `DispatchSource.makeSignalSource(signal: SIGTERM, queue: signalQueue)` on an explicit serial
  queue with a `@Sendable` handler that calls `service.terminate()`, restoring sleep if any
  connection guards before exiting.
- **Boot check:** stores the last seen `kern.bootsessionuuid` in
  `/Library/Application Support/PrinceDevTools/keepawake-boot-session` (directory `0700`, file
  `0600`, atomic write). A missing file is a fresh registration (preserves an existing flag for
  adoption); a different or undecodable UUID is a new boot and clears `SleepDisabled` to `0`.
- **Idle exit:** exits 5 s after its last reply whenever no connection guards, whatever
  `SleepDisabled` reads; launchd restarts it on demand.

### App integration (`KeepAwakeMonitor`)

- **Helper client (`KeepAwakeHelperClient`):** serializes XPC calls (`SerialCallQueue`), confirms
  `protocolVersion` on each connection, uses `@Sendable` closures on
  `remoteObjectProxyWithErrorHandler` and all XPC handlers (preventing Swift 6 main-actor traps on
  XPC failure/revocation), fails a call the helper hasn't answered in 20 s and drops its
  connection (XPC reports no error while launchd fails to start the helper), and re-registers after
  an app build change while off: calls `SMAppService.unregister(completionHandler:)` then
  `register()`, retrying with bounded backoff (250 ms, 500 ms, 1 s) if `register()` transiently
  throws `SMAppServiceErrorDomain Code=1` while status is `.notRegistered`.
- **External flag observation:** observes Darwin notification
  `com.apple.system.powermanagement.prefschange` always (zero idle cost) and reads `SleepDisabled`
  from IORegistry on each notification, plus at launch, panel open, wake, and timer/schedule ticks.
- **Power & battery monitoring (only while On):** observes `kIOPSNotifyPowerSource` via
  `notify_register_dispatch` and `NSProcessInfoPowerStateDidChange`; on battery, takes one
  `IOPSCopyPowerSourcesInfo` snapshot per one-shot timer spaced to ~half the estimated time to the
  floor (minimum 60 s).
- **Sleep/wake, clock, power-off:** wake arrives from `AppDelegate`'s `SystemPowerObserver`; clock
  and time-zone changes from `NSSystemClockDidChange` / `NSSystemTimeZoneDidChange`; power-off from
  `NSWorkspace.willPowerOffNotification`.
- **Notifications:** shares `UNUserNotificationCenter.current()` with Cloud Logins (`CloudLoginsMonitor`
  is the delegate and forwards Keep Awake categories to `KeepAwakeMonitor` via `AppDelegate`, while
  `Notifications.swift` registers Keep Awake's categories `KEEP_AWAKE_SCHEDULE_ON`,
  `KEEP_AWAKE_SCHEDULE_OFF`, and `KEEP_AWAKE_INFO` alongside Cloud Logins' categories).
  Authorization is requested only when a schedule or auto-off rule could notify.
- **Panel UI & Settings:**
  - `KeepAwakeCardView` in `PanelView`: a two-row control card with a trailing switch, opening
    `KeepAwakeView` (second view with an On/Off disc button, status/countdown line, duration
    buttons `∞`/`30m`/`1h`/`2h`/`4h`/`⏰` and an until-time picker; the status line opens the
    helper registration or Login Items approval when needed).
  - Right-click status item menu: adds a Keep Awake toggle item (Turn Keep Awake On / Off).
  - `SettingsView`: adds **Keep Awake** under **Tools** (schedule, battery floor, Low Power Mode,
    Stay on after a restart, helper status + Open Login Items).
- **Release pipeline (`.github/workflows/release.yml`):**
  - Signs `Contents/MacOS/com.princelundgren.princedevtools.keepawake.helper` first with Developer
    ID, `--options runtime --timestamp`, zero entitlements.
  - Verifies the helper has hardened runtime, zero entitlements, and the same team as the app.
  - Verifies the signed app satisfies `codesign --verify --strict -R "=<requirement>"` using the
    exact requirement printed by `print-keepawake-requirement`.

## Testing

- **`KeepAwakeTests`:** schedule boundaries & DST fall-back/spring-forward, catch-up & override
  holds, duration calculations, battery check spacing, auto-off rules (battery floor + Low Power
  Mode interactions), `Controller` state transitions (toggle, adopt, helper approval, restart
  resume, crash recovery, update re-registration), `HelperService` (`HelperServiceTests`),
  `GuardBook`, `BootCheck`, `BootFile`, `ListenerRequirement`, `PmsetCommand`, `SerialCallQueue`,
  and `KeepAwakeText` wording.
- **CI / CodeQL:** builds under both Xcode 27.3 (`build-and-test`) and Xcode 26.5 / Swift 6.3
  (`codeql.yml`).
- **Live macOS checks (before shipping):** register and approve helper in Login Items, verify
  `SleepDisabled` toggle and closed-lid awake, `SIGTERM` and `kill -9` crash recovery restoring
  `SleepDisabled=0`, XPC revocation without app crash, external `pmset` adoption via `prefschange`,
  and `powermetrics` idle budget when Keep Awake is unused.
