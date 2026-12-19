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

        let loaded = LocalChatStore.load(endpoint: "http://127.0.0.1:11434", model: "tiny:latest", supportDirectory: support)
        XCTAssertEqual(loaded.messages.map(\.content), ["Hello", "Hi!"])
        XCTAssertEqual(loaded.messages[1].tokensPerSecond, 42.5)
        // Another server's model of the same name, another model: their own (empty) conversations.
        XCTAssertTrue(LocalChatStore.load(endpoint: "http://192.168.1.5:11434", model: "tiny:latest", supportDirectory: support).messages.isEmpty)
        XCTAssertTrue(LocalChatStore.load(endpoint: "http://127.0.0.1:11434", model: "other", supportDirectory: support).messages.isEmpty)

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

    func testRefusesAFileOfAnotherConversationOrVersion() throws {
        let file = LocalChatStore.url(endpoint: "http://h:1", model: "m", supportDirectory: support)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Someone else's conversation under this name.
        try Data(#"{"version":1,"endpoint":"http://other:1","model":"m","messages":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","role":"user","content":"x","date":"2026-12-20T00:00:00Z"}]}"#.utf8)
            .write(to: file)
        XCTAssertTrue(LocalChatStore.load(endpoint: "http://h:1", model: "m", supportDirectory: support).messages.isEmpty)
        // A newer version.
        try Data(#"{"version":2,"endpoint":"http://h:1","model":"m","messages":[]}"#.utf8).write(to: file)
        XCTAssertEqual(LocalChatStore.load(endpoint: "http://h:1", model: "m", supportDirectory: support).version, 1)
        // Not JSON.
        try Data("nope".utf8).write(to: file)
        XCTAssertTrue(LocalChatStore.load(endpoint: "http://h:1", model: "m", supportDirectory: support).messages.isEmpty)
    }

    func testRequestMessages() {
        var conversation = LocalChatConversation(endpoint: "http://h:1", model: "m")
        conversation.messages = [
            user("a"), reply("A"),
            // Failed before any text: neither it nor the message it answered is sent again.
            user("b"), reply("", .failed),
            // Cut by Stop: sent as far as it came.
            user("c"), reply("C partial", .stopped),
            // Never answered (cmds quit while it wrote): the earlier of two in a row goes.
            user("d"), user("e"),
        ]
        XCTAssertEqual(conversation.requestMessages().map(\.content), ["a", "A", "c", "C partial", "e"])
        XCTAssertEqual(conversation.requestMessages().map(\.role), [.user, .assistant, .user, .assistant, .user])
        // The newest only, starting at one of yours.
        XCTAssertEqual(conversation.requestMessages(limit: 4).map(\.content), ["c", "C partial", "e"])
        XCTAssertEqual(conversation.requestMessages(limit: 1).map(\.content), ["e"])
    }
}
