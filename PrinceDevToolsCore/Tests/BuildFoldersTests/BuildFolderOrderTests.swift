import Foundation
import Testing

@testable import BuildFolders

@Suite("Build folder order")
struct BuildFolderOrderTests {
    private let day: TimeInterval = 86_400

    @Test("by size, the largest folder comes first and equal sizes go by path")
    func bySize() {
        let folders = [
            sampleFolder("small", bytes: 1, inode: 1),
            sampleFolder("b", bytes: 5, path: "/b", inode: 2),
            sampleFolder("a", bytes: 5, path: "/a", inode: 3),
        ]

        #expect(BuildFolderOrder.size.sorted(folders).map(\.name) == ["a", "b", "small"])
    }

    @Test("by last use, the longest unused comes first, ties go largest first and unknown goes last")
    func byLastUse() {
        let folders = [
            sampleFolder("unknown-small", bytes: 2, inode: 1, lastUsed: .distantPast),
            sampleFolder("unknown-large", bytes: 9, inode: 5, lastUsed: .distantPast),
            sampleFolder("recent", bytes: 8, inode: 2, lastUsed: Date(timeIntervalSince1970: 3 * day)),
            sampleFolder("old-small", bytes: 1, inode: 3, lastUsed: Date(timeIntervalSince1970: day)),
            sampleFolder("old-large", bytes: 5, inode: 4, lastUsed: Date(timeIntervalSince1970: day)),
        ]

        #expect(
            BuildFolderOrder.lastUsed.sorted(folders).map(\.name)
                == ["old-large", "old-small", "recent", "unknown-large", "unknown-small"])
    }
}
