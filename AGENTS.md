# PrinceDevTools: agent instructions

Everything in this repository is public: code, docs, commit messages, issues and pull requests.

- **Nothing personal or employer-specific.** No machine names, host names, account IDs or
  organisation names, in code, tests, fixtures, screenshots, docs or commits. Use placeholders.
- **The design is the authority:** `docs/superpowers/specs/2026-11-24-princedevtools-design.md`.
  A change that makes it untrue updates it in the same commit.
- **Privacy is a product feature.** No telemetry, analytics, crash reporting or SDK that collects
  any of them. The app carries only `com.apple.security.automation.apple-events` (for Cloud
  Logins' custom Terminal commands).
- **Subprocesses only in `CloudLogins`, `KeepAwakeHelper`, `SessionRestore` (restore only), `AgentWatcher` (focus only), `GitWork` (panel-open scans and confirmed worktree removal only), `BuildFolders` (confirmed deletion only), and `PullRequests` (active background/panel-open/manual `gh` polling only).** System Health, LocalServers,
  Containers, AIUsage, SessionRestore's discovery/snapshotting, and AgentWatcher's discovery/watching read the kernel through its APIs, container runtimes through their Docker
  Engine API sockets, and AI quota endpoints over `URLSession` (with read-only credential/SQLite
  reads and `libproc` loopback discovery), and open other apps only through `NSWorkspace`. `CloudLogins` runs the cloud CLIs
  directly by executable and argument list (never through a shell string) for user-initiated logins
  and event-triggered validity checks, plus a fixed login-shell invocation (`zsh`/`bash`, with a
  5 s timeout, cached once it succeeds) on the first CLI invocation to resolve `PATH`, and sends
  user-approved Custom commands to Terminal (by bundle identifier) as a `do script` Apple event,
  never as AppleScript source. `KeepAwakeHelper` (an `SMAppService.daemon` registered only on user
  action) runs `/usr/bin/pmset` directly by executable and argument list (`-a disablesleep 0|1`),
  never through a shell string. `SessionRestore` spawns `orca`, `hc`, or `herdr-app` directly by
  executable and argument list only on explicit user-initiated restore; for Orca (`--command`) and
  in-place Herdr (`hc send`) it passes the terminal a POSIX-quoted restore command string built
  through `shellQuote` (the boundary to audit for saved paths and names). `AgentWatcher` invokes
  `herdr-app` directly by executable and argument list (never through a shell string) only on
  explicit user-initiated focus. `GitWork` invokes `/usr/bin/git`
  directly by executable and argument list (never through a shell string, with `--no-optional-locks`
  on reads and `-c core.fsmonitor=false` on every call) only while the panel is open or on explicit
  user-confirmed clean linked worktree removal. `BuildFolders` runs `git rev-parse` and `git ls-files` through
  `GitWork`'s runner, with every inherited `GIT_*` variable removed, only when the user confirms
  deleting a Cargo target folder. `PullRequests` invokes `gh` (`gh api --hostname
  github.com graphql`) directly by executable and argument list (never through a shell string) for
  periodic background polling while active (paused on sleep or when inactive/unconfigured) plus
  debounced panel-open and manual refreshes.
- **Changes land through a pull request**, with signed commits.
- **CI runs on the maintainer's self-hosted pool `prince-devtools-macos`**, a fresh macOS VM per
  job with Xcode 27.3 selected, no secrets on CI jobs and no local network. A fork's pull request gets no
  macOS run: the pool refuses its job. No macOS job is moved back to a GitHub-hosted runner once it has left. The release's test and macOS archive/sign/notarize jobs run in the
  pool (`prince-devtools-macos`); its S3 upload and GitHub release jobs run on `ubuntu-24.04`.
  CodeQL's Swift scan runs on a second pool, `prince-devtools-codeql`, with the same protections: a fresh
  VM per job, no local network, and a fork's job refused. Every action is pinned by full commit SHA, except
  the AI review (`.github/workflows/ai-review.yml`): it calls
  `princelundgren/prince-ai-review-workflow/.github/workflows/ai-review.yml@v1` at its
  moving `v1` tag, since only that repository's maintainer can move its `v*` tags. It triggers on
  `pull_request` (`opened`, `synchronize`, `reopened`, `ready_for_review`), isolates non-maintainer
  events (checked by the maintainer's public GitHub user id) in a separate concurrency group, and
  leaves the called workflow to skip them.
- **CodeQL scans Swift and the workflows** (`.github/workflows/codeql.yml`). Its Swift scan builds with
  Xcode 26.5, since CodeQL can't trace a build with Xcode 27.
- **Build and test** from the repository root:
  - `swift test --package-path PrinceDevToolsCore`
  - `scripts/install-xcodegen.sh`, then in `PrinceDevTools/`:
    `../build/tools/xcodegen/bin/xcodegen generate` and
    `xcodebuild -scheme PrinceDevTools -configuration Debug -derivedDataPath ../build/DerivedData CODE_SIGNING_ALLOWED=NO build`.
    The `.xcodeproj` is generated from `PrinceDevTools/project.yml` and not committed.
- **Dependencies:** Dependabot (`.github/dependabot.yml`) covers GitHub Actions and watches
  `/PrinceDevToolsCore` for any future SwiftPM dependencies (the core package has none today;
  Sparkle is pinned by commit in `PrinceDevTools/project.yml`, which Dependabot doesn't read).
  XcodeGen, pinned with its checksum in `scripts/install-xcodegen.sh`, and Sparkle are checked
  against their latest releases, with the release notes read, before each release. A Sparkle bump
  also copies its `LICENSE` over `PrinceDevTools/PrinceDevTools/ThirdPartyNotices.txt`, which the
  release checks.
- **Releases** run from a `v*` tag on `main` (`.github/workflows/release.yml`), after the CI
  workflow passes. A tag with a suffix (`v0.1.0-rc.1`) is a rehearsal: it uploads only the
  rehearsal appcast and makes no GitHub release. Never rename `release.yml`: Sparkle's build number
  is that workflow's run number. The release signs `KeepAwakeHelper` first, strips Sparkle's
  `XPCServices` before re-signing, and fails unless the signed app carries only
  `com.apple.security.automation.apple-events`, satisfies the helper's `NSXPCListener` code-signing
  requirement, and has zero entitlements on `KeepAwakeHelper` and all remaining nested executables
  and bundles under `Contents/Frameworks`. The
  signing, notarization, Sparkle and upload
  secrets, and the `AWS_REGION` variable, go in the `release` environment; the maintainer sets them
  and pushes the tags.
