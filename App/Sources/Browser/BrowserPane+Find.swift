import AppKit
import WebKit
import CmdsCore

// Find in page (#338; docs/guide/workspaces-and-panes.md "Browser panes"): ⌘F opens the bar of `PageFind` over the page, the responsive view and a
// load error's notice. `browser.find` (`cmds browser find`) runs the same search without the bar.

extension BrowserPane {
    func openFind() { pageFind.open(in: self, over: viewportHost) }

    func find(_ text: String, backwards: Bool = false, caseSensitive: Bool = false) async -> Bool {
        await pageFind.find(text, backwards: backwards, caseSensitive: caseSensitive)
    }
}

#if DEBUG
extension BrowserPane {
    /// `debug.browser`: `findAction` `open` (with `findText` typed into the bar), `next`, `previous` or `close`, as ⌘F,
    /// typing, ⌘G, ⇧⌘G and Esc do.
    func debugFindAction(_ action: String?, text: String?) {
        switch action {
        case "open":
            openFind()
            if let text, let bar = pageFind.bar {
                bar.field.stringValue = text
                pageFind.changed()
            }
        case "next": pageFind.navigate(forward: true)
        case "previous": pageFind.navigate(forward: false)
        case "close": pageFind.close()
        default: break
        }
    }

    /// `debug.browser`: `editField` `address`, `find` (opens it) or `page` gets the keyboard, a field with `editText` and the
    /// selection `editLocation`, `editLength` (#1374).
    func debugEdit(_ name: String?, text: String, selection: NSRange) {
        switch name {
        case "address": focusAddressBar()
        case "find": openFind()
        case "page": window?.makeFirstResponder(webView)
        default: return
        }
        guard name != "page", let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor else { return }
        editor.string = text
        editor.didChangeText()
        let length = (text as NSString).length, start = min(max(0, selection.location), length)
        editor.setSelectedRange(NSRange(location: start, length: min(max(0, selection.length), length - start)))
    }

    /// `debug.browser`: the field of this pane that has the keyboard (nil: none).
    var debugEditedField: JSONValue {
        guard let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView,
              field.isDescendant(of: self) else { return .null }
        let selection = editor.selectedRange()
        let name = field === pageFind.bar?.field ? "find" : field === addressField ? "address" : "other"
        return .object(["name": .string(name), "text": .string(editor.string),
                        "location": .number(Double(selection.location)), "length": .number(Double(selection.length))])
    }

    /// `debug.browser`: the find bar's text and what it shows (nil: closed).
    var debugFind: JSONValue {
        guard let bar = pageFind.bar else { return .null }
        return .object(["text": .string(bar.field.stringValue), "status": .string(bar.countLabel.stringValue),
                        "keyboard": .bool(bar.fieldHasKeyboard)])
    }
}
#endif
