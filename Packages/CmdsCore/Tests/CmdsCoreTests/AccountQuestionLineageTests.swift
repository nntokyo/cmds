import XCTest
@testable import CmdsCore

/// The account question in both wordings, and Claude Code's copies of a session (#858).
final class AccountQuestionLineageTests: XCTestCase {
    private let belongs = """
        ▔▔▔▔▔▔▔▔▔▔
          This session belongs to another account

          Started as    another account
          Logged in as  someone@example.com (Team)

          ❯ Exit Claude Code
            Change login
            Copy to someone@example.com (Team) and continue

          enter to confirm · esc to exit
        """

    /// The Claude Code 2.1.3xx wording, with numbered options and a border.
    private let continueAs = """
        ╭──────────────────────────────────────────────╮
        │ Continue this session as someone@example.com (Team)? │
        │                                              │
        │ Started as    another account                │
        │ Using         someone@example.com (Team)     │
        │ Its organization's admins may be able to read it. │
        │                                              │
        │ ❯ 1. Continue                                │
        │   2. Continue, and don't ask again for another account │
        │   3. Change login                            │
        │   4. Exit Claude Code                        │
        ╰──────────────────────────────────────────────╯
        """

    func testBothWordingsAreDetected() {
        XCTAssertEqual(ClaudeSessionOwner.accountQuestion(screen: belongs), .belongsToAnother)
        XCTAssertEqual(ClaudeSessionOwner.accountQuestion(screen: continueAs), .continueAs)
        // Any of its options selected.
        for option in ["2. Continue, and don't ask again for another account", "3. Change login", "4. Exit Claude Code"] {
            let moved = continueAs.replacingOccurrences(of: "❯ 1. Continue  ", with: "  1. Continue  ")
                .replacingOccurrences(of: "  " + option, with: "❯ " + option)
            XCTAssertEqual(ClaudeSessionOwner.accountQuestion(screen: moved), .continueAs, option)
        }
        XCTAssertTrue(ClaudeFolderTrust.otherAccountQuestion(screen: continueAs))
        XCTAssertTrue(AgentPromptOptions.asksThePerson(screen: continueAs))
    }

    func testQuotesAreNotTheQuestion() {
        // Without a selected option, quoted in a reply, or the title inside a sentence.
        XCTAssertNil(ClaudeSessionOwner.accountQuestion(screen: continueAs.replacingOccurrences(of: "❯", with: " ")))
        XCTAssertNil(ClaudeSessionOwner.accountQuestion(screen: "> It said \"Continue this session as x?\"\n❯ 1. Continue"))
        XCTAssertNil(ClaudeSessionOwner.accountQuestion(screen: "Continue this session as x?\n" + String(repeating: "x\n", count: 16) + "❯ 1. Continue"))
        // The title printed as output, then a line typed or echoed with the marker: one option alone is not the menu.
        XCTAssertNil(ClaudeSessionOwner.accountQuestion(screen: "Continue this session as x?\n\n❯ Continue with the fix"))
        // Printed above Claude Code's input box: words, not the question in place of the box.
        let box = "\n" + String(repeating: "─", count: 40) + "\n❯ \n" + String(repeating: "─", count: 40)
        XCTAssertFalse(ClaudeSessionOwner.accountQuestionShown(screen: continueAs + box))
        XCTAssertTrue(ClaudeSessionOwner.accountQuestionShown(screen: continueAs))
        // A narrow pane wraps the body over many rows.
        let wrapped = "Continue this session as someone@example.com (Team)?\n" + String(repeating: "wrapped body\n", count: 14)
            + "  1. Continue\n  2. Continue, and don't ask\n  again for x\n  3. Change login\n❯ 4. Exit Claude Code"
        XCTAssertEqual(ClaudeSessionOwner.accountQuestion(screen: wrapped), .continueAs)
        XCTAssertEqual(ClaudeSessionOwner.accountQuestion(screen: wrapped.replacingOccurrences(of: "as someone", with: "as\nsomeone")), .continueAs)
        // Another dialog's "Continue" under another title.
        XCTAssertNil(ClaudeSessionOwner.accountQuestion(screen: "Resume this conversation?\n❯ 1. Continue"))
    }

    private func record(_ id: String, text: String = "hi") -> String {
        let object: [String: Any] = ["type": "user", "sessionId": id, "message": ["content": text]]
        return String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
    }

    private let original = "11111111-1111-4111-8111-111111111111"
    private let copy = "22222222-2222-4222-8222-222222222222"
    private let quoted = "33333333-3333-4333-8333-333333333333"

    func testSourceIDsParseRecordsNotText() {
        let lines = [record(original), record(copy, text: "see \"sessionId\":\"\(quoted)\""), record(copy)]
        let ids = ClaudeSessionCopy.sourceIDs(transcript: Data(lines.joined(separator: "\n").utf8), own: copy)
        XCTAssertEqual(ids, [original])
    }

    func testSourceIDsFromAFileWithALargeFirstRecordAndACutOffEnd() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-lineage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("\(copy).jsonl").path
        let big = record(original, text: String(repeating: "x", count: 70 * 1024))
        try (big + "\n" + record(copy) + "\n{\"sessionId\":\"" + quoted).write(toFile: path, atomically: true, encoding: .utf8)
        XCTAssertEqual(ClaudeSessionCopy.sourceIDs(path: path), [original])
        XCTAssertNil(ClaudeSessionCopy.sourceIDs(path: dir.appendingPathComponent("missing.jsonl").path))
        // Only the first records are read.
        XCTAssertEqual(ClaudeSessionCopy.sourceIDs(path: path, maxRecords: 0), [])
    }

    func testLineageKeepsTheRootWhenTrimming() {
        var lineage = ["root"]
        for n in 1...12 { lineage = SessionLineage.appending("c\(n)", to: lineage) }
        XCTAssertEqual(lineage.count, SessionLineage.limit)
        XCTAssertEqual(lineage.first, "root")
        XCTAssertEqual(lineage.last, "c12")
        XCTAssertEqual(SessionLineage.appending("c12", to: lineage), lineage)
        // Two and three switches: a copy of a copy carries an id of the lineage.
        XCTAssertTrue(SessionLineage.continues(["root", "c1"], sourceIDs: ["c1"]))
        XCTAssertFalse(SessionLineage.continues(["root", "c1"], sourceIDs: ["x"]))
    }
}
