import Foundation

/// Persisted preferences for the Git Work tool.
public struct GitWorkSettings: Equatable, Sendable, Codable {
    public static let defaultMaxDepth = 3
    public static let minDepth = 1
    public static let maxAllowedDepth = 5

    public var rootFolders: [String]
    public var maxDepth: Int
    public var checkOtherBranches: Bool

    public init(
        rootFolders: [String] = [],
        maxDepth: Int = defaultMaxDepth,
        checkOtherBranches: Bool = true
    ) {
        self.rootFolders = rootFolders
        self.maxDepth = Self.clampDepth(maxDepth)
        self.checkOtherBranches = checkOtherBranches
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            rootFolders: try container.decodeIfPresent([String].self, forKey: .rootFolders) ?? [],
            maxDepth: try container.decodeIfPresent(Int.self, forKey: .maxDepth) ?? Self.defaultMaxDepth,
            checkOtherBranches: try container.decodeIfPresent(Bool.self, forKey: .checkOtherBranches) ?? true)
    }

    public var clampedMaxDepth: Int {
        Self.clampDepth(maxDepth)
    }

    public static func clampDepth(_ depth: Int) -> Int {
        min(max(depth, minDepth), maxAllowedDepth)
    }
}

/// Status of a non-checked-out local branch returned by `git for-each-ref`.
public struct GitBranchStatus: Equatable, Sendable, Identifiable {
    public var id: String { fullRef }
    public let fullRef: String
    public let name: String
    public let upstream: String?
    public let aheadCount: Int
    public let behindCount: Int
    public let isUpstreamGone: Bool

    public init(
        fullRef: String,
        name: String,
        upstream: String?,
        aheadCount: Int,
        behindCount: Int,
        isUpstreamGone: Bool
    ) {
        self.fullRef = fullRef
        self.name = name
        self.upstream = upstream
        self.aheadCount = aheadCount
        self.behindCount = behindCount
        self.isUpstreamGone = isUpstreamGone
    }
}

/// Inspection state for a single working tree (main or linked) of a Git repository.
public struct GitWorktreeRecord: Equatable, Sendable, Identifiable {
    public var id: String { path }
    public let path: String
    public let isMain: Bool
    public let headOID: String?
    public let isInitial: Bool
    public let branch: String?
    public let branchRef: String?
    public let isDetached: Bool
    public let isBare: Bool
    public let isLocked: Bool
    public let lockReason: String?
    public let isPrunable: Bool
    public let prunableReason: String?
    public let upstream: String?
    public let upstreamGone: Bool
    public let aheadCount: Int
    public let behindCount: Int
    public let modifiedCount: Int
    public let untrackedCount: Int
    public let error: String?

    public init(
        path: String,
        isMain: Bool,
        headOID: String? = nil,
        isInitial: Bool = false,
        branch: String? = nil,
        branchRef: String? = nil,
        isDetached: Bool = false,
        isBare: Bool = false,
        isLocked: Bool = false,
        lockReason: String? = nil,
        isPrunable: Bool = false,
        prunableReason: String? = nil,
        upstream: String? = nil,
        upstreamGone: Bool = false,
        aheadCount: Int = 0,
        behindCount: Int = 0,
        modifiedCount: Int = 0,
        untrackedCount: Int = 0,
        error: String? = nil
    ) {
        self.path = path
        self.isMain = isMain
        self.headOID = headOID
        self.isInitial = isInitial
        self.branch = branch
        self.branchRef = branchRef
        self.isDetached = isDetached
        self.isBare = isBare
        self.isLocked = isLocked
        self.lockReason = lockReason
        self.isPrunable = isPrunable
        self.prunableReason = prunableReason
        self.upstream = upstream
        self.upstreamGone = upstreamGone
        self.aheadCount = aheadCount
        self.behindCount = behindCount
        self.modifiedCount = modifiedCount
        self.untrackedCount = untrackedCount
        self.error = error
    }

    public var statusInspectionSucceeded: Bool {
        !isBare && !isPrunable && error == nil
    }

    public var dirtyFileCount: Int {
        modifiedCount + untrackedCount
    }

    public var isDirty: Bool {
        statusInspectionSucceeded && dirtyFileCount > 0
    }

    public var hasUnpushedWork: Bool {
        statusInspectionSucceeded && !isDetached && (aheadCount > 0 || upstream == nil || upstreamGone)
    }

    public var isRemovableLinkedWorktree: Bool {
        !isMain && statusInspectionSucceeded && modifiedCount == 0 && untrackedCount == 0 && !isLocked
    }

    public var shortOID: String? {
        guard let headOID, !headOID.isEmpty, headOID != "(initial)" else { return nil }
        return String(headOID.prefix(7))
    }

    /// Sort tier for linked worktrees within a repository:
    /// 0 = error/dirty/unpushed/detached, 1 = prunable, 2 = clean.
    public var linkedSortTier: Int {
        if error != nil || isDirty || hasUnpushedWork || (statusInspectionSucceeded && isDetached) {
            return 0
        }
        if isPrunable {
            return 1
        }
        return 2
    }
}

/// Aggregated inspection state for a Git repository and all of its worktrees.
public struct GitRepositoryRecord: Equatable, Sendable, Identifiable {
    public var id: String { mainPath }
    public let name: String
    public let mainPath: String
    public let worktrees: [GitWorktreeRecord]
    public let stashCount: Int
    public let otherUnpushedBranches: [GitBranchStatus]
    public let error: String?

    public init(
        name: String,
        mainPath: String,
        worktrees: [GitWorktreeRecord],
        stashCount: Int = 0,
        otherUnpushedBranches: [GitBranchStatus] = [],
        error: String? = nil
    ) {
        self.name = name
        self.mainPath = mainPath
        self.worktrees = worktrees
        self.stashCount = stashCount
        self.otherUnpushedBranches = otherUnpushedBranches
        self.error = error
    }

    public var mainWorktree: GitWorktreeRecord? {
        worktrees.first(where: \.isMain)
    }

    public var linkedWorktrees: [GitWorktreeRecord] {
        worktrees.filter { !$0.isMain }
    }

    public var hasAnyError: Bool {
        error != nil || worktrees.contains { $0.error != nil }
    }

    public var hasAnyDirty: Bool {
        worktrees.contains(where: \.isDirty)
    }

    public var hasAnyUnpushed: Bool {
        worktrees.contains(where: \.hasUnpushedWork)
    }

    public var hasAnyDetached: Bool {
        worktrees.contains { $0.statusInspectionSucceeded && $0.isDetached }
    }

    public var hasAnyPrunableLinked: Bool {
        linkedWorktrees.contains(where: \.isPrunable)
    }

    public var isActionable: Bool {
        hasAnyError
            || hasAnyDirty
            || hasAnyUnpushed
            || hasAnyDetached
            || stashCount > 0
            || !linkedWorktrees.isEmpty
            || !otherUnpushedBranches.isEmpty
    }

    /// Sort tier across repositories:
    /// 0 = dirty, unpushed, detached HEAD (main or linked), or inspection error;
    /// 1 = stashes, other unpushed branches, or prunable linked worktrees;
    /// 2 = clean linked worktrees only.
    public var sortTier: Int {
        if hasAnyDirty || hasAnyUnpushed || hasAnyDetached || hasAnyError {
            return 0
        }
        if stashCount > 0 || !otherUnpushedBranches.isEmpty || hasAnyPrunableLinked {
            return 1
        }
        return 2
    }
}

/// Output of one complete scan across all configured root folders.
public struct GitWorkScanResult: Equatable, Sendable {
    public let repositories: [GitRepositoryRecord]
    public let totalRepositoryCount: Int
    public let hiddenCleanCount: Int

    public init(
        repositories: [GitRepositoryRecord],
        totalRepositoryCount: Int,
        hiddenCleanCount: Int
    ) {
        self.repositories = repositories
        self.totalRepositoryCount = totalRepositoryCount
        self.hiddenCleanCount = hiddenCleanCount
    }

    public var totalLinkedWorktreeCount: Int {
        repositories.reduce(0) { $0 + $1.linkedWorktrees.count }
    }
}
