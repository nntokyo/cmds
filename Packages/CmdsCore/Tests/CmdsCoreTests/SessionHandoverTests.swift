import XCTest
@testable import CmdsCore

final class SessionHandoverTests: XCTestCase {
    private let words = SessionHandover.Words(intro: "Goes on.", prompts: "Asked", answer: "Answer", todos: "Left", place: "Where", files: "Changed")

    private func user(_ text: String) -> String { #"{"type":"user","message":{"role":"user","content":"\#(text)"}}"# }
    private func assistant(_ block: String) -> String { #"{"type":"assistant","message":{"role":"assistant","content":[\#(block)]}}"# }
    private func said(_ text: String) -> String { assistant(#"{"type":"text","text":"\#(text)"}"#) }

    func testTakesTheEndOfTheConversation() {
        let handover = SessionHandover(transcriptLines: [
            user("one"), said("first"), user("two"), user("three"),
            assistant(#"{"type":"tool_use","id":"t","name":"Bash","input":{"command":"cat secret-file"}}"#),
            #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":"OUTPUT OF A COMMAND"}]}}"#,
            assistant(#"{"type":"tool_use","id":"u","name":"TodoWrite","input":{"todos":[{"content":"done thing","status":"completed"},{"content":"open thing","status":"in_progress"}]}}"#),
            said("last answer"), user("four"), said("You've hit your weekly limit · resets 3pm"),
        ])
        XCTAssertEqual(handover.prompts, ["two", "three", "four"])
        XCTAssertEqual(handover.answer, "last answer")
        XCTAssertEqual(handover.todos, ["open thing"])
        let text = handover.text(words).text
        XCTAssertFalse(text.contains("OUTPUT"))
        XCTAssertFalse(text.contains("secret-file"))
    }

    func testToDosOneByOne() {
        let handover = SessionHandover(transcriptLines: [
            assistant(#"{"type":"tool_use","id":"a","name":"TaskCreate","input":{"subject":"first"}}"#),
            assistant(#"{"type":"tool_use","id":"b","name":"TaskCreate","input":{"subject":"second"}}"#),
            assistant(#"{"type":"tool_use","id":"c","name":"TaskUpdate","input":{"taskId":"1","status":"completed"}}"#),
        ])
        XCTAssertEqual(handover.todos, ["second"])

        // From the middle of a record: the numbers are in the answers.
        func answered(_ id: String, _ number: Int) -> String {
            #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"Task #\#(number) created successfully: x"}]}}"#
        }
        let lines = [
            assistant(#"{"type":"tool_use","id":"a","name":"TaskCreate","input":{"subject":"seventh"}}"#), answered("a", 7),
            assistant(#"{"type":"tool_use","id":"b","name":"TaskCreate","input":{"subject":"eighth"}}"#), answered("b", 8),
            assistant(#"{"type":"tool_use","id":"c","name":"TaskUpdate","input":{"taskId":"7","status":"completed"}}"#),
            assistant(#"{"type":"tool_use","id":"d","name":"TaskUpdate","input":{"taskId":"1","status":"completed"}}"#),
        ]
        XCTAssertEqual(SessionHandover(transcriptLines: lines, isWhole: false).todos, ["eighth"])
        XCTAssertEqual(SessionHandover(transcriptLines: [lines[0]], isWhole: false).todos, [], "which one it is, is not known")
    }

    func testMasks() {
        for (text, wanted) in [
            ("mail taro.yamada@example.co.jp now", "mail [REDACTED] now"),
            ("clone git@github.com:o/r", "clone git@github.com:o/r"),
            ("install left-pad@1.3.0", "install left-pad@1.3.0"),
            ("DATABASE_URL=postgres://h/db ok", "DATABASE_URL=[REDACTED]"),
            ("with DATABASE_URL=postgres://h/db ok", "with DATABASE_URL=[REDACTED] ok"),
            ("a\nMAIL_FROM_NAME=Taro Yamada\nb", "a\nMAIL_FROM_NAME=[REDACTED]\nb"),
            ("API_KEY=Taro Yamada", "API_KEY=[REDACTED]"),
            ("- db_host=10.0.0.5", "- db_host=[REDACTED]"),
            ("> 2. x", "> 2. x"),
            ("2. DB_USER=a b", "2. DB_USER=[REDACTED]"),
            ("API key: abc-1234, then", "API key: [REDACTED], then"),
            ("the access key is in the safe", "the access key is in the safe"),
            ("A == B", "A == B"),
            ("export PORT=\"80 80\"", "export PORT=[REDACTED]"),
            ("a\nregion = tokyo\nb", "a\nregion = [REDACTED]\nb"),
            ("if a == b, A == B and x=1 here", "if a == b, A == B and x=1 here"),
            ("ghp_abcdefghijklmnopqrstuvwxyz0123456789", "[REDACTED]"),
            // Right behind Japanese, without a space. In two pieces, so that no scan takes them for real ones.
            ("キーはAKIA" + "ABCDEFGHIJKLMNOPです", "キーは[REDACTED]です"),
            ("鍵はsk-ant-" + "api03-abcdefghijklmnopqrstです", "鍵は[REDACTED]です"),
            ("中身はxoxb-" + "1234567890-abcdefです", "中身は[REDACTED]です"),
            ("決済はsk_live_" + "abcdefghijklmnop1234を使う", "決済は[REDACTED]を使う"),
            ("接続先はhttps://user:hunter2@host/db", "接続先はhttps://user:[REDACTED]@host/db"),
            ("redis://:hunter2@host", "redis://:[REDACTED]@host"),
            ("ヘッダはBearer abcdefghijkl1234", "ヘッダはBearer [REDACTED]"),
            ("設定はDATABASE_URL=postgres://h/db", "設定はDATABASE_URL=[REDACTED]"),
            ("連絡はtaro@example.co.jpへ", "連絡は[REDACTED]へ"),
            ("パスワード: hunter2 です", "パスワード: [REDACTED]"),
            ("パスワードは hunter2 です", "パスワードは [REDACTED] です"),
            ("\"pass\": \"hunter2\"", "\"pass\": [REDACTED]"),
            ("DB_PASS: hunter2", "DB_PASS: [REDACTED]"),
            ("password=correct horse battery\nnext", "password=[REDACTED]\nnext"),
            ("the compass: north", "the compass: north"),
            ("userPassword: correct horse", "userPassword: [REDACTED]"),
            ("Tests passed: 812, failed: 3", "Tests passed: 812, failed: 3"),
            ("PASS: 40 / FAIL: 2", "PASS: 40 / FAIL: 2"),
            ("secretary: ask Bob", "secretary: ask Bob"),
            ("トークンは節約して進めてください", "トークンは節約して進めてください"),
            ("パスワードは画面で入力してください", "パスワードは画面で入力してください"),
            ("https://b.example/x?X-Amz-Signature=0a1b2c&n=1", "https://b.example/x?X-Amz-Signature=[REDACTED]&n=1"),
            ("-----BEGIN PGP PRIVATE KEY BLOCK-----\nabc\n-----END PGP PRIVATE KEY BLOCK-----", "[REDACTED]"),
        ] { XCTAssertEqual(SessionHandover.masked(text), wanted) }
        var handover = SessionHandover()
        handover.prompts = ["to a@example.com and API_KEY=abc"]
        handover.changedFiles = ["b@example.com.txt"]
        XCTAssertEqual(handover.text(words).masked, 3)
    }

    /// A key at the place where a long text is cut is masked whole.
    func testStaysShortAndMasksBeforeItCuts() {
        var handover = SessionHandover()
        let key = "ghp_abcdefghijklmnopqrstuvwxyz0123456789"
        handover.prompts = (0..<5).map { _ in String(repeating: "あ", count: 320) + " \(key) " + String(repeating: "い", count: 5000) }
        handover.answer = String(repeating: "x y ", count: 50_000)
        handover.todos = Array(repeating: String(repeating: "t", count: 500), count: 100)
        handover.changedFiles = (0..<300).map { "folder/\($0)" + String(repeating: "n", count: 200) }
        handover.folder = String(repeating: "f", count: 5000)
        let text = handover.text(words).text
        XCTAssertLessThanOrEqual(text.count, SessionHandover.maxCharacters)
        XCTAssertFalse(text.contains("ghp_"))
        XCTAssertTrue(text.contains("- … 290"), "the last part is still there")
        XCTAssertLessThanOrEqual(text.utf8.count, ScheduleLimits.maxPromptBytes, "cmds types no longer prompt")
    }

    /// A key across the place where a very long text is cut must not be left in halves; and empty lines must not make it slow.
    func testMasksALongText() {
        let key = "ghp_" + "abcdefghijklmnopqrstuvwxyz0123456789"
        for place in [95_990, 99_985, 100_000] {
            var handover = SessionHandover()
            handover.prompts = [String(repeating: "word ", count: place / 5) + key + String(repeating: " word", count: 2_000)]
            XCTAssertFalse(handover.text(words).text.contains("ghp_"), "\(place)")
        }
        let start = Date()
        _ = SessionHandover.masked(String(repeating: "\n", count: 50_000) + String(repeating: "a-", count: 20_000))
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }

    func testReadsGit() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("handover-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func git(_ arguments: String...) throws { XCTAssertTrue(try Git.run(["-c", "user.name=t", "-c", "user.email=t@t"] + arguments, in: folder.path).succeeded) }
        try git("init", "-b", "work")
        for name in ["old name.txt", "b.txt"] { try Data("same text\n\(name)".utf8).write(to: folder.appendingPathComponent(name)) }
        try git("add", "-A")
        try git("commit", "-m", "x")
        try git("mv", "old name.txt", "new name.txt")
        try Data("other".utf8).write(to: folder.appendingPathComponent("b.txt"))
        var handover = SessionHandover()
        handover.readGit(in: folder.path)
        XCTAssertEqual(handover.branch, "work")
        XCTAssertEqual(handover.changedFiles.sorted(), ["b.txt", "new name.txt"])
    }

    func testReadsOnlyTheEndOfALongRecord() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("handover-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let filler = user(String(repeating: "x", count: 1_000_000))
        try Data((Array(repeating: filler, count: 18) + [user("last")]).joined(separator: "\n").utf8).write(to: url)
        XCTAssertEqual(SessionHandover(transcriptPath: url.path).prompts.last, "last")
        XCTAssertEqual(SessionHandover(transcriptPath: "/nowhere"), SessionHandover())
    }
}
