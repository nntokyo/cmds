// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "CmdsCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "CmdsCore", targets: ["CmdsCore"]),
        .executable(name: "cmds", targets: ["cmds-cli"]),
    ],
    targets: [
        // fork, setsid and TIOCSCTTY for the own terminal engine's pty (VTPTY), which posix_spawn cannot do.
        .target(name: "CVTPTY"),
        .target(name: "CmdsCore", dependencies: ["CVTPTY"]),
        .executableTarget(name: "cmds-cli", dependencies: ["CmdsCore"]),
        .testTarget(name: "CmdsCoreTests", dependencies: ["CmdsCore"]),
        // The CLI's text stays English whatever the language (docs/internals/localization.md).
        .testTarget(name: "CmdsCLITests", dependencies: ["cmds-cli", "CmdsCore"]),
    ]
)
