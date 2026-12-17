---
status: building
verified: 2026-12-17
governs:
  - PrinceDevToolsCore/Sources/PullRequests/**
  - PrinceDevToolsCore/Tests/PullRequestsTests/**
  - PrinceDevTools/PrinceDevTools/PullRequestsMonitor.swift
  - PrinceDevTools/PrinceDevTools/PullRequestsView.swift
  - PrinceDevTools/PrinceDevTools/PullRequestsSettingsPane.swift
---

# PrinceDevTools: Pull Requests design

The tenth tool in PrinceDevTools: tracks your open GitHub.com pull requests (**authored**,
**review requested**, and **assigned**) with CI check rollup, review decision, mergeability, and
draft status, raises configurable menu bar attention when CI fails or a review is needed, and opens
any pull request in your browser with one click.

## Goals

- **Zero manual token setup and zero Keychain ACL dialogs:** invokes the installed GitHub CLI
  (`gh api --hostname github.com graphql`) directly by executable path and argument list (never
  through a shell string), reusing the user's existing `gh auth login` session.
- **Single GraphQL request per poll:** fetches all enabled categories (`authored`,
  `reviewRequested`, `assigned`) in one combined GraphQL query (12 requests/hour at the default
  5 min interval against GitHub's 5,000/hour GraphQL budget).
- **Low idle cost:** configurable background polling (default 5 min, range 2–30 min, 10 % timer
  tolerance, paused on system sleep), plus a debounced refresh on panel open and system wake; zero
  background polling when `gh` is not installed, not authenticated, or all categories are disabled.
- **Signal without noise:** configurable menu bar attention tints the shared icon **red** when CI
  fails on a non-draft authored PR and **yellow** when a non-draft PR requests your review or has
  changes requested on your authored PR. Draft PRs and transient network errors never raise menu
  bar attention. No macOS notifications in v1.
- **One-click browser open:** clicking any row opens its validated `https://github.com/...` URL in
  the default browser via `NSWorkspace.shared.open`.
- **Zero new runtime dependencies and zero new entitlements:** native `PullRequests` target in
  `PrinceDevToolsCore` using Foundation only.

## Non-goals

- Supporting GitHub Enterprise Server custom hosts, GitLab, or Forgejo/Gitea in v1 (GitHub.com
  only).
- Approving, commenting on, merging, or re-running checks from the panel; the panel opens the PR in
  the browser so the user acts in context.
- Posting macOS user notifications (may be revisited as an opt-in setting later).
- Reading `gh`'s macOS Keychain item directly (triggers legacy Keychain ACL prompts on file-based
  keychains for an app that did not create the item).
- Storing or managing personal access tokens in v1.

## Alternatives considered

- **Direct `URLSession` to `api.github.com` using a PAT stored in Keychain:** avoids spawning a
  subprocess, but requires every user to create, scope, paste, and rotate a GitHub PAT (and SSO-
  authorize it per org). Rejected for v1 in favor of zero-setup `gh` auth reuse.
- **Direct `URLSession` reading `gh`'s own Keychain item:** triggers macOS Keychain ACL password
  dialogs on `login.keychain-db` and breaks when `gh` stores tokens in `hosts.yml` or uses
  per-account active switching. Rejected.
- **Standalone GitHub notification / PR menu bar apps (e.g., Gitify, PullBar):** add a separate
  menu bar icon and separate auth/settings flow, contradicting PrinceDevTools' single-panel goal.
  Rejected.
- **Native `PullRequests` module invoking `gh api --hostname github.com graphql` (chosen):** zero
  token management, single combined GraphQL query, zero new dependencies, and clean idle pause when
  unconfigured.

## Fetching and GraphQL query

### Executable resolution and subprocess safety

- Resolves `gh` using a shared validator (absolute path resolving symlinks to an executable regular
  file, rejecting relative paths, bare names, directories, and non-executable files):
  1. If `ghPathOverride` is non-empty after trimming, validate only that path and return
     `.notInstalled` if it fails validation rather than silently falling back to auto-detection.
  2. Otherwise (when `ghPathOverride` is blank), check `/opt/homebrew/bin/gh`,
     `/usr/local/bin/gh`, `/usr/bin/gh`, then the first valid `gh` in `PATH` (ignoring empty or
     relative `PATH` entries).
- Invokes `gh` directly by executable URL and argument list (never through a shell string):
  ```
  <gh> api --hostname github.com graphql -f query=<query>
  ```
- Environment sets `GH_PROMPT_DISABLED=1`, `NO_COLOR=1`, and `LC_ALL=C` so `gh` never blocks on
  interactive prompts or emits ANSI escape sequences.
- Uses asynchronous stdout/stderr pipe draining (`DispatchGroup` + `readToEnd()` on a background
  queue, matching `GitWork`'s `LiveGitCommandRunner`), a 15 s per-invocation timeout, and
  `Task` cancellation propagation (terminating the child `gh` process on cancel or app quit).

### Combined GraphQL query

Builds a single GraphQL query containing only the enabled search aliases (each using
`search(query: ..., type: ISSUE, first: 50)` with an inline `... on PullRequest { ... }` fragment,
excluding archived repositories via `archived:false`, sorted by `updated`):

- `authored`: `is:pr is:open archived:false author:@me sort:updated-desc`
- `reviewRequested`: `is:pr is:open archived:false review-requested:@me sort:updated-desc`
  (intentionally uses `review-requested:@me` rather than `user-review-requested:@me` so team review
  requests are not missed; users in noisy teams can toggle off the category or yellow attention in
  Settings)
- `assigned`: `is:pr is:open archived:false assignee:@me sort:updated-desc`

Requested fields per `PullRequest` node (tolerating `null` or non-`PullRequest` union nodes and
nullable `author` for deleted/ghost users):

- `id`, `number`, `title`, `url`, `isDraft`, `updatedAt`
- `reviewDecision` (`APPROVED`, `CHANGES_REQUESTED`, `REVIEW_REQUIRED`, or `null`)
- `mergeable` (`MERGEABLE`, `CONFLICTING`, `UNKNOWN`)
- `repository { nameWithOwner }`
- `author { login }`
- `commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }`
  mapped to `ciState`:
  - `FAILURE`, `ERROR` → `.failure`
  - `PENDING`, `EXPECTED` → `.pending`
  - `SUCCESS` → `.success`
  - `null` or missing commit → `.none`

Also requests `pageInfo { hasNextPage }` per alias to detect truncation accurately even when
`nodes` contains `null` or filtered entries.

### Deduplication and error classification

- Deduplicates PRs across enabled aliases by GraphQL node `id` (falling back to canonical `url`),
  merging their roles into `roles: Set<PullRequestRole>` (`.authored`, `.reviewRequested`,
  `.assigned`).
- Classifies subprocess failures into distinct states:
  - `.notInstalled`: `gh` executable could not be found.
  - `.authRequired`: `gh` exited non-zero with an authentication prompt/error (e.g., `gh auth
    login`, `HTTP 401`, `not logged into any GitHub hosts`).
  - `.rateLimited`: `gh` exited non-zero with HTTP 403/429 rate-limit text in stderr or a GraphQL
    `errors[].type == "RATE_LIMITED"` entry in stdout.
  - `.failed(String)`: transient network/DNS/timeout/parse error.
- **Partial GraphQL responses:** after checking for `.authRequired` and `.rateLimited`, when
  `gh api graphql` exits non-zero because of non-fatal per-org GraphQL `errors` (such as a SAML SSO
  `FORBIDDEN` error on one org) and stdout contains a `data` object where at least one enabled
  search alias decoded non-null results, parses and displays the returned PRs alongside a calm
  inline warning banner and resets transient-error backoff rather than discarding the snapshot.
  Responses with `data: null` or all enabled aliases `null` are classified as `.failed`.

## Scheduling, backoff, and efficiency

- **Launch and background timer:** on app launch (`start()`), runs an initial poll if at least one
  category is enabled and arms a background timer every `pollIntervalMinutes` (configurable
  `2...30`, clamped to `2...30` on read, default `5`, ~0.2 wakeups/min) with 10 % tolerance so
  macOS coalesces wakeups.
- **Zero idle cost when inactive:** no background timer is armed when all three PR categories are
  disabled, or after a poll enters `.notInstalled` or `.authRequired` (re-checked on panel open,
  manual Refresh, or Settings change; once a subsequent poll while at least one category is enabled
  exits `.notInstalled`/`.authRequired`, it re-arms the background timer—resetting backoff on a
  successful or partial response, or scheduling the backed-off interval on `.rateLimited`/`.failed`).
  Entering `.notInstalled`, `.authRequired`, or all-categories-disabled clears `scan` immediately so
  stale menu bar attention never persists.
- **Sleep and wake:** on `willSleep`, pauses the timer, cancels any pending wake-grace task or
  in-flight `gh` subprocess, invalidates the active poll token, and resets `isRefreshing = false`;
  on `didWake`, if active, re-arms the timer and schedules a cancellable 5 s wake grace poll
  (cancelled if another refresh starts, categories are disabled, or the system sleeps again).
- **Panel open and Settings changes:** opening the popover triggers a refresh if at least 30 s have
  elapsed since the last poll attempt (preventing repeated `gh` spawns when offline, rate-limited,
  or unauthenticated); manual **Refresh** in `PullRequestsView` always runs immediately. Changing
  category toggles or `ghPathOverride` resets backoff, cancels any pending wake task, re-arms the
  timer if active, and triggers an immediate refresh (or disarms the timer, cancels any in-flight
  poll and pending wake task, invalidates the active poll token, resets `isRefreshing = false`, and
  clears `scan` and error state if all categories are disabled). Changing `pollIntervalMinutes`
  resets backoff and re-arms the timer if active without forcing an immediate poll.
- **Transient error backoff:** on `.rateLimited` or `.failed`, keeps the last good `PullRequestsScan`
  visible with an inline stale/error banner and backs off the next background tick exponentially
  (`interval * 2`, capped at 30 min) until a poll succeeds.
- **No overlapping polls:** a new manual or settings-triggered poll cancels any in-flight poll;
  cancelled polls are ignored (never recorded as `.failed`, never bump backoff, and guarded by a
  poll token so stale completions cannot mutate `isRefreshing` or `scan`). A timer tick skips if a
  poll is already running.

## Classification, menu bar attention, and sorting

### Attention messages

Draft PRs (`isDraft == true`) never raise menu bar attention.

1. **Red (`.red`):** emitted when `settings.alertOnFailingCI` is `true` (default) and one or more
   non-draft `.authored` PRs have `ciState == .failure`:
   - Singular: `"1 PR has failing CI"`
   - Plural: `"N PRs have failing CI"`
2. **Yellow (`.yellow`):** emitted when `settings.alertOnReviewNeeded` is `true` (default) and one
   or more non-draft PRs either have role `.reviewRequested` or (have role `.authored` and
   `reviewDecision == .changesRequested`):
   - If only review-requested PRs match: `"1 PR needs your review"` / `"N PRs need your review"`
   - If only changes-requested authored PRs match: `"1 PR has changes requested"` / `"N PRs have
     changes requested"`
   - If both match: `"1 PR needs attention"` / `"N PRs need attention"` (counting distinct matching
     PRs)

`StatusItemController` prioritizes `.red` over `.yellow`, matching `SystemHealth` and `AIUsage`.

### Sort order

PRs in `PullRequestsView` are sorted by urgency tier ascending, then `updatedAt` descending, then
`repository` ascending (case-insensitive), then `number` ascending:

1. Tier 0: non-draft authored PR with `ciState == .failure`
2. Tier 1: non-draft authored PR with `reviewDecision == .changesRequested`
3. Tier 2: non-draft PR with role `.reviewRequested`
4. Tier 3: non-draft PR with `ciState == .failure` or `.pending`, `reviewDecision == .changesRequested`,
   or `mergeable == .conflicting`
5. Tier 4: all other non-draft PRs (e.g., approved, passing, or no checks)
6. Tier 5: draft PRs (`isDraft == true`)

## One-click actions (user-initiated only)

- **Click row / Open in Browser:** validates that `URL(string: pr.url)` has
  `scheme?.lowercased() == "https"`, `host?.lowercased() == "github.com"`, and no `user`,
  `password`, or `port` components, then opens it via `NSWorkspace.shared.open`.
- **Context menu:** **Open in Browser**, **Copy PR Link**, and **Copy Reference**
  (`owner/repo#number`).

## UI

- **First page (`MONITORS` column in `PanelView`, below `Git Work`):** `ToolRowView` titled
  **Pull Requests** (`arrow.triangle.pull` SF Symbol):
  - All categories disabled: value `"Off"`, detail `"Enable in Settings"`, tone `.info`.
  - `.notInstalled`: value `"gh not found"`, detail `"Install GitHub CLI"`, tone `.notKnown`.
  - `.authRequired`: value `"Sign in needed"`, detail `"Run gh auth login"`, tone `.notKnown`.
  - Initial load pending or in flight (`scan == nil && error == nil`): value `"Loading…"`, tone
    `.notKnown`.
  - Fetch failed with no prior snapshot (`scan == nil && error != nil`): value `"Unavailable"`,
    detail short error, tone `.notKnown`.
  - Snapshot loaded, zero open PRs: value `"None open"`, detail `nil`, tone `.info`.
  - Snapshot loaded with open PRs:
    - Tone is `.red` if any non-draft authored PR has failing CI (when `alertOnFailingCI` is on),
      else `.yellow` if any non-draft PR has role `.reviewRequested` or is an authored PR with
      changes requested (when `alertOnReviewNeeded` is on), else `.info`.
    - Value summarizes total open count (e.g., `"4 open"`, `"1 open"`); detail summarizes highlights
      (e.g., `"1 failing · 2 to review"`, `"1 changes requested"`, `"2 drafts"`).
  - Clicking the row opens `PullRequestsView`.
- **Second view (`PullRequestsView`):**
  - Header with Back, `"Pull Requests"`, and a manual **Refresh** button (progress spinner while
    refreshing).
  - Optional inline banner when a refresh fails while showing a previous snapshot, or when a
    partial GraphQL response returned non-fatal warnings alongside the current snapshot.
  - Empty / setup states:
    - All categories disabled: short explanation + **Open Settings…** button.
    - `.notInstalled`: instructions to install GitHub CLI (`brew install gh`) + **Open Settings…**
      button (for custom `gh` path override).
    - `.authRequired`: instructions to run `gh auth login` in a terminal + **Refresh** button.
    - Initial load pending or in flight (`scan == nil && error == nil`): progress spinner +
      `"Loading pull requests…"` (with the header's manual **Refresh** button available when not
      actively refreshing).
    - First fetch failed / rate-limited (`scan == nil && error != nil`): short error or rate-limit
      message + **Refresh** button.
    - Zero open PRs (`scan != nil`): `"No open pull requests."`
  - PR list (`ScrollView`, maxHeight 340): each row shows status dot (red/yellow/green/secondary),
    PR title, `owner/repo #N` (plus `@author` on non-authored PRs when `author` is present),
    relative `updatedAt`, wrapping status pills (`CI failing`, `CI pending`, `CI passing`,
    `Review requested`, `Changes requested`, `Approved`, `Conflicts`, `Draft`, `Assigned`),
    one-click open in browser, and context menu copy actions.
  - Optional muted footer when any category reported `pageInfo.hasNextPage == true` (e.g.,
    `"Showing up to 50 pull requests per category"`).
- **Settings (`Settings → Pull Requests`):**
  - Category toggles: **Authored by me** (default `true`), **Review requested** (default `true`),
    **Assigned to me** (default `true`).
  - Attention toggles: **Highlight menu bar when CI fails on my PRs** (default `true`), **Highlight
    menu bar when review or changes are requested** (default `true`).
  - Stepper: **Refresh interval** (`2`–`30` min, default `5`).
  - Optional `gh` executable path override (`CommitField`, blank for auto-detection).

## Repo docs to update with implementation

When implementing `PullRequests`, update in the same PR:

- `AGENTS.md`: add `PullRequests` (`gh api --hostname github.com graphql` directly by executable
  and argument list, for periodic background polling while active and paused on sleep/inactive,
  plus debounced panel-open and manual refreshes) to the subprocess exception list.
- `docs/superpowers/specs/2026-11-24-princedevtools-design.md`: add `PullRequests` to the
  `PrinceDevToolsCore` targets list, `MONITORS` rows, second-view tools, and Efficiency section.
- `README.md`: add **Pull requests** to the tools list and **What it does** section.

## Testing

Unit tests in `PullRequestsTests`:

- GraphQL query builder: includes only enabled aliases, includes `archived:false`, returns `nil`
  when all categories are disabled.
- GraphQL JSON response parser: parses `authored`, `reviewRequested`, `assigned`, deduplicates
  overlapping PRs while merging `roles`, handles `null` / non-`PullRequest` union nodes and
  nullable `author`, parses all `statusCheckRollup` (`FAILURE`, `ERROR`, `PENDING`, `EXPECTED`,
  `SUCCESS`, `null`), `reviewDecision`, `mergeable`, `isDraft`, `updatedAt`, detects `isTruncated`
  via `pageInfo.hasNextPage`, and handles partial GraphQL responses (usable `data` + non-fatal
  `errors` vs `data: null` / all aliases `null`).
- Error classification: `.notInstalled`, `.authRequired`, `.rateLimited`, `.failed`.
- Attention message generation: red on failing CI (non-draft authored only), yellow on review
  requested or changes requested (non-draft only), drafts ignored, settings toggles respected.
- Urgency sorting and deterministic tie-breaking across all 6 tiers.
- URL validation: accepts `https://github.com/...` (case-insensitive scheme/host), rejects
  `http://`, non-`github.com` hosts, userinfo/port components, `javascript:`, and malformed URLs.
- Executable resolver: follows symlinks to executable regular files, rejects relative/directory/
  non-executable overrides without falling back to system `gh`, and falls back to standard locations
  and `PATH` only when the override is blank.
- Monitor scheduling and state transitions (with injected runner and clock): exponential backoff
  (`interval * 2`, capped at 30 min) and reset on success/partial response, timer disarm on
  `.notInstalled`/`.authRequired`/all-categories-disabled and re-arm on recovery (including recovery
  into transient error with backoff), 30 s panel-open debounce vs immediate manual refresh,
  sleep/wake grace cancellation, and poll-token isolation preventing cancelled or superseded polls
  from mutating `scan`, `isRefreshing`, or backoff.
- `PullRequestsText`: card summary/detail/tone for every state (disabled, notInstalled,
  authRequired, loading, error, empty, healthy, yellow, red).
- `PullRequestsSettings`: `pollIntervalMinutes` clamping (`2...30`).
