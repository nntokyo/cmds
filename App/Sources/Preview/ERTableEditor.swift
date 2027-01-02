import AppKit
import CmdsCore

/// The sheet that edits one table of an ER diagram, or adds one (#878): its name and shown name, attributes and
/// relationships. It only collects the table; `ERTextEdit` writes it into the block and refuses what would not parse.
@MainActor
final class ERTableEditor: NSObject {
    typealias Table = ERTextEdit.Table

    private let original: Table?
    private let otherTables: [String]
    /// Returns nil when saved, else why not (shown in the sheet, which stays open).
    private let save: (Table) -> String?
    private var window: NSWindow!
    private let nameField = NSTextField()
    private let aliasField = NSTextField()
    private let attributeRows = NSStackView()
    private let relationshipRows = NSStackView()
    private let problem = NSTextField(wrappingLabelWithString: "")
    private var attributes: [(line: Int?, type: NSTextField, name: NSTextField, keys: [NSButton], comment: NSTextField, row: NSView)] = []
    private var relationships: [(line: Int?, thisIsFrom: Bool, thisEnd: NSPopUpButton, dashed: NSPopUpButton, otherEnd: NSPopUpButton,
                                 other: NSComboBox, label: NSTextField, row: NSView)] = []
    private static var open: [ERTableEditor] = []

    static func present(on parent: NSWindow, table: Table?, otherTables: [String], fileName: String,
                        save: @escaping (Table) -> String?) {
        let editor = ERTableEditor(original: table, otherTables: otherTables, fileName: fileName, save: save)
        open.append(editor)
        parent.beginSheet(editor.window) { _ in open.removeAll { $0 === editor } }
    }

    private let fileName: String

    private init(original: Table?, otherTables: [String], fileName: String, save: @escaping (Table) -> String?) {
        self.original = original
        self.fileName = fileName
        self.otherTables = otherTables
        self.save = save
        super.init()
        build()
    }

    private static let keyHelp = [
        "PK": String(localized: "Primary key", comment: "ER table editor: PK checkbox tooltip (#919)"),
        "FK": String(localized: "Foreign key", comment: "ER table editor: FK checkbox tooltip (#919)"),
        "UK": String(localized: "Unique key", comment: "ER table editor: UK checkbox tooltip (#919)"),
    ]

    private static let ends: [(ERTextEdit.End, String)] = [
        (.exactlyOne, String(localized: "exactly one")), (.zeroOrOne, String(localized: "zero or one")),
        (.oneOrMore, String(localized: "one or more")), (.zeroOrMore, String(localized: "zero or more")),
    ]

    private func build() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 480), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.title = original == nil ? String(localized: "Add Table") : String(localized: "Edit Table")
        window.minSize = NSSize(width: 640, height: 360)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18)

        let title = NSTextField(labelWithString: window.title)
        title.font = .boldSystemFont(ofSize: 14)
        let file = NSTextField(labelWithString: String(localized: "in \(fileName)"))
        file.textColor = .secondaryLabelColor
        file.lineBreakMode = .byTruncatingMiddle
        let heading = NSStackView(views: [title, file])
        heading.orientation = .horizontal
        heading.alignment = .firstBaseline
        stack.addArrangedSubview(heading)

        nameField.stringValue = original?.name ?? ""
        nameField.placeholderString = String(localized: "CUSTOMER")
        aliasField.stringValue = original?.alias ?? ""
        aliasField.placeholderString = String(localized: "Optional")
        let names = NSGridView(views: [
            [NSTextField(labelWithString: String(localized: "Name:")), nameField],
            [NSTextField(labelWithString: String(localized: "Shown name:")), aliasField],
        ])
        names.column(at: 0).xPlacement = .trailing
        nameField.widthAnchor.constraint(equalToConstant: 260).isActive = true
        aliasField.widthAnchor.constraint(equalToConstant: 260).isActive = true
        stack.addArrangedSubview(names)

        stack.addArrangedSubview(header(String(localized: "Attributes"), add: #selector(addAttribute)))
        attributeRows.orientation = .vertical
        attributeRows.alignment = .leading
        attributeRows.spacing = 4
        stack.addArrangedSubview(captionLabel(String(localized: "type · name · keys · comment",
                                                     comment: "ER table editor: what the fields of each attribute row are (#919)")))
        stack.addArrangedSubview(attributeRows)
        for a in original?.attributes ?? [] { addAttributeRow(a) }

        stack.addArrangedSubview(header(String(localized: "Relationships"), add: #selector(addRelationship)))
        relationshipRows.orientation = .vertical
        relationshipRows.alignment = .leading
        relationshipRows.spacing = 4
        stack.addArrangedSubview(captionLabel(String(localized: "This table's end · line · the other table's end · other table · label")))
        stack.addArrangedSubview(relationshipRows)
        for r in original?.relationships ?? [] { addRelationshipRow(r) }

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        scroll.documentView = document
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])

        problem.textColor = ChromeColors.failed
        problem.isHidden = true
        let cancel = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancelClicked))
        cancel.keyEquivalent = "\u{1b}"
        let saveButton = NSButton(title: String(localized: "Save"), target: self, action: #selector(saveClicked))
        saveButton.keyEquivalent = "\r"
        let note = NSTextField(labelWithString: String(localized: "Saving rewrites only this diagram's lines in the file. Undo with ⌘Z."))
        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: 11)
        let buttons = NSStackView(views: [note, NSView(), cancel, saveButton])
        buttons.orientation = .horizontal

        let outer = NSStackView(views: [scroll, problem, buttons])
        outer.orientation = .vertical
        outer.alignment = .leading
        outer.spacing = 8
        outer.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 14, right: 18)
        for view in [scroll, buttons] { view.widthAnchor.constraint(equalTo: outer.widthAnchor, constant: view === buttons ? -36 : 0).isActive = true }
        problem.leadingAnchor.constraint(equalTo: outer.leadingAnchor, constant: 18).isActive = true
        buttons.leadingAnchor.constraint(equalTo: outer.leadingAnchor, constant: 18).isActive = true
        window.contentView = outer
        window.initialFirstResponder = nameField
    }

    private func captionLabel(_ text: String) -> NSTextField {
        let caption = NSTextField(labelWithString: text)
        caption.font = .systemFont(ofSize: 11)
        caption.textColor = .secondaryLabelColor
        return caption
    }

    private func header(_ text: String, add: Selector) -> NSView {
        let label = NSTextField(labelWithString: text)
        label.font = .boldSystemFont(ofSize: 12)
        let button = NSButton(title: String(localized: "Add"), target: self, action: add)
        button.bezelStyle = .rounded
        button.controlSize = .small
        let row = NSStackView(views: [label, button])
        row.orientation = .horizontal
        return row
    }

    private func field(_ value: String, width: CGFloat, placeholder: String) -> NSTextField {
        let field = NSTextField(string: value)
        field.placeholderString = placeholder
        field.setAccessibilityLabel(placeholder)
        field.widthAnchor.constraint(equalToConstant: width).isActive = true
        return field
    }

    private func removeButton(_ action: Selector) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: "minus.circle", accessibilityDescription: String(localized: "Remove")) ?? NSImage(),
                              target: self, action: action)
        button.isBordered = false
        button.toolTip = String(localized: "Remove")
        return button
    }

    @objc private func addAttribute() { addAttributeRow(nil) }

    private func addAttributeRow(_ a: ERTextEdit.Attribute?) {
        let type = field(a?.type ?? "", width: 110, placeholder: String(localized: "type"))
        let name = field(a?.name ?? "", width: 140, placeholder: String(localized: "name"))
        let keys = ["PK", "FK", "UK"].map { key -> NSButton in
            let box = NSButton(checkboxWithTitle: key, target: nil, action: nil)
            box.state = a?.keys.contains(key) == true ? .on : .off
            box.toolTip = Self.keyHelp[key]
            return box
        }
        let comment = field(a?.comment ?? "", width: 200, placeholder: String(localized: "comment"))
        let remove = removeButton(#selector(removeAttribute(_:)))
        let row = NSStackView(views: [type, name] + keys + [comment, remove])
        row.orientation = .horizontal
        remove.tag = attributes.count
        attributes.append((a?.line, type, name, keys, comment, row))
        attributeRows.addArrangedSubview(row)
        if a == nil { window.makeFirstResponder(type) }
    }

    @objc private func removeAttribute(_ sender: NSButton) {
        guard let k = attributes.firstIndex(where: { $0.row.subviews.contains(sender) }) else { return }
        attributes[k].row.removeFromSuperview()
        attributes.remove(at: k)
    }

    @objc private func addRelationship() { addRelationshipRow(nil) }

    private func endPopUp(_ end: ERTextEdit.End) -> NSPopUpButton {
        let popUp = NSPopUpButton()
        for (_, title) in Self.ends { popUp.addItem(withTitle: title) }
        popUp.selectItem(at: Self.ends.firstIndex { $0.0 == end } ?? 0)
        return popUp
    }

    private func addRelationshipRow(_ r: ERTextEdit.Relationship?) {
        let thisEnd = endPopUp(r?.thisEnd ?? .exactlyOne)
        thisEnd.toolTip = String(localized: "How many of this table")
        let dashed = NSPopUpButton()
        dashed.addItems(withTitles: [String(localized: "solid (identifying)"), String(localized: "dashed (non-identifying)")])
        dashed.selectItem(at: r?.identifying == false ? 1 : 0)
        let otherEnd = endPopUp(r?.otherEnd ?? .zeroOrMore)
        otherEnd.toolTip = String(localized: "How many of the other table")
        let other = NSComboBox()
        other.addItems(withObjectValues: otherTables)
        other.stringValue = r?.other ?? ""
        other.placeholderString = String(localized: "other table")
        other.setAccessibilityLabel(other.placeholderString)
        other.widthAnchor.constraint(equalToConstant: 140).isActive = true
        let label = field(r?.label ?? "", width: 140, placeholder: String(localized: "label"))
        let remove = removeButton(#selector(removeRelationship(_:)))
        let row = NSStackView(views: [thisEnd, dashed, otherEnd, other, label, remove])
        row.orientation = .horizontal
        relationships.append((r?.line, r?.thisIsFrom ?? true, thisEnd, dashed, otherEnd, other, label, row))
        relationshipRows.addArrangedSubview(row)
    }

    @objc private func removeRelationship(_ sender: NSButton) {
        guard let k = relationships.firstIndex(where: { $0.row.subviews.contains(sender) }) else { return }
        relationships[k].row.removeFromSuperview()
        relationships.remove(at: k)
    }

    #if DEBUG
    /// Tests only (#878): the open sheet (if any): its title, fields and problem; with `apply`, changes typed into
    /// its fields (`name`, `comment0` for the first attribute's comment, `addAttribute` "type name", `removeRelationship0`)
    /// and Save pressed.
    static func debugState(apply: [String: String]?) -> [String: String] {
        guard let editor = open.last else { return [:] }
        if let dark = apply?["png"] {
            guard let view = editor.window.contentView, let png = OffscreenSnapshot.png(of: view, dark: dark == "dark") else { return [:] }
            return ["png_base64": png.base64EncodedString()]
        }
        if let apply {
            if let name = apply["name"] { editor.nameField.stringValue = name }
            if let comment = apply["comment0"], let first = editor.attributes.first { first.comment.stringValue = comment }
            if let added = apply["addAttribute"] {
                editor.addAttributeRow(nil)
                let words = added.split(separator: " ").map(String.init)
                editor.attributes.last?.type.stringValue = words.first ?? ""
                editor.attributes.last?.name.stringValue = words.dropFirst().first ?? ""
            }
            if apply["removeRelationship0"] != nil, let first = editor.relationships.first {
                first.row.removeFromSuperview()
                editor.relationships.removeFirst()
            }
            editor.saveClicked()
        }
        return ["title": editor.window.title, "name": editor.nameField.stringValue,
                "attributes": editor.attributes.map { "\($0.type.stringValue) \($0.name.stringValue)" }.joined(separator: ", "),
                "relationships": editor.relationships.map { "\($0.other.stringValue): \($0.label.stringValue)" }.joined(separator: ", "),
                "problem": editor.problem.isHidden ? "" : editor.problem.stringValue,
                "open": ERTableEditor.open.contains { $0 === editor } && editor.window.sheetParent != nil ? "yes" : "no"]
    }
    #endif

    @objc private func cancelClicked() { window.sheetParent?.endSheet(window) }

    @objc private func saveClicked() {
        let trim = { (s: String) in s.trimmingCharacters(in: .whitespaces) }
        let table = Table(
            name: trim(nameField.stringValue), alias: trim(aliasField.stringValue),
            attributes: attributes.map { a in
                ERTextEdit.Attribute(type: trim(a.type.stringValue), name: trim(a.name.stringValue),
                                     keys: zip(["PK", "FK", "UK"], a.keys).filter { $0.1.state == .on }.map(\.0),
                                     comment: trim(a.comment.stringValue), line: a.line)
            },
            relationships: relationships.map { r in
                ERTextEdit.Relationship(other: trim(r.other.stringValue), thisIsFrom: r.thisIsFrom,
                                        thisEnd: Self.ends[max(0, r.thisEnd.indexOfSelectedItem)].0,
                                        otherEnd: Self.ends[max(0, r.otherEnd.indexOfSelectedItem)].0,
                                        identifying: r.dashed.indexOfSelectedItem == 0, label: trim(r.label.stringValue), line: r.line)
            })
        if let why = save(table) {
            problem.stringValue = why
            problem.isHidden = false
            NSAccessibility.post(element: problem, notification: .announcementRequested,
                                 userInfo: [.announcement: why, .priority: NSAccessibilityPriorityLevel.high.rawValue])
            return
        }
        window.sheetParent?.endSheet(window)
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
