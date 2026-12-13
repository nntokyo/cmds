import XCTest
@testable import CmdsCore

final class ChatAttachmentTests: XCTestCase {
    func testReferences() {
        XCTAssertEqual(ChatAttachment.reference(path: "/Users/a/shot.png"), "/Users/a/shot.png")
        XCTAssertEqual(ChatAttachment.reference(path: "/Users/a/My Shot.png"), "\"/Users/a/My Shot.png\"")
        XCTAssertEqual(ChatAttachment.reference(path: "/tmp/a\"b\\c"), "\"/tmp/a\\\"b\\\\c\"")
        XCTAssertEqual(ChatAttachment.reference(path: "/tmp/$HOME"), "\"/tmp/$HOME\"")
        // A line break or an escape would split the message or become keys in the CLI.
        XCTAssertNil(ChatAttachment.reference(path: "/tmp/a\nb"))
        XCTAssertNil(ChatAttachment.reference(path: "/tmp/a\u{1B}[201~b"))
        XCTAssertNil(ChatAttachment.reference(path: ""))
        // Separators that become line breaks, and direction changes that disguise a name.
        XCTAssertNil(ChatAttachment.reference(path: "/tmp/a\u{2028}b"))
        XCTAssertNil(ChatAttachment.reference(path: "/tmp/a\u{2029}b"))
        XCTAssertNil(ChatAttachment.reference(path: "/tmp/gnp.\u{202E}exe"))
        // `@` would open Claude Code's file menu; quoted it stays text.
        XCTAssertEqual(ChatAttachment.reference(path: "/tmp/@notes"), "\"/tmp/@notes\"")
        XCTAssertEqual(ChatAttachment.reference(path: "/a.png", quoted: true), "\"/a.png\"")
    }

    func testAddingToDraft() {
        // A message never starts with `/` (one of Claude Code's commands): the first path of a blank draft is quoted.
        XCTAssertEqual(ChatAttachment.adding(["/a.png", "/b.png"], to: ""), "\"/a.png\" /b.png ")
        XCTAssertEqual(ChatAttachment.adding(["/a.png"], to: " "), " \"/a.png\" ")
        XCTAssertEqual(ChatAttachment.addition(["/a.png"], to: "see"), " /a.png ")
        XCTAssertEqual(ChatAttachment.addition(["/x\ny"], to: "see"), "")
        XCTAssertEqual(ChatAttachment.adding(["/a.png", "/b c.txt"], to: "Look at"), "Look at /a.png \"/b c.txt\" ")
        XCTAssertEqual(ChatAttachment.adding(["/a.png"], to: "Look at "), "Look at /a.png ")
        XCTAssertEqual(ChatAttachment.adding(["/x\ny"], to: "keep"), "keep")
        // The result still pastes as one message.
        XCTAssertEqual(ChatMessageText.pasteable(ChatAttachment.adding(["/a b.png"], to: "see")), "see \"/a b.png\"")
        XCTAssertEqual(ChatMessageText.pasteable(ChatAttachment.adding(["/a.txt"], to: ""))?.first, "\"")
    }

    func testSavePastedImageAndPrune() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("chat-attach-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date()
        let url = try ChatAttachment.savePastedImage(Data([0x89, 0x50]), in: dir, now: now)
        XCTAssertTrue(url.lastPathComponent.hasPrefix("pasted-") && url.pathExtension == "png")
        let perms = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(perms, 0o600)
        let dirPerms = try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int
        XCTAssertEqual(dirPerms, 0o700)
        // Old pasted images go; other files stay.
        let old = dir.appendingPathComponent("pasted-old.png")
        let other = dir.appendingPathComponent("notes.txt")
        for file in [old, other] {
            FileManager.default.createFile(atPath: file.path, contents: Data())
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-8 * 86_400)], ofItemAtPath: file.path)
        }
        ChatAttachment.prune(dir, now: now)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }
}
