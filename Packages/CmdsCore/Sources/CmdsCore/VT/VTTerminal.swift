import Foundation

/// What the program asked of the host besides drawing (#1047).
public enum VTEvent: Equatable, Sendable {
    case bell
    /// Bytes to send back to the program (device attributes, cursor position, mode reports).
    case reply([UInt8])
    /// OSC 0/2.
    case title(String)
    /// OSC 7, only for a file URL on this Mac (`VTTerminal.localHostNames`): the path, percent-decoded.
    case workingDirectory(String)
    /// OSC 9 / OSC 777;notify.
    case notification(title: String, body: String)
    /// OSC 9;4: state 0 removes it, 1 normal, 2 error, 3 indeterminate, 4 paused.
    case progress(state: Int, percent: Int?)
    /// OSC 133: A prompt start, B input start, C output start, D end (with the exit code, if given).
    case promptMark(Character, exitCode: Int?)
    /// OSC 52 write: the program wants `text` on the clipboard `target` (the host asks the person first).
    case clipboardWrite(target: String, text: String)
    /// OSC 52 read (`?`): never answered by the terminal itself; the host asks the person and may reply.
    case clipboardRead(target: String)
    /// OSC 5522: the program waits for an answer, also to a write.
    case clipboardDataRead(VTClipboardRead)
    case clipboardDataWrite(VTClipboardWrite)
    /// OSC 22, or the program began or stopped to follow the mouse.
    case pointerShape(VTPointerShape)
}

/// A terminal (#1047, docs/internals/terminal-engine.md stage 2): `VTParser` feeding `VTScreen`, with the modes the
/// input side reads and the replies the program asked for.
public struct VTTerminal: Sendable {
    /// The terminal programs are told they run in (TERM_PROGRAM, XTVERSION): the Ghostty this engine is ported from and
    /// behaves like, for they decide by it what they use. Not the version of cmds, which would read as a much older one.
    public static let announced = (name: "ghostty", version: "1.4.1")

    public internal(set) var screen: VTScreen
    private(set) var parser = VTParser()

    // Modes the input encoder reads.
    public private(set) var applicationCursorKeys = false
    public private(set) var applicationKeypad = false
    /// DECBKM (mode 67): backspace sends BS.
    public private(set) var backarrowKeyMode = false
    /// Mode 1035 (on at start, as libghostty): the keypad stays numeric whatever Num Lock is.
    public private(set) var ignoreKeypadWithNumlock = true
    /// Mode 1036 (on at start, as libghostty): Alt sends ESC before the key.
    public private(set) var altEscPrefix = true
    /// xterm modifyOtherKeys state 2 (CSI > 4 ; 2 m); any other CSI > Ps m or CSI > Ps n ends it.
    public private(set) var modifyOtherKeysState2 = false
    public private(set) var bracketedPaste = false
    var clipboard = VTClipboardProtocol()
    public private(set) var focusReporting = false
    /// The view has the focus: what a program is told that asks for it (mode 1004), at once and when it changes.
    public var isFocused = false
    /// The view shows: what a program is told that asks (`CSI ? 998 n`) or has mode 2033 on, then also when it changes.
    public var isVisible = true
    /// Mode 2033.
    public private(set) var reportsVisibility = false
    /// Modes that only are what they were set to: 4 (smooth scrolling), 8 (key repeat) and 1039, as in libghostty.
    private var idleModes: Set<Int> = []
    /// The same of the ANSI modes: 2 (the keyboard is off: libghostty ignores it by default) and 12 (no local echo).
    private var idleANSIModes: Set = [12]
    /// The pointer over the view.
    public internal(set) var pointerShape = VTPointerShape.text
    /// Mode 2048: the program is told the size when it changes (`sizeReport`).
    public private(set) var reportsSize = false
    /// A cell in pixels, for the size reports; 0: not known.
    public private(set) var cellSize: (width: Int, height: Int) {
        get { screen.cellSize }
        set { screen.cellSize = newValue }
    }
    /// Mode 1048 as last set.
    private var cursorSaved = false
    /// XTSAVE's modes. One not saved is restored to what it is at the start (12, the blinking, to off), as in libghostty.
    private var savedModes: [Int: Bool] = [:]
    /// Mode 2031: the program is told when the colours or the appearance change.
    public private(set) var reportsColorScheme = false
    /// The appearance the view has, for that report.
    public var isDark = false
    public private(set) var cursorVisible = true
    public private(set) var synchronizedOutput = false
    /// How often it was set, for the time it may hold the screen (`VTSession`).
    private(set) var synchronizedOutputStarts = 0
    /// LNM: LF, VT and FF also return the carriage.
    public private(set) var newLineMode = false
    /// 9 X10, 1000 press/release, 1002 with drags, 1003 any motion; nil: off. Only its own number switches it off.
    public private(set) var mouseTracking: Int?
    /// XTSHIFTESCAPE: whether the program wants clicks with Shift, nil: it did not say.
    private(set) var wantsShift: Bool?
    public var behaviour = VTBehaviour()
    /// Mode 1007 (on at start, as libghostty): on the alternate screen without mouse reporting, the wheel sends
    /// cursor keys.
    public private(set) var alternateScroll = true
    /// 1005 UTF-8, 1006 SGR, 1015 urxvt, 1016 SGR pixels; nil: the X10 bytes. Only its own number switches it off.
    public private(set) var mouseEncoding: Int?
    /// DECSCUSR (CSI Ps SP q).
    public private(set) var cursorShape = 0
    /// The primary screen's while the alternate one is shown.
    private var primaryCursorShape = 0
    /// DECSCNM (mode 5): the default foreground and background change places.
    public private(set) var reverseColors = false
    /// Mode 12 and DECSCUSR's odd shapes: the cursor blinks.
    public private(set) var cursorBlinking = true
    /// `cursor-style-blink`; nil: on, and mode 12 may change it. Set, only DECSCUSR changes it, as in libghostty.
    public var cursorBlinkDefault: Bool? {
        didSet { if cursorShape == 0, cursorBlinkDefault != oldValue { cursorBlinking = cursorBlinkDefault ?? true } }
    }
    /// `cursor-style`: what DECSCUSR's shape 0 is.
    public var cursorStyleDefault = VTCursorStyle.block
    /// The user's colours, and those the program set in their place.
    public var defaultColors = VTUserConfig.standardColors
    public internal(set) var programColors = VTProgramColors()
    /// `osc-color-report-format`: how OSC 4 and 10 to 12 are answered.
    public enum ColorReplies: Sendable { case none, narrow, wide }
    public var colorReplies = ColorReplies.wide
    /// OSC 0/2.
    public internal(set) var title = ""
    /// OSC 7 (a path on this Mac).
    public internal(set) var workingDirectory: String?
    /// Host names OSC 7 accepts as this Mac ("" is `file:///path`). The host adds its own names.
    public var localHostNames: Set<String> = ["", "localhost"]
    /// OSC 8 links by id (cells keep the id).
    public internal(set) var links: [Int32: String] = [:]
    var nextLinkID: Int32 = 1
    /// Links opened with an explicit `id=`: "id;uri" → link id, so the same pair shares one link.
    var namedLinks: [String: Int32] = [:]
    /// Link requests refused since the last sweep found nothing to drop: the next sweep waits for `maxLinks` of them,
    /// so a full table of links in use costs one scan per `maxLinks` requests, not one per request.
    var refusedLinks = 0
    /// Kitty keyboard flags, a stack per screen (CSI > u pushes, CSI < u pops, CSI = u sets).
    private var keyboardStacks: (primary: [Int], alternate: [Int]) = ([], [])
    /// Most entries kept on a keyboard-flags stack; pushing more drops the oldest.
    public static let maxKeyboardStack = 16
    /// The five kitty keyboard flags defined; other bits are not stored or reported.
    static let keyboardFlagsMask = 0x1F

    public init(rows: Int, columns: Int, scrollbackLimit: Int = 10_000) {
        screen = VTScreen(rows: rows, columns: columns, scrollbackLimit: scrollbackLimit)
    }

    /// A new size for both screens (a same-size call does nothing). The parser's state is kept.
    public mutating func resize(rows: Int, columns: Int, cellSize: (width: Int, height: Int)? = nil) {
        if let cellSize { self.cellSize = (max(cellSize.width, 0), max(cellSize.height, 0)) }
        screen.resize(rows: rows, columns: columns)
        synchronizedOutput = false // as libghostty: a program draws anew for the new size
    }

    /// What the key encoder needs from the terminal; Option-as-Alt is the person's setting.
    public func keyOptions(optionAsAlt: VTKeyOptions.OptionAsAlt) -> VTKeyOptions {
        var options = VTKeyOptions()
        options.cursorKeyApplication = applicationCursorKeys
        options.keypadKeyApplication = applicationKeypad
        options.backarrowKeyMode = backarrowKeyMode
        options.ignoreKeypadWithNumlock = ignoreKeypadWithNumlock
        options.altEscPrefix = altEscPrefix
        options.modifyOtherKeysState2 = modifyOtherKeysState2
        options.kittyFlags = keyboardFlags
        options.optionAsAlt = optionAsAlt
        return options
    }

    /// What the mouse encoder needs from the terminal for a view of this geometry.
    public func mouseOptions(geometry: VTMouseGeometry, anyButtonPressed: Bool) -> VTMouseOptions {
        let tracking: VTMouseOptions.Tracking
        switch mouseTracking {
        case 9: tracking = .x10
        case 1000: tracking = .normal
        case 1002: tracking = .button
        case 1003: tracking = .any
        default: tracking = .none
        }
        let format: VTMouseOptions.Format
        switch mouseEncoding {
        case 1005: format = .utf8
        case 1006: format = .sgr
        case 1015: format = .urxvt
        case 1016: format = .sgrPixels
        default: format = .x10
        }
        return VTMouseOptions(tracking: tracking, format: format, geometry: geometry,
                              anyButtonPressed: anyButtonPressed)
    }

    /// The bytes for pasted data in the terminal's paste mode (see `VTPaste.encode`).
    public func paste(_ data: [UInt8]) -> [UInt8] { VTPaste.encode(data, bracketed: bracketedPaste) }

    /// CSI I / CSI O when the view gains or loses focus and the program asked for them (mode 1004); else nothing.
    public func focusReport(focused: Bool) -> [UInt8] {
        guard focusReporting else { return [] }
        return [0x1B, UInt8(ascii: "["), UInt8(ascii: focused ? "I" : "O")]
    }

    /// The sizes a program can ask for (XTWINOPS), and what mode 2048 sends.
    enum SizeReport: Int { case textPixels = 14, cellPixels = 16, text = 18, display = 19, inBand = 2048 }

    /// The display's size is not known here: the text's is given for it, as in libghostty.
    func sizeReport(_ kind: SizeReport) -> [UInt8] {
        let (rows, columns, cell) = (screen.rows, screen.columns, cellSize)
        let values = switch kind {
        case .textPixels: "4;\(rows * cell.height);\(columns * cell.width)"
        case .cellPixels: "6;\(cell.height);\(cell.width)"
        case .text: "8;\(rows);\(columns)"
        case .display: "9;\(rows);\(columns)"
        case .inBand: "48;\(rows);\(columns);\(rows * cell.height);\(columns * cell.width)"
        }
        return Array("\u{1B}[\(values)t".utf8)
    }

    /// CSI ? 997 ; 1 n on a dark appearance, 2 on a light one.
    public var colorSchemeReport: [UInt8] { Array("\u{1B}[?997;\(isDark ? 1 : 2)n".utf8) }

    /// The kitty keyboard flags of the shown screen (0: legacy keys).
    public var keyboardFlags: Int { keyboardStack.last ?? 0 }

    private var keyboardStack: [Int] {
        get { screen.onAlternateScreen ? keyboardStacks.alternate : keyboardStacks.primary }
        set { if screen.onAlternateScreen { keyboardStacks.alternate = newValue } else { keyboardStacks.primary = newValue } }
    }

    /// Feeds program output; returns the events it raised, in order. A grapheme cut by the end of `bytes` is
    /// continued by the next call.
    @discardableResult
    public mutating func feed<S: Sequence>(_ bytes: S) -> [VTEvent] where S.Element == UInt8 {
        if let events = bytes.withContiguousStorageIfAvailable({ feed($0) }) { return events }
        return Array(bytes).withUnsafeBufferPointer { feed($0) }
    }

    private mutating func feed(_ bytes: UnsafeBufferPointer<UInt8>) -> [VTEvent] {
        var events: [VTEvent] = []
        let shape = pointerShape
        // Taken out, not copied: a string it is in the middle of (an image) would be copied with every piece that comes.
        var parser = VTParser(), i = 0
        swap(&parser, &self.parser)
        while i < bytes.count {
            // Runs of ASCII, most of all output, go to the screen as they are, and so do those of ideographs and kana.
            var end = i
            if parser.isAtText { while end < bytes.count, (0x20...0x7E).contains(bytes[end]) { end += 1 } }
            if end > i {
                screen.printASCII(UnsafeBufferPointer(rebasing: bytes[i..<end]))
                i = end
            } else if bytes[i] == 0x1B, parser.isAtText, let end = plainSGR(bytes, i) {
                i = end
            } else if bytes[i] >= 0xE1, parser.isAtText, case let end = VTWidth.endOfWideRun(bytes, from: i), end > i {
                screen.printWide(UnsafeBufferPointer(rebasing: bytes[i..<end]))
                i = end
            } else if case let end = parser.takeGraphics(bytes, from: i), end > i {
                i = end
            } else {
                parser.step(bytes[i]) { action in handle(action, &events) }
                i += 1
            }
        }
        self.parser = parser
        if pointerShape != shape { events.append(.pointerShape(pointerShape)) }
        return events
    }

    /// Applies the SGR sequence at `start` when all of it is there with digits and `;` only: where it ends. Nil: the parser
    /// reads it.
    mutating func plainSGR(_ bytes: UnsafeBufferPointer<UInt8>, _ start: Int) -> Int? {
        guard start + 2 < bytes.count, bytes[start + 1] == UInt8(ascii: "[") else { return nil }
        return withUnsafeTemporaryAllocation(of: Int.self, capacity: 16) { values -> Int? in
            var count = 0, number: Int?, i = start + 2
            while i < bytes.count {
                let byte = bytes[i]
                i += 1
                switch byte {
                case UInt8(ascii: "0")...UInt8(ascii: "9"):
                    number = min((number ?? 0) * 10 + Int(byte - UInt8(ascii: "0")), 65_535) // as `VTParser`
                case UInt8(ascii: ";"), UInt8(ascii: "m"):
                    guard count < values.count else { return nil }
                    if byte == UInt8(ascii: ";") || number != nil {
                        values[count] = number ?? -1
                        count += 1
                        number = nil
                    }
                    guard byte == UInt8(ascii: "m") else { continue }
                    VTSGR.apply(UnsafeBufferPointer(rebasing: values[..<count]), to: &screen.style)
                    return i
                default: return nil
                }
            }
            return nil
        }
    }

    // MARK: Dispatch

    private mutating func handle(_ action: VTAction, _ events: inout [VTEvent]) {
        if case .print(let scalar) = action {
            screen.printScalar(scalar)
            return
        }
        switch action {
        case .print: break
        case .execute(let byte): execute(byte, &events)
        case .csi(let params, let marker, let intermediates, let final): csi(params, marker, intermediates, final, &events)
        case .esc(let intermediates, let final): esc(intermediates, final)
        case .osc(let bytes, let bell): osc(bytes, bell: bell, &events)
        case .dcs(_, let marker, let intermediates, let final, let data): dcs(marker, intermediates, final, data, &events)
        case .graphics(let bytes):
            if let command = VTGraphicsCommand(bytes[...]), let reply = screen.perform(command)?.encoded { events.append(.reply(reply)) }
        }
    }

    private mutating func execute(_ byte: UInt8, _ events: inout [VTEvent]) {
        switch byte {
        case 0x07: events.append(.bell)
        case 0x08: screen.cursorBackward(1)
        case 0x09: screen.tab()
        case 0x0A, 0x0B, 0x0C:
            screen.newLine()
            if newLineMode { screen.carriageReturn() }
        case 0x0D: screen.carriageReturn()
        case 0x0E: screen.charset.gl = 1 // SO: G1 into GL
        case 0x0F: screen.charset.gl = 0 // SI: G0 into GL
        default: break
        }
    }

    private mutating func esc(_ intermediates: [UInt8], _ final: UInt8) {
        if intermediates == [UInt8(ascii: "#")], final == UInt8(ascii: "8") { return screen.alignmentTest() } // DECALN
        if intermediates.count == 1 {
            // SCS: ESC ( ) * + designate G0–G3.
            guard let slot = [UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "*"), UInt8(ascii: "+")]
                .firstIndex(of: intermediates[0]), let set = VTCharset(final: final) else { return }
            screen.charset.slots[slot] = set
            return
        }
        guard intermediates.isEmpty else { return }
        switch final {
        case UInt8(ascii: "N"): screen.charset.singleShift = 2                 // SS2
        case UInt8(ascii: "O"): screen.charset.singleShift = 3                 // SS3
        case UInt8(ascii: "n"): screen.charset.gl = 2                          // LS2
        case UInt8(ascii: "o"): screen.charset.gl = 3                          // LS3
        case UInt8(ascii: "V"): screen.setProtects(true, iso: true)           // SPA
        case UInt8(ascii: "W"): screen.setProtects(false)                     // EPA
        case UInt8(ascii: "6"): screen.backIndex()                            // DECBI
        case UInt8(ascii: "9"): screen.forwardIndex()                         // DECFI
        case UInt8(ascii: "7"): screen.saveCursor()
        case UInt8(ascii: "8"): screen.restoreCursor()
        case UInt8(ascii: "D"): screen.newLine()                              // IND
        case UInt8(ascii: "E"): screen.newLine(); screen.carriageReturn()     // NEL
        case UInt8(ascii: "H"): screen.setTabStop()                           // HTS
        case UInt8(ascii: "M"): screen.reverseIndex()                         // RI
        case UInt8(ascii: "c"): reset()                                       // RIS
        case UInt8(ascii: "="): applicationKeypad = true                      // DECKPAM
        case UInt8(ascii: ">"): applicationKeypad = false                     // DECKPNM
        default: break
        }
    }

    // MARK: CSI

    private mutating func csi(_ params: [[Int]], _ marker: UInt8?, _ intermediates: [UInt8], _ final: UInt8,
                              _ events: inout [VTEvent]) {
        // As libghostty's parser: a sequence with more values than this is no command, and `:` is for SGR alone.
        if params.reduce(0, { $0 + $1.count }) > 24 || (final != UInt8(ascii: "m") && params.contains { $0.count > 1 }) { return }
        let count = VTParameters.count(params, 0)
        let selector = VTParameters.selector(params, 0)
        switch (marker, intermediates, final) {
        case (UInt8(ascii: "?"), [], UInt8(ascii: "h")), (UInt8(ascii: "?"), [], UInt8(ascii: "l")):
            // Every parameter is a mode (CSI ? 1049 ; 2004 h).
            for param in params { setPrivateMode(param.first ?? -1, final == UInt8(ascii: "h"), &events) }
        case (UInt8(ascii: "?"), [], UInt8(ascii: "s")):                          // XTSAVE
            for mode in params.compactMap(\.first) { if let on = privateMode(mode) { savedModes[mode] = on } }
        case (UInt8(ascii: "?"), [], UInt8(ascii: "r")):                          // XTRESTORE
            for mode in params.compactMap(\.first) where privateMode(mode) != nil {
                setPrivateMode(mode, savedModes[mode] ?? Self.modesOnAtStart.contains(mode), &events)
            }
        case (UInt8(ascii: "?"), [UInt8(ascii: "$")], UInt8(ascii: "p")):
            let mode = selector
            let state = privateMode(mode).map { $0 ? 1 : 2 } ?? 0
            events.append(.reply(Array("\u{1B}[?\(mode);\(state)$y".utf8)))       // DECRQM
        case (nil, [UInt8(ascii: "$")], UInt8(ascii: "p")):
            let mode = selector
            let state: Int
            switch mode {
            case 4: state = screen.insertMode ? 1 : 2
            case 20: state = newLineMode ? 1 : 2
            case 2, 12: state = idleANSIModes.contains(mode) ? 1 : 2
            default: state = 0
            }
            events.append(.reply(Array("\u{1B}[\(mode);\(state)$y".utf8)))        // DECRQM, ANSI modes
        case (UInt8(ascii: "?"), [], UInt8(ascii: "n")):
            if params.count != 1 { return }
            if selector == 6 {                                                    // DECXCPR, always on page 1
                let (row, column) = reportedCursor()
                events.append(.reply(Array("\u{1B}[?\(row);\(column);1R".utf8)))
            }
            if selector == 998 { events.append(.reply(visibilityReport)) }
            if selector == 996 { events.append(.reply(colorSchemeReport)) }
        case (UInt8(ascii: "?"), [], UInt8(ascii: "u")):
            events.append(.reply(Array("\u{1B}[?\(keyboardFlags)u".utf8)))
        case (UInt8(ascii: ">"), [], UInt8(ascii: "m")):
            // XTMODKEYS: only modifyOtherKeys' numeric form (4 ; 2) is kept, as libghostty; a bad one changes nothing.
            if params.count > 2 || (!params.isEmpty && ![0, 1, 2, 4].contains(selector)) { return }
            modifyOtherKeysState2 = selector == 4 && params.count == 2 && VTParameters.selector(params, 1) == 2
        case (UInt8(ascii: ">"), [], UInt8(ascii: "s")):                          // XTSHIFTESCAPE
            if params.count <= 1, selector <= 1 { wantsShift = selector == 1 }
        case (UInt8(ascii: ">"), [], UInt8(ascii: "n")):
            modifyOtherKeysState2 = false // XTMODKEYS off: back to "numeric except"
        case (UInt8(ascii: ">"), [], UInt8(ascii: "c")):
            events.append(.reply(Array("\u{1B}[>1;10;0c".utf8))) // DA2
        case (UInt8(ascii: ">"), [], UInt8(ascii: "q")):                          // XTVERSION
            events.append(.reply(Array("\u{1B}P>|\(Self.announced.name) \(Self.announced.version)\u{1B}\\".utf8)))
        case (UInt8(ascii: ">"), [], UInt8(ascii: "u")):
            var stack = keyboardStack
            if stack.count >= Self.maxKeyboardStack { stack.removeFirst() }
            stack.append(Self.keyboardFlagsMask & max(0, selector))
            keyboardStack = stack
        case (UInt8(ascii: "<"), [], UInt8(ascii: "u")):
            var stack = keyboardStack
            stack.removeLast(min(count, stack.count))
            keyboardStack = stack
        case (UInt8(ascii: "="), [], UInt8(ascii: "u")):
            let flags = Self.keyboardFlagsMask & max(0, selector), how = VTParameters.count(params, 1)
            var stack = keyboardStack
            let current = stack.last ?? 0
            let updated: Int
            switch how {
            case 1: updated = flags
            case 2: updated = current | flags
            case 3: updated = current & ~flags
            default: return // not a mode: nothing changes
            }
            if stack.isEmpty { stack.append(updated) } else { stack[stack.count - 1] = updated }
            keyboardStack = stack
        case (nil, [UInt8(ascii: " ")], UInt8(ascii: "q")):
            if (0...6).contains(selector) {                                        // DECSCUSR
                cursorShape = selector
                cursorBlinking = selector == 0 ? cursorBlinkDefault ?? true : selector % 2 == 1
            }
        case (UInt8(ascii: "?"), [], UInt8(ascii: "W")):
            if params.count == 1, selector == 5 { screen.resetTabStops() }          // DECST8C
        case (nil, [UInt8(ascii: "$")], UInt8(ascii: "}")):
            if params.count == 1, (0...1).contains(selector) { screen.writesStatusLine = selector == 1 } // DECSASD
        case (nil, [UInt8(ascii: "\"")], UInt8(ascii: "q")):
            if params.count <= 1, (0...2).contains(selector) { screen.setProtects(selector == 1) } // DECSCA
        case (UInt8(ascii: "?"), [], UInt8(ascii: "J")):
            if params.count <= 1 { screen.eraseDisplay(selector, aroundProtected: true) } // DECSED
        case (UInt8(ascii: "?"), [], UInt8(ascii: "K")):
            if params.count <= 1 { screen.eraseLine(selector, aroundProtected: true) }     // DECSEL
        case (nil, [UInt8(ascii: "'")], UInt8(ascii: "}")):
            if params.count <= 1 { screen.insertColumns(count) }                  // DECIC
        case (nil, [UInt8(ascii: "'")], UInt8(ascii: "~")):
            if params.count <= 1 { screen.deleteColumns(count) }                  // DECDC
        case (nil, [UInt8(ascii: "!")], UInt8(ascii: "p")):
            softReset()                                                            // DECSTR
        case (nil, [], _):
            plainCSI(params, final, count, selector, &events)
        default:
            break
        }
    }

    private static func distance(_ params: [[Int]]) -> Int { params.isEmpty ? 1 : VTParameters.selector(params, 0) }

    private static let takesOneCount = Set("@ABCDEFGIJKLMPSTXZ`abdejk".utf8), takesZero = Set("ILMPSTZ".utf8)

    private mutating func plainCSI(_ params: [[Int]], _ final: UInt8, _ count: Int, _ selector: Int,
                                   _ events: inout [VTEvent]) {
        // As libghostty reads them: these take one parameter and do nothing with more, and an explicit 0 is none for some
        // where it is 1 for the others.
        if params.count > 1, Self.takesOneCount.contains(final) { return }
        if params.count == 1, params[0].first ?? 0 <= 0, Self.takesZero.contains(final) { return }
        switch final {
        case UInt8(ascii: "@"): screen.insertBlanks(count)
        case UInt8(ascii: "A"), UInt8(ascii: "k"): screen.cursorUp(count)
        case UInt8(ascii: "B"): screen.cursorDown(count)
        case UInt8(ascii: "C"): screen.cursorForward(count)
        // VPR and HPR go on past the margins, but for origin mode, where they count from the region's first row or column
        // when the cursor is before it. By 0 they only end a pending wrap.
        case UInt8(ascii: "e"):
            screen.moveTo(row: max(screen.cursorRow - originTop, 0) + Self.distance(params), column: screen.cursorColumn - originLeft)
        case UInt8(ascii: "a"):
            screen.moveTo(row: screen.cursorRow - originTop, column: max(screen.cursorColumn - originLeft, 0) + Self.distance(params))
        case UInt8(ascii: "D"), UInt8(ascii: "j"): screen.cursorBackward(count)
        case UInt8(ascii: "E"): screen.cursorDown(count); screen.carriageReturn()
        case UInt8(ascii: "F"): screen.cursorUp(count); screen.carriageReturn()
        case UInt8(ascii: "G"), UInt8(ascii: "`"):
            screen.moveTo(row: screen.cursorRow - originTop, column: count - 1)
        case UInt8(ascii: "H"), UInt8(ascii: "f"):
            if params.count <= 2 { screen.moveTo(row: count - 1, column: VTParameters.count(params, 1) - 1) }
        case UInt8(ascii: "I"): screen.tab(count)
        case UInt8(ascii: "J"): screen.eraseDisplay(selector)
        case UInt8(ascii: "K"): screen.eraseLine(selector)
        case UInt8(ascii: "L"): screen.insertLines(count)
        case UInt8(ascii: "M"): screen.deleteLines(count)
        case UInt8(ascii: "P"): screen.deleteCharacters(count)
        case UInt8(ascii: "S"): screen.scrollUp(count)
        case UInt8(ascii: "T"): screen.scrollDown(count) // with more: XTHIMOUSE, ignored
        case UInt8(ascii: "X"): screen.eraseCharacters(count)
        case UInt8(ascii: "Z"): screen.backTab(count)
        case UInt8(ascii: "b"): screen.repeatLast(count)
        case UInt8(ascii: "c"):
            events.append(.reply(Array("\u{1B}[?62;22c".utf8))) // DA1: VT220, ANSI colour
        case UInt8(ascii: "d"): screen.moveTo(row: count - 1, column: screen.cursorColumn - originLeft)
        case UInt8(ascii: "g"):
            if params.count > 1 { return }
            if selector == 0 { screen.clearTabStops(all: false) } else if selector == 3 { screen.clearTabStops(all: true) }
        case UInt8(ascii: "W"): // CTC
            if params.count > 1 { return }
            if selector == 0 { screen.setTabStop() } else if selector == 2 { screen.clearTabStops(all: false) }
            else if selector == 5 { screen.clearTabStops(all: true) }
        case UInt8(ascii: "h"), UInt8(ascii: "l"):
            for param in params { setANSIMode(param.first ?? -1, final == UInt8(ascii: "h")) }
        case UInt8(ascii: "m"):
            VTSGR.apply(params, to: &screen.style)
        case UInt8(ascii: "n"):
            if params.count != 1 { return }
            switch selector {
            case 5: events.append(.reply(Array("\u{1B}[0n".utf8)))
            case 6:
                let (row, column) = reportedCursor()
                events.append(.reply(Array("\u{1B}[\(row);\(column)R".utf8)))
            default: break
            }
        case UInt8(ascii: "r"):
            if params.count > 2 { return }
            screen.setScrollRegion(top: VTParameters.count(params, 0),
                                   bottom: VTParameters.selector(params, 1, default: 0))
        // With DECLRMM on, CSI s is DECSLRM (no parameters: the whole width); else SCOSC without parameters.
        case UInt8(ascii: "s"):
            if params.count > 2 { return }
            if screen.horizontalMarginsEnabled {
                screen.setHorizontalMargins(left: VTParameters.count(params, 0),
                                            right: VTParameters.selector(params, 1, default: 0))
            } else if params.isEmpty {
                screen.saveCursor()
            }
        case UInt8(ascii: "t"):
            // Only what is asked; a program does not move or resize the window, nor read the title (`title-report`).
            guard params.count == 1, let kind = SizeReport(rawValue: selector), kind != .inBand else { return }
            events.append(.reply(sizeReport(kind)))
        case UInt8(ascii: "u"): screen.restoreCursor()
        default: break
        }
    }

    /// The first row CUP and CPR count from: the region's top in origin mode.
    private var originTop: Int { screen.originMode ? screen.scrollTop : 0 }

    /// The cursor for CPR/DECXCPR, 1-based and relative to the region in origin mode.
    private func reportedCursor() -> (row: Int, column: Int) {
        (max(1, screen.cursorRow - originTop + 1), max(1, screen.cursorColumn - originLeft + 1))
    }

    /// The first column CUP and CPR count from: the left margin in origin mode.
    private var originLeft: Int { screen.originMode ? screen.leftMargin : 0 }

    // MARK: Modes

    private mutating func setANSIMode(_ mode: Int, _ on: Bool) {
        switch mode {
        case 4: screen.setInsert(on)   // IRM
        case 20: newLineMode = on      // LNM
        case 2, 12: if on { idleANSIModes.insert(mode) } else { idleANSIModes.remove(mode) } // KAM, SRM
        default: break
        }
    }

    private static let modesOnAtStart: Set = [7, 25, 1007, 1035, 1036, 2027]

    private mutating func setPrivateMode(_ mode: Int, _ on: Bool, _ events: inout [VTEvent]) {
        switch mode {
        case 1: applicationCursorKeys = on
        case 4, 8, 1039: if on { idleModes.insert(mode) } else { idleModes.remove(mode) }
        case 2027: screen.joinsClusters = on
        case 2033:
            reportsVisibility = on
            if on { events.append(.reply(visibilityReport)) }
        case 5: reverseColors = on
        case 6: screen.setOrigin(on)
        case 7: screen.setAutowrap(on)
        case 45: screen.setReverseWrap(on)
        case 1045: screen.setExtendedReverseWrap(on)
        case 69: screen.setHorizontalMarginsEnabled(on)
        case 66: applicationKeypad = on
        case 67: backarrowKeyMode = on
        case 1035: ignoreKeypadWithNumlock = on
        case 1036: altEscPrefix = on
        case 12: if cursorBlinkDefault == nil { cursorBlinking = on }
        case 25: cursorVisible = on
        case 47:
            if on { keepPrimaryCursorShape() }
            screen.switchScreen(alternate: on, copiesCursor: true)
        case 1047:
            if on { keepPrimaryCursorShape() }
            // Leaving clears the alternate screen first.
            if !on, screen.onAlternateScreen {
                screen.clearShownScreen()
                screen.pendingWrap = false
            }
            screen.switchScreen(alternate: on, copiesCursor: true)
        case 1048:
            cursorSaved = on
            if on { screen.saveCursor() } else { screen.restoreCursor() }
        case 1049:
            // The primary screen's cursor is saved, the alternate screen cleared; leaving restores the cursor.
            // As xterm: the save and restore happen even when already on that screen.
            if on {
                keepPrimaryCursorShape()
                screen.saveCursor()
                let switches = !screen.onAlternateScreen, wraps = screen.pendingWrap, style = screen.style
                // With the style last set on the alternate screen.
                let cleared = switches ? screen.inactive.style : screen.style
                screen.switchScreen(alternate: true, copiesCursor: true)
                screen.style = cleared
                screen.clearShownScreen()
                screen.style = style
                // Clearing ends a pending wrap, but the cursor comes from the primary screen after it.
                screen.pendingWrap = switches && wraps
            } else {
                // 47 and 1047 take the alternate screen's shape along; blinking is one mode for both screens.
                if screen.onAlternateScreen { cursorShape = primaryCursorShape }
                screen.switchScreen(alternate: false, copiesCursor: false)
                screen.restoreCursor()
            }
        case 9, 1000, 1001, 1002, 1003:
            if on { mouseTracking = mode } else if mouseTracking == mode { mouseTracking = nil }
            pointerShape = mouseTracking == nil ? .text : .default
        case 1005, 1006, 1015, 1016:
            if on { mouseEncoding = mode } else if mouseEncoding == mode { mouseEncoding = nil }
        case 1004:
            focusReporting = on
            if on { events.append(.reply(focusReport(focused: isFocused))) }
        case 1007: alternateScroll = on
        case 2004: bracketedPaste = on
        case 5522: clipboard.reportsPastes = on
        case 2031: reportsColorScheme = on
        case 2048:
            reportsSize = on
            if on { events.append(.reply(sizeReport(.inBand))) }
        case 2026:
            synchronizedOutput = on
            if on { synchronizedOutputStarts += 1 }
        default: break
        }
    }

    /// A private mode's state for DECRQM; nil: not recognised.
    private func privateMode(_ mode: Int) -> Bool? {
        switch mode {
        case 1: return applicationCursorKeys
        case 4, 8, 1039: return idleModes.contains(mode)
        case 2027: return screen.joinsClusters
        case 2033: return reportsVisibility
        case 5: return reverseColors
        case 6: return screen.originMode
        case 7: return screen.autowrap
        case 45: return screen.reverseWrap
        case 1045: return screen.extendedReverseWrap
        case 69: return screen.horizontalMarginsEnabled
        case 66: return applicationKeypad
        case 67: return backarrowKeyMode
        case 1035: return ignoreKeypadWithNumlock
        case 1036: return altEscPrefix
        case 12: return cursorBlinking
        case 25: return cursorVisible
        case 47, 1047, 1049: return screen.onAlternateScreen
        case 1048: return cursorSaved
        case 9, 1000, 1001, 1002, 1003: return mouseTracking == mode
        case 1005, 1006, 1015, 1016: return mouseEncoding == mode
        case 1004: return focusReporting
        case 1007: return alternateScroll
        case 2004: return bracketedPaste
        case 5522: return clipboard.reportsPastes
        case 2031: return reportsColorScheme
        case 2048: return reportsSize
        case 2026: return synchronizedOutput
        default: return nil
        }
    }

    private mutating func keepPrimaryCursorShape() {
        if !screen.onAlternateScreen { primaryCursorShape = cursorShape }
    }

    /// Whether the view shows, as `CSI ? 998 n` and mode 2033 report it.
    var visibilityReport: [UInt8] { Array("\u{1B}[?999;\(isVisible ? 1 : 2)n".utf8) }

    /// A program that set mode 2026 and did not unset it in time: the screen is shown again.
    mutating func endSynchronizedOutput() { synchronizedOutput = false }

    // MARK: Resets

    /// DECSTR: modes back to their defaults; the screens' contents stay.
    private mutating func softReset() {
        // The cursor stays where it is, with its pending wrap.
        let (row, column, wraps) = (screen.cursorRow, screen.cursorColumn, screen.pendingWrap)
        defer {
            screen.moveTo(row: row, column: column)
            screen.pendingWrap = wraps
        }
        cursorVisible = true
        cursorShape = 0
        cursorBlinking = cursorBlinkDefault ?? true
        modifyOtherKeysState2 = false
        applicationCursorKeys = false
        applicationKeypad = false
        idleANSIModes.remove(2)
        screen.writesStatusLine = false
        screen.setInsert(false)
        screen.setOrigin(false)
        screen.setAutowrap(true)
        screen.setReverseWrap(false)
        screen.setExtendedReverseWrap(false)
        screen.setStyle(VTStyle())
        screen.setScrollRegion(top: 1, bottom: 0)
        // DECLRMM is off again, so CSI s saves the cursor.
        screen.setHorizontalMarginsEnabled(false)
        screen.charset = VTCharsetState()
        screen.saved = nil
        screen.resetProtection()
        programColors.palette = [:]
    }

    /// RIS: everything back to the start (both screens, scrollback, modes, keyboard flags).
    mutating func reset() {
        let screen = self.screen, hostNames = localHostNames, blink = cursorBlinkDefault, starts = synchronizedOutputStarts
        let behaviour = self.behaviour
        let view = (isFocused: isFocused, isVisible: isVisible, cellSize: cellSize, cursorStyle: cursorStyleDefault)
        var colors = (defaults: defaultColors, program: programColors, isDark: isDark, replies: colorReplies)
        self = VTTerminal(rows: screen.rows, columns: screen.columns, scrollbackLimit: screen.scrollbackLimit)
        self.screen.scrollbackLimits = screen.scrollbackLimits
        (isFocused, isVisible) = (view.isFocused, view.isVisible)
        (cellSize, cursorStyleDefault) = (view.cellSize, view.cursorStyle)
        // The host's settings, not the program's.
        localHostNames = hostNames
        self.behaviour = behaviour
        cursorBlinkDefault = blink
        synchronizedOutputStarts = starts
        // What it added to the clusters all terminals share is still there.
        self.screen.clusterQuota = screen.clusterQuota
        self.screen.images.limit = screen.images.limit
        self.screen.inactive.images.limit = screen.images.limit
        // As libghostty (and xterm for DECSTR): the palette is the user's again, the text's, the background's and the
        // cursor's colours stay.
        colors.program.palette = [:]
        (defaultColors, programColors, isDark, colorReplies) = colors
    }
}
