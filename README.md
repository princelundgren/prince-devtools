# PrinceDevTools

[![CI](https://github.com/princelundgren/prince-devtools/actions/workflows/ci.yml/badge.svg)](https://github.com/princelundgren/prince-devtools/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

A macOS menu bar app that gathers a developer's everyday status and one-click actions in one
panel, in place of a menu bar app for each job.

**Status:** active development; releases are on the
[Releases](https://github.com/princelundgren/prince-devtools/releases) page. Its tools are system
health, localhost servers, containers, cloud logins, keep awake, AI usage, session restore, agent
watcher, git work, build folders and pull requests.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/panel-dark.png">
  <img alt="The PrinceDevTools panel: Keep Awake, Logins and Sessions controls; monitors for servers, containers, AI usage, agents, git work, build folders and pull requests; and memory, CPU, disk and process cards" src="docs/images/panel-light.png" width="520">
</picture>

## What it does

- **One menu bar icon** that changes only when something needs attention.
- **System health** as a panel of cards: memory pressure, CPU (averaged over minutes for the whole
  Mac, and checked minute by minute for any one of your processes that keeps a core busy), free
  disk space, and your process count against the macOS limit, each against a threshold you can
  change in Settings. A notification tells you when free disk space drops below its threshold,
  unless you turn it off there; it names the largest build folders, and a click opens them.
- **When something needs attention**, the affected metric or control highlights the problem and,
  where a process is behind it, names the process most responsible, with inline **Activity Monitor**
  or **Log In** actions.
- **Localhost servers**: a card counting the servers you started that are listening, and a list
  of them with port, process, pid, folder and time running, marking those whose starting process
  has exited. A click copies the link, name or pid or shows the folder in Finder, and a row's menu
  opens it in the browser or stops it.
- **Containers**: a card counting the containers running in Docker-compatible runtimes (OrbStack,
  Docker Desktop, Podman, Colima, Rancher Desktop) and the memory they use, and a list of them
  with name, image, runtime, time up and memory, largest first. A click copies the name or image.
- **Cloud logins**: tracks AWS SSO sessions, Databricks profiles, gcloud accounts, Azure CLI
  tenants and custom commands; notifies before sessions expire (with an optional working-hours
  schedule); and runs manual single or sequential batch logins and presets. Completely idle when
  zero logins are tracked.
- **Keep awake**: keeps a MacBook awake with the lid closed on battery via a crash-safe privileged
  helper (`SMAppService.daemon`, registered only on first use), with one-click toggle, auto-off
  timers, weekday schedule, battery floor, Low Power Mode auto-off, and optional restart recovery.
- **AI usage**: tracks quota and credit usage across Claude, Kiro and Gemini (Antigravity) accounts
  with configurable yellow/red attention thresholds, auto-discovered local profiles and optional
  extra accounts in Settings. Claude is off until you turn it on; see
  [What it reads and where it connects](#what-it-reads-and-where-it-connects).
- **Session restore**: snapshots running Claude Code, Kiro CLI and Antigravity (`agy`) sessions
  across Orca and Herdr.app without background subprocesses, preserves the last non-empty snapshot
  across restarts, and restores non-running sessions into their own tabs with one click.
- **Agent watcher**: watches live coding-agent sessions in Herdr.app and standalone Claude Code
  using filesystem and process-exit events (no hooks, no background polling), tints the menu bar
  icon yellow when any session is waiting for input or approval, and focuses Herdr sessions in one
  click.
- **Git work**: inspects local Git repositories under folders you choose in Settings only while the
  panel is open (zero background polling, zero network fetches) to surface uncommitted changes,
  unpushed or no-upstream branches, stashes, and linked worktrees, with one-click Reveal in Finder,
  copy actions, and confirmed removal of clean linked worktrees.
- **Build folders**: lists Rust `target` folders in your Git Work folders and Xcode DerivedData
  folders by size and last use, opens one in Finder or Terminal so you can look inside, and deletes
  one after a confirmation, unless it is in use, just used or can't be proven to be build output.
- **Pull requests**: tracks your open GitHub.com pull requests (authored, review requested, and
  assigned) via your existing `gh auth login` session in one combined GraphQL query, raises
  configurable red/yellow menu bar attention for failing CI or requested reviews/changes, and opens
  any PR in your browser with one click.
- **Cheap to run**: until the panel is first opened, under 0.4 ms of CPU a second and under 15
  wakeups a minute; low RAM.
- **Private**: no telemetry, analytics or crash reporting.

Later tools join the same panel, one at a time, each one you glance at or act on with one click.

## Install

Needs macOS 26 or later.

1. Download the `.dmg` from the
   [latest release](https://github.com/princelundgren/prince-devtools/releases/latest). It is signed
   and notarized.
2. Open it and drag PrinceDevTools to Applications.

It checks for updates once a day and shows one it finds in the panel. **Check for Updates…** is in
Settings → About.

## Uninstall

1. Turn off Keep Awake, and **Launch at login** in Settings → General.
2. In System Settings → General → Login Items & Extensions, turn off anything left from
   PrinceDevTools, such as the Keep Awake helper.
3. Quit PrinceDevTools and move it from Applications to the Trash.

## What it reads and where it connects

No telemetry, analytics or crash reporting. These features use your accounts or the network:

- **AI usage** reads the sign-ins Kiro CLI and Antigravity already store on your Mac and asks AWS
  and Google for your quota. Turning an account off in Settings → AI Usage stops this for that account.
- **Claude usage** is off until you turn it on. It then reads Claude Code's sign-in token and asks
  Anthropic for your usage, identifying itself as Claude Code.
  [Anthropic's terms](https://code.claude.com/docs/en/legal-and-compliance) restrict other apps from
  using that sign-in, so turning it on is at your own risk.
- **Cloud logins** runs the cloud CLIs you already use, such as `aws`, `gcloud`, `az` and
  `databricks`.
- **Pull requests** asks GitHub through your `gh` sign-in.
- **Updates** come from `updates.princeworks.app`, with no system profile sent.

## Set up your logins

PrinceDevTools doesn't set up SSO itself, and you don't edit config files by hand for it: it lists
what each CLI's own setup command wrote. Run the command once in a terminal, then choose the login
from the `+` menu in Settings → Cloud Logins.

| To track | Run | What the `+` menu lists |
|---|---|---|
| An AWS IAM Identity Center session | `aws configure sso`, giving it an SSO session name | The `[sso-session <name>]` it writes to `~/.aws/config` |
| A Databricks workspace | `databricks auth login --host <workspace-url>` | The profile it saves to `~/.databrickscfg`, with `auth_type = databricks-cli` |
| A Databricks account | `databricks auth login --host <account-console-url> --account-id <account-id>` | The account profile it saves |
| A gcloud user account | `gcloud auth login` | The account, by its email |
| An Azure CLI tenant | `az login` (or `az login --tenant <tenant>`) | The tenant, by its name |

`aws configure sso` without a session name writes the older profile-only form, which the `+` menu
doesn't list. Anything else, such as a VPN, a password manager or a CLI not listed here, can be a
custom login: **Custom Login…** in the `+` menu takes a name, an optional command to run in
Terminal and a session length.

Each login's **Session length** is how long a sign-in lasts before you must log in again; the
countdown and the notification are based on it. None of these CLIs reports it, so it comes from
whoever runs the sign-in: IAM Identity Center's session duration, the Databricks account's OAuth
token policy, Google Cloud session control or Entra Conditional Access's sign-in frequency. Ask
your administrator if you don't know yours.

## Design

The design, its decisions and their reasons:
[docs/superpowers/specs/2026-11-24-princedevtools-design.md](docs/superpowers/specs/2026-11-24-princedevtools-design.md).

## Help and contributing

- Questions and bugs: [open an issue](https://github.com/princelundgren/prince-devtools/issues).
- Security problems: report them privately, as the
  [security policy](https://github.com/princelundgren/prince-devtools/security/policy) says.
- Contributions: read the
  [contributing guide](https://github.com/princelundgren/.github/blob/main/CONTRIBUTING.md) first.

Maintained by [Prince Lundgren](https://github.com/princelundgren). MIT licensed; see
[LICENSE](LICENSE).
