---
status: building
verified: 2027-01-01
governs:
  - PrinceDevToolsCore/Sources/AIUsage/**
  - PrinceDevTools/PrinceDevTools/AIUsageMonitor.swift
  - PrinceDevTools/PrinceDevTools/AIUsageView.swift
  - PrinceDevTools/PrinceDevTools/AIUsageSettingsPane.swift
---

# PrinceDevTools: AI Usage design

The sixth tool in PrinceDevTools: glanceable quota and credit usage across **Claude**, **Kiro**,
and **Gemini (Antigravity)** accounts, with panel and menu bar attention when a limit is close.

## Goals

- **Three providers:** Claude (5-hour session and 7-day weekly utilization), Kiro (plan credits and
  overage), and Gemini via Antigravity (Gemini models and Claude/GPT model quota pools).
- **Multiple accounts:** auto-discovers each provider's default local CLI/app profile, and lets the
  user add extra accounts in Settings by pointing to custom config/data directories or OAuth
  credentials files (`CLAUDE_CONFIG_DIR`, `KIRO_DATA_DIR`, or an Antigravity OAuth credentials JSON
  file).
- **Claude is opt-in** (Prince, 2027-01-01): its default account is off until the user turns it on,
  with a warning in Settings, since Anthropic's terms say developers may not collect, store or
  intermediate Claude.ai session tokens
  (<https://code.claude.com/docs/en/legal-and-compliance>). An on/off choice already saved is
  kept. Kiro and Gemini default on.
- **Zero new runtime dependencies:** native `AIUsage` target in `PrinceDevToolsCore` using only
  Foundation, CryptoKit, Security, Darwin (`libproc`), and the existing `CCloudLoginsSQLite` SQLite
  bridge. Sparkle remains the app's only third-party runtime dependency.
- **Zero subprocesses and zero new entitlements:** reads local credentials/SQLite read-only and
  queries provider HTTP endpoints directly over `URLSession`.
- **Attention without noise:** raises yellow (warning) and red (critical) messages in the panel's
  `MessageArea` and tints the menu bar icon when an enabled account's usage crosses configurable
  thresholds; no macOS notifications.
- **Cheap when idle:** one low-frequency timer (default 10 min, range 5–60 min, with 10 %
  tolerance), paused on sleep, resumed on wake, and a 60 s staleness guard on panel open.

## Non-goals

- Adopting `CodexBarCore` as a SwiftPM dependency (pulls in `CQuickJS`, `SweetCookieKit`,
  `swift-crypto`, `swift-log`, `Commander`, `KeyboardShortcuts`, `Vortex`, breaking the Sparkle-only
  dependency constraint) or shelling out to `codexbar` CLI (requires external installation and adds
  subprocesses). CodexBar (`steipete/CodexBar`, MIT) was studied as prior art for endpoint and
  credential schemas.
- Browser cookie scraping or interactive CLI PTY scraping.
- Mutating or refreshing provider-owned tokens; each CLI or app owns its own authentication
  lifecycle.
- Standalone Gemini CLI (`~/.gemini/oauth_creds.json`) or other AI providers in this first release;
  Gemini support targets Antigravity (`agy`).
- macOS notifications for quota thresholds.

## Providers and credential sources

### Claude

- **Credentials (read-only):**
  1. `<configDir>/.credentials.json` (`claudeAiOauth.accessToken`, falling back to top-level
     `accessToken` / `access_token`), where `configDir` is the account's custom `sourcePath` or
     `~/.claude`.
  2. macOS Keychain generic password (on background refreshes, probes item metadata with
     `kSecReturnAttributes` and reads data under a lock with
     `SecKeychainSetUserInteractionAllowed(false)` so `login.keychain-db` never prompts uninvited;
     returns `.needsKeychainAccess` when the item exists but requires one-time approval from the
     panel) under service `"Claude Code-credentials"` for the default directory, or
     `"Claude Code-credentials-<8-char-sha256-of-path>"` for a custom `CLAUDE_CONFIG_DIR`.
- **Endpoint:** `GET https://api.anthropic.com/api/oauth/usage` with
  `Authorization: Bearer <token>`, `anthropic-beta: oauth-2025-04-20`, `Accept: application/json`,
  and `User-Agent: claude-code/2.1.0`.
- **Windows parsed:** `five_hour` ("5h session"), `seven_day` ("7d weekly"), and optional
  `seven_day_sonnet` ("7d Sonnet") and `seven_day_opus` ("7d Opus"), each with `utilization`
  (0–100 %) and ISO-8601 `resets_at`.
- **Rate limits and auth errors:** HTTP `401` and `403` map to `.needsSignIn`; HTTP `429` parses
  `Retry-After` (default 5 min backoff), records `.rateLimited(retryAfter:)`, and preserves the
  previous snapshot until the window expires.

### Kiro

- **Credentials (read-only SQLite):** opens `<sourcePath>/data.sqlite3` (or `sourcePath` directly
  when it ends with `.sqlite3` or `.db`, defaulting to
  `~/Library/Application Support/kiro-cli/data.sqlite3`) with `SQLITE_OPEN_READONLY` and a 250 ms
  busy timeout. Reads `access_token` from `auth_kv`
  (`kirocli:odic:token`, `kirocli:social:token`, `kirocli:external-idp:token`, or any
  `kirocli:%:token`) and optional `arn` from `state` (`api.codewhisperer.profile`).
- **Endpoint:** validates `arn:aws:codewhisperer:<region>:...:profile/<id>` and routes `us-east-1`
  to `https://codewhisperer.us-east-1.amazonaws.com/` and `eu-central-1` to
  `https://q.eu-central-1.amazonaws.com/`, failing closed on unrecognized regions (defaulting to
  `us-east-1` when no profile ARN is persisted). Sends `POST` with
  `X-Amz-Target: AmazonCodeWhispererService.GetUsageLimits`,
  `Content-Type: application/x-amz-json-1.0`, and `Authorization: Bearer <token>`.
- **Windows parsed:** `usageBreakdownList` entry where `resourceType == "CREDIT"`, computing plan
  credit usage (`planUsed / planLimit`, excluding overage), optional overage (`overageUsed /
  overageCap` when overage is `ENABLED` with a cap), and `nextDateReset`.

### Gemini (Antigravity)

- **Keychain & remote OAuth path:** for the default auto-discovered account, reads `agy`'s
  Keychain item (`service: "gemini"`, `account: "antigravity"`, `go-keyring-base64:` JSON holding
  `token.access_token` and `id_token_email`) silently in the background via `kSecReturnAttributes` +
  `SecKeychainSetUserInteractionAllowed(false)` (surfacing **Allow Keychain Access** on user click
  when approval is needed), or reads
  a custom `sourcePath` / `~/.gemini/antigravity/oauth_creds.json` file. Calls
  `POST https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist` to resolve
  `cloudaicompanionProject` and tier name, then
  `POST https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary` for real 5h
  and weekly quota buckets (skipping `disabled` buckets, falling back to
  `https://cloudcode-pa.googleapis.com/v1internal:fetchAvailableModels`) with
  `User-Agent: antigravity/hub/2.38.0 darwin/<arch>`.
- **Local loopback path (default auto-discovered account):** discovers the current user's running
  `agy` or Antigravity `language_server` listening TCP ports on `127.0.0.1` / `::1` via `libproc`
  (`proc_listpids`, `proc_pidpath`, `proc_pidinfo`) and reads `--csrf_token` /
  `ANTIGRAVITY_SERVER_CSRF_TOKEN` via `KERN_PROCARGS2`, querying
  `POST https://<host>:<port>/exa.language_server_pb.LanguageServerService/GetUserStatus` with
  `Connect-Protocol-Version: 1` and `X-Codeium-Csrf-Token`. A dedicated loopback-only
  `URLSessionDelegate` trusts the local self-signed certificate strictly for `127.0.0.1` and
  `::1`.
- **Windows parsed:** groups model quotas into **Gemini models** and **Claude & GPT** by taking the
  lowest `remainingFraction` in each pool (`usedPercent = (1 - remainingFraction) * 100`), keeping
  that model's `resetTime`. When neither credentials nor a running process are present, reports
  `.notConfigured` quietly.

## Transport and file security

- Ephemeral `URLSessionConfiguration` with `urlCache = nil`, `urlCredentialStorage = nil`,
  `httpCookieStorage = nil`, `httpShouldSetCookies = false`, and `.reloadIgnoringLocalCacheData`.
- Redirect delegate refuses all HTTP redirects so bearer and CSRF tokens are never forwarded.
- Loopback self-signed TLS trust is scoped strictly to literal `127.0.0.1` and `::1`.
- Credential JSON files are read non-blocking with `S_IFREG`, current-user ownership, and a 1 MiB
  size cap; Kiro's SQLite file is stat-checked and fails closed if defensive mode cannot be enabled.

## Panel, messages and Settings

- **Main panel row:** `ToolRowView` below Logins (`title: "AI Usage"`, `systemImage: "sparkles"`),
  showing the highest usage percentage across enabled accounts (or `"Not set up"` / `"Sign in"` /
  `"Checking…"`), with a detail line naming the highest-usage provider/window when elevated or the
  active account count otherwise.
- **Messages:** one message per enabled account whose highest window crosses the configured
  threshold (`>= criticalThresholdPercent` -> red, `>= warningThresholdPercent` -> yellow), ordered
  after Keep Awake.
- **Second view (`AIUsageView`):** header with Back, "AI Usage", and a manual Refresh button; cards
  for signed-in / active accounts plus any user-added custom accounts (hiding only auto-discovered
  `.notConfigured` accounts, while custom accounts with no credentials at their configured path
  show a quiet note), showing provider, label, plan, each window's progress bar, percentage,
  optional credit detail, and reset countdown (plus a one-click "Allow Keychain Access" action when
  Claude's or Antigravity's Keychain entry needs approval).
  When zero signed-in accounts are present, shows setup instructions and an **Open Settings…**
  button that opens Settings → AI Usage.
- **Settings (`AIUsageSettingsPane`):** refresh interval (5–60 min, default 10), warning threshold
  (50–95 %, default 80), critical threshold (60–100 %, default 95), and an account list supporting
  enable/disable toggles, renaming, adding custom accounts (provider + label + path), and removing
  custom accounts.

## Testing

- **`AIUsageTests`:** unit tests with injected fake `AIUsageHTTPTransport` and temporary SQLite /
  JSON fixtures covering Claude OAuth JSON parsing, 401/429 `Retry-After` handling, Kiro SQLite
  read-only credential extraction, ARN region validation (including fail-closed on invalid regions),
  Kiro credit/overage parsing, Antigravity `GetUserStatus` and remote quota parsing, settings
  clamping, and `AIUsageText` card/message/threshold evaluation.
