import XCTest
@testable import cmds_cli

/// `--every` for `cmds roadmap` / `cmds team map` (#852 phase 3).
final class MapRepeatTests: XCTestCase {
    private struct Boom: Error {}

    /// A fake clock that sleeping moves forward.
    private final class Clock {
        var now = Date(timeIntervalSince1970: 1_000_000)
        var slept: [TimeInterval] = []
    }

    private func repeater(_ clock: Clock, seconds: Int = 600, runs: Int, lines: inout [String]) -> CLI.Repeater {
        var r = CLI.Repeater(seconds: seconds)
        r.now = { clock.now }
        r.sleep = { clock.slept.append($0); clock.now = clock.now.addingTimeInterval($0) }
        r.runs = runs
        return r
    }

    func testRunsOnAWallClockWithoutDrift() throws {
        let clock = Clock()
        var lines: [String] = []
        var r = repeater(clock, runs: 3, lines: &lines)
        r.report = { lines.append($0) }
        var starts: [Date] = []
        try r.run {
            starts.append(clock.now)
            clock.now = clock.now.addingTimeInterval(45)  // a slow gh call
        }
        XCTAssertEqual(starts.map { $0.timeIntervalSince1970 - 1_000_000 }, [0, 600, 1200])
        XCTAssertTrue(clock.slept.allSatisfy { $0 <= 30 })
        XCTAssertEqual(lines.count, 3)
    }

    /// The Mac slept past the deadline: the next run comes at once, not a whole interval later.
    func testRunsOnWakingAfterTheDeadline() throws {
        let clock = Clock()
        var lines: [String] = []
        var r = repeater(clock, runs: 2, lines: &lines)
        r.report = { _ in }
        r.sleep = { _ in clock.now = clock.now.addingTimeInterval(5_000) }  // one nap spans the lid closed
        var starts: [Date] = []
        try r.run { starts.append(clock.now) }
        XCTAssertEqual(starts.map { $0.timeIntervalSince1970 - 1_000_000 }, [0, 5_000])
    }

    func testFirstFailureEndsLaterOnesAreReported() throws {
        let clock = Clock()
        var lines: [String] = []
        var r = repeater(clock, runs: 3, lines: &lines)
        r.report = { _ in }
        XCTAssertThrowsError(try r.run { throw Boom() })
        var errors: [String] = []
        r.reportError = { errors.append($0) }
        var count = 0
        try r.run {
            count += 1
            if count == 2 { throw CLIError.failure("gh failed") }
        }
        XCTAssertEqual(count, 3)
        XCTAssertEqual(errors.count, 1)
        XCTAssertTrue(errors[0].hasSuffix(" gh failed"), errors[0])
    }

    /// Wrong `--every` values are usage errors before anything runs (no gh, no app).
    func testOptionsAreChecked() {
        let out = ["--out", NSTemporaryDirectory() + "cmds-map-every-\(UUID().uuidString).md"]
        XCTAssertEqual(CLI.main(["roadmap", "--every", "59"] + out, environment: [:]), 2)
        XCTAssertEqual(CLI.main(["roadmap", "--every", "abc"] + out, environment: [:]), 2)
        XCTAssertEqual(CLI.main(["team", "map", "--every", "86401"] + out, environment: [:]), 2)
        XCTAssertEqual(CLI.main(["team", "map", "--every", "600"], environment: [:]), 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: out[1]))
    }
}
