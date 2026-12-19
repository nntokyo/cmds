import AppKit

@MainActor
enum TerminalEngineProvider {
    static let shared: TerminalEngine = {
        #if DEBUG
        // The own engine (#1047) while it is built: DEBUG builds started with CMDS_TERMINAL_ENGINE=cmds only.
        if ProcessInfo.processInfo.environment["CMDS_TERMINAL_ENGINE"] == "cmds" { return VTTerminalEngine() }
        #endif
        return GhosttyTerminalEngine()
    }()
}
