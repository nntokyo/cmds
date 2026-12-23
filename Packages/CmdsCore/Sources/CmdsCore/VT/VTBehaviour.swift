import Foundation

/// How a terminal answers the mouse, the keys and the clipboard, from the user's Ghostty config. What each key means is
/// in `config/Config.zig`.
public struct VTBehaviour: Equatable, Sendable {
    /// `mouse-shift-capture`: whether a program gets clicks with Shift; `always` and `never` leave it no say (XTSHIFTESCAPE).
    public enum ShiftCapture: Sendable { case no, yes, never, always }
    public enum RightClick: Sendable { case menu, ignore, paste, copy, copyOrPaste }
    public enum Access: Sendable { case ask, allow, deny }

    /// `cursor-click-to-move`
    public var clickMovesCursor = true
    public var reportsMouse = true
    public var shiftCapture = ShiftCapture.no
    /// `mouse-scroll-multiplier`: of a trackpad, and of a wheel's ticks.
    public var precisionMultiplier = 1.0
    public var discreteMultiplier = 3.0
    public var hidesPointerWhileTyping = false
    /// `middle-click-action`: only `clipboard-paste` does something on macOS.
    public var middleClickPastes = false
    public var rightClick = RightClick.menu
    /// `click-repeat-interval` in seconds, nil: that of the system.
    public var clickInterval: TimeInterval?
    public var typingClearsSelection = true
    public var copyClearsSelection = false
    public var selectionCopies = false
    public var wordBoundaries = VTSelection.defaultWordBoundaries
    /// `scroll-to-bottom = keystroke`
    public var typingScrollsDown = true
    public var clipboardRead = Access.ask
    public var clipboardWrite = Access.allow
    public var copyTrims = true
    public var asksBeforePaste = true
    /// `clipboard-paste-bracketed-safe`
    public var trustsBracketedPaste = true
    /// `link-url`: addresses and paths in the text, not only OSC 8 links.
    public var findsLinks = true
    /// `link-osc8`
    public var followsLinks = true

    public init() {}

    static func wordBoundaries(_ value: String) -> Set<Unicode.Scalar>? {
        guard let bytes = VTKeyBinding.unescaped(value[...]), let text = String(bytes: bytes, encoding: .utf8) else { return nil }
        return Set(text.unicodeScalars).union(["\u{0}"])
    }

    /// `keystroke` and `output` with a comma between, each also with `no-`; or one value for both.
    static func scrollsOnKey(_ value: String) -> Bool? {
        if let both = VTUserConfig.bool(value) { return both }
        var keystroke = true
        for part in value.split(separator: ",", omittingEmptySubsequences: false) {
            switch part.trimmingCharacters(in: VTUserConfig.blanks) {
            case "keystroke": keystroke = true
            case "no-keystroke": keystroke = false
            case "output", "no-output": break
            default: return nil
            }
        }
        return keystroke
    }

    /// One number for both, or `precision:` and `discrete:` with a comma between.
    mutating func setMultipliers(_ value: String) {
        func number(_ text: some StringProtocol) -> Double? {
            VTUserConfig.number(text.trimmingCharacters(in: VTUserConfig.blanks)).flatMap { $0.isNaN ? nil : min(max($0, 0.01), 10_000) }
        }
        var new = self
        if let both = number(value) {
            (new.precisionMultiplier, new.discreteMultiplier) = (both, both)
        } else {
            for part in value.split(separator: ",", omittingEmptySubsequences: false) {
                let pair = part.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2, let number = number(pair[1]) else { return }
                switch pair[0].trimmingCharacters(in: VTUserConfig.blanks) {
                case "precision": new.precisionMultiplier = number
                case "discrete": new.discreteMultiplier = number
                default: return
                }
            }
        }
        self = new
    }
}

extension VTTerminal {
    /// The program gets the mouse.
    var reportsMouse: Bool { mouseTracking != nil && behaviour.reportsMouse }

    /// A click with Shift is the program's too.
    var capturesShift: Bool {
        switch behaviour.shiftCapture {
        case .never: false
        case .always: true
        case .no: wantsShift ?? false
        case .yes: wantsShift ?? true
        }
    }

    /// Whether a paste needs no question (`completeClipboardPaste`).
    func isSafeToPaste(_ bytes: [UInt8]) -> Bool {
        !behaviour.asksBeforePaste || VTPaste.isSafe(bytes, bracketed: bracketedPaste && behaviour.trustsBracketedPaste)
    }
}
