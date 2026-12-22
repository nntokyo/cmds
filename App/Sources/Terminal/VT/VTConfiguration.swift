import CmdsCore
import Foundation

/// The user's Ghostty config as the own engine (#1047) reads it, so a terminal looks the same in both engines.
@MainActor
enum VTConfiguration {
    private static var loaded: (settings: String, config: VTConfigFile.Loaded)?

    /// Read once, and again when the terminal settings of cmds change, as libghostty's (`GhosttyRuntime.applySettings`).
    static func current(isDark: Bool) -> VTUserConfig {
        let settings = AppSettings.shared.ghosttyOverrides
        if loaded?.settings != settings { loaded = (settings, load()) }
        return (isDark ? loaded?.config.dark : loaded?.config.light) ?? VTUserConfig()
    }

    private static func load() -> VTConfigFile.Loaded {
        let environment = ProcessInfo.processInfo.environment, home = environment["HOME"] ?? NSHomeDirectory()
        return VTConfigFile.load(
            files: VTConfigFile.defaultFiles(home: home, environment: environment),
            themeFolders: VTConfigFile.themeFolders(home: home, environment: environment,
                                                    resources: Bundle.main.resourceURL?
                                                        .appendingPathComponent("ghostty").path),
            home: home)
    }
}
