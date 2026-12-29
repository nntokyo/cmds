import XCTest
@testable import CmdsCore

final class ResumeWatchTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testAFolderQuestionIsToldOnceAndItsEndOffersTheSessionAgain() {
        var watch = ResumeWatch(typedAt: start)
        func look(_ at: TimeInterval, _ front: PaneForeground = .agent, question: Bool = true, reported: Bool = false) -> ResumeWatch.Step {
            watch.look(reported: reported, foreground: front, trustQuestion: question, now: start + at)
        }
        XCTAssertEqual(look(0.5, .shell, question: false), .wait(1), "not started yet")
        XCTAssertEqual(look(2), .wait(1))
        XCTAssertEqual(look(4), .wait(1), "a schedule's run may answer it")
        XCTAssertEqual(look(7), .tellQuestion)
        XCTAssertEqual(look(8), .wait(1), "told once")
        XCTAssertEqual(look(600), .wait(5))
        XCTAssertEqual(look(601, .unknown), .wait(5), "macOS did not tell what runs there")
        XCTAssertEqual(look(602, .shell, question: false), .ended)
    }

    func testAResumeThatWorksOrFailsAtOnce() {
        var watch = ResumeWatch(typedAt: start)
        XCTAssertEqual(watch.look(reported: false, foreground: .agent, trustQuestion: false, now: start + 1), .wait(1))
        XCTAssertEqual(watch.look(reported: true, foreground: .agent, trustQuestion: false, now: start + 3), .done)
        var failed = ResumeWatch(typedAt: start)
        XCTAssertEqual(failed.look(reported: false, foreground: .shell, trustQuestion: false, now: start + 1), .wait(1))
        XCTAssertEqual(failed.look(reported: false, foreground: .shell, trustQuestion: false, now: start + 19), .wait(1), "a slow shell")
        XCTAssertEqual(failed.look(reported: false, foreground: .shell, trustQuestion: false, now: start + 20), .ended)
        XCTAssertEqual(ResumeWatch(typedAt: start).ended(at: start + 3600), .done, "it has an end")
        XCTAssertEqual(ResumeWatch(typedAt: start).ended(at: start - 1), .done, "the clock was set back")
    }

    /// A question left open for a minute: the silent Claude Code is the session's own (cmds used to forget the session then).
    func testASilentResumeAtAQuestionKeepsItsSession() {
        func asks(_ id: String, _ resumed: (String, Date)?, after: TimeInterval, asked: TimeInterval?) -> Bool {
            ResumeWatch.asks(for: id, resumed: resumed, processStarted: start + after, askedAt: asked.map { start + $0 }, now: start + 1_000)
        }
        XCTAssertTrue(asks("a", ("a", start), after: 0.4, asked: 1_000))
        XCTAssertTrue(asks("a", ("a", start), after: 25, asked: 1_000), "a slow shell")
        XCTAssertTrue(asks("a", ("a", start), after: 1, asked: 990), "just answered, its first report is on the way")
        XCTAssertFalse(asks("a", ("a", start), after: 1, asked: 900), "answered long ago, and it does not report")
        XCTAssertFalse(asks("a", ("a", start), after: 1, asked: nil), "it never asked: it runs without reporting")
        XCTAssertFalse(asks("a", ("a", start), after: 600, asked: 1_000), "started by hand later")
        XCTAssertFalse(asks("a", ("a", start), after: -60, asked: 1_000), "was there before")
        XCTAssertFalse(asks("a", ("b", start), after: 1, asked: 1_000), "another session")
        XCTAssertFalse(asks("a", nil, after: 1, asked: 1_000), "nothing was typed")
    }

    /// Claude Code asks for the home folder at every start: a session started there is resumed where it worked last.
    func testASessionStartedInTheHomeFolderIsResumedWhereItWorkedLast() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath().path
        defer { try? FileManager.default.removeItem(atPath: home) }
        let id = "0f0e0d0c-1111-4222-8333-444455556666", projects = home + "/.claude/projects/-home", work = home + "/work"
        try FileManager.default.createDirectory(atPath: projects, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        func write(_ folders: [String]) throws {
            let lines = folders.map { #"{"type":"user","cwd":"\#($0)","message":{"content":"x"}}"# } + [#"{"type":"summary"}"#]
            try (lines.joined(separator: "\n") + "\n").write(toFile: projects + "/\(id).jsonl", atomically: true, encoding: .utf8)
        }
        func typed(_ cwd: String?) -> String? {
            AgentResume.typedCommand(for: AgentSession(agent: .claude, sessionID: id, cwd: cwd, lastSeen: start), home: home)
        }
        try write([home, work, home])
        XCTAssertEqual(typed(home), "cd '\(work)' && claude --resume \(id)", "the last folder that is not the home folder")
        XCTAssertEqual(typed("~"), "cd '\(work)' && claude --resume \(id)")
        XCTAssertEqual(typed(home + "/"), "cd '\(work)' && claude --resume \(id)")
        XCTAssertEqual(typed(work), "cd '\(work)' && claude --resume \(id)")
        try write([home, work, home + "/gone"])
        XCTAssertEqual(typed(home), "cd '\(work)' && claude --resume \(id)", "a folder that is no more is passed over")
        try write([home, home + "/gone"])
        XCTAssertEqual(typed(home), "cd '\(home)' && claude --resume \(id)")
        try write([home])
        XCTAssertEqual(typed(home), "cd '\(home)' && claude --resume \(id)")
    }
}

private extension ResumeWatch {
    func ended(at now: Date) -> Step { var watch = self; return watch.look(reported: false, foreground: .agent, trustQuestion: false, now: now) }
}
