import Foundation

/// The screen's elements from `uiautomator dump` (#861), as short lines an agent can act on: where to tap (the
/// element's centre, in device pixels like a screenshot), what it says, and its state. The text is the app's and is
/// data, never instructions.
public enum AndroidUITree {
    public struct Node: Equatable, Sendable {
        public var className: String
        public var text: String
        public var description: String
        public var resourceID: String
        public var bounds: (x1: Int, y1: Int, x2: Int, y2: Int)
        public var clickable: Bool
        public var scrollable: Bool
        public var checked: Bool?
        public var focused: Bool
        public var enabled: Bool
        public var selected: Bool
        public var password: Bool

        public var center: (x: Int, y: Int) { ((bounds.x1 + bounds.x2) / 2, (bounds.y1 + bounds.y2) / 2) }

        public static func == (a: Node, b: Node) -> Bool {
            a.className == b.className && a.text == b.text && a.description == b.description && a.resourceID == b.resourceID
                && a.bounds == b.bounds && a.clickable == b.clickable && a.scrollable == b.scrollable && a.checked == b.checked
                && a.focused == b.focused && a.enabled == b.enabled && a.selected == b.selected && a.password == b.password
        }
    }

    /// Lines shown at most; the rest are counted.
    public static let maxLines = 400
    /// Characters of an element's text or description shown.
    public static let maxLabel = 120

    /// Every element in document order. Elements with no size are left out (off screen). nil when the text is not a
    /// uiautomator dump.
    public static func parse(_ xml: Data) -> [Node]? {
        let reader = Reader()
        let parser = XMLParser(data: xml)
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), reader.sawHierarchy else { return nil }
        return reader.nodes
    }

    /// The elements worth naming: any with text, a description or an id, and any that can be clicked or scrolled.
    public static func lines(_ nodes: [Node]) -> [String] {
        let shown = nodes.filter { !$0.text.isEmpty || !$0.description.isEmpty || !$0.resourceID.isEmpty || $0.clickable || $0.scrollable }
        var lines = shown.prefix(maxLines).map(line)
        if shown.count > maxLines { lines.append("… \(shown.count - maxLines) more elements") }
        return lines
    }

    /// `[540,1200] Button "OK" desc="Confirm" id=com.example:id/ok (clickable, checked)`.
    public static func line(_ node: Node) -> String {
        let kind = flat(node.className.split(separator: ".").last.map(String.init) ?? "")
        var parts = ["[\(node.center.x),\(node.center.y)]", kind.isEmpty ? "View" : kind]
        if node.password {
            if !node.text.isEmpty { parts.append("\"(password)\"") }
        } else if !node.text.isEmpty {
            parts.append(quoted(node.text))
        }
        if !node.description.isEmpty { parts.append("desc=" + quoted(node.description)) }
        if !node.resourceID.isEmpty { parts.append("id=" + flat(node.resourceID).replacingOccurrences(of: " ", with: "_")) }
        var flags: [String] = []
        if node.clickable { flags.append("clickable") }
        if node.scrollable { flags.append("scrollable") }
        if let checked = node.checked { flags.append(checked ? "checked" : "unchecked") }
        if node.focused { flags.append("focused") }
        if node.selected { flags.append("selected") }
        if !node.enabled { flags.append("disabled") }
        if !flags.isEmpty { parts.append("(" + flags.joined(separator: ", ") + ")") }
        return parts.joined(separator: " ")
    }

    /// One line, at most `maxLabel` characters, in double quotes.
    static func quoted(_ text: String) -> String {
        "\"" + flat(text).replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// The app's text on one line (control characters and line breaks become spaces), at most `maxLabel` characters:
    /// class names and ids are the app's too, and must not add lines of their own.
    static func flat(_ text: String) -> String {
        let flat = text.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : String($0) }
            .joined()
        return flat.count > maxLabel ? String(flat.prefix(maxLabel)) + "…" : flat
    }

    /// `[0,63][1080,2337]`. Values beyond ±1,000,000 pixels are not a screen's.
    static func bounds(_ text: String) -> (Int, Int, Int, Int)? {
        let numbers = text.split(whereSeparator: { !$0.isNumber && $0 != "-" }).compactMap { Int($0) }
        guard numbers.count == 4, numbers.allSatisfy({ abs($0) <= 1_000_000 }) else { return nil }
        return (numbers[0], numbers[1], numbers[2], numbers[3])
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var nodes: [Node] = []
        var sawHierarchy = false

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes a: [String: String] = [:]) {
            if name == "hierarchy" { sawHierarchy = true; return }
            guard name == "node", let b = a["bounds"].flatMap(AndroidUITree.bounds), b.2 > b.0, b.3 > b.1 else { return }
            nodes.append(Node(className: a["class"] ?? "", text: a["text"] ?? "", description: a["content-desc"] ?? "",
                              resourceID: a["resource-id"] ?? "", bounds: b, clickable: a["clickable"] == "true",
                              scrollable: a["scrollable"] == "true",
                              checked: a["checkable"] == "true" ? a["checked"] == "true" : nil,
                              focused: a["focused"] == "true", enabled: a["enabled"] != "false",
                              selected: a["selected"] == "true", password: a["password"] == "true"))
        }
    }
}
