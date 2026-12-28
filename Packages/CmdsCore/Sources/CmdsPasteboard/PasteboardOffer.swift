#if os(macOS)
import AppKit

/// What a pasteboard offers, by the names of its types only. For Paste in the menus: macOS may ask before a shortcut,
/// and a program that hands its contents over late would hold the whole app while they are read.
public enum PasteboardOffer {
    /// Text, also what macOS converts to text (RTF, UTF-16).
    public static func hasText(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.availableType(from: [.string]) != nil
    }

    public static func hasURL(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: nil)
    }

    /// Files on this Mac, not links to the web.
    public static func hasFiles(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }

    public static func hasImage(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.availableType(from: [.png, .tiff]) != nil
    }
}
#endif
