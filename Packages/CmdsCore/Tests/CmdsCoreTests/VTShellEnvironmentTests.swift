@testable import CmdsCore
import XCTest

/// The shell's environment (#1047 stage 3): libghostty's termio/Exec.zig and shell_integration.zig tests, and the
/// values scripts/vt/read-libghostty-shell-env.py read from a real pane.
final class VTShellEnvironmentTests: XCTestCase {
    private let resources = "/App.app/Contents/Resources/ghostty"

    private func options() -> VTShellEnvironment.Options {
        VTShellEnvironment.Options(resourcesDirectory: resources, executableDirectory: "/App.app/Contents/MacOS",
                                   termProgramVersion: "1.4.1-main+b2c78c9")
    }

    func testFeatures() {
        // shell_integration.zig test "setup features".
        XCTAssertEqual(VTShellEnvironment.features(["cursor", "sudo", "title", "ssh-env", "ssh-terminfo", "path"],
                                                   cursorBlink: true), "cursor:blink,path,ssh-env,ssh-terminfo,sudo,title")
        XCTAssertNil(VTShellEnvironment.features([], cursorBlink: true))
        XCTAssertEqual(VTShellEnvironment.features(["sudo", "ssh-env"], cursorBlink: true), "ssh-env,sudo")
        XCTAssertEqual(VTShellEnvironment.features(["cursor"], cursorBlink: true), "cursor:blink")
        XCTAssertEqual(VTShellEnvironment.features(["cursor"], cursorBlink: false), "cursor:steady")
    }

    func testDetectShell() {
        // shell_integration.zig test "detectShell" (macOS).
        XCTAssertNil(VTShellEnvironment.detectShell("sh"))
        XCTAssertEqual(VTShellEnvironment.detectShell("bash"), .bash)
        XCTAssertEqual(VTShellEnvironment.detectShell("elvish"), .elvish)
        XCTAssertEqual(VTShellEnvironment.detectShell("fish"), .fish)
        XCTAssertEqual(VTShellEnvironment.detectShell("nu"), .nushell)
        XCTAssertEqual(VTShellEnvironment.detectShell("zsh"), .zsh)
        XCTAssertNil(VTShellEnvironment.detectShell("/bin/bash"), "Apple's bash 3.2 is left alone")
        XCTAssertEqual(VTShellEnvironment.detectShell("bash -c 'command'"), .bash)
        XCTAssertEqual(VTShellEnvironment.detectShell("\"/a b/bash\""), .bash)
        XCTAssertEqual(VTShellEnvironment.detectShell("/bin/zsh"), .zsh)
        XCTAssertNil(VTShellEnvironment.detectShell(""))
        XCTAssertNil(VTShellEnvironment.detectShell("nushell"))
    }

    func testEnvironmentAsAPaneGetsIt() {
        // The values read from a pane of cmds on libghostty (docs/internals/terminal-engine.md stage 3).
        let base = ["PATH": "/usr/bin:/bin", "VTE_VERSION": "7000", "LANG": "ja_JP.UTF-8", "CMDS_PANE_ID": "p1"]
        let (env, shell) = VTShellEnvironment.build(base: base, command: "/bin/zsh", options: options()) { _ in true }
        XCTAssertEqual(shell, .zsh)
        XCTAssertEqual(env["TERM"], "xterm-ghostty")
        XCTAssertEqual(env["COLORTERM"], "truecolor")
        XCTAssertEqual(env["TERMINFO"], "/App.app/Contents/Resources/terminfo")
        XCTAssertEqual(env["GHOSTTY_RESOURCES_DIR"], resources)
        XCTAssertEqual(env["GHOSTTY_BIN_DIR"], "/App.app/Contents/MacOS")
        XCTAssertEqual(env["PATH"], "/usr/bin:/bin:/App.app/Contents/MacOS")
        XCTAssertEqual(env["XDG_DATA_DIRS"], "/usr/local/share:/usr/share:\(resources)/..")
        XCTAssertEqual(env["MANPATH"], ":\(resources)/../man")
        XCTAssertEqual(env["TERM_PROGRAM"], "ghostty")
        XCTAssertEqual(env["TERM_PROGRAM_VERSION"], "1.4.1-main+b2c78c9")
        XCTAssertEqual(env["GHOSTTY_SHELL_FEATURES"], "cursor:blink,path,title")
        XCTAssertEqual(env["ZDOTDIR"], "\(resources)/shell-integration/zsh")
        XCTAssertNil(env["GHOSTTY_ZSH_ZDOTDIR"])
        XCTAssertNil(env["VTE_VERSION"])
        XCTAssertEqual(env["LANG"], "ja_JP.UTF-8")
        XCTAssertEqual(env["CMDS_PANE_ID"], "p1")
    }

    func testPathAndManpathEdges() {
        var (env, _) = VTShellEnvironment.build(base: ["PATH": "/App.app/Contents/MacOS:/bin", "MANPATH": "/m"],
                                                command: "sh", options: options()) { _ in true }
        XCTAssertEqual(env["PATH"], "/App.app/Contents/MacOS:/bin", "already there: not added twice")
        XCTAssertEqual(env["MANPATH"], "/m:\(resources)/../man")
        (env, _) = VTShellEnvironment.build(base: [:], command: "sh", options: options()) { _ in true }
        XCTAssertEqual(env["PATH"], "/App.app/Contents/MacOS")
        XCTAssertEqual(env["XDG_DATA_DIRS"], "/usr/local/share:/usr/share:\(resources)/..")
    }

    func testNoResources() {
        var plain = options()
        plain.resourcesDirectory = nil
        let (env, shell) = VTShellEnvironment.build(base: [:], command: "zsh", options: plain) { _ in true }
        XCTAssertNil(shell)
        XCTAssertEqual(env["TERM"], "xterm-256color")
        XCTAssertNil(env["TERMINFO"])
        XCTAssertNil(env["ZDOTDIR"])
        XCTAssertNil(env["XDG_DATA_DIRS"])
    }

    func testZsh() {
        // shell_integration.zig tests "zsh", "zsh: ZDOTDIR", "zsh: missing resources".
        var (env, shell) = VTShellEnvironment.build(base: ["ZDOTDIR": "/mine"], command: "zsh", options: options()) { _ in true }
        XCTAssertEqual(shell, .zsh)
        XCTAssertEqual(env["GHOSTTY_ZSH_ZDOTDIR"], "/mine")
        XCTAssertEqual(env["ZDOTDIR"], "\(resources)/shell-integration/zsh")
        (env, shell) = VTShellEnvironment.build(base: [:], command: "zsh", options: options()) { _ in false }
        XCTAssertNil(shell)
        XCTAssertNil(env["ZDOTDIR"])
        var off = options()
        off.shellIntegration = false
        (env, shell) = VTShellEnvironment.build(base: [:], command: "zsh", options: off) { _ in true }
        XCTAssertNil(shell)
        XCTAssertNil(env["ZDOTDIR"])
        XCTAssertEqual(env["GHOSTTY_SHELL_FEATURES"], "cursor:blink,path,title", "features are set either way")
    }

    func testXdgShells() {
        // shell_integration.zig tests "xdg: empty XDG_DATA_DIRS", "existing", "missing resources".
        let dir = "\(resources)/shell-integration"
        var (env, shell) = VTShellEnvironment.build(base: [:], command: "fish", options: options()) { _ in true }
        XCTAssertEqual(shell, .fish)
        XCTAssertEqual(env["GHOSTTY_SHELL_INTEGRATION_XDG_DIR"], dir)
        XCTAssertEqual(env["XDG_DATA_DIRS"], "\(dir):/usr/local/share:/usr/share:\(resources)/..")
        (env, shell) = VTShellEnvironment.build(base: ["XDG_DATA_DIRS": "/opt/share"], command: "elvish",
                                                options: options()) { _ in true }
        XCTAssertEqual(shell, .elvish)
        XCTAssertEqual(env["XDG_DATA_DIRS"], "\(dir):/opt/share:\(resources)/..")
        (env, shell) = VTShellEnvironment.build(base: [:], command: "fish", options: options()) { _ in false }
        XCTAssertNil(shell)
        XCTAssertNil(env["GHOSTTY_SHELL_INTEGRATION_XDG_DIR"])
    }

    func testRealResourcesFolderIsChecked() {
        XCTAssertTrue(VTShellEnvironment.isDirectory("/usr"))
        XCTAssertFalse(VTShellEnvironment.isDirectory("/nonexistent-folder"))
        XCTAssertFalse(VTShellEnvironment.isDirectory("/bin/sh"))
    }
}
