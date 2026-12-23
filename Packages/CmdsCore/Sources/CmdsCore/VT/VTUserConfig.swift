import Foundation

/// What the own engine (#1047) takes from the user's Ghostty config. Each key as `config/Config.zig` parses it; a value
/// that is wrong changes nothing, an empty one gives the default back.
public struct VTUserConfig: Equatable, Sendable {
    public typealias RGB = VTColorScheme.RGB

    /// `window-padding-x` and `-y`, in points.
    public struct Padding: Equatable, Sendable {
        public var left = 2, right = 2, top = 2, bottom = 2
    }

    /// `window-padding-balance`: what is left beside the grid goes to all sides; `true` keeps the first row near the top.
    public enum Balance: Equatable, Sendable {
        case none, balanced, equal
    }

    /// `font-family`, `-bold`, `-italic` and `-bold-italic`, as written: see `VTFontFamilies.completed`.
    public var fonts = VTFontFamilies()
    public var fontSize = 13.0
    /// The palette is as written; `drawnColors` has the generated one.
    public var colors = VTUserConfig.standardColors
    /// The palette's colours the user set.
    var paletteKeys: Set<UInt8> = []
    var generatesPalette = false
    var isPaletteHarmonious = false
    public var cursorStyle = VTCursorStyle.block
    /// `cursor-style-blink`, nil when it is not set.
    public var cursorBlinks: Bool?
    /// `cursor-opacity`, 0 to 255.
    public var cursorAlpha: UInt8 = 255
    public var minimumContrast = 1.0
    /// Only for terminals made afterwards, as there.
    public var scrollback = VTScrollbackLimits()
    /// `osc-color-report-format`.
    public var colorReplies = VTTerminal.ColorReplies.wide
    public var padding = Padding()
    public var balance = Balance.none
    /// `window-padding-color`.
    public var paddingColor = VTPaddingColor.background

    /// `macos-option-as-alt`; nil: as `OptionAsAlt.standard` has it.
    public var optionAsAlt: VTKeyOptions.OptionAsAlt?

    public var behaviour = VTBehaviour()

    /// `keybind`
    public var keybinds = VTKeybinds.standard

    static let standardColors = VTColorScheme(foreground: RGB(0xFF, 0xFF, 0xFF), background: RGB(0x28, 0x2C, 0x34))

    public init() {}

    init(_ entries: [VTConfigFile.Entry]) {
        for entry in entries { set(entry.key, entry.value) }
    }

    /// The colours with the palette `palette-generate` makes of the first 16; without a colour of the user's it stays.
    public var drawnColors: VTColorScheme {
        guard generatesPalette, !paletteKeys.isEmpty else { return colors }
        var colors = colors
        colors.palette = VTPaletteGenerator.palette(colors, keeping: paletteKeys, isHarmonious: isPaletteHarmonious)
        return colors
    }

    /// `value` nil: a line without `=`, which only switches something on.
    mutating func set(_ key: String, _ value: String?) {
        let standard = VTUserConfig(), isEmpty = value?.isEmpty == true

        func change<T>(_ path: WritableKeyPath<VTUserConfig, T>, _ parse: (String) -> T?) {
            if isEmpty {
                self[keyPath: path] = standard[keyPath: path]
            } else if let value, let parsed = parse(value) {
                self[keyPath: path] = parsed
            }
        }
        func change(_ path: WritableKeyPath<VTUserConfig, Bool>) {
            if isEmpty { self[keyPath: path] = standard[keyPath: path] }
            else if let on = Self.bool(value ?? "true") { self[keyPath: path] = on }
        }
        func add(_ path: WritableKeyPath<VTFontFamilies, [String]>) {
            if isEmpty { fonts[keyPath: path] = [] } else if let value { fonts[keyPath: path].append(value) }
        }
        /// Keys of older versions, which only ever set something.
        var isOn: Bool { !isEmpty && Self.bool(value ?? "true") == true }

        switch key {
        case "font-family": add(\.regular)
        case "font-family-bold": add(\.bold)
        case "font-family-italic": add(\.italic)
        case "font-family-bold-italic": add(\.boldItalic)
        case "font-style": fonts.choices[.regular, default: .init()].setStyle(value)
        case "font-style-bold": fonts.choices[.bold, default: .init()].setStyle(value)
        case "font-style-italic": fonts.choices[.italic, default: .init()].setStyle(value)
        case "font-style-bold-italic": fonts.choices[.boldItalic, default: .init()].setStyle(value)
        case "font-variation": fonts.choices[.regular, default: .init()].addVariation(value)
        case "font-variation-bold": fonts.choices[.bold, default: .init()].addVariation(value)
        case "font-variation-italic": fonts.choices[.italic, default: .init()].addVariation(value)
        case "font-variation-bold-italic": fonts.choices[.boldItalic, default: .init()].addVariation(value)
        case "font-codepoint-map":
            if isEmpty { fonts.replacements = [] } else if let value { fonts.replacements += VTFontReplacement.parse(value) }
        case "font-feature":
            if isEmpty { fonts.look.features = [] } else if let value { fonts.look.features += VTFontLook.features(value) }
        case "font-synthetic-style": change(\.fonts.look.synthesized, VTFontLook.synthesized)
        case "font-thicken": change(\.fonts.look.thickens)
        case "font-thicken-strength": change(\.fonts.look.strength) { Self.integer($0).flatMap { UInt8(exactly: $0) } }
        case "font-shaping-break": change(\.fonts.look.breaksAtCursor) { Self.flags($0, ["cursor"])?["cursor"] }
        case "font-size": change(\.fontSize) { Self.number($0).flatMap { $0.isFinite ? min(max($0, 1), 255) : nil } }
        case "foreground": change(\.colors.foreground, Self.color)
        case "background": change(\.colors.background, Self.color)
        case "palette": setPalette(value)
        case "palette-generate": change(\.generatesPalette)
        case "palette-harmonious": change(\.isPaletteHarmonious)
        case "cursor-color": change(\.colors.cursor, Self.choice)
        case "cursor-text": change(\.colors.cursorText, Self.choice)
        case "cursor-invert-fg-bg":
            if isOn { (colors.cursor, colors.cursorText) = (.cellForeground, .cellBackground) }
        case "cursor-style":
            change(\.cursorStyle) {
                ["block": .block, "bar": .bar, "underline": .underline, "block_hollow": .hollowBlock][$0]
            }
        case "cursor-opacity": change(\.cursorAlpha, Self.alpha)
        case "cursor-style-blink":
            if isEmpty { cursorBlinks = nil } else if let blinks = Self.bool(value ?? "true") { cursorBlinks = blinks }
        case "selection-foreground": change(\.colors.selectionForeground, Self.choice)
        case "selection-background": change(\.colors.selectionBackground, Self.choice)
        case "selection-invert-fg-bg":
            if isOn { (colors.selectionForeground, colors.selectionBackground) = (.cellBackground, .cellForeground) }
        case "search-foreground": change(\.colors.searchForeground, Self.choice)
        case "search-background": change(\.colors.searchBackground, Self.choice)
        case "search-selected-foreground": change(\.colors.searchSelectedForeground, Self.choice)
        case "search-selected-background": change(\.colors.searchSelectedBackground, Self.choice)
        case "bold-color": change(\.colors.bold) { $0 == "bright" ? .bright : Self.color($0).map { .color($0) } }
        case "bold-is-bright": if isOn { colors.bold = .bright }
        case "faint-opacity":
            change(\.colors.faintAlpha, Self.alpha)
        case "minimum-contrast":
            change(\.minimumContrast) { Self.number($0).flatMap { $0.isNaN ? nil : min(max($0, 1), 21) } }
        case "scrollback-limit-bytes", "scrollback-limit": change(\.scrollback.bytes, Self.limit)
        case "scrollback-limit-lines": change(\.scrollback.lines, Self.limit)
        case "osc-color-report-format":
            change(\.colorReplies) { ["none": VTTerminal.ColorReplies.none, "8-bit": .narrow, "16-bit": .wide][$0] }
        case "window-padding-x":
            change(\.padding.x, Self.pair)
        case "window-padding-y":
            change(\.padding.y, Self.pair)
        case "window-padding-balance":
            change(\.balance) { ["false": Balance.none, "true": .balanced, "equal": .equal][$0] }
        case "window-padding-color":
            change(\.paddingColor) { ["background": .background, "extend": .extend, "extend-always": .always][$0] }
        case "cursor-click-to-move": change(\.behaviour.clickMovesCursor)
        case "mouse-reporting": change(\.behaviour.reportsMouse)
        case "mouse-shift-capture":
            change(\.behaviour.shiftCapture) { ["false": .no, "true": .yes, "never": .never, "always": .always][$0] }
        case "mouse-scroll-multiplier":
            if isEmpty {
                behaviour.precisionMultiplier = standard.behaviour.precisionMultiplier
                behaviour.discreteMultiplier = standard.behaviour.discreteMultiplier
            } else if let value {
                behaviour.setMultipliers(value)
            }
        case "mouse-hide-while-typing": change(\.behaviour.hidesPointerWhileTyping)
        case "middle-click-action":
            change(\.behaviour.middleClickPastes) { ["clipboard-paste": true, "primary-paste": false, "ignore": false][$0] }
        case "right-click-action":
            change(\.behaviour.rightClick) {
                ["context-menu": .menu, "ignore": .ignore, "paste": .paste, "copy": .copy, "copy-or-paste": .copyOrPaste][$0]
            }
        case "click-repeat-interval":
            change(\.behaviour.clickInterval) { Self.digits($0).flatMap { UInt32($0) }.map { $0 == 0 ? nil : Double($0) / 1000 } }
        case "selection-clear-on-typing": change(\.behaviour.typingClearsSelection)
        case "selection-clear-on-copy": change(\.behaviour.copyClearsSelection)
        case "copy-on-select":
            // `primary` is the clipboard for selections, which macOS does not have.
            change(\.behaviour.selectionCopies) {
                ["true": true, "clipboard": true, "both": true, "false": false, "none": false, "primary": false][$0]
            }
        case "selection-word-chars": change(\.behaviour.wordBoundaries, VTBehaviour.wordBoundaries)
        case "scroll-to-bottom": change(\.behaviour.typingScrollsDown, VTBehaviour.scrollsOnKey)
        case "clipboard-read": change(\.behaviour.clipboardRead, Self.access)
        case "clipboard-write": change(\.behaviour.clipboardWrite, Self.access)
        case "clipboard-trim-trailing-spaces": change(\.behaviour.copyTrims)
        case "clipboard-paste-protection": change(\.behaviour.asksBeforePaste)
        case "clipboard-paste-bracketed-safe": change(\.behaviour.trustsBracketedPaste)
        case "link-url": change(\.behaviour.findsLinks)
        case "link-osc8": change(\.behaviour.followsLinks)
        case "keybind": if let value { keybinds.add(value) }
        case "macos-option-as-alt":
            change(\.optionAsAlt) { ["false": .no, "true": .yes, "left": .left, "right": .right][$0] }
        default:
            guard let metric = VTFontLook.Metric(rawValue: key), let value else { return }
            if isEmpty {
                fonts.look.changes[metric] = nil
            } else if let change = VTFontLook.Change(value) {
                fonts.look.changes[metric] = change
            }
        }
    }

    /// `index=colour`; the index may be written as 0x, 0o or 0b.
    private mutating func setPalette(_ value: String?) {
        guard let value else { return }
        guard !value.isEmpty else {
            (colors.palette, paletteKeys) = (VTColorScheme.standardPalette, [])
            return
        }
        guard let equals = value.firstIndex(of: "=") else { return }
        guard let number = Self.integer(value[..<equals].trimmingCharacters(in: Self.blanks)).flatMap(UInt8.init(exactly:)),
              let color = Self.color(String(value[value.index(after: equals)...])) else { return }
        colors.palette[Int(number)] = color
        paletteKeys.insert(number)
    }

    static let blanks = CharacterSet(charactersIn: " \t")

    static func bool(_ value: String) -> Bool? {
        ["1": true, "t": true, "T": true, "true": true, "0": false, "f": false, "F": false, "false": false][value]
    }

    /// Without the underscores Zig allows inside a number.
    static func digits(_ value: String) -> String? {
        value.hasPrefix("_") || value.hasSuffix("_") ? nil : value.replacingOccurrences(of: "_", with: "")
    }

    /// A number, also as 0x, 0o or 0b, or `unlimited`.
    private static func limit(_ value: String) -> Int? {
        if value == "unlimited" { return .max }
        return integer(value).map { Int(clamping: $0) }
    }

    /// Also as 0x, 0o or 0b.
    private static func integer(_ value: String) -> UInt64? {
        let lower = value.lowercased(), radix = ["0x": 16, "0o": 8, "0b": 2][String(lower.prefix(2))]
        return digits(radix == nil ? lower : String(lower.dropFirst(2))).flatMap { UInt64($0, radix: radix ?? 10) }
    }

    /// `left = right`, without the blanks around either.
    static func pair(_ value: String) -> (String, String)? {
        guard let equals = value.firstIndex(of: "=") else { return nil }
        return (value[..<equals].trimmingCharacters(in: blanks), value[value.index(after: equals)...].trimmingCharacters(in: blanks))
    }

    /// Names with commas between, each also with `no-`, or one value for all. Those not named are on.
    static func flags(_ value: String, _ names: [String]) -> [String: Bool]? {
        if let all = bool(value) { return Dictionary(uniqueKeysWithValues: names.map { ($0, all) }) }
        var flags = Dictionary(uniqueKeysWithValues: names.map { ($0, true) })
        for part in value.split(separator: ",", omittingEmptySubsequences: false) {
            let name = part.trimmingCharacters(in: blanks), isOff = name.hasPrefix("no-"), key = isOff ? String(name.dropFirst(3)) : name
            guard flags[key] != nil else { return nil }
            flags[key] = !isOff
        }
        return flags
    }

    static func number(_ value: String) -> Double? { digits(value).flatMap(Double.init) }

    /// An opacity, 0 to 1.
    private static func alpha(_ value: String) -> UInt8? {
        number(value).flatMap { $0.isNaN ? nil : UInt8((min(max($0, 0), 1) * 255).rounded(.up)) }
    }

    private static func access(_ value: String) -> VTBehaviour.Access? { ["ask": .ask, "allow": .allow, "deny": .deny][value] }

    private static func color(_ value: String) -> RGB? { VTColorSpec.parse(value.utf8) }

    private static func choice(_ value: String) -> VTColorScheme.Choice? {
        switch value {
        case "cell-foreground": .cellForeground
        case "cell-background": .cellBackground
        default: color(value).map { .color($0) }
        }
    }

    /// One number for both sides, or two with a comma. (Larger ones than a screen leave one cell either way.)
    private static func pair(_ value: String) -> [Int]? {
        let parts = value.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
            .map { digits($0.trimmingCharacters(in: blanks)).flatMap { UInt32($0) }.map { Int(min($0, 100_000)) } }
        guard let first = parts[0], let last = parts[parts.count - 1] else { return nil }
        return [first, last]
    }
}

extension VTUserConfig.Padding {
    fileprivate var x: [Int] {
        get { [left, right] }
        set { (left, right) = (newValue[0], newValue[1]) }
    }
    fileprivate var y: [Int] {
        get { [top, bottom] }
        set { (top, bottom) = (newValue[0], newValue[1]) }
    }
}

/// What the padding around the grid shows (`window-padding-color`).
public enum VTPaddingColor: Sendable {
    /// The terminal's background.
    case background
    /// The background of the cell beside it, except above and below rows where that looks wrong (`VTRowBuilder.extends`).
    case extend
    /// The background of the cell beside it.
    case always
}

/// Where the grid is in a view, in pixels (`renderer/size.zig`).
public struct VTGridLayout: Equatable, Sendable {
    public var columns: Int, rows: Int
    public var left: Int, top: Int

    /// Nil when the view is smaller than a cell. Padding that leaves no room for one still leaves one, as there.
    public init?(width: Int, height: Int, cellWidth: Int, cellHeight: Int, scale: Double, config: VTUserConfig) {
        guard cellWidth > 0, cellHeight > 0, width >= cellWidth, height >= cellHeight else { return nil }
        func pixels(_ points: Int) -> Int { Int((Double(points) * scale).rounded(.down)) }
        let padding = config.padding, (left, right) = (pixels(padding.left), pixels(padding.right))
        columns = max(1, (width - left - right) / cellWidth)
        rows = max(1, (height - pixels(padding.top) - pixels(padding.bottom)) / cellHeight)
        (self.left, top) = (left, pixels(padding.top))
        guard config.balance != .none else { return }
        self.left = (width - columns * cellWidth) / 2
        top = (height - rows * cellHeight) / 2
        // The first row stays near the top; the rest of the space goes below the grid.
        if config.balance == .balanced { top = min(top, (left + right + cellWidth) / 2) }
    }
}
