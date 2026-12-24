---
status: building
verified: 2026-12-07
governs:
  - PrinceDevToolsCore/Sources/CloudLogins/**
  - PrinceDevToolsCore/Tests/CloudLoginsTests/**
  - PrinceDevTools/PrinceDevTools/CloudLogins*.swift
  - PrinceDevTools/PrinceDevTools/Logins*.swift
  - PrinceDevTools/PrinceDevTools/PresetsSettingsPane.swift
  - PrinceDevTools/PrinceDevTools/NotificationsSettingsPane.swift
  - PrinceDevTools/PrinceDevTools/Notifications.swift
  - PrinceDevTools/PrinceDevTools/TerminalOpener.swift
  - PrinceDevTools/PrinceDevTools/PrinceDevTools.entitlements
---

# PrinceDevTools: cloud logins

PrinceDevTools' fourth tool: tracks cloud CLI login expiry, alerts before sessions lapse, and runs
manual single or sequential batch logins for AWS SSO, Databricks, gcloud, Azure CLI and custom
commands. It folds standalone `PrinceClockIn`'s feature set (minus the menu bar extras listed in
Non-goals) into `PrinceDevTools` so a developer runs one menu bar app instead of two, and improves
on it with direct main-panel actions and inline timer controls.

The app's design (`2026-11-24-princedevtools-design.md`) covers the shell; this design governs the
`CloudLogins` module, its Settings panes, its panel card and second view, its notifications, and
its narrow exceptions to the shell's no-subprocess, no-entitlement and no-notification rules.

## Why

Developers who sign in to multiple cloud accounts each day lose flow when an SSO session lapses
mid-command. Running a separate menu bar app just for cloud logins duplicates the shell, update
pipeline and menu bar slot. Folding cloud logins into PrinceDevTools with full feature parity —
and fixing standalone PrinceClockIn's main ergonomic limits — lets the user retire the separate app.

## Goals

- **Full parity with `PrinceClockIn`** (owner, 2026-12-06):
  - All five login kinds: AWS SSO sessions, Databricks workspace and account profiles, gcloud
    accounts, Azure CLI tenants, and Custom logins (optionally opening a command in Terminal).
  - Automatic discovery from local CLI configs (`~/.aws/config`, `~/.databrickscfg`,
    `~/.config/gcloud/credentials.db`, `~/.azure/azureProfile.json`).
  - External login and logout detection via File System Events, including AWS's in-memory
    `refreshToken` SHA-256 fingerprint, gcloud's `rowid`, and Azure's `azureProfile.json` presence.
  - Live CLI validity checks (`databricks current-user me`,
    `gcloud config config-helper --force-auth-refresh`, `az account get-access-token`) with
    5-minute per-login cooldown, "Still valid" detection and **Check Now**.
  - Sequential login queue (one login at a time so browser SSO sign-ins don't conflict), editable
    **Presets**, **Log In to N Due**, configurable login timeout, process-group cancellation,
    in-memory failure output (**Show Output…**), keyboard navigation (`prominentAction`,
    `panelKeyResponse`), and Sparkle relaunch deferral while a batch runs.
  - macOS notifications with an optional **working-hours schedule**, grouped delivery, and
    **Log In** / **Done** notification actions.
- **Improvements over standalone `PrinceClockIn`:**
  - **Main-panel glance and one-click renewal:** the **Logins** card in the 2-column grid shows
    active/due/running state at a glance, and when any login is due the top message area shows one
    summary message with a direct **Log In to N Due** (or **Log In**) button and raises the menu
    bar attention icon.
  - **Always-reachable Set Timer:** each login tile in the Logins view offers a sibling
    **Set Timer…** button (never nested inside the tile button and never a SwiftUI `Menu`,
    avoiding macOS 27's popover activation bug), so a timer can always be adjusted whenever the
    login isn't running or queued, without waiting for a "Was that you?" prompt.
  - **Zero idle overhead when unused:** with zero logins tracked, `CloudLogins` registers no
    FSEvents watchers, arms no deadline timer, holds no App Nap assertion, never requests
    notification permission, and never resolves login-shell `PATH`.

## Non-goals

- **Automatic or background re-authentication:** logins are always started by the user (tile,
  preset, **Log In to N Due**, or notification action), never on a timer.
- **Storing or displaying tokens:** OAuth access/refresh tokens are never written to disk, logged
  or shown. Only an in-memory SHA-256 of AWS's `refreshToken` is kept for change detection.
- **Setting up CLI profiles from the app:** users configure profiles with each CLI (`aws configure
  sso`, `databricks auth login`, `gcloud auth login`, `az login`), then track them from `+`.
- **OCI or other providers in v1:** can be added later as new login kinds.
- **Pulsing menu bar icon or VoiceOver minute-countdown ticks while closed:** sharing one menu bar
  icon across tools intentionally drops `PrinceClockIn`'s pulsing `clock.arrow.circlepath` icon
  during a batch, its unseen-failure badge for non-due early renewals, and its `isVoiceOverEnabled`
  minute-tick observer (the shared status item's accessibility label names the summary message, not
  a per-minute countdown).

## Anti-goals

- **Showing AWS's hourly access-token `expiresAt` as the session end:** with `[sso-session]`,
  `expiresAt` in `~/.aws/sso/cache/*.json` is only the hourly access token that refreshes until
  the portal session ends; the real session end is stored nowhere locally.
- **Parallel logins in a batch:** concurrent browser SSO sign-ins collide in the IdP; the queue
  always runs one login at a time.
- **Prompting unused users:** never request notification permission or run shell/CLI subprocesses
  when zero logins are tracked.

## Exceptions to the shell's rules

Relaxing three rules from `2026-11-24-princedevtools-design.md` and `AGENTS.md`, scoped strictly
to `CloudLogins` (owner, 2026-12-06):

1. **Subprocesses:** `CloudLogins` runs the `aws`, `databricks`, `gcloud` and `az` CLIs directly
   by executable + argument array (never through a shell string) for user-initiated logins and
   event-triggered validity checks, plus a fixed login-shell invocation (`zsh` or `bash` only,
   with a 5 s timeout, cached once it succeeds) on the first CLI invocation to resolve `PATH`.
   System Health, LocalServers and Containers remain strictly subprocess-free.
2. **Entitlement:** the app carries `com.apple.security.automation.apple-events` and
   `NSAppleEventsUsageDescription` solely so Custom logins with a command can send a `do script`
   Apple event to Terminal. `.github/workflows/release.yml` strips Sparkle's `XPCServices` before
   re-signing, verifies exact canonical entitlement equality
   (`{"com.apple.security.automation.apple-events":true}`) on the app bundle, and verifies zero
   entitlements on all remaining nested executables and bundles under `Contents/Frameworks`.
3. **Notifications:** `CloudLogins` posts macOS notifications for expiring logins, custom logins
   waiting for **Done** or approval, and state-save failures. LocalServers and Containers still
   post no notifications; System Health posts only the low-space one
   (`2026-12-24-disk-space-design.md`).

## Approaches

1. **Import `PrinceClockInCore` as an SPM dependency from `princelundgren/prince-clockin`.**
   Shares one core with standalone `PrinceClockIn`, but adds a second external SPM dependency
   beside Sparkle and forces coordinated releases across two repositories. Rejected.
2. **Read-only cache watcher without subprocesses.** Keeps the shell's original no-subprocess and
   no-entitlement rules, but cannot run logins or live Databricks/gcloud/Azure checks, leaving the
   user running two menu bar apps. Rejected (owner, 2026-12-06).
3. **Fold `PrinceClockInCore` into a `CloudLogins` target in `PrinceDevToolsCore`.** **Chosen**
   (owner, 2026-12-06): keeps one self-contained repository with Sparkle as the only external
   dependency, preserves every proven parser, watcher, queue and test from `PrinceClockIn`, and
   lets `PrinceDevTools` replace standalone `PrinceClockIn`.

## Logins and discovery

A **login** has a display name, a kind, a session length and a timer:

- **AWS SSO session:** `[sso-session <name>]` in `~/.aws/config` (or `AWS_CONFIG_FILE`, `~`
  expanded), respecting quoted session names and trailing comments. Login runs
  `aws sso login --sso-session=<name>` with `stdin` from `/dev/null`. Default session length: 8 h.
- **Databricks profile:** a profile in `~/.databrickscfg` (or `DATABRICKS_CONFIG_FILE`) with
  `auth_type = databricks-cli`. The INI parser retains only section names, `auth_type`, `host`,
  `account_id` and `workspace_id`, discarding all other keys (such as static PATs or client
  secrets) immediately and never echoing raw lines in errors or logs. Login runs
  `databricks auth login --profile=<name>` with `stdin` from `/dev/null`. Account profiles (having
  `host` + `account_id` and no `workspace_id` or `workspace_id = none`) are tracked on their timer
  alone ("Not checked"). No default session length.
- **gcloud account:** a user account in `credentials.db` under `CLOUDSDK_CONFIG` (else
  `~/.config/gcloud`), opened with `SQLITE_OPEN_READONLY` after verifying the resolved file is a
  regular file owned by the current user (`stat`/`S_ISREG`, `st_uid == getuid()`), with
  `SQLITE_DBCONFIG_DEFENSIVE` and a 200 ms `sqlite3_busy_timeout`, and queried with a static
  `SELECT account_id, rowid FROM credentials` (never `value`). Service accounts
  (`.gserviceaccount.com`) are excluded. Login runs
  `gcloud auth login --force --no-activate --account=<email>` with `stdin` from `/dev/null`. No
  default session length; a new one starts on **No timer** (only Databricks shows the
  missing-session-length sub-card).
- **Azure CLI tenant:** a `user.type == "user"` entry outside Cloud Shell in `azureProfile.json`
  under `AZURE_CONFIG_DIR` (else `~/.azure`), stripping any UTF-8 BOM. Never reads
  `msal_token_cache.json` or `service_principal_entries.*`. `AzureAccount` preserves `user.name`'s
  original casing for display while comparing and hashing `user` case-insensitively (matching `az`),
  so discovery deduplication, presence detection and live-check cooldowns treat differently cased
  copies of the same user in one tenant as identical. Login runs
  `az login --tenant=<tenantId> --allow-no-subscriptions` with `stdin` from `/dev/null`. No default
  session length; a new one starts on **No timer** (only Databricks shows the
  missing-session-length sub-card).
- **Custom login:** user-defined name, session length and optional shell command. With a command,
  it opens Terminal strictly by bundle identifier
  (`NSAppleEventDescriptor(bundleIdentifier: "com.apple.Terminal")`) via a `do script` Apple event
  (command as direct parameter, never quoted into script source) and waits for **Done**; without a
  command, it waits for **Done** without opening Terminal.
  - **Automation permission denied** (`errAEEventNotPermitted`): the login fails without waiting
    for **Done**, its Failed sub-card says `"PrinceDevTools isn't allowed to control Terminal"`
    with **Open System Settings…** (Privacy & Security → Automation), and the batch moves on.
  - **Per-Mac command approval:** stored in `UserDefaults` (outside the portable state file) as a
    map of `[loginID: SHA-256(UTF-8 command)]`, re-verified immediately before sending the Apple
    event. In Settings, editing the command field auto-approves the new text only when the login is
    new or already approved, the full command is displayed untruncated (e.g. a multi-line editor)
    and the text contains no characters requiring escaping below; if the edited text contains any
    such character (or if an unapproved command is edited), it stays **Not yet approved** and shows
    the read-only escaped preview with **Approve Command** / **Run It** — never approved as a side
    effect of editing the name or session length. Commands modified on disk show
    **Not yet approved** with the full, untruncated command in a scrollable
    monospaced view — escaping every Unicode control (`Cc`) character except `\n` and `\r`, and
    every Unicode format (`Cf`) character, including BiDi (`U+061C`, `U+200E–U+200F`,
    `U+202A–U+202E`, `U+2066–U+2069`) and zero-width characters (`U+200B–U+200D`, `U+2060`,
    `U+FEFF`) — before **Run It** / **Not Now**.

**Lazy discovery & file safety:** CLI config discovery runs only when opening the Logins second
view's empty state or Settings → Cloud Logins (never when opening the main panel's card grid). The
config-path overrides (`AWS_CONFIG_FILE`, `DATABRICKS_CONFIG_FILE`, `CLOUDSDK_CONFIG`,
`AZURE_CONFIG_DIR`) are read from the app's own launch environment (launchd's), not the login
shell's. CLI config files (`~/.aws/config`, `~/.databrickscfg`, `~/.azure/azureProfile.json`) may
be symlinks (e.g. from dotfiles managers) and open with `O_RDONLY | O_NONBLOCK` as long as the
resolved target is a regular file owned by the current user (`fstat`: `S_ISREG`,
`st_uid == getuid()`, bounded size); `~/.aws/sso/cache/*.json` opens with
`O_RDONLY | O_NOFOLLOW | O_NONBLOCK` + `fstat` (`S_ISREG`, `st_uid == getuid()`, bounded size);
`credentials.db` checks `stat` (`S_ISREG`, `st_uid == getuid()`) before `SQLITE_OPEN_READONLY`.
Every CLI identifier (`<name>`, `<email>`, `<tenantId>`) is validated on discovery and load (non-empty, bounded length, no NUL or control characters, no leading
`-`, plus email/UUID-or-domain checks for gcloud/Azure).

Session lengths use one list everywhere: 8 hours, 12 hours, 1 day, 3 days, 7 days, **Custom…**
(1 minute to 1 year) and **No timer**.

## Timers, external detection and live checks

- **Derivation:** expiry is `loginTime + sessionLength`. States are **ok**, **expiring** (within
  the configurable warning lead time, default 30 min), **expired** (which includes **logged out**
  sessions detected on disk), **unknown** ("No timer"), **logged in with no expiry**, and **still
  valid** (timer expired, but the last live check since expiry reported valid). A login is **due**
  when expiring or expired (including logged out) and not still valid.
- **External login/logout detection (FSEvents):** watchers reconcile dynamically so only the config
  directories of currently tracked kinds are watched:
  - **AWS:** watches `~/.aws/sso/cache/` (SHA-1 of session name). Compares presence, mtime,
    in-memory SHA-256 of `refreshToken`, and rewrite timing (>15 min before `expiresAt` or past
    timer expiry = login; ambiguous rewrite while unknown or within warning window raises the
    **"Its login changed at <time>. Was that you?"** prompt, adding `"…while this Mac slept."` on
    the first check after wake). Missing file after a seen file marks **"Logged out"**.
  - **gcloud:** watches the gcloud config directory for `credentials.db` (and `-journal`/`-wal`).
    Larger `rowid` = login; missing row after a seen row = **"Logged out"**.
  - **Azure:** watches the Azure config directory for `azureProfile.json`. Listed after not =
    login; not listed after listed = **"Logged out"**.
  - **Databricks:** detected when a live check moves a tracked profile from invalid to valid.
- **Live checks:** one check at a time, with a fixed 30 s timeout (recording `"couldn't check"` on
  timeout) and the same `POSIX_SPAWN_SETPGROUP` process-group cleanup (`SIGTERM`, then `SIGKILL`
  2 seconds later, and cleaned up by `runner.killAll()` on quit). Never runs while a login of the
  same CLI runs; starting a login of a CLI cancels any in-flight check of that CLI (process-group
  `SIGTERM` → `SIGKILL`) and discards its result, and a check result older than the login's start
  is ignored. Automatic checks run at most every 5 minutes per login when a tracked Databricks
  workspace profile, gcloud account or Azure tenant enters its notification window, reaches expiry,
  or launches/wakes while due. Manual **Check Now** bypasses the 5-minute cooldown.
  - **Databricks:** `databricks current-user me --profile=<name>` with `stdin` and `stdout` to
    `/dev/null` (no-credentials error on stderr = invalid).
  - **gcloud:** `gcloud config config-helper --force-auth-refresh --account=<email> --format=none`
    with `stdin` and `stdout` to `/dev/null`; invalid only on documented reauth / `invalid_grant` /
    missing-credentials stderr strings.
  - **Azure:** `az account get-access-token --tenant=<tenantId> --output=none` with `stdin` and
    `stdout` to `/dev/null`, only when the default subscription's `user.name` matches the tracked
    user (otherwise skipped, keeping the last check result unchanged); invalid only on documented
    MSAL cache miss or Entra `AADSTS*` sign-in-required codes.
  - A failed check (offline, VPN down) records `"couldn't check"` without changing validity.

## Running logins, PATH resolution and queue

- **Lazy login-shell `PATH` resolution:** runs once, on the first CLI login or live check (never
  eagerly; a launch with a due checkable login triggers it then). Allowlists only `/bin/zsh` and
  `/bin/bash` (any other shell falls back to standard Homebrew, `/usr/local` and system paths),
  runs with `stdin` from `/dev/null` in its own process group with a 5 s timeout and
  `SIGTERM` → `SIGKILL` cleanup, extracts **only** `PATH` framed by unique start/end sentinels, and
  sanitizes entries (absolute paths only, dropping empty, relative or world-writable directories).
  On timeout or a missing sentinel, falls back to the standard paths for the rest of this launch
  (a manual **Check Now** or the next launch tries again).
- **Sequential queue:** every login trigger (tile click, **Log In to N Due**, preset, message-area
  button, notification action, right-click menu) feeds one sequential queue. Logins already running
  or queued are not duplicated.
- **Unapproved custom command in a batch:** if a queued Custom login has an unapproved command, the
  queue pauses on it, switches to the Logins second view (when the panel is open), and posts a
  notification whose body click opens the panel on the Logins second view (it carries no **Run It**
  action), so the user chooses **Run It** or **Not Now** beside the escaped command; when a Custom
  login waits for **Done**, it switches to the Logins view and posts a notification with **Done**.
- **Timeouts and process-group cleanup:** each login has a configurable timeout (Settings pop-up
  offers 2, 5, 10 or 15 min, default 5 min; a hand-edited value outside those four is
  kept and clamped to 2 min–24 h on load, matching `PrinceClockIn`). Every CLI spawns via `posix_spawn` with
  `POSIX_SPAWN_SETPGROUP` (`pgroup = 0`) so timeout or **Cancel All** signals only that CLI's
  process group (`SIGTERM`, then `SIGKILL` 2 seconds later, cancelling the `SIGKILL` timer once
  reaped).
- **Quit and updates:** quitting while a batch runs calls `updater.dropPostponedRelaunch()`,
  cancels the batch, and waits up to 3 seconds in `applicationShouldTerminate`;
  `applicationWillTerminate` calls `runner.killAll()` to clean up any surviving process groups.
  Sparkle postpones relaunch for an update while a batch runs (`shouldPostponeRelaunchForUpdate`),
  and `PanelFooter` shows `"Version <x> installs after the logins finish"` without `View…`.
- **Failure output:** kept in memory only, capped to a 64 KiB tail buffer, and expandable inline
  via **Show Output…**.

## Notifications and working hours

- `UNUserNotificationCenter.current().delegate` is installed at launch (needed for
  notification-triggered launches), while Cloud Logins' own `requestAuthorization()` and the
  "Notifications off" banner check run only once at least one login is tracked.
- One grouped notification when logins enter their warning window (or at launch / wake /
  working-hours start for ones that passed while asleep or closed), with a **Log In** action that
  starts those logins. Clicking the notification body while the app is running opens the panel
  directly on the Logins second view (hiding Servers/Containers if shown); a click that launches
  the app opens no panel (matching `PrinceClockIn`).
- Optional **Notification schedule** (working hours + weekdays in Settings → Cloud Logins →
  Notifications): holds
  expiry notifications outside the allowed window and delivers them grouped at the next start.
  Menu bar attention, panel status and live checks never wait for working hours.
- Custom logins waiting for **Done** or command approval, and state-save failures, post an
  immediate notification.
- If macOS notification permission is denied (while ≥1 login is tracked), a one-time dismissible
  banner appears in the Logins view (and permanently in Settings → Cloud Logins → Notifications)
  with
  **Open System Settings…**.

## Panel and Settings integration

### Main panel: message area and card

- **Message area:** `CloudLogins` follows the shell's "messages define attention" invariant and
  contributes messages in panel order (after the System Health, Servers and Containers messages):
  - When one or more logins are **due** (expiring, expired or logged out): one summary message —
    naming the single login when only one is due (e.g. `"prod expired"` or `"prod expiring in
    18m"`), or the counts when several are (e.g. `"2 cloud logins expiring"`, `"1 expired, 1
    expiring"`). Uses `PanelTone.red` for expired/logged-out and `PanelTone.yellow` (warning) when
    only expiring; either raises the menu bar attention icon so expiring logins are never missed.
    Carries a **Log In to N Due** (or **Log In** when `N == 1`) button shown while at least one due
    login is not currently running or queued (`N` counts those logins; clicking adds them to the
    queue, joining any running batch; hides when `N == 0`). Trailing action buttons in `MessageArea`
    use `ViewThatFits` (side-by-side when they fit, stacked vertically when **Open Activity
    Monitor** and **Log In to N Due** both appear at 320 pt).
  - When `cloud-logins.json` was unreadable or unsupported at launch and couldn't be set aside:
    `"Couldn't read cloud logins"` (detail `"Couldn't set the file aside; changes won't be saved in
    this session."`, `PanelTone.red`), driving the red menu bar attention icon (`StatusItemController`)
    and `LoginsControlCard`'s red error subtitle, with the full non-dismissible banner in `LoginsView`.
  - When saving `cloud-logins.json` fails (shown after the due summary): `"Couldn't save cloud
    logins"` (detail `"Changes will be lost when PrinceDevTools quits."`, `PanelTone.red`), so
    clicking the red menu bar icon immediately explains why it is red.
  - A failed early renewal of a non-due login turns the Logins card red and shows its error inline
    in the Logins view without raising a message-area alert; a failed due login stays due in the
    message area.
- **Logins card** (7th card in `CardGrid`, row 4 left):
  - Title: `"Logins"`.
  - Tone:
    - `.notKnown` before initial load;
    - `.info` when zero logins are tracked or all tracked logins have **No timer** (`unknown`) and
      none is failed;
    - `.green` when at least one tracked login is ok, logged in with no expiry, or still valid, and
      none is due or failed (`unknown` logins do not pull `.green` down);
    - `.yellow` when any login is expiring and none is expired, logged out or failed;
    - `.red` when any login is expired, logged out or failed;
    - while a batch runs, `.red` if any login not currently running or queued is expired, logged
      out or failed; `.yellow` if any login not currently running or queued is expiring; otherwise
      `.info`.
  - Value & detail: e.g. `"4 active"` / `"Next in 3h 12m"`, `"2 expiring"` / `"prod in 18m"`,
    `"1 expired"` / `"dev, 1 expiring"`, `"Logging in…"` / `"1 of 2"`, `"No timers"` /
    `"2 tracked"`, or `"None tracked"` / `"Click to set up"`.
  - Clicking the card opens the panel's second view (**Logins**).
- **Right-click status item menu:** adds a right-click `NSMenu` to `StatusItemController`
  (available even when 0 logins are tracked): **Log In to N Due** (or **Log In** when `N == 1`;
  same rule as the message area — shown while at least one due login is not currently running or
  queued, hidden when `N == 0`), **Install Update <version>…** (when waiting and not postponed),
  **Settings…**, **Check for Updates…** and **Quit**.

### Second view: Logins

Uses PrinceDevTools' standard 320 pt panel width (avoiding a width jump when opening from the
cards), capped to the screen's `visibleFrame` height via `panelListHeights`, with **Back**, title
`"Logins"`, and **Check Now** in the header (shown when at least one checkable login is tracked,
disabled with a reason tooltip while a check or CLI login is running):

1. **Banners** (at most two, highest priority first — a third waits until one clears): State set
   aside (Show in Finder… / Dismiss) or State not set aside (Show in Finder…, non-dismissible while
   saving is paused for the session), Save failed (Try Again), Notifications off (Open System
   Settings…).
2. **Batch card** while a batch runs: current login, progress (`"1 of 2"`), next login or custom
   **Done** prompt, failure count, and **Cancel All**.
3. **Login tiles** in Settings order (scrolling past 8 tiles): a sibling HStack with the main
   clickable tile button (state symbol, name, kind or due status, and trailing **Log In** always
   visible on due tiles or on hover for non-due tiles) beside a trailing icon button **Set Timer…**
   (VoiceOver label `"Set timer for <name>"`, disabled while that login is running or queued, since
   its timer is about to be reset; enabled for unapproved logins; never nested inside the tile
   button). Inline sub-cards for Failed (**Try Again**, **Show Output…**), **Logged in
   elsewhere?** (**Mark as Logged In**, **Log In**, **Set Timer…**), **Still valid** (**Edit
   Session Length…**), **Not yet approved** (full monospaced command, **Run It**, **Not Now**),
   Databricks missing session length, and inline **Set Timer** (**Expires In** hours/minutes or
   **Logged In At** clock time, **Session Length** pop-up, live expiry caption, **Cancel** and
   **Set**). Pressing **Escape** cancels an open inline **Set Timer** form before closing the
   popover (`PanelHostingController.cancelOperation(_:)`).
4. **Log In to N Due** button when 2 or more due logins are not currently running or queued (`N`
   counts those logins; hidden when `N == 1` because that single due tile's own **Log In** is
   visible directly beside it, and hidden when `N == 0`).
5. **Presets** section (scrolling past 5 tiles): one tile per preset; clicking starts its batch.
6. **Empty state** when zero logins are tracked: shows discovered CLI count and **Add Logins…**
   (opens Settings → Cloud Logins on the Logins tab with `+` open).

### Settings window

Adds one **Cloud Logins** (`person.badge.key`) entry under **Tools** in `SettingsPane`, with a
segmented tab bar switching between three sub-panes (preserving `PrinceClockIn`'s commit-on-close
`onDisappear` and `LoginsPaneRequest` deep-link):
- **Logins**: tracked list with drag-to-reorder and empty-state placeholder,
  `+` (`NSMenu` listing **Add All N Found** when multiple untracked logins are discovered, each
  discovered untracked login, and Custom Login…), `−` (confirming if in presets), **Check Now**
  (when at least one checkable login is tracked), Setup Guide link to `README.md` ("Set up your
  logins"), Login timeout pop-up, and the selected login's detail form (Name, Session length,
  Custom command with plaintext warning and explicit **Approve Command** when unapproved).
- **Presets**: create, rename, reorder and edit ordered login sets.
- **Notifications**: warning lead time (default 30 min), notification schedule (working
  hours + weekdays), and notification-permission notice if disabled.

### Persistence

- Directory `~/Library/Application Support/PrinceDevTools/` is created with mode `0700`. State
  lives at `cloud-logins.json` and is written atomically via a uniquely named temp file in the same
  directory (`cloud-logins.json.<random>.tmp`, `open(..., O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW,
  0600)`, retrying on `EEXIST`), flushed with `fcntl(fd, F_FULLFSYNC)` (falling back to `fsync(2)`
  only when unsupported) before `close(2)` + `rename(2)`; stale `cloud-logins.json.*.tmp` files are
  removed at load. Set-aside backups get a timestamped unique name the same way. If setting an unreadable or
  unsupported file aside fails, `load()` returns `.unreadableNotSetAside`, the session shows a
  non-dismissible notice, and neither `CloudLoginsStore.save(_:)` nor `Coordinator` overwrites the
  file during that session.
- Loading opens the file once with `O_RDONLY | O_NOFOLLOW | O_NONBLOCK`, verifies via
  `fstat` (`S_ISREG`, `st_uid == getuid()`, `st_size <= 1 MiB`), clamps `sessionLength`
  (`1 min–1 year`), `warningLeadTime` (`1 min–24 h`, default 30 min) and `loginTimeout`
  (`2 min–24 h`), caps login/preset counts, deduplicates IDs, and drops dangling preset references.

## Efficiency

- **Zero tracked logins:** no FSEvents stream, no deadline timer, no App Nap assertion, no
  notification authorization prompt, no login-shell `PATH` subprocess, zero background work.
- **With tracked logins:** purely event-driven (dynamic FSEvents on only the config directories of
  tracked kinds + one deadline timer for the next notification/expiry/check, 1 s tolerance).
  **App Nap trade-off:** holding `.userInitiatedAllowingIdleSystemSleep` while any tracked login
  has a deadline means App Nap is held off nearly continuously whenever timed logins are tracked
  (matching `PrinceClockIn`, while still allowing idle system sleep; owner, 2026-12-06). Sleep and
  wake arrive through `AppDelegate`'s existing `SystemPowerObserver` (`IORegisterForSystemPower`),
  never `NSWorkspace` wake notifications; clock and time-zone changes arrive via
  `NSSystemClockDidChange` and `NSSystemTimeZoneDidChange`, and wake calls
  `CloudLoginsMonitor.systemDidWake()`. No polling.
- Re-measure PrinceDevTools' release budgets (`powermetrics` CPU, interrupt wakeups, `footprint`,
  `leaks`) both with 0 logins tracked and with tracked logins before shipping.

## Shell changes

- `PrinceDevToolsCore/Package.swift`: add `CloudLogins` library target and `CloudLoginsTests`.
- `PanelKit/Colors.xcassets`: add `Running` (purple), `Accent` and `Link` colour tokens with
  light, dark and Increase Contrast variants (≥4.5:1).
- `PanelKit/MessageArea.swift`: generalize trailing action buttons (`ViewThatFits` stacking at
  320 pt) and allow `PanelTone.yellow` warning messages beside `PanelTone.red`.
- `PanelKit/PanelFooter.swift`: add postponed-relaunch state (`"Version <x> installs after the
  logins finish"`, hiding `View…`).
- `PrinceDevTools/PrinceDevTools/PanelView.swift`: add the Logins card (row 4 left in `CardGrid`),
  add `LoginsView` to the second-view router with `panelListHeights`, and support opening directly
  on `LoginsView` from a notification click.
- `PrinceDevTools/PrinceDevTools/SettingsView.swift`: group `SettingsPane` into **App** (General,
  About) and **Tools** (System Health, Cloud Logins), host Logins, Presets and Notifications under
  Cloud Logins' segmented tab bar, and support the `LoginsPaneRequest` deep link.
- `PrinceDevTools/PrinceDevTools/StatusItemController.swift`: observe `CloudLogins` messages
  alongside `HealthMonitor`, render the attention icon yellow when only `.yellow` messages are
  present (red when any `.red` message is present), and add the right-click status item `NSMenu`.
- `PrinceDevTools/PrinceDevTools/AppDelegate.swift`: forward `SystemPowerObserver` sleep/wake to
  `CloudLoginsMonitor` (calling `systemDidWake()`), observe `NSSystemClockDidChange` and
  `NSSystemTimeZoneDidChange`, add Control-click guard (`!event.modifierFlags.contains(.control)`)
  to `popoverShouldClose`, wrap panel in `PanelHostingController` (`cancelOperation(_:)`), add
  `applicationShouldTerminate` (`dropPostponedRelaunch()` + 3 s batch cleanup wait) and
  `applicationWillTerminate` (`runner.killAll()`), open the Logins second view on notification
  click, and support opening Settings directly on Logins with `+` popped open.
- `PrinceDevTools/PrinceDevTools/Updater.swift`: wire `SPUUpdaterDelegate` for
  `shouldPostponeRelaunchForUpdate` and `dropPostponedRelaunch()`.
- `PrinceDevTools/project.yml`: add `CloudLogins` product and
  `CODE_SIGN_ENTITLEMENTS: PrinceDevTools/PrinceDevTools.entitlements`.
- `PrinceDevTools/PrinceDevTools/Info.plist`: add `NSAppleEventsUsageDescription`.
- `README.md`: add `"Set up your logins"` section for Settings → Cloud Logins' Setup Guide link.
- `.github/workflows/release.yml`: keeps stripping Sparkle's `XPCServices` before re-signing,
  updates the entitlement step to verify exact canonical JSON
  `{"com.apple.security.automation.apple-events":true}` via `plutil -convert json` + `jq -cS '.'`
  on the app bundle, and verifies zero entitlements on all remaining nested executables and bundles
  under `Contents/Frameworks`.
- Update `docs/superpowers/specs/2026-11-24-princedevtools-design.md`, `AGENTS.md` and this
  spec's `status` once Cloud Logins lands to drop the pre-landing entitlement and right-click
  qualifiers.

## Testing

- **Unit tests (`CloudLoginsTests`):** INI parser (quoted sessions, trailing comments, discarding
  non-allowlisted Databricks keys), AWS cache heuristics (refresh-token hash, 15-min renewal
  window, ambiguous "Was that you?" + wake wording, logout), gcloud `rowid` and Azure presence
  detection, CLI config opens (symlink to own regular file accepted; symlink in `sso/cache`
  refused; other user's, non-regular and oversized targets refused; `credentials.db` `stat` checks),
  CLI identifier validation, login-shell `PATH` resolution (shell allowlist, sentinel extraction,
  timeout and missing-sentinel fallback) and `PATH` sanitization, Databricks/gcloud/Azure live-check
  stderr parsing, 30 s timeout and process-group `SIGTERM` → `SIGKILL` cleanup, 5-min cooldown
  (with manual **Check Now** bypass and case-insensitive Azure user matching across discovery and
  cooldown), and cancelling/discarding an in-flight check when a login of
  the same CLI starts, `LoginQueue` ordering/timeout/cancellation/unapproved-pause and
  `errAEEventNotPermitted` Automation-denied failure mapping, `CommandApproval` SHA-256 binding, edit
  auto-approval (only new/approved logins with no escapable characters; unapproved stays
  unapproved; name/session-length edits never approve), and escaping of every `Cc` (except `\n` and
  `\r`) and every `Cf` character (including `U+00AD`, tag characters, BiDi and zero-width ones),
  `WorkingHours` DST/midnight spans, `Store` `0600` atomic save/set-aside (including
  `F_FULLFSYNC` / `fsync` fallback flushing before rename, saving with a leftover temp file present,
  and keeping an unreadable file untouched without saving over it when set-aside fails), load
  rejecting a symlink, a non-regular file, another
  user's file and a file over 1 MiB, clamping of out-of-range lengths and timeouts, count caps,
  duplicate-ID removal and dangling preset references, `TickDeadline`, `panelListHeights`,
  yellow-only vs red menu bar attention states, and
  all card / message / tile / preset / VoiceOver wording.
- **CI / CodeQL:** verify new SwiftUI views build under both Xcode 27.2 (`build-and-test`) and
  Xcode 26.6 / Swift 6.2 (`.github/workflows/codeql.yml`).
- **Manual checks on a real Mac:**
  - Run a real AWS SSO login and a multi-login preset sequentially; verify browser opens, timer
    starts, and Cancel All terminates the CLI process group.
  - Run `aws sso login` in a separate terminal and verify FSEvents updates the timer without
    polling.
  - Verify expiring/expired summary appears in the main panel's message area, raises the menu bar
    attention icon, and **Log In to N Due** starts the batch directly (switching to Logins when a
    Custom login needs **Done** or **Run It**).
  - Verify notifications arrive on time (and wait outside working hours), denying Terminal
    Automation surfaces the Failed sub-card with **Open System Settings…**, Escape cancels Set
    Timer before closing the popover, Control-click closes the popover cleanly, and `powermetrics`
    budgets pass both with 0 logins and with tracked logins.
