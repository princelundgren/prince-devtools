import Testing
@testable import GitWork

@Suite("GitWorkParsers")
struct GitWorkParsersTests {
    @Test("status porcelain v2 parses clean tracked branch")
    func statusClean() {
        let output = """
        # branch.oid 0123456789abcdef0123456789abcdef01234567
        # branch.head main
        # branch.upstream origin/main
        # branch.ab +0 -0
        """
        let summary = GitWorkParsers.parseStatusPorcelainV2(output)
        #expect(summary.headOID == "0123456789abcdef0123456789abcdef01234567")
        #expect(!summary.isInitial)
        #expect(summary.branch == "main")
        #expect(!summary.isDetached)
        #expect(summary.upstream == "origin/main")
        #expect(!summary.upstreamGone)
        #expect(summary.aheadCount == 0)
        #expect(summary.behindCount == 0)
        #expect(summary.stashCount == 0)
        #expect(summary.modifiedCount == 0)
        #expect(summary.untrackedCount == 0)
    }

    @Test("status porcelain v2 counts modified, renamed, unmerged, untracked, ahead/behind, and stash")
    func statusDirtyAndAhead() {
        let output = """
        # branch.oid deadbeef
        # branch.head feature/work
        # branch.upstream origin/feature/work
        # branch.ab +3 -1
        # stash 2
        1 .M N... 100644 100644 100644 aaa bbb Sources/App.swift
        2 R. N... 100644 100644 100644 aaa bbb R100 new.swift\told.swift
        u UU N... 100644 100644 100644 100644 a b c conflict.swift
        ? untracked.txt
        ? build-note.md
        ! ignored.log
        malformed line
        """
        let summary = GitWorkParsers.parseStatusPorcelainV2(output)
        #expect(summary.aheadCount == 3)
        #expect(summary.behindCount == 1)
        #expect(summary.stashCount == 2)
        #expect(summary.modifiedCount == 3)
        #expect(summary.untrackedCount == 2)
        #expect(!summary.upstreamGone)
    }

    @Test("status porcelain v2 detects missing upstream and gone upstream")
    func statusUpstreamStates() {
        let noUpstream = """
        # branch.oid 1234567
        # branch.head local-only
        """
        let parsedNoUpstream = GitWorkParsers.parseStatusPorcelainV2(noUpstream)
        #expect(parsedNoUpstream.upstream == nil)
        #expect(!parsedNoUpstream.upstreamGone)

        let gone = """
        # branch.oid 1234567
        # branch.head merged-pr
        # branch.upstream origin/merged-pr
        """
        let parsedGone = GitWorkParsers.parseStatusPorcelainV2(gone)
        #expect(parsedGone.upstream == "origin/merged-pr")
        #expect(parsedGone.upstreamGone)
    }

    @Test("status porcelain v2 handles unborn (initial) with and without upstream")
    func statusUnbornInitial() {
        let bareInit = """
        # branch.oid (initial)
        # branch.head main
        """
        let parsedInit = GitWorkParsers.parseStatusPorcelainV2(bareInit)
        #expect(parsedInit.isInitial)
        #expect(parsedInit.upstream == nil)
        #expect(!parsedInit.upstreamGone)

        let clonedEmpty = """
        # branch.oid (initial)
        # branch.head main
        # branch.upstream origin/main
        """
        let parsedCloned = GitWorkParsers.parseStatusPorcelainV2(clonedEmpty)
        #expect(parsedCloned.isInitial)
        #expect(parsedCloned.upstream == "origin/main")
        #expect(!parsedCloned.upstreamGone)
    }

    @Test("status porcelain v2 detects detached HEAD")
    func statusDetached() {
        let output = """
        # branch.oid abcdef012345
        # branch.head (detached)
        """
        let summary = GitWorkParsers.parseStatusPorcelainV2(output)
        #expect(summary.isDetached)
        #expect(summary.branch == nil)
    }

    @Test("worktree list porcelain parses main, linked, detached, bare, locked, and prunable")
    func worktreeListParsing() {
        let output = """
        worktree /tmp/repo
        HEAD 1111111
        branch refs/heads/main

        worktree /tmp/repo/.worktrees/feat
        HEAD 2222222
        branch refs/heads/feat
        locked working on migration

        worktree /tmp/repo/.worktrees/detached
        HEAD 3333333
        detached
        locked

        worktree /tmp/repo/.worktrees/gone
        HEAD 4444444
        branch refs/heads/old
        prunable gitdir file points to non-existent location

        worktree /tmp/bare.git
        bare
        prunable
        """
        let entries = GitWorkParsers.parseWorktreeList(output)
        #expect(entries.count == 5)
        #expect(entries[0].path == "/tmp/repo")
        #expect(entries[0].shortBranchName == "main")
        #expect(entries[1].isLocked)
        #expect(entries[1].lockReason == "working on migration")
        #expect(entries[2].isDetached)
        #expect(entries[2].isLocked)
        #expect(entries[2].lockReason == nil)
        #expect(entries[3].isPrunable)
        #expect(entries[3].prunableReason == "gitdir file points to non-existent location")
        #expect(entries[4].isBare)
        #expect(entries[4].isPrunable)
        #expect(entries[4].prunableReason == nil)
    }

    @Test("for-each-ref filters checked-out branches by full refname and classifies track states")
    func forEachRefParsing() {
        let output = [
            "refs/heads/main\torigin/main\t",
            "refs/tags/main\t\t",
            "refs/heads/checked-out\t\t",
            "refs/heads/behind-only\torigin/behind-only\t[behind 2]",
            "refs/heads/ahead-only\torigin/ahead-only\t[ahead 3]",
            "refs/heads/diverged\torigin/diverged\t[ahead 1, behind 4]",
            "refs/heads/local-wip\t\t",
            "refs/heads/merged-gone\torigin/merged-gone\t[gone]"
        ].joined(separator: "\n")

        let checkedOut: Set<String> = ["refs/heads/main", "refs/heads/checked-out"]
        let branches = GitWorkParsers.parseForEachRef(output, checkedOutRefs: checkedOut)

        #expect(branches.map(\.name) == ["ahead-only", "diverged", "local-wip", "merged-gone"])
        #expect(branches[0].aheadCount == 3)
        #expect(branches[0].behindCount == 0)
        #expect(branches[1].aheadCount == 1)
        #expect(branches[1].behindCount == 4)
        #expect(branches[2].upstream == nil)
        #expect(branches[3].isUpstreamGone)
    }
}
