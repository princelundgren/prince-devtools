import Foundation
import GitWork

/// Asks Git whether it tracks anything inside a folder, and takes only a clean "nothing" for no.
struct TrackedFilesCheck: Sendable {
    var gitPath = LiveGitCommandRunner.gitExecutablePath
    var environment = ProcessInfo.processInfo.environment
    var timeout = GitWorkScanner.commandTimeout

    /// Returns only when `root` is the top of its Git worktree and Git has nothing, in the index or
    /// in `HEAD`, inside `folder`, which is below it, or at a folder between the two, and every
    /// repository above `root` likewise has nothing inside `folder`.
    func requireUntracked(_ folder: String, in root: String) async throws {
        let parent = (root as NSString).deletingLastPathComponent
        // A colon would split the ceiling.
        guard folder.hasPrefix(root + "/"), !parent.contains(":") else {
            throw BuildFolderDeletionError.gitCheckFailed
        }
        try await requireNothingListed(folder, in: root)
        // A submodule that lost its `.git` is walked as part of its parent, which lists only the gitlink.
        let names = folder.dropFirst(root.count + 1).split(separator: "/")
        for count in 1..<names.count {
            let between = names.prefix(count).joined(separator: "/")
            let pattern = between.replacing(/[*?\[\\]/) { "\\\($0.output)" }
            let pathspecs = [":(literal,icase)\(between)", ":(exclude,glob,icase)\(pattern)/**"]
            guard try await entries(pathspecs, in: root).isEmpty else {
                throw BuildFolderDeletionError.gitCheckFailed
            }
        }
        // A repository above can track files inside one below it.
        var above = root
        while above != "/" {
            above = (above as NSString).deletingLastPathComponent
            if FileStatus(path: above + "/.git") != nil {
                try await requireNothingListed(folder, in: above)
            }
        }
    }

    /// Returns only when `top` is the top of its worktree and Git has nothing inside `folder`.
    private func requireNothingListed(_ folder: String, in top: String) async throws {
        let relative = String(folder.dropFirst(top == "/" ? 1 : top.count + 1))
        // Git's `icase` folds only ASCII. With `core.worktree` elsewhere, `ls-files` prints
        // nothing for a tracked file.
        guard relative.allSatisfy(\.isASCII),
              try await output(of: ["rev-parse", "--show-toplevel"], in: top) == top + "\n"
        else { throw BuildFolderDeletionError.gitCheckFailed }
        guard try await entries([":(literal,icase)\(relative)"], in: top).isEmpty else {
            throw BuildFolderDeletionError.tracked
        }
    }

    /// The names matching `pathspecs` in the index or in `HEAD`, which a missing index or
    /// `git rm --cached` would otherwise hide.
    private func entries(_ pathspecs: [String], in root: String) async throws -> String {
        try await output(of: ["ls-files", "--with-tree=HEAD", "--"] + pathspecs, in: root)
    }

    private func output(of subcommand: [String], in root: String) async throws -> String {
        // Inherited `GIT_*` variables can name another index or repository.
        var environment = environment.filter { !$0.key.hasPrefix("GIT_") }
        // So that a broken `.git` in `root` can't make Git answer for a repository above it.
        environment["GIT_CEILING_DIRECTORIES"] = (root as NSString).deletingLastPathComponent
        // In a partial clone a fetch runs the repository's `uploadpack`; the second is for a Git
        // too old to know the first.
        environment["GIT_NO_LAZY_FETCH"] = "1"
        environment["GIT_ALLOW_PROTOCOL"] = ""

        let runner = LiveGitCommandRunner(executablePath: gitPath, inheritedEnvironment: environment)
        let arguments = GitWorkScanner.readArguments(repoPath: root, subcommand: subcommand)
        let result: GitCommandResult
        do {
            result = try await runner.run(arguments: arguments, timeout: timeout)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw BuildFolderDeletionError.gitCheckFailed
        }
        guard result.succeeded, result.stderr.isEmpty else { throw BuildFolderDeletionError.gitCheckFailed }
        return result.stdout
    }
}
