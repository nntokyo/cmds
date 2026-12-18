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
        let (env, _, shell) = VTShellEnvironment.build(base: base, command: "/bin/zsh", options: options(), directoryExists: { _ in true })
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
        var (env, _, _) = VTShellEnvironment.build(base: ["PATH": "/App.app/Contents/MacOS:/bin", "MANPATH": "/m"],
                                                command: "sh", options: options(), directoryExists: { _ in true })
        XCTAssertEqual(env["PATH"], "/App.app/Contents/MacOS:/bin", "already there: not added twice")
        XCTAssertEqual(env["MANPATH"], "/m:\(resources)/../man")
        (env, _, _) = VTShellEnvironment.build(base: [:], command: "sh", options: options(), directoryExists: { _ in true })
        XCTAssertEqual(env["PATH"], "/App.app/Contents/MacOS")
        XCTAssertEqual(env["XDG_DATA_DIRS"], "/usr/local/share:/usr/share:\(resources)/..")
    }

    func testNoResources() {
        var plain = options()
        plain.resourcesDirectory = nil
        let (env, _, shell) = VTShellEnvironment.build(base: [:], command: "zsh", options: plain, directoryExists: { _ in true })
        XCTAssertNil(shell)
        XCTAssertEqual(env["TERM"], "xterm-256color")
        XCTAssertNil(env["TERMINFO"])
        XCTAssertNil(env["ZDOTDIR"])
        XCTAssertNil(env["XDG_DATA_DIRS"])
    }

    func testZsh() {
        // shell_integration.zig tests "zsh", "zsh: ZDOTDIR", "zsh: missing resources".
        var (env, _, shell) = VTShellEnvironment.build(base: ["ZDOTDIR": "/mine"], command: "zsh", options: options(), directoryExists: { _ in true })
        XCTAssertEqual(shell, .zsh)
        XCTAssertEqual(env["GHOSTTY_ZSH_ZDOTDIR"], "/mine")
        XCTAssertEqual(env["ZDOTDIR"], "\(resources)/shell-integration/zsh")
        (env, _, shell) = VTShellEnvironment.build(base: [:], command: "zsh", options: options(), directoryExists: { _ in false })
        XCTAssertNil(shell)
        XCTAssertNil(env["ZDOTDIR"])
        var off = options()
        off.shellIntegration = false
        (env, _, shell) = VTShellEnvironment.build(base: [:], command: "zsh", options: off, directoryExists: { _ in true })
        XCTAssertNil(shell)
        XCTAssertNil(env["ZDOTDIR"])
        XCTAssertEqual(env["GHOSTTY_SHELL_FEATURES"], "cursor:blink,path,title", "features are set either way")
    }

    func testXdgShells() {
        // shell_integration.zig tests "xdg: empty XDG_DATA_DIRS", "existing", "missing resources".
        let dir = "\(resources)/shell-integration"
        var (env, _, shell) = VTShellEnvironment.build(base: [:], command: "fish", options: options(), directoryExists: { _ in true })
        XCTAssertEqual(shell, .fish)
        XCTAssertEqual(env["GHOSTTY_SHELL_INTEGRATION_XDG_DIR"], dir)
        XCTAssertEqual(env["XDG_DATA_DIRS"], "\(dir):/usr/local/share:/usr/share:\(resources)/..")
        (env, _, shell) = VTShellEnvironment.build(base: ["XDG_DATA_DIRS": "/opt/share"], command: "elvish",
                                                options: options(), directoryExists: { _ in true })
        XCTAssertEqual(shell, .elvish)
        XCTAssertEqual(env["XDG_DATA_DIRS"], "\(dir):/opt/share:\(resources)/..")
        (env, _, shell) = VTShellEnvironment.build(base: [:], command: "fish", options: options(), directoryExists: { _ in false })
        XCTAssertNil(shell)
        XCTAssertNil(env["GHOSTTY_SHELL_INTEGRATION_XDG_DIR"])
    }

    func testRealResourcesFolderIsChecked() {
        XCTAssertTrue(VTShellEnvironment.isDirectory("/usr"))
        XCTAssertFalse(VTShellEnvironment.isDirectory("/nonexistent-folder"))
        XCTAssertFalse(VTShellEnvironment.isDirectory("/bin/sh"))
    }

    // MARK: Bash and nushell (shell_integration.zig tests)

    private func bash(_ command: String, base: [String: String] = [:], script: Bool = true)
        -> (env: [String: String], command: String, shell: VTShellEnvironment.Shell?) {
        var options = options()
        options.home = "/Users/someone"
        let result = VTShellEnvironment.build(base: base, command: command, options: options,
                                              directoryExists: { _ in true }, fileExists: { _ in script })
        return (result.environment, result.command, result.shell)
    }

    func testBash() {
        let plain = bash("bash")
        XCTAssertEqual(plain.shell, .bash)
        XCTAssertEqual(plain.command, "bash --posix")
        XCTAssertEqual(plain.env["GHOSTTY_BASH_INJECT"], "1")
        XCTAssertEqual(plain.env["ENV"], "\(resources)/shell-integration/bash/ghostty.bash")
        XCTAssertEqual(plain.env["HISTFILE"], "/Users/someone/.bash_history")
        XCTAssertEqual(plain.env["GHOSTTY_BASH_UNEXPORT_HISTFILE"], "1")

        for unsupported in ["bash --posix", "bash --rcfile script.sh --posix", "bash --init-file script.sh --posix",
                            "bash -c script.sh", "bash -ic script.sh"] {
            let result = bash(unsupported)
            XCTAssertNil(result.shell, unsupported)
            XCTAssertEqual(result.command, unsupported)
            XCTAssertNil(result.env["ENV"], unsupported)
            XCTAssertNil(result.env["GHOSTTY_BASH_INJECT"], unsupported)
        }
        XCTAssertEqual(bash("bash --norc").env["GHOSTTY_BASH_INJECT"], "1 --norc")
        XCTAssertEqual(bash("bash --noprofile").env["GHOSTTY_BASH_INJECT"], "1 --noprofile")
        for flag in ["--rcfile", "--init-file"] {
            let result = bash("bash \(flag) profile.sh")
            XCTAssertEqual(result.command, "bash --posix")
            XCTAssertEqual(result.env["GHOSTTY_BASH_RCFILE"], "profile.sh")
        }
        let own = bash("bash", base: ["HISTFILE": "my_history", "ENV": "env.sh"])
        XCTAssertEqual(own.env["HISTFILE"], "my_history")
        XCTAssertNil(own.env["GHOSTTY_BASH_UNEXPORT_HISTFILE"])
        XCTAssertEqual(own.env["GHOSTTY_BASH_ENV"], "env.sh")
        XCTAssertEqual(bash("bash - --arg file1 file2").command, "bash --posix - --arg file1 file2")
        XCTAssertEqual(bash("bash -- --arg file1 file2").command, "bash --posix -- --arg file1 file2")
        let missing = bash("bash", base: ["ENV": "env.sh"], script: false)
        XCTAssertNil(missing.shell)
        XCTAssertEqual(missing.env["ENV"], "env.sh")
        XCTAssertNil(missing.env["GHOSTTY_BASH_ENV"])
    }

    func testNushell() {
        let plain = bash("nu")
        XCTAssertEqual(plain.shell, .nushell)
        XCTAssertEqual(plain.command, "nu --execute 'use ghostty *'")
        XCTAssertEqual(plain.env["GHOSTTY_SHELL_INTEGRATION_XDG_DIR"], "\(resources)/shell-integration")
        for unsupported in ["nu --command exit", "nu --lsp", "nu -c script.nu", "nu -lc script.nu"] {
            let result = bash(unsupported)
            XCTAssertNil(result.shell, unsupported)
            XCTAssertEqual(result.command, unsupported)
            XCTAssertNotNil(result.env["GHOSTTY_SHELL_INTEGRATION_XDG_DIR"], "the XDG folders stay set")
        }
    }

    func testArgumentsSplitAsLibghostty() {
        XCTAssertEqual(VTShellEnvironment.arguments("bash -c 'command'"), ["bash", "-c", "'command'"],
                       "single quotes are ordinary characters")
        XCTAssertEqual(VTShellEnvironment.arguments("\"/a b/bash\" x"), ["/a b/bash", "x"])
        XCTAssertEqual(VTShellEnvironment.arguments("  a\tb  "), ["a", "b"])
        XCTAssertEqual(VTShellEnvironment.arguments("a\\b"), ["a\\b"], "a backslash before a letter stays")
        XCTAssertEqual(VTShellEnvironment.arguments("a\\\"b"), ["a\"b"], "one before a quote makes it literal")
        XCTAssertEqual(VTShellEnvironment.arguments("a\\\\\"b c\""), ["a\\b c"], "two make one, the quote opens")
        XCTAssertEqual(VTShellEnvironment.arguments("\"\""), [""])
        XCTAssertEqual(VTShellEnvironment.arguments(""), [])
    }

    func testReviewEdges() {
        XCTAssertEqual(VTShellEnvironment.parent("/App.app/Contents/Resources/ghostty/"), "/App.app/Contents/Resources")
        XCTAssertEqual(VTShellEnvironment.parent("/ghostty"), "/")
        var noHome = options()
        noHome.home = nil
        let (env, _, _) = VTShellEnvironment.build(base: ["HOME": "/Users/someone"], command: "bash", options: noHome,
                                                   directoryExists: { _ in true }, fileExists: { _ in true })
        XCTAssertEqual(env["HISTFILE"], "/Users/someone/.bash_history", "HOME of the base environment")
        var emptyBin = options()
        emptyBin.executableDirectory = ""
        let (plain, _, _) = VTShellEnvironment.build(base: ["PATH": "/usr/bin"], command: "sh", options: emptyBin,
                                                     directoryExists: { _ in true })
        XCTAssertEqual(plain["PATH"], "/usr/bin")
    }
}
