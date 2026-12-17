import Foundation

/// Parsed entry from `git worktree list --porcelain`.
public struct GitWorktreeListEntry: Equatable, Sendable {
    public let path: String
    public let headOID: String?
    public let branchRef: String?
    public let isDetached: Bool
    public let isBare: Bool
    public let isLocked: Bool
    public let lockReason: String?
    public let isPrunable: Bool
    public let prunableReason: String?

    public init(
        path: String,
        headOID: String? = nil,
        branchRef: String? = nil,
        isDetached: Bool = false,
        isBare: Bool = false,
        isLocked: Bool = false,
        lockReason: String? = nil,
        isPrunable: Bool = false,
        prunableReason: String? = nil
    ) {
        self.path = path
        self.headOID = headOID
        self.branchRef = branchRef
        self.isDetached = isDetached
        self.isBare = isBare
        self.isLocked = isLocked
        self.lockReason = lockReason
        self.isPrunable = isPrunable
        self.prunableReason = prunableReason
    }

    public var shortBranchName: String? {
        guard let branchRef else { return nil }
        if branchRef.hasPrefix("refs/heads/") {
            return String(branchRef.dropFirst("refs/heads/".count))
        }
        return branchRef
    }
}

/// Parsed summary from `git status --porcelain=v2 --branch --show-stash --untracked-files=normal`.
public struct GitStatusSummary: Equatable, Sendable {
    public let headOID: String?
    public let isInitial: Bool
    public let branch: String?
    public let isDetached: Bool
    public let upstream: String?
    public let upstreamGone: Bool
    public let aheadCount: Int
    public let behindCount: Int
    public let stashCount: Int
    public let modifiedCount: Int
    public let untrackedCount: Int

    public init(
        headOID: String? = nil,
        isInitial: Bool = false,
        branch: String? = nil,
        isDetached: Bool = false,
        upstream: String? = nil,
        upstreamGone: Bool = false,
        aheadCount: Int = 0,
        behindCount: Int = 0,
        stashCount: Int = 0,
        modifiedCount: Int = 0,
        untrackedCount: Int = 0
    ) {
        self.headOID = headOID
        self.isInitial = isInitial
        self.branch = branch
        self.isDetached = isDetached
        self.upstream = upstream
        self.upstreamGone = upstreamGone
        self.aheadCount = aheadCount
        self.behindCount = behindCount
        self.stashCount = stashCount
        self.modifiedCount = modifiedCount
        self.untrackedCount = untrackedCount
    }
}

/// Pure parsers for Git porcelain outputs.
public enum GitWorkParsers {
    /// Parses `git worktree list --porcelain` output into worktree entries.
    public static func parseWorktreeList(_ output: String) -> [GitWorktreeListEntry] {
        var entries: [GitWorktreeListEntry] = []

        var currentPath: String?
        var headOID: String?
        var branchRef: String?
        var isDetached = false
        var isBare = false
        var isLocked = false
        var lockReason: String?
        var isPrunable = false
        var prunableReason: String?

        func flush() {
            guard let path = currentPath, !path.isEmpty else { return }
            entries.append(
                GitWorktreeListEntry(
                    path: path,
                    headOID: headOID,
                    branchRef: branchRef,
                    isDetached: isDetached,
                    isBare: isBare,
                    isLocked: isLocked,
                    lockReason: lockReason,
                    isPrunable: isPrunable,
                    prunableReason: prunableReason))
            currentPath = nil
            headOID = nil
            branchRef = nil
            isDetached = false
            isBare = false
            isLocked = false
            lockReason = nil
            isPrunable = false
            prunableReason = nil
        }

        for rawLine in output.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(rawLine)
            if line.isEmpty {
                flush()
                continue
            }
            if line.hasPrefix("worktree ") {
                if currentPath != nil { flush() }
                currentPath = String(line.dropFirst("worktree ".count))
            } else if line.hasPrefix("HEAD ") {
                headOID = String(line.dropFirst("HEAD ".count))
            } else if line.hasPrefix("branch ") {
                branchRef = String(line.dropFirst("branch ".count))
            } else if line == "detached" {
                isDetached = true
            } else if line == "bare" {
                isBare = true
            } else if line == "locked" {
                isLocked = true
            } else if line.hasPrefix("locked ") {
                isLocked = true
                let reason = String(line.dropFirst("locked ".count)).trimmingCharacters(in: .whitespaces)
                lockReason = reason.isEmpty ? nil : reason
            } else if line == "prunable" {
                isPrunable = true
            } else if line.hasPrefix("prunable ") {
                isPrunable = true
                let reason = String(line.dropFirst("prunable ".count)).trimmingCharacters(in: .whitespaces)
                prunableReason = reason.isEmpty ? nil : reason
            }
        }
        flush()
        return entries
    }

    /// Parses `git status --porcelain=v2 --branch --show-stash --untracked-files=normal`.
    public static func parseStatusPorcelainV2(_ output: String) -> GitStatusSummary {
        var headOID: String?
        var isInitial = false
        var branch: String?
        var isDetached = false
        var upstream: String?
        var hasAB = false
        var aheadCount = 0
        var behindCount = 0
        var stashCount = 0
        var modifiedCount = 0
        var untrackedCount = 0

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            if line.hasPrefix("# branch.oid ") {
                let value = String(line.dropFirst("# branch.oid ".count))
                headOID = value
                isInitial = (value == "(initial)")
            } else if line.hasPrefix("# branch.head ") {
                let value = String(line.dropFirst("# branch.head ".count))
                if value == "(detached)" {
                    isDetached = true
                    branch = nil
                } else {
                    isDetached = false
                    branch = value
                }
            } else if line.hasPrefix("# branch.upstream ") {
                let value = String(line.dropFirst("# branch.upstream ".count))
                upstream = value.isEmpty ? nil : value
            } else if line.hasPrefix("# branch.ab ") {
                let parts = line.dropFirst("# branch.ab ".count).split(separator: " ")
                if parts.count >= 2,
                   let ahead = Int(parts[0].dropFirst(parts[0].hasPrefix("+") ? 1 : 0)),
                   let behind = Int(parts[1].dropFirst(parts[1].hasPrefix("-") ? 1 : 0))
                {
                    hasAB = true
                    aheadCount = max(0, ahead)
                    behindCount = max(0, behind)
                }
            } else if line.hasPrefix("# stash ") {
                if let count = Int(line.dropFirst("# stash ".count).trimmingCharacters(in: .whitespaces)) {
                    stashCount = max(0, count)
                }
            } else if line.hasPrefix("1 ") || line.hasPrefix("2 ") || line.hasPrefix("u ") {
                modifiedCount += 1
            } else if line.hasPrefix("? ") {
                untrackedCount += 1
            }
        }

        let upstreamGone = !isInitial && upstream != nil && !hasAB
        return GitStatusSummary(
            headOID: headOID,
            isInitial: isInitial,
            branch: branch,
            isDetached: isDetached,
            upstream: upstream,
            upstreamGone: upstreamGone,
            aheadCount: aheadCount,
            behindCount: behindCount,
            stashCount: stashCount,
            modifiedCount: modifiedCount,
            untrackedCount: untrackedCount)
    }

    /// Parses `git for-each-ref --format=%(refname)%09%(upstream:short)%09%(upstream:track) refs/heads`
    /// and returns non-checked-out local branches that have unpushed commits, no upstream, or `[gone]`.
    public static func parseForEachRef(
        _ output: String,
        checkedOutRefs: Set<String>
    ) -> [GitBranchStatus] {
        var results: [GitBranchStatus] = []

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let parts = rawLine.split(separator: "\t", omittingEmptySubsequences: false)
            guard !parts.isEmpty else { continue }
            let fullRef = String(parts[0])
            guard fullRef.hasPrefix("refs/heads/"), !checkedOutRefs.contains(fullRef) else { continue }

            let name = String(fullRef.dropFirst("refs/heads/".count))
            let upstreamRaw = parts.count > 1 ? String(parts[1]) : ""
            let upstream = upstreamRaw.isEmpty ? nil : upstreamRaw
            let track = parts.count > 2 ? String(parts[2]) : ""

            let isGone = track.contains("gone")
            let aheadCount = extractTrackCount(named: "ahead", from: track)
            let behindCount = extractTrackCount(named: "behind", from: track)

            if upstream == nil || aheadCount > 0 || isGone {
                results.append(
                    GitBranchStatus(
                        fullRef: fullRef,
                        name: name,
                        upstream: upstream,
                        aheadCount: aheadCount,
                        behindCount: behindCount,
                        isUpstreamGone: isGone))
            }
        }

        return results.sorted { lhs, rhs in
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if order != .orderedSame {
                return order == .orderedAscending
            }
            return lhs.name < rhs.name
        }
    }

    private static func extractTrackCount(named token: String, from track: String) -> Int {
        guard let range = track.range(of: "\(token) ") else { return 0 }
        let tail = track[range.upperBound...]
        let digits = tail.prefix(while: \.isNumber)
        return Int(digits) ?? 0
    }
}
