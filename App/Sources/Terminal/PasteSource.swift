import AppKit
import CmdsCore

extension NSPasteboard {
    /// What Paste reads, and what the menus ask about it: the clipboard. An isolated instance of a DEBUG build can be given a
    /// private pasteboard by name (`CMDS_TEST_PASTEBOARD`), so that a test never touches the person's clipboard.
    #if DEBUG
    static let forPaste: NSPasteboard = {
        guard CmdsEnv.supportDirectoryOverride() != nil, let name = ProcessInfo.processInfo.environment["CMDS_TEST_PASTEBOARD"],
              !name.isEmpty else { return .general }
        return NSPasteboard(name: NSPasteboard.Name(name))
    }()
    #else
    static var forPaste: NSPasteboard { .general }
    #endif
}
