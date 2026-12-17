import Foundation
import XCTest
@testable import CmdsCore

/// What a resumed session is told (#440): continue, and create its scheduled jobs again.
final class ResumeNoteTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_500_000)
    private func at(_ secondsAgo: TimeInterval) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return iso.string(from: now.addingTimeInterval(-secondsAgo))
    }
    private func use(_ id: String, _ name: String, _ input: String, ago: TimeInterval = 3600) -> Substring {
        Substring(#"{"type":"assistant","timestamp":"\#(at(ago))","message":{"content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]}}"#)
    }
    private func result(_ id: String, _ text: String, ago: TimeInterval = 3600) -> Substring {
        Substring(#"{"type":"user","timestamp":"\#(at(ago))","message":{"content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"\#(text)"}]}}"#)
    }

    func testActiveJobs() {
        let lines = [
            use("t1", "CronCreate", #"{"cron":"3-58/5 * * * *","prompt":"run PROCESS.md"}"#),
            result("t1", "Scheduled recurring job 89b1ef41 (3-58/5 * * * *). Session-only (not written to disk, dies when Claude exits)."),
            use("t2", "CronCreate", #"{"cron":"0 9 * * *","prompt":"daily report"}"#),
            result("t2", "Scheduled recurring job e2374620 (0 9 * * *). Session-only (not written to disk)."),
            use("t3", "CronDelete", #"{"id":"e2374620"}"#),
            use("t4", "CronCreate", #"{"cron":"0 * * * *","prompt":"old","recurring":true}"#, ago: 8 * 86400),
            result("t4", "Scheduled recurring job aaaa1111 (0 * * * *). Session-only.", ago: 8 * 86400),
            use("t5", "CronCreate", #"{"cron":"*/10 * * * *","prompt":"kept on disk","durable":true}"#),
            result("t5", "Scheduled recurring job bbbb2222 (*/10 * * * *). Written to disk."),
            use("t6", "ScheduleWakeup", #"{"delaySeconds":600,"prompt":"<<autonomous-loop-dynamic>>"}"#, ago: 300),
        ]
        let jobs = ResumeNote.jobs(transcriptLines: lines, now: now)
        XCTAssertEqual(jobs, [ResumeNote.Job(kind: .cron("3-58/5 * * * *"), prompt: "run PROCESS.md", id: "89b1ef41"),
                              ResumeNote.Job(kind: .loop, prompt: "<<autonomous-loop-dynamic>>", dueAt: now.addingTimeInterval(300))],
                       "cancelled, expired and durable jobs are left out")
        let again = lines + [use("t8", "CronCreate", #"{"cron":"3-58/5 * * * *","prompt":"run PROCESS.md"}"#, ago: 600),
                             result("t8", "Scheduled recurring job 99cc8800 (3-58/5 * * * *). Session-only.", ago: 600)]
        XCTAssertEqual(ResumeNote.jobs(transcriptLines: again, now: now).filter { $0.kind != .loop }.count, 1,
                       "made again after an earlier restart: once")
        let stopped = lines + [use("t7", "ScheduleWakeup", #"{"stop":true}"#, ago: 60)]
        XCTAssertFalse(ResumeNote.jobs(transcriptLines: stopped, now: now).contains { $0.kind == .loop }, "the loop was stopped")
    }

    func testPrompts() throws {
        XCTAssertNil(ResumeNote.prompt(reason: .restart, cutOff: false, jobs: []), "an idle session: nothing to say")
        let restart = try XCTUnwrap(ResumeNote.prompt(reason: .restart, cutOff: true, jobs: []))
        XCTAssertEqual(restart, "cmds was restarted while you were working. Continue where you left off.")
        let jobs = [ResumeNote.Job(kind: .cron("3-58/5 * * * *"), prompt: "run\nPROCESS.md"), ResumeNote.Job(kind: .loop, prompt: "")]
        let withJobs = try XCTUnwrap(ResumeNote.prompt(reason: .accountSwitch(from: "work", to: "spare"), cutOff: false, jobs: jobs))
        XCTAssertTrue(withJobs.hasPrefix("cmds moved this session to the Claude account “spare” because “work” hit its limit."), withJobs)
        XCTAssertTrue(withJobs.contains("`3-58/5 * * * *`: “run PROCESS.md”"), withJobs)
        XCTAssertTrue(withJobs.contains("ScheduleWakeup"))
        XCTAssertTrue(withJobs.contains("cmds schedule from-session --apply"), withJobs)
        XCTAssertFalse(withJobs.contains("\n"), "one line")
        XCTAssertNotNil(ResumeNote.prompt(reason: .restart, cutOff: false, jobs: jobs), "idle, but its jobs are gone")
        // After a switch the session may be Claude Code's copy, which may or may not carry the jobs (#858).
        XCTAssertTrue(withJobs.contains("Run CronList first and create with CronCreate only the ones that are missing."), withJobs)
        let restartJobs = try XCTUnwrap(ResumeNote.prompt(reason: .restart, cutOff: true, jobs: jobs))
        XCTAssertTrue(restartJobs.contains("create them again with CronCreate as before"), "a restart ended the process: unchanged")
        XCTAssertFalse(restartJobs.contains("CronList first"))
    }

    private func userText(_ text: String, ago: TimeInterval) -> Substring {
        let json = String(decoding: try! JSONSerialization.data(withJSONObject: ["type": "user", "timestamp": at(ago),
                                                                             "message": ["content": text]]), as: UTF8.self)
        return Substring(json)
    }

    /// One-time jobs and background commands that die with the process (#980).
    func testOneTimeJobsAndBackgroundWaits() throws {
        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let due = now.addingTimeInterval(5 * 3600)
        let once = Substring(#"{"type":"user","timestamp":"\#(at(3000))","toolUseResult":{"id":"03a47474","recurring":false,"nextFireAt":\#(Int(due.timeIntervalSince1970 * 1000))},"message":{"content":[{"type":"tool_result","tool_use_id":"o1","content":"Scheduled one-shot task 03a47474 (7 9 18 12 *). Next run: Dec 18 9:07am. Session-only (not written to disk, dies when Claude exits). It will fire once then auto-delete."}]}}"#)
        let fired = Substring(#"{"type":"user","timestamp":"\#(at(9000))","toolUseResult":{"id":"0bb00000","recurring":false,"nextFireAt":\#(Int((now.timeIntervalSince1970 - 100) * 1000))},"message":{"content":[{"type":"tool_result","tool_use_id":"o2","content":"Scheduled one-shot task 0bb00000 (1 1 1 1 *). Session-only."}]}}"#)
        let target = ISO8601DateFormatter.string(from: now.addingTimeInterval(6 * 3600), timeZone: tokyo,
                                                 formatOptions: [.withFullDate, .withSpaceBetweenDateAndTime, .withTime, .withColonSeparatorInTime])
        let waitUntil = "now=$(date +%s); target=$(TZ=Asia/Tokyo date -j -f '%Y-%m-%d %H:%M:%S' \"\(target)\" +%s); sleep $((target-now)); echo done"
        func bash(_ id: String, _ command: String, ago: TimeInterval) -> Substring {
            let input = String(decoding: try! JSONSerialization.data(withJSONObject: ["command": command, "run_in_background": true]), as: UTF8.self)
            return use(id, "Bash", input, ago: ago)
        }
        let lines: [Substring] = [
            use("o2", "CronCreate", #"{"cron":"1 1 1 1 *","prompt":"already fired","recurring":false}"#, ago: 9000),
            fired,
            bash("b0", "sleep 900", ago: 7200),
            result("b0", "Command running in background with ID: before0. Output is being written to: x", ago: 7200),
            userText("cmds was restarted while you were working. Continue where you left off.", ago: 5000),
            use("o1", "CronCreate", #"{"cron":"7 9 18 12 *","prompt":"publish the article","recurring":false}"#, ago: 3000),
            once,
            bash("b1", "sleep 1200 && echo ok", ago: 600),
            result("b1", "Command running in background with ID: bsleep1. Output is being written to: x", ago: 600),
            bash("b2", waitUntil, ago: 500),
            result("b2", "Command running in background with ID: bwait22. Output is being written to: x", ago: 500),
            bash("b3", "while ! curl -s localhost:3000; do sleep 5; done", ago: 400),
            result("b3", "Command running in background with ID: bpoll33. Output is being written to: x", ago: 400),
            bash("b4", "make build", ago: 300),
            result("b4", "Command running in background with ID: bdone44. Output is being written to: x", ago: 300),
            userText("<task-notification>\n<task-id>bdone44</task-id>\n<status>completed</status>\n</task-notification>", ago: 100),
            bash("b6", "npm run build", ago: 250),
            result("b6", "Command running in background with ID: bqueue6. Output is being written to: x", ago: 250),
            Substring(#"{"type":"queue-operation","operation":"enqueue","timestamp":"\#(at(90))","content":"<task-notification>\n<task-id>bqueue6</task-id>\n<status>completed</status>\n</task-notification>"}"#),
            bash("b7", "sleep 4000", ago: 120),
            result("b7", "Command running in background with ID: bkill77. Output is being written to: x", ago: 120),
            Substring(#"{"type":"queue-operation","operation":"enqueue","timestamp":"\#(at(60))","content":"<task-notification>\n<task-id>bkill77</task-id>\n<status>killed</status>\n<summary>Background command was stopped</summary>\n</task-notification>"}"#),
            bash("b5", "sleep 3000", ago: 200),
            result("b5", "Command running in background with ID: bstop55. Output is being written to: x", ago: 200),
            use("s5", "TaskStop", #"{"task_id":"bstop55"}"#, ago: 150),
        ]
        let jobs = ResumeNote.jobs(transcriptLines: lines, now: now, timeZone: tokyo)
        XCTAssertEqual(jobs.map(\.id), ["03a47474", "bsleep1", "bwait22", "bpoll33", "bkill77"],
                       "fired, finished, stopped and pre-restart ones are left out; one killed by Claude Code's quit stays")
        XCTAssertEqual(jobs[0].kind, .once("7 9 18 12 *"))
        XCTAssertEqual(jobs[0].dueAt, Date(timeIntervalSince1970: (due.timeIntervalSince1970 * 1000).rounded(.down) / 1000))
        XCTAssertEqual(jobs[1].dueAt, now.addingTimeInterval(600), "sleep 1200 started 600 s ago")
        XCTAssertEqual(jobs[2].dueAt.map { Int($0.timeIntervalSince1970) }, Int(now.timeIntervalSince1970) + 6 * 3600,
                       "the literal time, in its TZ")
        XCTAssertNil(jobs[3].dueAt, "a polling loop has no end time")
        XCTAssertEqual(jobs.map { $0.restorable(now: now) }, [true, true, true, false, true])

        var restored = jobs
        restored[0].restored = true
        restored[1].restored = true
        let note = try XCTUnwrap(ResumeNote.prompt(reason: .restart, cutOff: false, jobs: restored, now: now, timeZone: tokyo))
        XCTAssertTrue(note.contains("cmds will wake you in its own schedules"), note)
        XCTAssertTrue(note.contains("the one-time job `7 9 18 12 *` (“publish the article”)"), note)
        XCTAssertTrue(note.contains("do not start those again"), note)
        XCTAssertTrue(note.contains("These ended with the old process: the background command `now=$(date"), note)
        XCTAssertTrue(note.contains("cmds schedule add --name NAME --at"), note)
        XCTAssertFalse(note.contains("\n"))
        let line = restored[1].wakeLine(timeZone: tokyo)
        XCTAssertTrue(line.hasPrefix("cmds: it is the time your background wait `sleep 1200 && echo ok` was for ("), line)

        var late = jobs[1]
        late.dueAt = now.addingTimeInterval(-60)
        let passed = try XCTUnwrap(ResumeNote.prompt(reason: .restart, cutOff: false, jobs: [late], now: now, timeZone: tokyo))
        XCTAssertTrue(passed.contains("their time has passed"), passed)
    }

    func testWaitEnd() {
        let start = now
        XCTAssertEqual(ResumeNote.waitEnd("sleep 90", startedAt: start), start.addingTimeInterval(90))
        XCTAssertEqual(ResumeNote.waitEnd("cd x; sleep 2h; make", startedAt: start), start.addingTimeInterval(7200))
        XCTAssertNil(ResumeNote.waitEnd("sleep 30", startedAt: start), "under a minute: not a wake-up")
        XCTAssertNil(ResumeNote.waitEnd("for i in 1 2; do sleep 600; done", startedAt: start), "a loop")
        XCTAssertNil(ResumeNote.waitEnd("sleep 60; sleep 60", startedAt: start), "two sleeps")
        XCTAssertNil(ResumeNote.waitEnd("make test", startedAt: start))
        XCTAssertNil(ResumeNote.waitEnd("deep_sleep 600", startedAt: start))
    }

    /// Against a real transcript when one is named (CMDS_TRANSCRIPT), read only; skipped otherwise.
    func testRealTranscript() throws {
        guard let path = ProcessInfo.processInfo.environment["CMDS_TRANSCRIPT"] else { throw XCTSkip("set CMDS_TRANSCRIPT") }
        let started = Date()
        let lines = ResumeNote.jobLines(path: path)
        let jobs = ResumeNote.jobs(transcriptLines: lines, now: Date())
        print("REAL: \(lines.count) lines in \(Date().timeIntervalSince(started)) s; jobs: \(jobs)")
    }
}
