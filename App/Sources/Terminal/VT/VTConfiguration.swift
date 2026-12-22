import CmdsCore
import GhosttyKit

/// What the own engine (#1047) takes from the user's Ghostty config, so a terminal looks the same in both engines.
/// Until stage 5 libghostty reads the config files. Its C interface gives no value for `cursor-color`, `cursor-text`,
/// the selection and search colours and `bold-color`, nor a theme for light and dark: those keep libghostty's defaults.
struct VTConfiguration: Equatable {
    var colors = VTColorScheme(foreground: .init(0xFF, 0xFF, 0xFF), background: .init(0x28, 0x2C, 0x34))
    var cursorStyle = VTCursorStyle.block
    /// `cursor-style-blink`, nil when it is not set.
    var cursorBlinks: Bool?
    var minimumContrast: Float = 1

    init() {}

    init(_ config: ghostty_config_t) {
        func get<T>(_ key: String, _ value: inout T) -> Bool {
            ghostty_config_get(config, &value, key, UInt(key.utf8.count))
        }
        func color(_ key: String) -> VTColorScheme.RGB? {
            var color = ghostty_config_color_s()
            return get(key, &color) ? .init(color.r, color.g, color.b) : nil
        }
        colors.foreground = color("foreground") ?? colors.foreground
        colors.background = color("background") ?? colors.background
        var palette = ghostty_config_palette_s()
        if get("palette", &palette) {
            colors.palette = withUnsafeBytes(of: palette.colors) {
                $0.bindMemory(to: ghostty_config_color_s.self).map { .init($0.r, $0.g, $0.b) }
            }
        }
        var faint = 0.5
        if get("faint-opacity", &faint) { colors.faintAlpha = UInt8((min(max(faint, 0), 1) * 255).rounded(.up)) }
        var contrast = 1.0
        if get("minimum-contrast", &contrast) { minimumContrast = Float(contrast) }
        var blinks = false
        if get("cursor-style-blink", &blinks) { cursorBlinks = blinks }
        var name: UnsafePointer<CChar>?
        if get("cursor-style", &name), let name {
            switch String(cString: name) {
            case "bar": cursorStyle = .bar
            case "underline": cursorStyle = .underline
            case "block_hollow": cursorStyle = .hollowBlock
            default: cursorStyle = .block
            }
        }
    }
}

extension GhosttyRuntime {
    /// Of the config the libghostty surfaces have.
    func vtConfiguration() -> VTConfiguration { withConfig(VTConfiguration.init) ?? VTConfiguration() }
}
