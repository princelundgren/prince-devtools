// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PrinceDevToolsCore",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "SystemHealth", targets: ["SystemHealth"]),
        .library(name: "PanelKit", targets: ["PanelKit"]),
        .library(name: "LocalServers", targets: ["LocalServers"]),
        .library(name: "Containers", targets: ["Containers"]),
        .library(name: "CloudLogins", targets: ["CloudLogins"]),
        .library(name: "KeepAwake", targets: ["KeepAwake"]),
        .library(name: "AIUsage", targets: ["AIUsage"]),
        .library(name: "SessionRestore", targets: ["SessionRestore"]),
        .library(name: "AgentWatcher", targets: ["AgentWatcher"]),
        .library(name: "GitWork", targets: ["GitWork"]),
        .library(name: "PullRequests", targets: ["PullRequests"]),
        .library(name: "BuildFolders", targets: ["BuildFolders"]),
        .executable(name: "print-keepawake-requirement", targets: ["print-keepawake-requirement"])
    ],
    targets: [
        .target(name: "TextSanitizing", swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(name: "SystemHealth", dependencies: ["TextSanitizing"], swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(
            name: "PanelKit",
            resources: [.process("Resources")],
            swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(name: "LocalServers", dependencies: ["SystemHealth", "TextSanitizing"], swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(name: "Containers", dependencies: ["TextSanitizing"], swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(name: "CCloudLoginsSQLite", linkerSettings: [.linkedLibrary("sqlite3")]),
        .target(
            name: "CloudLogins",
            dependencies: ["CCloudLoginsSQLite"],
            swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(name: "KeepAwake", swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(
            name: "AIUsage",
            dependencies: ["CCloudLoginsSQLite"],
            swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(
            name: "SessionRestore",
            dependencies: ["SystemHealth", "CCloudLoginsSQLite"],
            swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(
            name: "AgentWatcher",
            dependencies: ["SystemHealth"],
            swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(
            name: "GitWork",
            swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(
            name: "PullRequests",
            swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(
            name: "BuildFolders",
            dependencies: ["GitWork", "SystemHealth", "TextSanitizing"],
            swiftSettings: [.swiftLanguageMode(.v6)]),
        .executableTarget(
            name: "print-keepawake-requirement",
            dependencies: ["KeepAwake"],
            swiftSettings: [.swiftLanguageMode(.v6)]),
        .testTarget(name: "SystemHealthTests", dependencies: ["SystemHealth"]),
        .testTarget(name: "PanelKitTests", dependencies: ["PanelKit"]),
        .testTarget(name: "LocalServersTests", dependencies: ["LocalServers"]),
        .testTarget(name: "ContainersTests", dependencies: ["Containers"], resources: [.process("Resources")]),
        .testTarget(name: "CloudLoginsTests", dependencies: ["CloudLogins"]),
        .testTarget(name: "KeepAwakeTests", dependencies: ["KeepAwake"]),
        .testTarget(name: "AIUsageTests", dependencies: ["AIUsage", "CCloudLoginsSQLite"]),
        .testTarget(name: "SessionRestoreTests", dependencies: ["SessionRestore", "CCloudLoginsSQLite"]),
        .testTarget(name: "AgentWatcherTests", dependencies: ["AgentWatcher"]),
        .testTarget(name: "GitWorkTests", dependencies: ["GitWork"]),
        .testTarget(name: "PullRequestsTests", dependencies: ["PullRequests"]),
        .testTarget(name: "BuildFoldersTests", dependencies: ["BuildFolders", "GitWork"])
    ]
)
