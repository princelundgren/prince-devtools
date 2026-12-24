---
status: live
verified: 2026-12-24
governs:
  - PrinceDevToolsCore/Sources/SystemHealth/DiskDrop.swift
  - PrinceDevToolsCore/Sources/SystemHealth/HealthEvaluator.swift
  - PrinceDevToolsCore/Sources/SystemHealth/HealthMonitor.swift
  - PrinceDevToolsCore/Sources/SystemHealth/HealthSettings.swift
  - PrinceDevToolsCore/Sources/SystemHealth/HealthText.swift
  - PrinceDevTools/PrinceDevTools/AppDelegate.swift
  - PrinceDevTools/PrinceDevTools/CloudLoginsMonitor.swift
  - PrinceDevTools/PrinceDevTools/Notifications.swift
  - PrinceDevTools/PrinceDevTools/SystemHealthSettingsPane.swift
  - PrinceDevToolsCore/Sources/BuildFolders/**
  - PrinceDevTools/PrinceDevTools/BuildFoldersMonitor.swift
  - PrinceDevTools/PrinceDevTools/BuildFoldersView.swift
---

# PrinceDevTools: Disk Space design

Two additions for a startup disk that coding agents fill: a **low-space notification** from System
Health, and **Build Folders**, the eleventh tool, which lists Rust `target` and Xcode DerivedData
folders with their size and last use and deletes one after a confirmation.

## Why

Agents building in many worktrees can fill a disk within hours: one Rust `target` folder reached
68 GB. System Health already turns the menu bar icon red below 30 GB free, but an icon is
easy to miss while the disk fills, and the panel doesn't say what to delete.

## Goals

- **One notification** each time free space drops below the existing disk threshold (owner,
  2026-12-24).
- **Name what can go:** the largest build folders, with size and last use.
- **One click and a confirmation** to delete one (owner, 2026-12-24).
- **Never delete a folder in use,** or one that isn't provably build output.
- **No new idle cost:** no timer beyond System Health's 60 s tick.

## Non-goals

- Automatic or scheduled deletion (owner, 2026-12-24). The
  [cache directory tag specification](https://bford.info/cachedir/) also asks system software not
  to clear tagged folders on a purely automatic basis.
- Other caches and build output: `node_modules`, `.build`, virtual environments, package managers'
  caches, simulators, archives and containers. Each can be added once it proves to be a problem.
- A general disk analyser, or history and trends.
- Build folders outside the listed places: a custom `CARGO_TARGET_DIR` or DerivedData location.
- Other volumes: the warning is about the startup disk.

## Alternatives considered

Checked on 2026-12-24.

| | Finds | Interface | Warns when low | Protects recent folders | Licence |
|---|---|---|---|---|---|
| [Mole](https://github.com/tw93/Mole) CLI, `mo purge` | `target`, `node_modules`, `.build` and more | terminal | not documented | yes, 7 days | GPL-3.0 |
| [Mole](https://mole.fit/) app | caches, developer caches included | app and menu bar | not documented | not documented | paid, USD 19 |
| [cargo-clean-all](https://github.com/dnlmlr/cargo-clean-all) | `target` | terminal | no | yes, chosen days | MIT |
| [kondo](https://github.com/tbillington/kondo) | 20+ project types | terminal, or a window | not documented | yes, chosen age | MIT |
| [DevCleaner](https://github.com/vashpan/xcode-dev-cleaner) | Xcode only | app | scan reminder only | not checked | GPL-3.0 |

1. **Use Mole beside this app.** The closest: `mo purge` also protects Git-tracked files and nested
   repositories. But it starts from a terminal, after someone has noticed the disk is full, and its
   app is a second menu bar app. It stays the better choice for a broad clean-up.
2. **Run one of the command-line tools from the panel.** A runtime dependency the user must
   install, with output to parse. Rejected.
3. **A small native module (chosen).** The app already has the threshold, the icon, the
   notifications and Git Work's repository discovery; what is missing is a scan and a guarded
   delete.

## Low-space notification

- **When:** the disk message appears after a reading at launch, on wake, on the 60 s tick or while
  the panel is open. A message caused by changing the threshold in Settings posts nothing, since
  the user is looking at it.
- **Once per drop:** System Health's hysteresis decides. The message clears 2 GB above the
  threshold, and only a new drop after that notifies again. Lowering the threshold to or below the
  free space ends the drop too. A failed reading, which clears the red today, neither ends a drop
  nor starts one.
- **Text:** title "Startup disk is low on space", body "12 GB free." Once Build Folders exists, the
  body adds the two largest folders, whether or not they can be deleted now: "Largest build folders:
  api (68 GB, in use), web (4 GB)." Names pass through `DisplayText.sanitized` here, in the disk
  message and in the view.
- **Names never hold it up:** the scan delivers its result by callback, since awaiting a
  `.background` task would raise its priority. If none has arrived 10 s after the drop, the
  notification goes without names and the scan finishes for the view.
- **Click:** opens the panel, and once it exists, the Build Folders view. The notification has its
  own category, handled before Cloud Logins' fallback, which would open the Logins view. A click
  that launches the app opens no panel, as for the other notifications.
- **Permission** is asked for at the first drop, not at launch, unless Cloud Logins or Keep Awake
  already has it. If it is denied, the icon and panel still show the problem.
- **Setting:** System Health → Disk gets **Notify when space is low**, on by default. Cloud Logins'
  notification schedule doesn't apply.

This makes the disk the one exception to System Health's "no notifications" non-goal. The other
metrics stay silent: they pass by themselves, and a full disk doesn't.

## Build Folders

### What is listed

Only folders on the home folder's volume, and only while that volume shares the startup disk's APFS
container, since deleting elsewhere frees nothing there. Symbolic links are never followed or listed.

- **Rust:** a folder named `target`, inside a repository or linked worktree, whose `CACHEDIR.TAG` is
  a regular file with the standard signature and the line saying cargo created it.
  - Repositories come from `GitWorkDiscovery.discoverCandidateRepositories` under Git Work's
    configured folders, not from its scan result, which leaves clean repositories out.
  - Linked worktrees come from each repository's `.git/worktrees/<id>/gitdir` files
    (`gitrepository-layout`), so a scan runs no subprocess. The file names the worktree's `.git`
    file, so its parent is the worktree; a relative path starts at `.git/worktrees/<id>/`; an entry
    whose worktree is gone is skipped.
  - A worktree can be found both ways, so each folder is listed once, by device and inode.
  - The walk goes 5 levels into each, tests for `target` before applying Git Work's excluded names,
    which include it, and doesn't enter nested repositories.
- **Xcode:** a direct child of `~/Library/Developer/Xcode/DerivedData` named `<project>-` and 28
  lowercase letters, Xcode's own form. This leaves out the shared caches (`ModuleCache.noindex` and
  others) and folders a script chose by name. The project's path comes from `WorkspacePath` in the
  folder's `info.plist`; the file can be missing, and the row then says "Project unknown". Nothing is
  listed when a folder from the home folder down to `DerivedData` is on another volume.

With no Git Work folders configured, only DerivedData is listed, and the view links to Git Work's
settings.

### Size and last use

- One walk per folder adds up allocated sizes, counting a hard-linked file once, and takes the
  newest modification time of its files and folders. Adding up a 13,772-file, 1.6 GB `target` took
  0.09 s on a 12-core Mac, 2026-12-24.
- The size is what the files occupy. APFS clones share blocks, so deleting can free less; the
  confirmation says "up to".

### When it scans

Once when the panel opens, on **Refresh**, after a deletion, and once when free space drops below
the threshold, if the notification is on or the panel is open. It runs as a `.background` priority
task, one at a time: Refresh and a deletion start it over, and the other requests use the one
running. Closing the panel cancels a scan only if nothing but the panel asked for it.

### What blocks a deletion

A row shows the first reason that holds, in this order, in place of its **Delete…** button:

| Reason | Check |
|---|---|
| Building | Rust: any regular `.cargo-*lock` file is locked, tried with a non-blocking exclusive `flock`, wherever the walk finds one, since `--target` puts them a level deeper. Opened with `O_NOFOLLOW` and `O_NONBLOCK`, since opening a named pipe would hang |
| Xcode is building or open | `Xcode`, `xcodebuild`, `XCBBuildService` or `SWBBuildService` is running, by the last component of `proc_pidpath`, which blocks every DerivedData row |
| In use | a running process's executable is inside the folder |
| Contains a repository | Rust: any `.git` inside. Not for DerivedData, whose package checkouts have them |
| Just used | something in it changed within the last hour |
| Couldn't check | one of the checks above couldn't run |

- **Exclusive, not shared:** during `cargo build` on cargo 1.96.1, 2026-12-24, a shared lock on
  `.cargo-lock` succeeded and an exclusive one was refused.
- **The process check is needed beside the lock:** the locks were free while `cargo run`'s program
  ran. Both paths are compared as the kernel gives them (`realpath`), since Foundation turns
  `/private/tmp` into `/tmp` and `proc_pidpath` doesn't.
- **The lock files are internal to Cargo** and may be renamed. The one-hour rule covers a build that
  writes files even if no lock is recognised.
- **One hour, not a day:** the folder that fills a disk is usually one from today, so a longer rule
  would block the deletion that matters most.
- **"Couldn't check"** means the process list, a lock file or part of the folder can't be read, or
  that another volume is mounted inside it. One process without a path doesn't: it has exited
  (`ESRCH`) or its executable is already gone (`ENOENT`). Any other error for one of the user's
  processes blocks.

### Deleting

1. **Confirm**, in the panel: the full path, "up to" the size, that the next build starts from
   scratch, which tool made the folder, and that files the user put in it go too. For Rust, also that
   nothing is deleted if Git tracks one of them; for DerivedData, that its test results and logs go.
   **Show in Finder** there closes the question without deleting.
2. **Check again.** For Rust, Git is asked first and neither the folder's own repository nor one
   above it may track anything there, as below, so that nothing slow sits between the next checks and
   the move. Git never fetches: in a partial clone it would download missing trees, running the
   command the repository names in `remote.<name>.uploadpack`. `GIT_NO_LAZY_FETCH=1` stops that, an
   empty `GIT_ALLOW_PROTOCOL` does for a Git too old to know it, and the folder is then refused. Then
   the folder is still the one scanned (same device and inode), still passes "What is listed", and
   nothing blocks it, with the process list read after the folder walk. The Cargo locks taken here
   are held until step 3 is done.
3. **Move** it with one `rename` into `~/Library/Caches/<bundle id>/Moving/<uuid>`, then compare
   device and inode again. Every folder from the home folder down to `Moving` and `Deleting` must be
   a real folder on the home folder's volume, not a link, since a volume mounted there holds files no
   deletion put there. The right folder goes on to `Deleting/<uuid>`. Any other is moved back
   with `renamex_np` and `RENAME_EXCL`, since a plain `rename` replaces an empty folder; if the path
   is taken by then, it stays in `Moving`. A folder that can't go on to `Deleting` is moved back the
   same way. In each case the view shows an error. A build that starts
   now makes a fresh folder instead of racing the deletion.
4. **Remove** it from `Deleting` in the background, without following links, and making read-only
   folders inside it writable first, since `FileManager.removeItem` fails on them. Only the volume
   `Deleting` is on is entered, so a volume mounted at or in the folder keeps its files. Closing the
   panel doesn't stop this.

**At launch,** what a quit or crash left in `Deleting` is removed, since the user confirmed it and
step 3 checked it: only direct children with a UUID name, and only after step 3's check of the folders.
Anything left in `Moving` is never deleted; the view shows its path.

The Trash is not used: it frees no space until it is emptied. An error before the move leaves the
folder where it was. After it, the row says "Couldn't finish deleting", with its size and **Try
Again**. Every scan lists what is in `Deleting` and not being removed this way, so a stuck folder
stays visible after a refresh or a relaunch.

**What Git tracks** counts both the index and `HEAD`. `<root>` is the worktree that holds the
folder, not the main one. Each command runs through Git Work's runner and must succeed without
warnings:

- `git -C <root> rev-parse --show-toplevel` prints `<root>`: with `core.worktree` pointing
  elsewhere, `ls-files` prints nothing for a tracked file.
- `git -C <root> ls-files --with-tree=HEAD -- ':(literal,icase)<path in root>'` prints nothing.
  `--with-tree=HEAD` finds committed files that a missing index or a staged `git rm --cached` hides,
  so a repository with no commits is refused. `icase` finds a folder whose case differs from Git's
  index, and `literal` keeps wildcard characters in the path plain. The `:(…)` form also covers a
  path that starts with `:`.
- The same lists no entry at a folder between `<root>` and the folder: a submodule that lost its
  `.git` file is walked as part of its parent, which has only the gitlink.
- Every folder above `<root>` with a `.git`, up to `/`, passes the first two checks too, as `<root>`
  itself: an outer repository can track files inside an inner one, such as a folder that was
  committed before it got its own repository. A submodule's gitlink there is no match. A repository
  above that tracks only other files, as a home folder's often does, doesn't block; one that can't
  be asked does.

Every inherited `GIT_*` variable is removed, since one can name another index or repository.
`GIT_CEILING_DIRECTORIES` is set to the parent of the repository asked, so that a broken `.git`
can't make a repository above it answer. `icase` folds only ASCII, so a folder whose path in the root has other
characters is refused.

### Panel

- **Row** in `MONITORS`, below Git Work: **Build Folders**, value the total size, detail the largest
  folder, or "Couldn't finish deleting" while a deletion is unfinished, or "Left in Moving, not
  deleted" while a folder is stranded there. It never raises the menu bar icon; System Health does that.
- **View:** Back, title, **Refresh**, then the rows: project or repository name, kind,
  worktree or folder, size, last use, and **Delete…** or the blocking reason.
- **Sort by** Size, largest first, or Last used, longest unused first and unknown last (Prince Lundgren,
  2026-12-24). The choice is kept. It shows with two or more folders. There is no filter, since the
  list is short.
- **Looking before deleting** (Prince Lundgren, 2026-12-24), since a size and a **Delete…** button
  alone aren't enough to trust: every row has a visible **…** menu, also on right-click, with Show in
  Finder, Open in Terminal (Apple's Terminal, through `NSWorkspace`, and only while the path is still
  a folder, since Terminal would run a file) and Copy Path.
- **Disk message:** while the disk is red, the note under the health strip names the largest folder,
  with its blocking reason if it has one, and opens the view.

## Code

- `SystemHealth` reports a new drop to its caller; the app target posts the notification.
- `BuildFolders`, a new `PrinceDevToolsCore` target without AppKit: discovery, sizing, the blocking
  checks and the deletion, with the file system, process list and clock injected. It uses `GitWork`
  for repository discovery and to run Git.

## Delivery

1. The low-space notification, useful alone.
2. Build Folders, and then the folder names in the notification.

## Repo docs to update with implementation

- `2026-11-24-princedevtools-design.md`: the notifications non-goal, "Culprit" (disk has none
  today), Settings, the targets list, the `MONITORS` rows, "Efficiency", and the sentence that only
  Cloud Logins and Keep Awake notifications open a view.
- `2026-12-17-git-work-design.md`: its runner and discovery gain a second user.
- `AGENTS.md`: the subprocess rule, for Git on a confirmed deletion.
- `README.md`: System health and the tools list.

## Testing

- **Notification:** one per drop; none while it stays low, on a threshold change, or inside the 2 GB
  margin; one after recovery and a new drop; one at launch when already low; none after a failed
  reading in the middle of a drop; one without names when the scan is late.
- **Listing:** no tag, a wrong signature, a tag cargo didn't write, a symbolic link in place of the
  folder or the tag, another volume, also mounted above `DerivedData`, a clean repository, a linked worktree, a DerivedData shared
  cache, a fixed-name folder, a missing `info.plist`; a worktree found twice, one with a relative
  path and one that is gone.
- **Blocks:** each reason, and each check failing; a lock under a `--target` folder; a named pipe or
  link named like a lock; a program running under `/private/tmp`; an exited process that doesn't
  block; a `.git` in any case; the first reason winning.
- **Deletion,** in a temporary folder: a folder replaced after the scan or just before the move, a
  folder that changes while Git is asked, a repository then reached through a link, cancellation
  before the move, a
  tracked file inside, also in a linked worktree, under a path that starts with `:`, under a folder
  whose case differs from the index, with `GIT_INDEX_FILE` set, committed but no longer in the
  index, in a repository with no commits or with `core.worktree` elsewhere, below a submodule that
  lost its `.git` file, in a partial clone missing `HEAD`'s trees, tracked by a repository above,
  under a repository above that tracks only other files or can't be asked, a submodule's own target,
  a failed first or second `rename`, a move back onto a new folder, a read-only folder inside, a
  volume mounted at or in the folder being removed or on `Moving`, `Deleting` or a folder above them,
  launch clean-up of `Deleting` but not `Moving`,
  `Deleting` or a folder above it replaced by a link, a failed removal still listed after a refresh
  and a relaunch, and nothing outside the chosen folder touched.
- **On a real Mac:** a running `cargo build` shows Building, a running `cargo run` program shows In
  use, a deletion raises free space, and the idle budgets still hold.
