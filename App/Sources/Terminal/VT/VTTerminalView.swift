import AppKit
import CmdsCore

/// The own engine's view for stage 4 step 2: the screen drawn with Core Text cell by cell, keys and input methods
/// to the session. Step 4 replaces the drawing with the Metal renderer, step 5 the keys with the full input view.
@MainActor
final class VTTerminalView: NSView, NSTextInputClient {
    weak var owner: VTTerminalSurface?
    weak var keyboardRedirect: NSView? {
        didSet {
            guard let keyboardRedirect, window?.firstResponder === self else { return }
            window?.makeFirstResponder(keyboardRedirect)
        }
    }
    var lastKeyDownAt: Date?
    private(set) var lastKeyWasReturn = false
    /// Set by the surface when it closes: the view then sends nothing more to the session.
    var closed = false {
        didSet { if closed { dismissConfirmation() } }
    }

    private let session: VTSession
    private var font: NSFont
    private var boldFont: NSFont
    private var italicFont: NSFont
    /// The cell in points (libghostty's metrics are in pixels at the window's scale).
    private var cell = CGSize(width: 8, height: 16)
    /// From the cell's top to the text's baseline, in points.
    private var baselineFromTop: CGFloat = 12
    private var scale: CGFloat = 0
    private let padding: CGFloat = 4
    private var markedText = NSMutableAttributedString()
    private var markedSelection = NSRange(location: 0, length: 0)
    /// The key being handled by `keyDown`, for the text the input method commits from it.
    private var currentKey: NSEvent?
    /// Composition was going on when that key came: what it commits is text, not the key.
    private var keyWasComposing = false
    /// The grid and cell size last sent to the session.
    private var sentSize: (rows: Int, columns: Int, width: Int, height: Int)?
    private var confirmation: NSAlert?

    init(session: VTSession) {
        self.session = session
        font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        boldFont = .monospacedSystemFont(ofSize: 13, weight: .bold)
        italicFont = font
        super.init(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        updateFont()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { keyboardRedirect == nil && !closed }

    // MARK: Size

    /// The font of cmds › Settings (a family, as libghostty's `font-family`; or libghostty's default size) and its
    /// cell as `VTFontMetrics` computes it.
    private func updateFont() {
        let settings = AppSettings.shared
        let points = settings.terminalFontSize ?? GhosttyRuntime.shared.defaultFontSize
        let family = settings.terminalFontFamily.flatMap { $0.isEmpty ? nil : $0 } ?? "Menlo"
        scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let manager = NSFontManager.shared
        font = manager.font(withFamily: family, traits: [], weight: 5, size: points)
            ?? NSFont(name: family, size: points) ?? .monospacedSystemFont(ofSize: points, weight: .regular)
        boldFont = manager.convert(font, toHaveTrait: .boldFontMask)
        italicFont = manager.convert(font, toHaveTrait: .italicFontMask)
        let metrics = VTFontMetrics(family: font.familyName ?? family, points: points, scale: scale)
        cell = CGSize(width: CGFloat(metrics.cellWidth) / scale, height: CGFloat(metrics.cellHeight) / scale)
        baselineFromTop = CGFloat(metrics.cellHeight - metrics.cellBaseline) / scale
        resizeGrid()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let window, window.backingScaleFactor != scale { updateFont() }
    }

    override func layout() {
        super.layout()
        resizeGrid()
    }

    /// Rows and columns that fit the view, to the session and the program (SIGWINCH) when they or the cell's pixel
    /// size change. A view too small for one cell (a pane being laid out or collapsed) changes nothing.
    private func resizeGrid() {
        guard !closed, cell.width > 0, cell.height > 0,
              bounds.width >= cell.width + 2 * padding, bounds.height >= cell.height + 2 * padding else { return }
        let columns = Int((bounds.width - 2 * padding) / cell.width)
        let rows = Int((bounds.height - 2 * padding) / cell.height)
        let size = (rows: rows, columns: columns, width: Int(cell.width * scale), height: Int(cell.height * scale))
        if let sentSize, sentSize == size { return }
        sentSize = size
        session.resize(rows: rows, columns: columns, cellWidth: size.width, cellHeight: size.height)
        needsDisplay = true
    }

    func cellRect(row: Int, column: Int, width: Int) -> NSRect? {
        let grid = session.gridSize
        guard row >= 0, row < grid.rows, column >= 0, column < grid.cols else { return nil }
        // `cellRect` is in the view's coordinates, which are flipped here.
        return NSRect(x: padding + CGFloat(column) * cell.width, y: padding + CGFloat(row) * cell.height,
                      width: cell.width * CGFloat(max(width, 1)), height: cell.height)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let background = NSColor.textBackgroundColor, foreground = NSColor.textColor
        background.setFill()
        dirtyRect.fill()
        let rows = session.visibleStyledRows()
        for (index, row) in rows.enumerated() {
            let y = padding + CGFloat(index) * cell.height
            guard y < dirtyRect.maxY, y + cell.height > dirtyRect.minY else { continue }
            // Backgrounds of the runs, then the text cell by cell.
            for run in row.runs {
                let colors = colors(run.style, foreground: foreground, background: background)
                if let fill = colors.background {
                    fill.setFill()
                    NSRect(x: padding + CGFloat(run.column) * cell.width, y: y,
                           width: CGFloat(run.length) * cell.width, height: cell.height).fill()
                }
            }
            var column = 0, runIndex = 0
            for character in row.text {
                let width = TerminalCells.width(of: character)
                while runIndex < row.runs.count, row.runs[runIndex].end <= column { runIndex += 1 }
                let style = runIndex < row.runs.count && row.runs[runIndex].column <= column
                    ? row.runs[runIndex].style : .plain
                let lined = !style.attributes.isDisjoint(with: [.underline, .strikethrough])
                if character != " " || lined {
                    draw(String(character), style: style, at: column, y: y,
                         color: colors(style, foreground: foreground, background: background).foreground)
                }
                column += width
            }
        }
        drawCursor(foreground)
    }

    /// Text on the row's baseline (whatever font Core Text falls back to for it).
    private func draw(_ text: String, style: TerminalStyle, at column: Int, y: CGFloat, color: NSColor) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: style.attributes.contains(.bold) ? boldFont : style.attributes.contains(.italic) ? italicFont : font,
            .foregroundColor: color,
            .underlineStyle: style.attributes.contains(.underline) ? NSUnderlineStyle.single.rawValue : 0,
            .strikethroughStyle: style.attributes.contains(.strikethrough) ? NSUnderlineStyle.single.rawValue : 0,
        ]
        // Without `.usesLineFragmentOrigin` the rectangle's origin is the baseline.
        NSAttributedString(string: text, attributes: attributes).draw(
            with: NSRect(x: padding + CGFloat(column) * cell.width, y: y + baselineFromTop, width: 0, height: 0),
            options: [])
    }

    private func colors(_ style: TerminalStyle, foreground: NSColor, background: NSColor)
        -> (foreground: NSColor, background: NSColor?) {
        style.colors(foreground: foreground, background: background,
                     color: { Self.color($0) }, faint: { $0.withAlphaComponent(TerminalStyle.faintOpacity) })
    }

    private static func color(_ color: TerminalColor) -> NSColor {
        let rgb = TerminalPalette.rgb(color)
        return NSColor(srgbRed: CGFloat(rgb.r) / 255, green: CGFloat(rgb.g) / 255, blue: CGFloat(rgb.b) / 255, alpha: 1)
    }

    /// The cursor blended over its cell (outlined while the view is not focused), and the input method's marked
    /// text at the cursor, underlined.
    private func drawCursor(_ color: NSColor) {
        let cursor = session.cursorPosition
        guard let rect = cellRect(row: cursor.row, column: cursor.col, width: 1) else { return }
        if hasMarkedText() {
            let text = markedText.string
            let width = CGFloat(max(TerminalCells.width(of: text), 1)) * cell.width
            NSColor.textBackgroundColor.setFill()
            NSRect(x: rect.minX, y: rect.minY, width: width, height: rect.height).fill()
            draw(text, style: TerminalStyle(attributes: .underline), at: cursor.col, y: rect.minY, color: color)
            return
        }
        color.withAlphaComponent(0.5).setFill()
        if window?.firstResponder === self {
            rect.fill(using: .sourceOver)
        } else {
            rect.frame(withWidth: 1, using: .sourceOver)
        }
    }

    // MARK: Focus

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted, !closed {
            session.focus(true)
            owner?.viewDidBecomeFocused()
            needsDisplay = true
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned, !closed {
            session.focus(false)
            needsDisplay = true
        }
        return resigned
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(keyboardRedirect ?? self)
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        guard !closed else { return }
        lastKeyDownAt = Date()
        lastKeyWasReturn = (event.keyCode == 0x24 || event.keyCode == 0x4C) && !hasMarkedText()
        owner?.viewDidReceiveKeyInput()
        // Control combinations and keys without text (arrows, function keys) are encoded from the key; the rest,
        // dead keys (no characters yet) included, goes through the input method, which commits text with
        // `insertText`.
        let scalar = event.characters?.unicodeScalars.first?.value
        let special = scalar.map { $0 < 0x20 || $0 == 0x7F || (0xF700...0xF8FF).contains($0) } ?? false
        if !hasMarkedText(), event.modifierFlags.contains(.control) || special {
            _ = session.key(keyEvent(event, text: []))
            return
        }
        currentKey = event
        keyWasComposing = hasMarkedText()
        interpretKeyEvents([event])
        currentKey = nil
        keyWasComposing = false
    }

    private func keyEvent(_ event: NSEvent, text: [UInt8]) -> VTKeyEvent {
        var mods: VTKeyMods = []
        let flags = event.modifierFlags
        if flags.contains(.shift) { mods.insert(.shift) }
        if flags.contains(.control) { mods.insert(.ctrl) }
        if flags.contains(.option) { mods.insert(.alt) }
        if flags.contains(.command) { mods.insert(.command) }
        if flags.contains(.capsLock) { mods.insert(.capsLock) }
        // Without any modifier, Shift included (`charactersIgnoringModifiers` keeps Shift: "@" for Shift+2).
        let unshifted = event.characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0
        return VTKeyEvent(action: event.isARepeat ? .repeated : .press,
                          key: VTKey(macKeyCode: event.keyCode) ?? .unidentified, mods: mods,
                          consumedMods: text.isEmpty ? [] : mods.intersection([.shift, .alt]), text: text,
                          unshiftedCodepoint: unshifted)
    }

    override func doCommand(by selector: Selector) {
        // Keys the input method did not turn into text: as keys, except what it consumed (`noop:` while composing)
        // and Command shortcuts no menu took.
        guard let event = currentKey, !closed, !keyWasComposing, selector != Selector(("noop:")),
              !event.modifierFlags.contains(.command) else { return }
        _ = session.key(keyEvent(event, text: []))
    }

    @objc func paste(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        lastKeyDownAt = Date()
        lastKeyWasReturn = false
        owner?.viewDidReceiveKeyInput()
        owner?.pasteText(text)
    }

    // MARK: NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        let wasComposing = hasMarkedText() || keyWasComposing
        unmarkText()
        guard !closed, !text.isEmpty else { return }
        lastKeyDownAt = Date()
        if let event = currentKey, !wasComposing, text.unicodeScalars.count == 1 {
            // A key's own character: encoded with the key (kitty keyboard protocol, Option as Alt).
            _ = session.key(keyEvent(event, text: Array(text.utf8)))
        } else {
            // An input method's commit (whatever key committed it) or text from elsewhere: as text.
            _ = session.send(Array(text.utf8))
        }
        needsDisplay = true
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        markedText = NSMutableAttributedString(attributedString: (string as? NSAttributedString)
            ?? NSAttributedString(string: string as? String ?? ""))
        markedSelection = selectedRange
        needsDisplay = true
    }

    func unmarkText() {
        guard hasMarkedText() else { return }
        markedText = NSMutableAttributedString()
        markedSelection = NSRange(location: 0, length: 0)
        needsDisplay = true
    }

    func hasMarkedText() -> Bool { markedText.length > 0 }
    func markedRange() -> NSRange {
        hasMarkedText() ? NSRange(location: 0, length: markedText.length) : NSRange(location: NSNotFound, length: 0)
    }
    func selectedRange() -> NSRange { hasMarkedText() ? markedSelection : NSRange(location: 0, length: 0) }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard hasMarkedText(), let bounded = Range(range, in: markedText.string).map({ NSRange($0, in: markedText.string) })
        else { return nil }
        actualRange?.pointee = bounded
        return markedText.attributedSubstring(from: bounded)
    }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    /// Where the input method's candidate window goes: under the cursor's cell, in screen coordinates.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let cursor = session.cursorPosition
        let rect = cellRect(row: cursor.row, column: cursor.col, width: 1) ?? .zero
        guard let window else { return rect }
        return window.convertToScreen(convert(rect, to: nil))
    }

    // MARK: Confirmation

    /// A sheet asking a person to allow something a program asked for, Cancel the default button (Return denies:
    /// a key meant for the terminal must not allow it). One at a time: a second request while one is up is denied,
    /// as is one without a window. Closing the pane denies it.
    func presentConfirmation(message: String, detail: String, completion: @escaping @MainActor (Bool) -> Void) {
        guard confirmation == nil, !closed, let window else {
            completion(false)
            return
        }
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        let cancel = alert.addButton(withTitle: String(localized: "Cancel"))
        let allow = alert.addButton(withTitle: String(localized: "Allow"))
        cancel.keyEquivalent = "\r"
        allow.keyEquivalent = ""
        confirmation = alert
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                self?.confirmation = nil
                completion(response == .alertSecondButtonReturn)
            }
        }
    }

    private func dismissConfirmation() {
        guard let alert = confirmation else { return }
        window?.endSheet(alert.window, returnCode: .alertFirstButtonReturn)
    }
}
