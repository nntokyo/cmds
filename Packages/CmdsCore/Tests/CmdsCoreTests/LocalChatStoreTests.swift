@testable import CmdsCore
import XCTest

final class LocalChatStoreTests: XCTestCase {
    private var support: URL!

    override func setUpWithError() throws {
        support = FileManager.default.temporaryDirectory.appendingPathComponent("LocalChatStoreTests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: support)
    }

    private func user(_ text: String) -> LocalChatMessage { LocalChatMessage(role: .user, content: text) }
    private func reply(_ text: String, _ ending: LocalChatMessage.Ending? = nil) -> LocalChatMessage {
        LocalChatMessage(role: .assistant, content: text, ending: ending)
    }

    func testSavesAndLoadsPerServerAndModel() throws {
        var conversation = LocalChatConversation(endpoint: "http://127.0.0.1:11434", model: "tiny:latest")
        conversation.append(user("Hello"))
        conversation.append(LocalChatMessage(role: .assistant, content: "Hi!", replyTokens: 3, tokensPerSecond: 42.5))
        try LocalChatStore.save(conversation, supportDirectory: support)

        let loaded = LocalChatStore.load(endpoint: "http://127.0.0.1:11434", model: "tiny:latest", supportDirectory: support).conversation
        XCTAssertEqual(loaded.messages.map(\.content), ["Hello", "Hi!"])
        XCTAssertEqual(loaded.messages[1].tokensPerSecond, 42.5)
        // Another server's model of the same name, another model: their own (empty) conversations.
        XCTAssertTrue(LocalChatStore.load(endpoint: "http://192.168.1.5:11434", model: "tiny:latest", supportDirectory: support).conversation.messages.isEmpty)
        XCTAssertTrue(LocalChatStore.load(endpoint: "http://127.0.0.1:11434", model: "other", supportDirectory: support).conversation.messages.isEmpty)

        // The file is named by a hash (no model name or address in it) and only you can read it.
        let file = LocalChatStore.url(endpoint: "http://127.0.0.1:11434", model: "tiny:latest", supportDirectory: support)
        XCTAssertFalse(file.lastPathComponent.contains("tiny"))
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)
    }

    func testEmptyConversationRemovesTheFile() throws {
        var conversation = LocalChatConversation(endpoint: "http://h:1", model: "m")
        conversation.append(user("x"))
        try LocalChatStore.save(conversation, supportDirectory: support)
        let file = LocalChatStore.url(endpoint: "http://h:1", model: "m", supportDirectory: support)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        conversation.messages = []
        try LocalChatStore.save(conversation, supportDirectory: support)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testKeepsTheNewestMessages() throws {
        var conversation = LocalChatConversation(endpoint: "http://h:1", model: "m")
        for index in 0..<(LocalChatStore.keptMessages + 15) { conversation.append(user("\(index)")) }
        XCTAssertEqual(conversation.messages.count, LocalChatStore.keptMessages)
        XCTAssertEqual(conversation.messages.first?.content, "15")
    }

    func testSetsAsideAFileItCannotTake() throws {
        let file = LocalChatStore.url(endpoint: "http://h:1", model: "m", supportDirectory: support)
        let aside = file.appendingPathExtension("unreadable")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Someone else's conversation under this name.
        try Data(#"{"version":1,"endpoint":"http://other:1","model":"m","messages":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","role":"user","content":"x","date":"2026-12-20T00:00:00Z"}]}"#.utf8)
            .write(to: file)
        XCTAssertTrue(LocalChatStore.load(endpoint: "http://h:1", model: "m", supportDirectory: support).conversation.messages.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: aside.path))
        // A newer version: set aside too (a second one gets a number), so a save does not write over it.
        let newer = Data(#"{"version":2,"endpoint":"http://h:1","model":"m","messages":[]}"#.utf8)
        try newer.write(to: file)
        XCTAssertEqual(LocalChatStore.load(endpoint: "http://h:1", model: "m", supportDirectory: support).conversation.version, 1)
        XCTAssertEqual(try Data(contentsOf: file.appendingPathExtension("2.unreadable")), newer)
        // Not JSON.
        try Data("nope".utf8).write(to: file)
        XCTAssertTrue(LocalChatStore.load(endpoint: "http://h:1", model: "m", supportDirectory: support).conversation.messages.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        // No file: nothing set aside.
        XCTAssertTrue(LocalChatStore.load(endpoint: "http://h:1", model: "none", supportDirectory: support).conversation.messages.isEmpty)
    }

    func testStaysUnderTheReadLimit() throws {
        var conversation = LocalChatConversation(endpoint: "http://h:1", model: "m")
        // 40 replies of 300,000 characters: far over the write limit together.
        for index in 0..<40 {
            conversation.append(user("q\(index)"))
            conversation.append(reply(String(repeating: "x", count: 300_000)))
        }
        // One reply over the per-message limit is cut to it.
        conversation.append(user("last"))
        conversation.append(reply(String(repeating: "y", count: LocalChatStore.messageLimit + 50_000)))
        try LocalChatStore.save(conversation, supportDirectory: support)
        let file = LocalChatStore.url(endpoint: "http://h:1", model: "m", supportDirectory: support)
        let size = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int)
        XCTAssertLessThanOrEqual(size, LocalChatStore.writeLimit)
        let loaded = LocalChatStore.load(endpoint: "http://h:1", model: "m", supportDirectory: support).conversation
        XCTAssertEqual(loaded.messages.last?.content.count, LocalChatStore.messageLimit)
        XCTAssertEqual(loaded.messages.dropLast().last?.content, "last")
        XCTAssertLessThan(loaded.messages.count, conversation.messages.count)
    }

    func testCutsByBytesAtAScalarBoundary() {
        XCTAssertEqual(LocalChatStore.cut("あいう", toBytes: 7), "あい")
        XCTAssertEqual(LocalChatStore.cut("あいう", toBytes: 9), "あいう")
        XCTAssertEqual(LocalChatStore.cut("a👍b", toBytes: 4), "a")
        XCTAssertEqual(LocalChatStore.cut("abc", toBytes: 0), "")
        // A long Japanese reply is kept under the byte limit, whole characters only.
        var conversation = LocalChatConversation(endpoint: "http://h:1", model: "m")
        conversation.append(user("q"))
        conversation.append(reply(String(repeating: "あ", count: LocalChatStore.messageLimit)))
        let data = try? LocalChatStore.encoded(conversation)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let kept = data.flatMap { try? decoder.decode(LocalChatConversation.self, from: $0) }
        XCTAssertLessThanOrEqual(kept?.messages.last?.content.utf8.count ?? .max, LocalChatStore.messageLimit)
        XCTAssertEqual(kept?.messages.last?.content.count, LocalChatStore.messageLimit / 3)
    }

    func testOneMessageNeverPassesTheLimit() throws {
        // Quotes and control characters grow when written as JSON (2 and 6 bytes): one message over the per-message
        // limit's worth of escapes still fits.
        var conversation = LocalChatConversation(endpoint: "http://h:1", model: "m")
        conversation.append(reply(String(repeating: "\u{01}", count: LocalChatStore.messageLimit)))
        let data = try LocalChatStore.encoded(conversation)
        XCTAssertLessThanOrEqual(data.count, LocalChatStore.writeLimit)
        XCTAssertFalse(try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]).isEmpty)
    }

    func testUnreadableFileThatCannotBeSetAsideIsNotWritable() throws {
        let file = LocalChatStore.url(endpoint: "http://h:1", model: "m", supportDirectory: support)
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("damaged".utf8).write(to: file)
        // The folder cannot be written: the file can be neither moved nor replaced.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        let loaded = LocalChatStore.load(endpoint: "http://h:1", model: "m", supportDirectory: support)
        XCTAssertFalse(loaded.writable)
        XCTAssertTrue(loaded.conversation.messages.isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), Data("damaged".utf8))
        // A readable one, or none: writable.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        XCTAssertTrue(LocalChatStore.load(endpoint: "http://h:1", model: "m", supportDirectory: support).writable)
    }

    func testRemovesStaleTemporaryFiles() throws {
        let folder = LocalChatStore.folder(supportDirectory: support)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stale = folder.appendingPathComponent(".old.tmp"), fresh = folder.appendingPathComponent(".new.tmp")
        let other = folder.appendingPathComponent("keep.tmp")
        for url in [stale, fresh, other] { try Data("x".utf8).write(to: url) }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: stale.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: other.path)
        _ = LocalChatStore.load(endpoint: "http://h:1", model: "m", supportDirectory: support)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
    }

    func testFolderAndFileAreYoursAlone() throws {
        var conversation = LocalChatConversation(endpoint: "http://h:1", model: "m")
        conversation.append(user("x"))
        let folder = LocalChatStore.folder(supportDirectory: support)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try LocalChatStore.save(conversation, supportDirectory: support)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int, 0o700)
        // No temporary file left.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1)
    }

    func testMarksUnfinishedRepliesStopped() {
        var conversation = LocalChatConversation(endpoint: "http://h:1", model: "m")
        conversation.messages = [
            user("a"), LocalChatMessage(role: .assistant, content: "A", replyTokens: 3),
            // Complete without a count from the server (0).
            user("b"), LocalChatMessage(role: .assistant, content: "B", replyTokens: 0),
            user("c"), reply("C partial"),
        ]
        conversation.markUnfinishedStopped()
        XCTAssertEqual(conversation.messages.map(\.ending), [nil, nil, nil, nil, nil, .stopped])
        XCTAssertEqual(conversation.messages.map(\.isComplete), [false, true, false, true, false, false])
    }

    func testRequestMessages() {
        var conversation = LocalChatConversation(endpoint: "http://h:1", model: "m")
        conversation.messages = [
            user("a"), reply("A"),
            // Failed before any text: neither it nor the message it answered is sent again.
            user("b"), reply("", .failed),
            // Failed after some text: the same.
            user("b2"), reply("B2 partial", .failed),
            // Cut by Stop: sent as far as it came.
            user("c"), reply("C partial", .stopped),
            // Stopped before any text: the reply is left out, your message stays (two of yours in a row).
            user("d"), reply("", .stopped),
            user("e"),
        ]
        XCTAssertEqual(conversation.requestMessages().map(\.content), ["a", "A", "c", "C partial", "d", "e"])
        XCTAssertEqual(conversation.requestMessages().map(\.role), [.user, .assistant, .user, .assistant, .user, .user])
        // The newest only, starting at one of yours.
        XCTAssertEqual(conversation.requestMessages(limit: 5).map(\.content), ["c", "C partial", "d", "e"])
        XCTAssertEqual(conversation.requestMessages(limit: 4).map(\.content), ["c", "C partial", "d", "e"])
        XCTAssertEqual(conversation.requestMessages(limit: 3).map(\.content), ["d", "e"])
        XCTAssertEqual(conversation.requestMessages(limit: 1).map(\.content), ["e"])
    }
}
