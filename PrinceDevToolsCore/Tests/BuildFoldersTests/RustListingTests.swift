import Foundation
import Testing
@testable import BuildFolders

@Suite("Rust listing")
struct RustListingTests {
    let tree: TestTree

    init() throws {
        tree = try TestTree()
    }

    private func paths(device: dev_t? = nil) throws -> [String] {
        try RustListing(device: device ?? tree.device)
            .folders(under: [tree.path("code")], maxDepth: 3)
            .map(\.path)
    }

    @Test("lists the target of a clean repository, down to five levels")
    func cleanRepository() throws {
        try tree.repository("code/app")
        let top = try tree.cargoTarget("code/app/target")
        let deep = try tree.cargoTarget("code/app/a/b/c/d/target")
        try tree.cargoTarget("code/app/a/b/c/d/e/target")

        #expect(try paths() == [deep, top])
    }

    @Test("lists nothing without cargo's own tag", arguments: [
        nil,
        "Signature: 0000\n# This file is a cache directory tag created by cargo.\n",
        "Signature: 8a477f597d28d172789f06886806bc55\n# This file is a cache directory tag created by uv.\n"
    ])
    func untagged(tag: String?) throws {
        try tree.repository("code/app")
        try tree.folder("code/app/target/debug")
        if let tag { try tree.file("code/app/target/CACHEDIR.TAG", tag) }

        #expect(try paths().isEmpty)
    }

    @Test("follows no link in place of the folder, its parent or the tag")
    func links() throws {
        try tree.repository("code/app")
        try tree.cargoTarget("elsewhere/target")
        try tree.link("code/app/target", to: tree.path("elsewhere/target"))
        try tree.link("code/app/sub", to: tree.path("elsewhere"))
        try tree.file("elsewhere/tag", TestTree.cargoTag)
        try tree.link("code/app/other/target/CACHEDIR.TAG", to: tree.path("elsewhere/tag"))

        #expect(try paths().isEmpty)
    }

    @Test("leaves out excluded folders, nested repositories and folders outside a repository")
    func outsideScope() throws {
        try tree.repository("code/app")
        try tree.cargoTarget("code/app/node_modules/x/target")
        try tree.repository("code/app/nested")
        try tree.cargoTarget("code/app/nested/target")
        try tree.cargoTarget("code/loose/target")

        #expect(try paths().isEmpty)
    }

    @Test("lists nothing on another volume")
    func otherVolume() throws {
        try tree.repository("code/app")
        try tree.cargoTarget("code/app/target")

        #expect(try paths(device: tree.device &+ 1).isEmpty)
    }

    @Test("lists a linked worktree outside the folders once, named after its repository")
    func linkedWorktree() throws {
        try tree.repository("code/app")
        try tree.git(["worktree", "add", "--quiet", tree.path("trees/feature")], in: "code/app")
        try tree.cargoTarget("trees/feature/target")

        let folders = try RustListing(device: tree.device).folders(under: [tree.path("code")], maxDepth: 3)

        #expect(folders.map(\.kind) == [.rust(root: tree.path("trees/feature"))])
        #expect(folders.map(\.name) == ["app"])
    }

    @Test("lists a worktree found both ways once, under its repository's name")
    func worktreeFoundTwice() throws {
        try tree.repository("code/app")
        try tree.git(["worktree", "add", "--quiet", tree.path("code/a-feature")], in: "code/app")
        try tree.cargoTarget("code/a-feature/target")

        let folders = try RustListing(device: tree.device).folders(under: [tree.path("code")], maxDepth: 3)

        #expect(folders.map(\.name) == ["app"])
    }

    @Test("follows a relative gitdir and skips a worktree that is gone")
    func relativeAndGone() throws {
        try tree.repository("code/app")
        try tree.git(["worktree", "add", "--quiet", tree.path("trees/moved")], in: "code/app")
        try tree.git(["worktree", "add", "--quiet", tree.path("trees/gone")], in: "code/app")
        try tree.file("code/app/.git/worktrees/moved/gitdir", "../../../../../trees/moved/.git\n")
        let kept = try tree.cargoTarget("trees/moved/target")
        try FileManager.default.removeItem(atPath: tree.path("trees/gone"))

        #expect(try paths() == [kept])
    }
}
