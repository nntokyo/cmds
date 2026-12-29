import XCTest
@testable import CmdsCore

/// Short stalls of the main thread and their record (#1353).
final class MainThreadStallsTests: XCTestCase {
    private func ms(_ milliseconds: Double) -> UInt64 { UInt64(milliseconds * 1_000_000) + 1_000 }
    private let around = MainThreadStalls.Surroundings(inFront: true, agents: 12, load: 5.13)

    func testOnlyAStallFromHalfASecondCounts() {
        var clock = MainThreadStalls.Clock()
        XCTAssertNil(clock.begin(at: ms(0)))
        XCTAssertNil(clock.end(at: ms(400)))
        // Waiting for something to do is no stall, however long.
        XCTAssertNil(clock.begin(at: ms(60_000)))
        XCTAssertEqual(clock.end(at: ms(60_600))?.duration ?? 0, 0.6, accuracy: 0.001)
        // Going round without a wait: each pass by itself.
        XCTAssertNil(clock.begin(at: ms(70_000)))
        XCTAssertNil(clock.begin(at: ms(70_300)))
        XCTAssertNil(clock.begin(at: ms(70_600)))
        XCTAssertEqual(clock.begin(at: ms(76_600))?.duration ?? 0, 6, accuracy: 0.001)
        XCTAssertNil(clock.end(at: ms(76_700)))
        XCTAssertNil(clock.end(at: ms(99_000)))
    }

    func testTheStallNamesTheWorkThatTookLongest() {
        var clock = MainThreadStalls.Clock()
        func name(_ stall: MainThreadStalls.Stall?) -> String? { stall?.work.map { "\($0)" } }
        _ = clock.begin(at: ms(0))
        clock.workBegan("outer", at: ms(10))
        clock.workBegan("inner", at: ms(20))
        clock.workEnded(at: ms(720))
        clock.workEnded(at: ms(800))
        XCTAssertEqual(name(clock.end(at: ms(810))), "inner")
        // Named work that does not explain it is not blamed, nor that of the pass before.
        _ = clock.begin(at: ms(1_000))
        clock.workBegan("small", at: ms(1_000))
        clock.workEnded(at: ms(1_100))
        let unknown = clock.end(at: ms(1_900))
        XCTAssertNotNil(unknown)
        XCTAssertNil(name(unknown))
        // Work that shows a dialog runs the loop itself: the wait in it is not counted, what goes on is.
        _ = clock.begin(at: ms(2_000))
        clock.workBegan("dialog", at: ms(2_000))
        XCTAssertNil(clock.end(at: ms(2_010)))
        _ = clock.begin(at: ms(90_000))
        XCTAssertEqual(name(clock.end(at: ms(90_700))), "dialog")
        clock.workEnded(at: ms(90_800))
        // An end without a beginning is left alone.
        clock.workEnded(at: ms(90_900))
    }

    func testADialogOfCmdsForAPersonIsNoStall() {
        var clock = MainThreadStalls.Clock()
        _ = clock.begin(at: ms(0))
        clock.workBegan("dialog", at: ms(0))
        clock.waitedForPerson(until: ms(29_800))
        clock.workEnded(at: ms(29_900))
        XCTAssertNil(clock.end(at: ms(30_000)))
        // A real stall after it is told, without the time in the dialog.
        _ = clock.begin(at: ms(30_000))
        clock.waitedForPerson(until: ms(40_000))
        XCTAssertEqual(clock.end(at: ms(40_600))?.duration ?? 0, 0.6, accuracy: 0.001)
        _ = clock.begin(at: ms(31_000))
        XCTAssertNotNil(clock.end(at: ms(32_000)), "only that pass")
    }

    /// The record has the time, numbers and names written in the code; a client's method, with a path in it, does not get in.
    func testNothingPrivateGetsIntoTheRecord() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        for method in ["pane./Users/me/secret plan", "/Users/me/secret plan", "secret", "", "browser.secret plan"] {
            let line = MainThreadStalls.logLine(.init(duration: 0.64, work: MainThreadStalls.apiWork(method)), startedAt: date, around)
            XCTAssertFalse(line.contains("secret"), line)
            XCTAssertFalse(line.contains("/Users"), line)
        }
        let line = MainThreadStalls.logLine(.init(duration: 0.64, work: "session.save"), startedAt: date, around)
        XCTAssertNotNil(line.range(of: #"^[0-9T:+Z-]+\t0\.6 s\tsession\.save\tfront\tagents 12\tload 5\.1\n$"#, options: .regularExpression), line)
        XCTAssertEqual("\(MainThreadStalls.apiWork("browser.open"))", "api.browser")
        for name in ["close", "export", "focus", "list", "move", "new_tab", "open_file", "read_text", "reconnect", "send_text",
                     "split", "swap", "tag", "wait_command"] {
            XCTAssertEqual("\(MainThreadStalls.apiWork("pane.\(name)"))", "api.pane.\(name)")
        }
        XCTAssertEqual("\(MainThreadStalls.apiWork("pane.read_text /Users/me"))", "api.pane")
        XCTAssertTrue(MainThreadStalls.logLine(.init(duration: 1, work: nil), startedAt: date, .init(inFront: false, agents: 0, load: 0))
            .hasSuffix("\t1.0 s\t-\tbehind\tagents 0\tload 0.0\n"))
    }

    func testTheHour() throws {
        let start = Date(timeIntervalSinceReferenceDate: 3600 * 100)
        var hour = MainThreadStalls.Hour(at: start.addingTimeInterval(1234))
        XCTAssertEqual(hour.start, start)
        XCTAssertFalse(hour.isOver(at: start.addingTimeInterval(3599)))
        XCTAssertTrue(hour.isOver(at: start.addingTimeInterval(3600)))
        XCTAssertNil(hour.logLine(around), "never in front")
        hour.add(front: 1800)
        hour.add(.init(duration: 0.6, work: nil), inFront: true)
        hour.add(.init(duration: 2.44, work: nil), inFront: true)
        hour.add(.init(duration: 9, work: nil), inFront: false)
        let line = try XCTUnwrap(hour.logLine(around))
        XCTAssertTrue(line.hasSuffix("\thour\tfront 1800 s\tstalls 2\tof 2 s and more 1\tlongest 2.4 s\tagents 12\tload 5.1\n"), line)
    }

    func testTheLogStaysSmall() throws {
        let line = "2026-12-26T16:20:01+09:00\t0.6 s\t-\n"
        let log = Data((String(repeating: line, count: 40) + "last\n").utf8)
        XCTAssertNil(MainThreadStalls.trimmed(log, max: log.count))
        let kept = String(decoding: try XCTUnwrap(MainThreadStalls.trimmed(log, max: 400)), as: UTF8.self)
        XCTAssertLessThanOrEqual(kept.utf8.count, 300)
        XCTAssertTrue(kept.hasPrefix("2026-") && kept.hasSuffix("last\n"), "whole lines, the newest")
        XCTAssertEqual(MainThreadStalls.trimmed(Data(repeating: 65, count: 100), max: 10), Data(), "one endless line")
    }
}
