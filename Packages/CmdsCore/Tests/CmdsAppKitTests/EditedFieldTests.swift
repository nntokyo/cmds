#if os(macOS)
import AppKit
import XCTest
@testable import CmdsAppKit

/// #1374, in a window that is never shown.
@MainActor
final class EditedFieldTests: XCTestCase {
    /// As `PaneWebView` does.
    private final class Page: NSView {
        override var acceptsFirstResponder: Bool { true }
        override func becomeFirstResponder() -> Bool { (superview as? Pane)?.edited.forget(); return true }
    }

    private final class Pane: NSView {
        let page = Page()
        let address = NSTextField(string: "https://site.test/one"), find = NSTextField(string: "needle")
        lazy var edited = EditedField(in: self)
        override init(frame: NSRect) {
            super.init(frame: frame)
            for (row, field) in [address, find].enumerated() {
                field.frame = NSRect(x: 0, y: row * 30, width: 200, height: 22)
                addSubview(field)
            }
            addSubview(page)
            _ = edited
        }
        required init?(coder: NSCoder) { nil }
        override func viewWillMove(toWindow newWindow: NSWindow?) { super.viewWillMove(toWindow: newWindow); edited.ownerWillMove(to: newWindow) }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); edited.ownerMoved() }
    }

    private let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
    private let pane = Pane(frame: NSRect(x: 0, y: 0, width: 400, height: 200)), other = NSTextField(string: "elsewhere")
    private let container = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
    private var host: NSView { window.contentView! }

    override func setUp() async throws {
        window.isReleasedWhenClosed = false
        host.addSubview(pane)
        host.addSubview(other)
    }

    /// As the window does: all of the old layout goes, the new one holds the same panes.
    private func buildAgain() {
        let old = pane.superview!, new = NSView(frame: host.bounds)
        old === host ? pane.removeFromSuperview() : old.removeFromSuperview()
        new.addSubview(pane)
        host.addSubview(new)
    }

    /// As a split does: the new layout takes the pane, inside its container, before the old one goes.
    private func moveIntoNewLayout() {
        let old = container.superview, new = NSView(frame: host.bounds)
        if old == nil { container.addSubview(pane) }
        new.addSubview(container)
        old?.removeFromSuperview()
        host.addSubview(new)
    }

    @discardableResult private func edit(_ field: NSTextField, _ selection: NSRange) -> NSTextView {
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = field.currentEditor() as! NSTextView
        editor.setSelectedRange(selection)
        return editor
    }

    private var keyboard: NSView? { (window.firstResponder as? NSTextView)?.delegate as? NSView }

    func testTheEditedFieldHasTheKeyboardAgain() {
        for field in [pane.address, pane.find] {
            for _ in 0..<2 { // the second time the old layout is a view of its own
                edit(field, NSRange(location: 2, length: 3))
                buildAgain()
                XCTAssertNil(keyboard, "the layout took it away")
                XCTAssertTrue(pane.edited.holds(field))
                XCTAssertTrue(pane.edited.takeKeyboard())
                XCTAssertTrue(keyboard === field)
                XCTAssertEqual(field.currentEditor()?.selectedRange, NSRange(location: 2, length: 3))
                XCTAssertFalse(pane.edited.holds(field))
            }
        }
    }

    func testTheNewLayoutTakesThePaneFirst() {
        moveIntoNewLayout()
        for field in [pane.address, pane.find] {
            edit(field, NSRange(location: 2, length: 3))
            (field.currentEditor() as! NSTextView).insertText("typed", replacementRange: NSRange(location: 0, length: 0))
            field.currentEditor()?.selectedRange = NSRange(location: 2, length: 3)
            moveIntoNewLayout()
            XCTAssertTrue(pane.edited.holds(field))
            XCTAssertTrue(field.stringValue.hasPrefix("typed"))
            XCTAssertTrue(pane.edited.takeKeyboard())
            XCTAssertTrue(keyboard === field)
            XCTAssertEqual(field.currentEditor()?.selectedRange, NSRange(location: 2, length: 3))
        }
    }

    func testLettersBeingComposedStay() { composed(buildAgain) }

    func testLettersBeingComposedStayWhenTheNewLayoutTakesThePaneFirst() {
        moveIntoNewLayout()
        composed(moveIntoNewLayout)
    }

    private func composed(_ move: () -> Void) {
        let editor = edit(pane.address, NSRange(location: 8, length: 0))
        editor.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 8, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        move()
        XCTAssertTrue(pane.edited.takeKeyboard())
        XCTAssertEqual(pane.address.stringValue, "https://にほsite.test/one")
        XCTAssertEqual(pane.address.currentEditor()?.selectedRange, NSRange(location: 10, length: 0), "typing goes on behind them")
    }

    /// Another workspace is shown for a while: the turns of the run loop between do not matter.
    func testAlsoWhenThePaneComesBackLater() async throws {
        edit(pane.address, NSRange(location: 4, length: 0))
        pane.removeFromSuperview()
        try await Task.sleep(for: .milliseconds(50))
        pane.address.stringValue = "abc"
        host.addSubview(pane)
        pane.address.stringValue = "ab"
        XCTAssertTrue(pane.edited.takeKeyboard())
        XCTAssertEqual(pane.address.currentEditor()?.selectedRange, NSRange(location: 2, length: 0), "within a text that is shorter now")
    }

    func testNotWhenThePersonLeftTheField() async throws {
        edit(pane.address, NSRange(location: 0, length: 0))
        window.makeFirstResponder(other)
        try await Task.sleep(for: .milliseconds(50))
        buildAgain()
        XCTAssertFalse(pane.edited.takeKeyboard())
        XCTAssertTrue(keyboard === other, "it keeps the keyboard")
        // Went on in the page.
        edit(pane.address, NSRange(location: 0, length: 0))
        buildAgain()
        XCTAssertTrue(window.makeFirstResponder(pane.page))
        buildAgain()
        XCTAssertFalse(pane.edited.takeKeyboard())
        XCTAssertNil(keyboard)
    }

    /// An agent opens a pane that takes the keyboard: the field shows the page's address again, and does not get the keyboard long after.
    func testNotWhenAnotherPaneGotTheKeyboard() async throws {
        var told = 0
        pane.edited.onForgotten = { told += 1 }
        edit(pane.address, NSRange(location: 0, length: 0))
        buildAgain()
        window.makeFirstResponder(other)
        XCTAssertTrue(pane.edited.holds(pane.address))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(pane.edited.holds(pane.address))
        XCTAssertEqual(told, 1)
        XCTAssertFalse(pane.edited.takeKeyboard())
        XCTAssertTrue(keyboard === other)
        // Built again twice in one turn, and the keyboard is back: nothing is forgotten afterwards.
        edit(pane.address, NSRange(location: 0, length: 0))
        buildAgain()
        buildAgain()
        XCTAssertTrue(pane.edited.takeKeyboard())
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(keyboard === pane.address)
        XCTAssertEqual(told, 1)
    }

    func testToldWhenTheEditingEndsAsUsual() async throws {
        var told = 0
        pane.edited.onForgotten = { told += 1 }
        edit(pane.address, NSRange(location: 0, length: 0))
        window.makeFirstResponder(other)
        XCTAssertEqual(told, 0)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(told, 1)
    }

    /// A pane that is only drawn (an agent looks at its page) waits for its own window.
    func testAWindowThatOnlyDrawsChangesNothing() async throws {
        final class Drawing: NSWindow { override var canBecomeKey: Bool { false } }
        let drawing = Drawing(contentRect: NSRect(x: -5000, y: -5000, width: 400, height: 200), styleMask: [], backing: .buffered, defer: true)
        drawing.isReleasedWhenClosed = false
        edit(pane.address, NSRange(location: 1, length: 0))
        pane.removeFromSuperview()
        drawing.contentView!.addSubview(pane)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(pane.edited.holds(pane.address))
        host.addSubview(pane)
        XCTAssertTrue(pane.edited.takeKeyboard())
    }

    func testAFieldThatIsEditedKeepsTheKeyboard() {
        XCTAssertFalse(pane.edited.takeKeyboard())
        edit(pane.find, NSRange(location: 1, length: 2))
        XCTAssertTrue(pane.edited.takeKeyboard())
        XCTAssertEqual(pane.find.currentEditor()?.selectedRange, NSRange(location: 1, length: 2))
        edit(pane.address, NSRange(location: 0, length: 0))
        buildAgain()
        pane.address.isHidden = true
        XCTAssertFalse(pane.edited.takeKeyboard(), "a field that is not shown any more")
    }
}
#endif
