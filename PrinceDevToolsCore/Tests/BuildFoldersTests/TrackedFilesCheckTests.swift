import Darwin
import Foundation
import Testing
@testable import BuildFolders

extension TrackedFilesCheck {
    /// Tests that run at once can hold up Git's answer for longer than the app's own limit.
    static let patience = Duration.seconds(60)
}

@Suite("Tracked files")
struct TrackedFilesCheckTests {
    let tree: TestTree

    init() throws {
        tree = try TestTree()
        try tree.repository("code/app")
    }

    private func track(_ file: String, in repository: String = "code/app") throws {
        try tree.file(repository + "/" + file)
        try tree.git(["--literal-pathspecs", "add", "--force", "--", file], in: repository)
    }

    private func check(
        _ folder: String,
        in root: String = "code/app",
        _ check: TrackedFilesCheck = TrackedFilesCheck(timeout: TrackedFilesCheck.patience)
    ) async throws -> BuildFolderDeletionError? {
        do {
            try await check.requireUntracked(tree.path(root + "/" + folder), in: tree.path(root))
            return nil
        } catch let error as BuildFolderDeletionError {
            return error
        }
    }

    private func commit() throws {
        try tree.git(["commit", "--quiet", "-m", "change"], in: "code/app")
    }

    /// A stand-in for git that confirms `code/app` as a worktree's top and otherwise runs `script`.
    private func fakeGit(_ script: String, timeout: Duration) throws -> TrackedFilesCheck {
        let answer = "case \"$*\" in *rev-parse*) echo '\(tree.path("code/app"))'; exit;; esac"
        let path = try tree.file("fake-git", "#!/bin/sh\n\(answer)\n\(script)\n")
        chmod(path, 0o700)
        return TrackedFilesCheck(gitPath: path, timeout: timeout)
    }

    @Test("an ignored folder is untracked")
    func untracked() async throws {
        try tree.file("code/app/target/debug/app")

        #expect(try await check("target") == nil)
    }

    @Test("a tracked file inside is found, also under a path that starts with a colon",
          arguments: ["target", ":odd/target"])
    func tracked(folder: String) async throws {
        try track(folder + "/kept")

        #expect(try await check(folder) == .tracked)
    }

    @Test("a tracked file in a linked worktree is found")
    func linkedWorktree() async throws {
        try tree.git(["worktree", "add", "--quiet", tree.path("trees/feature")], in: "code/app")
        try track("target/kept", in: "trees/feature")

        #expect(try await check("target", in: "trees/feature") == .tracked)
    }

    @Test("a tracked file is found when the folder's case differs from the index")
    func otherCase() async throws {
        try track("Sub/target/kept")
        #expect(rename(tree.path("code/app/Sub"), tree.path("code/app/sub")) == 0)

        #expect(try await check("sub/target") == .tracked)
    }

    @Test("a committed file the index no longer holds is found", arguments: [true, false])
    func onlyInHead(isIndexMissing: Bool) async throws {
        try track("Sub/target/kept")
        try commit()
        if isIndexMissing {
            #expect(unlink(tree.path("code/app/.git/index")) == 0)
        } else {
            try tree.git(["rm", "--quiet", "--cached", "Sub/target/kept"], in: "code/app")
        }
        #expect(rename(tree.path("code/app/Sub"), tree.path("code/app/sub")) == 0)

        #expect(try await check("sub/target") == .tracked)
    }

    @Test("a repository with no commits is no answer")
    func noCommits() async throws {
        try tree.folder("code/new")
        try tree.git(["init", "--quiet"], in: "code/new")

        #expect(try await check("target", in: "code/new") == .gitCheckFailed)
    }

    @Test("a partial clone missing HEAD's trees is no answer, and nothing is fetched")
    func partialClone() async throws {
        try track("target/kept")
        try commit()
        try tree.git(["config", "uploadpack.allowFilter", "true"], in: "code/app")
        try tree.git(["config", "uploadpack.allowAnySHA1InWant", "true"], in: "code/app")
        let source = "file://" + tree.path("code/app")
        try tree.git(["clone", "--quiet", "--no-checkout", "--filter=tree:0", source, "../part"], in: "code/app")
        let marker = tree.path("fetched")
        let uploadPack = try tree.file("upload-pack", "#!/bin/sh\ntouch '\(marker)'\nexec git-upload-pack \"$@\"\n")
        chmod(uploadPack, 0o700)
        try tree.git(["config", "remote.origin.uploadpack", uploadPack], in: "code/part")

        #expect(try await check("target", in: "code/part") == .gitCheckFailed)
        #expect(FileStatus(path: marker) == nil)
    }

    @Test("a worktree set below the root is no answer")
    func worktreeElsewhere() async throws {
        try tree.file("code/app/src/target/kept")
        try tree.git(["config", "core.worktree", tree.path("code/app/src")], in: "code/app")
        try tree.git(["--git-dir=" + tree.path("code/app/.git"), "add", "--force", "target/kept"], in: "code/app/src")

        #expect(try await check("src/target") == .gitCheckFailed)
    }

    @Test("a folder below a submodule that lost its .git is no answer", arguments: ["both", "index", "HEAD"])
    func belowGitlink(heldBy: String) async throws {
        try tree.repository("code/app/Libs/Sub")
        try tree.git(["add", "Libs/Sub"], in: "code/app")
        if heldBy != "index" { try commit() }
        if heldBy == "HEAD" { try tree.git(["rm", "--quiet", "--cached", "Libs/Sub"], in: "code/app") }
        try FileManager.default.removeItem(atPath: tree.path("code/app/Libs/Sub/.git"))
        #expect(rename(tree.path("code/app/Libs/Sub"), tree.path("code/app/Libs/sub")) == 0)
        #expect(rename(tree.path("code/app/Libs"), tree.path("code/app/libs")) == 0)

        #expect(try await check("libs/sub/target") == .gitCheckFailed)
    }

    @Test("tracked files beside the folder don't count, whatever the case of its parent")
    func trackedBeside() async throws {
        try track("Sub/file")
        #expect(rename(tree.path("code/app/Sub"), tree.path("code/app/sub")) == 0)

        #expect(try await check("sub/target") == nil)
    }

    @Test("wildcard characters in a folder's name match only themselves")
    func wildcards() async throws {
        try track("a/target")
        try track("[b]/kept")

        #expect(try await check("[a]/target") == nil)
        #expect(try await check("[b]/target") == nil)
    }

    @Test("a file tracked by a repository above the one that holds the folder is found")
    func trackedAbove() async throws {
        try track("inner/target/kept")
        try commit()
        try tree.repository("code/app/inner")

        #expect(try await check("target", in: "code/app/inner") == .tracked)
    }

    @Test("a repository above that tracks only other files doesn't count")
    func otherFilesAbove() async throws {
        try tree.repository("")
        try track("notes", in: "")

        #expect(try await check("target") == nil)
    }

    @Test("a repository above that can't be asked is no answer")
    func brokenAbove() async throws {
        try tree.folder(".git")

        #expect(try await check("target") == .gitCheckFailed)
    }

    @Test("a path a repository above can't compare without case is refused")
    func nonASCIIAbove() async throws {
        try tree.repository("")
        try tree.repository("Ärger/app")

        #expect(try await check("target", in: "Ärger/app") == .gitCheckFailed)
    }

    @Test("an intact submodule's own target is untracked, gitlink and all")
    func submodule() async throws {
        try tree.repository("library")
        try tree.git(
            ["-c", "protocol.file.allow=always", "submodule", "--quiet", "add", tree.path("library"), "Libs/sub"],
            in: "code/app")
        try commit()
        try tree.file("code/app/Libs/sub/target/debug/app")

        #expect(try await check("target", in: "code/app/Libs/sub") == nil)
    }

    @Test("an inherited variable can't point Git elsewhere", arguments: [
        "GIT_INDEX_FILE", "GIT_DIR", "GIT_LITERAL_PATHSPECS"
    ])
    func inheritedVariables(name: String) async throws {
        try track("target/kept")
        try tree.repository("other")
        let value = ["GIT_INDEX_FILE": tree.path("no-index"), "GIT_DIR": tree.path("other/.git")][name] ?? "1"

        let environment = [name: value]

        #expect(try await check("target", TrackedFilesCheck(environment: environment, timeout: TrackedFilesCheck.patience)) == .tracked)
    }

    @Test("a broken repository isn't answered for by the one above it")
    func brokenRepository() async throws {
        try tree.folder("code/app/inner/.git")
        try tree.file("code/app/inner/target/out")

        #expect(try await check("target", in: "code/app/inner") == .gitCheckFailed)
    }

    @Test("a repository below a folder with a colon in its name is no answer")
    func colonAbove() async throws {
        try tree.repository("code/a:b/app")

        #expect(try await check("target", in: "code/a:b/app") == .gitCheckFailed)
    }

    @Test("a path Git can't compare without case is refused")
    func nonASCII() async throws {
        try track("Ärger/target/kept")

        #expect(try await check("ärger/target") == .gitCheckFailed)
    }

    @Test("a timeout, a failure or a warning is no answer", arguments: [
        ("exec sleep 30", Duration.milliseconds(500)),
        ("exit 1", TrackedFilesCheck.patience),
        ("echo warning >&2", TrackedFilesCheck.patience)
    ])
    func noAnswer(script: String, timeout: Duration) async throws {
        #expect(try await check("target", fakeGit(script, timeout: timeout)) == .gitCheckFailed)
    }

    @Test("a git that can't be started is no answer")
    func launchFailure() async throws {
        #expect(try await check("target", TrackedFilesCheck(gitPath: tree.path("missing"))) == .gitCheckFailed)
    }
}
