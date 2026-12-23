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

    /// DEBUG builds started with CMDS_TERMINAL_MEASURE=1 (`scripts/vt/measure-engines.py`): terminals of either engine
    /// draw, and the first responder's cursor blinks, though the window is behind others.
    #if DEBUG
    static let measuresUnseen = ProcessInfo.processInfo.environment["CMDS_TERMINAL_MEASURE"] == "1"
    #else
    static let measuresUnseen = false
    #endif
}
