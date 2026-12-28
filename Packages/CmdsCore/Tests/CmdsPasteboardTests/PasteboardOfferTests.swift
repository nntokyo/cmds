#if os(macOS)
import AppKit
import XCTest
@testable import CmdsPasteboard

/// On private pasteboards: the clipboard of the Mac is neither read nor written.
final class PasteboardOfferTests: XCTestCase {
    /// Promises contents, and counts how often they are asked for.
    private final class Promise: NSObject, NSPasteboardItemDataProvider {
        var asked = 0
        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            asked += 1
            item.setString(type == .fileURL ? "file:///tmp/" : type == .URL ? "https://example.com/" : "text", forType: type)
        }
    }

    private func offers(_ types: [NSPasteboard.PasteboardType]) -> (text: Bool, url: Bool, files: Bool, image: Bool, asked: Int) {
        let board = NSPasteboard(name: .init("cmds.test.\(UUID().uuidString)")), promise = Promise()
        defer { board.releaseGlobally() }
        board.clearContents()
        if !types.isEmpty {
            let item = NSPasteboardItem()
            item.setDataProvider(promise, forTypes: types)
            XCTAssertTrue(board.writeObjects([item]))
        }
        // Read before the pasteboard goes: that asks for every promise that is left.
        let found = (PasteboardOffer.hasText(board), PasteboardOffer.hasURL(board), PasteboardOffer.hasFiles(board),
                     PasteboardOffer.hasImage(board), promise.asked)
        if types == [.string] { // The promise works: reading the text does ask for it.
            XCTAssertEqual(board.string(forType: .string), "text")
            XCTAssertEqual(promise.asked, 1)
        }
        return found
    }

    func testOffersWithoutReadingTheContents() {
        let all: [([NSPasteboard.PasteboardType], Bool, Bool, Bool, Bool)] = [
            ([.string], true, false, false, false),
            ([.rtf], true, false, false, false),
            ([.init("public.utf16-plain-text")], true, false, false, false),
            ([.html], false, false, false, false),
            ([.fileURL], false, true, true, false),
            ([.URL], false, true, false, false),
            ([.png], false, false, false, true),
            ([.tiff], false, false, false, true),
            ([.string, .png], true, false, false, true),
            ([.string, .fileURL], true, true, true, false),
            ([], false, false, false, false),
        ]
        for (types, text, url, files, image) in all {
            let found = offers(types), name = "\(types.map(\.rawValue))"
            XCTAssertEqual(found.text, text, name)
            XCTAssertEqual(found.url, url, name)
            XCTAssertEqual(found.files, files, name)
            XCTAssertEqual(found.image, image, name)
            XCTAssertEqual(found.asked, 0, name)
        }
    }
}
#endif
