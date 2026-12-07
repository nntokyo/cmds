import XCTest
@testable import CmdsCore

/// Quiet times (#243 P2): a camera on, or the quiet hours, keep the assistant silent.
final class AssistantQuietTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()

    private func at(_ hour: Int, _ minute: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: hour, minute: minute))!
    }

    func testCameraFirstThenHours() {
        let quiet = AssistantQuiet(whileCamera: true, hours: AssistantQuiet.defaultHours)
        XCTAssertEqual(quiet.reason(cameraInUse: true, now: at(12, 0), calendar: calendar), .camera)
        XCTAssertEqual(quiet.reason(cameraInUse: true, now: at(23, 0), calendar: calendar), .camera)
        XCTAssertEqual(quiet.reason(cameraInUse: false, now: at(23, 0), calendar: calendar), .hours)
        XCTAssertEqual(quiet.reason(cameraInUse: false, now: at(6, 59), calendar: calendar), .hours)
        XCTAssertNil(quiet.reason(cameraInUse: false, now: at(7, 0), calendar: calendar))
        XCTAssertNil(quiet.reason(cameraInUse: false, now: at(21, 59), calendar: calendar))
    }

    func testSettingsOff() {
        let off = AssistantQuiet(whileCamera: false, hours: nil)
        XCTAssertNil(off.reason(cameraInUse: true, now: at(23, 0), calendar: calendar))
        // Hours within one day, and equal start and end (never quiet).
        XCTAssertTrue(AssistantQuiet.within((start: 13 * 60, end: 14 * 60), minute: 13 * 60 + 30))
        XCTAssertFalse(AssistantQuiet.within((start: 13 * 60, end: 14 * 60), minute: 14 * 60))
        XCTAssertFalse(AssistantQuiet.within((start: 600, end: 600), minute: 600))
    }

    func testSilencingAnAnswerBeingWritten() {
        // A quiet time begins while the first sentence is spoken: the answer stays open for more (said muted) and
        // ends at close, once.
        var utterances = AssistantUtterances<String>()
        let number = utterances.start("done", open: true)
        XCTAssertNil(utterances.silence())
        XCTAssertNil(utterances.ended(number), "a late cancel of the stopped part ends nothing")
        XCTAssertEqual(utterances.add(), number)
        XCTAssertNil(utterances.ended(number))
        XCTAssertEqual(utterances.close(), "done")
        // Silencing a closed utterance ends it at once.
        let closed = utterances.start("closed")
        XCTAssertEqual(utterances.silence(), "closed")
        XCTAssertNil(utterances.ended(closed))
    }

    func testClock() {
        XCTAssertEqual(AssistantQuiet.clock(22 * 60), "22:00")
        XCTAssertEqual(AssistantQuiet.clock(7 * 60 + 5), "07:05")
        XCTAssertEqual(AssistantQuiet.minute(fromClock: "22:00"), 1320)
        XCTAssertEqual(AssistantQuiet.minute(fromClock: "07:05:00"), 425)
        for bad in ["24:00", "7:00", "ab:cd", "", "12:60", "１２:００"] {
            XCTAssertNil(AssistantQuiet.minute(fromClock: bad), bad)
        }
    }
}
