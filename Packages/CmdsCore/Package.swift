// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "CmdsCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "CmdsCore", targets: ["CmdsCore"]),
        .library(name: "CmdsPasteboard", targets: ["CmdsPasteboard"]),
        .library(name: "CmdsAppKit", targets: ["CmdsAppKit"]),
        .executable(name: "cmds", targets: ["cmds-cli"]),
    ],
    targets: [
        // The C the own terminal engine needs: fork, setsid and TIOCSCTTY for its pty (VTPTY), which posix_spawn cannot do, and
        // shm_open (VTImageLoader).
        .target(name: "CVTPTY"),
        .target(name: "CmdsCore", dependencies: ["CVTPTY"]),
        // Apart from CmdsCore: they need AppKit, which the CLI must not load at every start.
        .target(name: "CmdsPasteboard"),
        .target(name: "CmdsAppKit"),
        .executableTarget(name: "cmds-cli", dependencies: ["CmdsCore"]),
        .testTarget(name: "CmdsCoreTests", dependencies: ["CmdsCore", "CVTPTY"]),
        .testTarget(name: "CmdsPasteboardTests", dependencies: ["CmdsPasteboard"]),
        .testTarget(name: "CmdsAppKitTests", dependencies: ["CmdsAppKit"]),
        // The CLI's text stays English whatever the language (docs/internals/localization.md).
        .testTarget(name: "CmdsCLITests", dependencies: ["cmds-cli", "CmdsCore"]),
    ]
)
