import XCTest
@testable import CmdsCore

final class TitleBarTextTests: XCTestCase {
    /// Every character is one wide.
    private func fitted(_ title: String, _ subtitle: String, _ room: Double) -> String {
        let text = TitleBarText(title: title, subtitle: subtitle).fitted(room: room) { Double($0.count) }
        return text.line
    }

    func testWhatFitsStaysAsItIs() {
        XCTAssertEqual(fitted("app", "make test", 15), "app – make test")
        XCTAssertEqual(fitted("app", "", 3), "app")
    }

    func testTheSubtitleGivesWayFirst() {
        XCTAssertEqual(fitted("app", "make test", 14), "app – make te…")
        XCTAssertEqual(fitted("app", "make test", 8), "app – m…")
        XCTAssertEqual(fitted("app", "make test", 7), "app")
    }

    func testNoSpaceBeforeTheDots() {
        XCTAssertEqual(fitted("app", "make test", 12), "app – make…")
    }

    func testThenTheTitle() {
        XCTAssertEqual(fitted("my-app", "make test", 5), "my-a…")
        XCTAssertEqual(fitted("my-app", "", 5), "my-a…")
    }

    func testWithoutRoomTheDotsStay() {
        XCTAssertEqual(fitted("my-app", "make test", 1), "…")
        XCTAssertEqual(fitted("my-app", "make test", -40), "…")
    }

    func testTheLongestThatFits() {
        let command = String(repeating: "abcdefghij", count: 30)
        for room in 9...280 { XCTAssertEqual(fitted("app", command, Double(room)).count, room, "\(room)") }
    }
}
