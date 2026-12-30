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

    func testCutsBetweenWholeCharacters() {
        let family = "👨‍👩‍👧‍👦"
        XCTAssertEqual(fitted("app", family + family + family, 8), "app – \(family)…")
        XCTAssertEqual(fitted("か\u{3099}き\u{3099}く\u{3099}", "", 2), "か\u{3099}…")
        XCTAssertEqual(fitted("作業　中です", "", 4), "作業…")  // a full-width space
    }

    func testTheTitleKeepsAThirdOfTheWindow() {
        // The narrowest window with a wide sidebar: a long title is not pushed out by buttons that fit. The formula only: the
        // buttons that are always there may need more than this and leave the title less.
        let room = TitleBarRoom(window: 640, start: 356, margin: 16, centred: false)
        XCTAssertEqual(room.forButtons(title: 900), 640 - 356 - 640.0 / 3 - 16, accuracy: 0.001)
        XCTAssertEqual(room.forTitle(buttons: room.forButtons(title: 900)), 640.0 / 3, accuracy: 0.001)
        // A short one takes only what it needs.
        XCTAssertEqual(room.forButtons(title: 60), 208)
        XCTAssertEqual(room.forTitle(buttons: 208), 60)
    }

    func testTheLongestThatFits() {
        let command = String(repeating: "abcdefghij", count: 30)
        for room in 9...280 { XCTAssertEqual(fitted("app", command, Double(room)).count, room, "\(room)") }
    }

    /// Before macOS 27 the title is in the middle of the window: the buttons must not reach it there either.
    func testCentredTitleKeepsClearOfTheButtons() {
        // Short title, wide room beside the sidebar: 528 pt of buttons would cover the title at 400 to 500.
        XCTAssertEqual(TitleBarRoom(window: 900, start: 256, margin: 16, centred: false).forButtons(title: 100), 528)
        XCTAssertEqual(TitleBarRoom(window: 900, start: 256, margin: 16, centred: true).forButtons(title: 100), 384)
        for window in stride(from: 640.0, through: 2000, by: 40) {
            for start in [90.0, 256, 356] {
                let room = TitleBarRoom(window: window, start: start, margin: 16, centred: true)
                for title in stride(from: 20.0, through: 1500, by: 40) {
                    let buttons = max(0, room.forButtons(title: title))
                    let shown = min(title, room.forTitle(buttons: buttons))
                    XCTAssertLessThanOrEqual((window + shown) / 2, window - buttons - 16 + 0.001, "centred: \(window) \(start) \(title)")
                    XCTAssertLessThanOrEqual(start + shown, window - buttons - 16 + 0.001, "beside: \(window) \(start) \(title)")
                }
            }
        }
    }
}
