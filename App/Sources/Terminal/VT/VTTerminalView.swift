import AppKit
import CmdsCore

/// The own engine's view for stage 4 step 2: the screen drawn with Core Text cell by cell, keys and input methods
/// to the session. Step 4 replaces the drawing with the Metal renderer, step 5 the keys with the full input view.
@MainActor
final class VTTerminalView: NSView, NSTextInputClient {
    weak var owner: VTTerminalSurface?
    var keyboardRedirect: NSView?
    var lastKeyDownAt: Date?
    private(set) var lastKeyWasReturn = false

    private let session: VTSession
    private var font: NSFont
    private var boldFont: NSFont
    /// The cell in points (libghostty's metrics are in pixels at the window's scale).
    private var cell = CGSize(width: 8, height: 16)
    private var baseline: CGFloat = 4
    private var scale: CGFloat = 0
    private let padding: CGFloat = 4
    private var markedText = NSMutableAttributedString()
    /// The key being handled by `keyDown`, for the text the input method commits from it.
    private var currentKey: NSEvent?
    private var alertShowing = false

    init(session: VTSession) {
        self.session = session
        font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        boldFont = .monospacedSystemFont(ofSize: 13, weight: .bold)
        super.init(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        updateFont()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { keyboardRedirect == nil }

    // MARK: Size

    /// The font of cmds › Settings (or libghostty's default size) and its cell as `VTFontMetrics` computes it.
    private func updateFont() {
        let settings = AppSettings.shared
        let points = settings.terminalFontSize ?? GhosttyRuntime.shared.defaultFontSize
        let family = settings.terminalFontFamily.flatMap { $0.isEmpty ? nil : $0 } ?? "Menlo"
        scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        font = NSFont(name: family, size: points) ?? .monospacedSystemFont(ofSize: points, weight: .regular)
        boldFont = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        let metrics = VTFontMetrics(family: font.familyName ?? family, points: points, scale: scale)
        cell = CGSize(width: CGFloat(metrics.cellWidth) / scale, height: CGFloat(metrics.cellHeight) / scale)
        baseline = CGFloat(metrics.cellBaseline) / scale
        resizeGrid()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if window?.backingScaleFactor != scale { updateFont() }
    }

    override func layout() {
        super.layout()
        resizeGrid()
    }

    /// Rows and columns that fit the view, to the session and the program (SIGWINCH) when they change.
    private func resizeGrid() {
        guard cell.width > 0, cell.height > 0 else { return }
        let columns = max(Int((bounds.width - 2 * padding) / cell.width), 1)
        let rows = max(Int((bounds.height - 2 * padding) / cell.height), 1)
        let current = session.gridSize
        guard current.rows != rows || current.cols != columns else { return }
        session.resize(rows: rows, columns: columns, cellWidth: Int(cell.width * scale),
                       cellHeight: Int(cell.height * scale))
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
                if character != " " {
                    let color = colors(style, foreground: foreground, background: background).foreground
                    let attributes: [NSAttributedString.Key: Any] = [
                        .font: style.attributes.contains(.bold) ? boldFont : font,
                        .foregroundColor: color,
                        .underlineStyle: style.attributes.contains(.underline) ? NSUnderlineStyle.single.rawValue : 0,
                        .strikethroughStyle: style.attributes.contains(.strikethrough)
                            ? NSUnderlineStyle.single.rawValue : 0,
                    ]
                    let point = NSPoint(x: padding + CGFloat(column) * cell.width,
                                        y: y + cell.height - baseline - font.ascender)
                    NSAttributedString(string: String(character), attributes: attributes).draw(at: point)
                }
                column += max(width, 1)
            }
        }
        drawCursor(foreground)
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

    private func drawCursor(_ color: NSColor) {
        let cursor = session.cursorPosition
        guard let rect = cellRect(row: cursor.row, column: cursor.col, width: 1) else { return }
        color.withAlphaComponent(0.5).setFill()
        if window?.firstResponder === self { rect.fill() } else { rect.frame(withWidth: 1) }
    }

    // MARK: Focus

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            session.focus(true)
            owner?.viewDidBecomeFocused()
            needsDisplay = true
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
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
        lastKeyDownAt = Date()
        lastKeyWasReturn = (event.keyCode == 0x24 || event.keyCode == 0x4C) && !hasMarkedText()
        owner?.viewDidReceiveKeyInput()
        let flags = event.modifierFlags
        // Control combinations and keys without text (arrows, function keys) are encoded from the key; the rest
        // goes through the input method, which commits text with `insertText`.
        let special = event.characters?.unicodeScalars.first.map { $0.value < 0x20 || $0.value == 0x7F
            || (0xF700...0xF8FF).contains($0.value) } ?? true
        if !hasMarkedText(), flags.contains(.control) || special {
            _ = session.key(keyEvent(event, text: []))
            return
        }
        currentKey = event
        interpretKeyEvents([event])
        currentKey = nil
    }

    private func keyEvent(_ event: NSEvent, text: [UInt8]) -> VTKeyEvent {
        var mods: VTKeyMods = []
        let flags = event.modifierFlags
        if flags.contains(.shift) { mods.insert(.shift) }
        if flags.contains(.control) { mods.insert(.ctrl) }
        if flags.contains(.option) { mods.insert(.alt) }
        if flags.contains(.command) { mods.insert(.command) }
        if flags.contains(.capsLock) { mods.insert(.capsLock) }
        let unshifted = event.charactersIgnoringModifiers?.lowercased().unicodeScalars.first?.value ?? 0
        return VTKeyEvent(action: event.isARepeat ? .repeated : .press,
                          key: VTKey(macKeyCode: event.keyCode) ?? .unidentified, mods: mods,
                          consumedMods: text.isEmpty ? [] : mods.intersection([.shift, .alt]), text: text,
                          unshiftedCodepoint: unshifted)
    }

    override func doCommand(by selector: Selector) {
        // Keys the input method did not turn into text (Return, Tab, arrows while composing ended): as keys.
        if let event = currentKey { _ = session.key(keyEvent(event, text: [])) }
    }

    @objc func paste(_ sender: Any?) {
        lastKeyDownAt = Date()
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        session.paste(text)
    }

    // MARK: NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        markedText = NSMutableAttributedString()
        guard !text.isEmpty else { return }
        lastKeyDownAt = Date()
        if let event = currentKey {
            _ = session.key(keyEvent(event, text: Array(text.utf8)))
        } else {
            _ = session.send(Array(text.utf8))
        }
        needsDisplay = true
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        markedText = NSMutableAttributedString(attributedString: (string as? NSAttributedString)
            ?? NSAttributedString(string: string as? String ?? ""))
        needsDisplay = true
    }

    func unmarkText() { markedText = NSMutableAttributedString() }
    func hasMarkedText() -> Bool { markedText.length > 0 }
    func markedRange() -> NSRange { hasMarkedText() ? NSRange(location: 0, length: markedText.length) : NSRange(location: NSNotFound, length: 0) }
    func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    /// Where the input method's candidate window goes: under the cursor's cell, in screen coordinates.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let cursor = session.cursorPosition
        let rect = cellRect(row: cursor.row, column: cursor.col, width: 1) ?? .zero
        guard let window else { return rect }
        return window.convertToScreen(convert(rect, to: nil))
    }

    // MARK: Confirmation

    /// A sheet with Allow and Cancel, as `GhosttySurfaceView.presentConfirmation` shows it; one at a time (a second
    /// request while one is up is denied).
    func presentConfirmation(message: String, detail: String, completion: @escaping @MainActor (Bool) -> Void) {
        guard !alertShowing, let window else {
            completion(false)
            return
        }
        alertShowing = true
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = String(detail.prefix(2000))
        alert.addButton(withTitle: String(localized: "Allow"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                self?.alertShowing = false
                completion(response == .alertFirstButtonReturn)
            }
        }
    }
}
