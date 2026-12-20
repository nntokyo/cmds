import XCTest
@testable import CmdsCore

final class LocalModelSessionsTests: XCTestCase {
    func testInsertKeepsTheNewestWithinTheLimit() {
        var sessions = LocalModelSessions()
        XCTAssertTrue(sessions.insert("a"))
        XCTAssertFalse(sessions.insert("a"))
        XCTAssertFalse(sessions.insert(""))
        for i in 0..<LocalModelSessions.limit { sessions.insert("s\(i)") }
        XCTAssertEqual(sessions.ids.count, LocalModelSessions.limit)
        XCTAssertFalse(sessions.contains("a"))
        XCTAssertTrue(sessions.contains("s0"))
        XCTAssertTrue(sessions.contains("s\(LocalModelSessions.limit - 1)"))
        XCTAssertEqual(LocalModelSessions(ids: (0..<300).map { "x\($0)" }).ids.first, "x100")
    }

    func testSavedAndLoaded() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("local-sessions-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = LocalModelSessions.url(supportDirectory: folder)
        XCTAssertEqual(LocalModelSessions.load(from: url), LocalModelSessions())
        var sessions = LocalModelSessions()
        sessions.insert("5e0c1a2b-0000-4000-8000-00000000000a")
        try sessions.save(to: url)
        XCTAssertEqual(LocalModelSessions.load(from: url), sessions)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        try Data("not json".utf8).write(to: url)
        XCTAssertEqual(LocalModelSessions.load(from: url), LocalModelSessions())
    }
}
