import AppKit
import CmdsCore

/// Settings › Claude Accounts › Copy Settings… (#858): picks two accounts and the top-level settings.json keys to copy
/// from one to the other, one tick per key (SettingsKeyCopy). Only key names are shown, never values. Nothing is ticked
/// at the start, so nothing is copied unless the person ticks it; keys that change what runs, what is allowed or which
/// sign-in is used are marked. The differences are read off the main thread, again whenever an account is changed.
@MainActor
final class SettingsCopySheet: NSObject {
    typealias Account = (name: String, folder: String)

    let alert = NSAlert()
    private let accounts: [Account]
    private let fromPopUp = NSPopUpButton()
    private let toPopUp = NSPopUpButton()
    private let list = FlippedView()
    private let status = NSTextField(wrappingLabelWithString: "")
    private var boxes: [(key: String, box: NSButton)] = []
    /// Bumped on every reload: an older read that finishes late is dropped.
    private var generation = 0
    /// The From and To folders the list was last read for.
    private var shownPair: (String, String)?

    /// `to`: the index of the account to copy into; `from` the one to copy from.
    init(accounts: [Account], from: Int, to: Int) {
        self.accounts = accounts
        super.init()
        alert.messageText = String(localized: "Copy settings between accounts")
        alert.informativeText = String(localized: """
            Tick the settings.json keys to copy; each is set to the From account’s value in the To account. Keys marked \
            “check first” change what runs, what is allowed or which sign-in is used. A copy of the To account’s file is \
            saved first. The status line is not copied: Set Up for cmds writes each account’s own.
            """)
        alert.addButton(withTitle: String(localized: "Copy"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        for popUp in [fromPopUp, toPopUp] {
            popUp.addItems(withTitles: accounts.map(\.name))
            popUp.target = self
            popUp.action = #selector(accountChanged)
        }
        fromPopUp.selectItem(at: from)
        toPopUp.selectItem(at: to)
        fromPopUp.setAccessibilityIdentifier("cmds.copySettings.from")
        toPopUp.setAccessibilityIdentifier("cmds.copySettings.to")
        alert.accessoryView = buildAccessory()
        updateCopyButton()
    }

    var source: Account? { accounts.indices.contains(fromPopUp.indexOfSelectedItem) ? accounts[fromPopUp.indexOfSelectedItem] : nil }
    var target: Account? { accounts.indices.contains(toPopUp.indexOfSelectedItem) ? accounts[toPopUp.indexOfSelectedItem] : nil }
    /// The ticked keys, in the order shown.
    var selectedKeys: [String] { boxes.filter { $0.box.isEnabled && $0.box.state == .on }.map(\.key) }

    private func buildAccessory() -> NSView {
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: String(localized: "From:")), fromPopUp],
            [NSTextField(labelWithString: String(localized: "To:")), toPopUp],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        let scroll = NSScrollView()
        scroll.documentView = list
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = false
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [grid, scroll, status])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        // NSAlert sizes the accessory once: the status has room for three lines (an error names a file's path).
        status.preferredMaxLayoutWidth = 440
        status.maximumNumberOfLines = 3
        // Wrapped (middle truncation would keep one line and cut the reason out of an error, #919); a long path
        // without spaces still breaks where it must.
        status.lineBreakMode = .byWordWrapping
        status.cell?.truncatesLastVisibleLine = true
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalToConstant: 440),
            scroll.heightAnchor.constraint(equalToConstant: 170),
            status.widthAnchor.constraint(equalToConstant: 440),
            status.heightAnchor.constraint(equalToConstant: 3 * ceil(NSFont.smallSystemFontSize * 1.3)),
        ])
        stack.frame = NSRect(origin: .zero, size: stack.fittingSize)
        return stack
    }

    /// Choosing the same account again keeps the ticks.
    @objc private func accountChanged() {
        guard let source, let target, shownPair.map({ $0 != (source.folder, target.folder) }) ?? true else { return }
        reload()
    }

    /// Reads the two accounts' differences off the main thread and lists them.
    func reload() {
        generation += 1
        let current = generation
        setRows([])
        updateCopyButton()
        guard let source, let target else { return }
        shownPair = (source.folder, target.folder)
        guard source.folder != target.folder else {
            status.stringValue = String(localized: "Choose two different accounts.")
            return
        }
        status.stringValue = String(localized: "Reading…")
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try SettingsKeyCopy.differences(source: source.folder, target: target.folder) }
            }.value
            guard let self, self.generation == current else { return }
            self.show(result)
        }
    }

    /// Lists `result` (also used by the debug snapshot, which reads on the main thread).
    func show(_ result: Result<[SettingsKeyCopy.KeyDifference], Error>) {
        switch result {
        case .failure(let error):
            setRows([])
            status.stringValue = String(localized: "The settings cannot be compared: \(Self.message(for: error))",
                                        comment: "Copy Settings sheet: reading an account's settings.json failed (#919)")
        case .success(let differences):
            setRows(differences)
            let copyable = differences.filter(\.inSource).count
            status.stringValue = differences.isEmpty
                ? String(localized: "The two settings.json files have the same keys and values (the status line aside).")
                : String(localized: "\(copyable) of \(differences.count) differing keys can be copied; keys only in To are left as they are.")
        }
        updateCopyButton()
    }

    private func setRows(_ differences: [SettingsKeyCopy.KeyDifference]) {
        list.subviews.forEach { $0.removeFromSuperview() }
        boxes = []
        var y: CGFloat = 6
        var width: CGFloat = 420
        for difference in differences {
            let box = NSButton(checkboxWithTitle: difference.key, target: self, action: #selector(boxToggled))
            box.state = .off
            box.isEnabled = difference.inSource
            box.setAccessibilityIdentifier("cmds.copySettings.key.\(difference.key)")
            let note = NSTextField(labelWithString: Self.note(for: difference))
            note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            note.textColor = difference.sensitive && difference.inSource ? .systemOrange : .secondaryLabelColor
            box.sizeToFit()
            note.sizeToFit()
            box.frame.origin = NSPoint(x: 8, y: y)
            note.frame.origin = NSPoint(x: max(180, box.frame.maxX + 8), y: y + (box.frame.height - note.frame.height) / 2)
            box.setAccessibilityHelp(note.stringValue)
            box.toolTip = note.stringValue
            width = max(width, note.frame.maxX + 8)
            list.addSubview(box)
            list.addSubview(note)
            boxes.append((difference.key, box))
            y += max(box.frame.height, note.frame.height) + 4
        }
        list.frame = NSRect(x: 0, y: 0, width: width, height: max(y + 2, 160))
    }

    /// A settings.json error in the person's language where cmds knows what it is (#919); else its text as it is.
    static func message(for error: Error) -> String {
        guard let error = error as? SettingsKeyCopy.SettingsError else { return error.localizedDescription }
        switch error.kind {
        case .notAFile(let path)?:
            return String(localized: "\(path.abbreviatingHome) is not a file.", comment: "settings.json error (#919)")
        case .unreadable(let path)?:
            return String(localized: "\(path.abbreviatingHome) cannot be read, or is larger than 1 MB.", comment: "settings.json error (#919)")
        case .notAnObject(let path)?:
            return String(localized: "\(path.abbreviatingHome) is not a JSON object (fix it in an editor first).", comment: "settings.json error (#919)")
        case .repeatedKey(let key, let path)?:
            return String(localized: "\(path.abbreviatingHome) has the key “\(key)” more than once, so cmds leaves it as it is.",
                          comment: "settings.json error (#919)")
        case nil:
            return error.description
        }
    }

    static func note(for difference: SettingsKeyCopy.KeyDifference) -> String {
        guard difference.inSource else { return String(localized: "only in To; left as it is") }
        let state = difference.inTarget ? String(localized: "differs") : String(localized: "not in To yet")
        return difference.sensitive ? String(localized: "\(state) · check first") : state
    }

    @objc private func boxToggled() { updateCopyButton() }

    private func updateCopyButton() {
        alert.buttons.first?.isEnabled = !selectedKeys.isEmpty
    }
}

/// A view whose origin is at the top, so the list starts at the top of its scroll view.
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
