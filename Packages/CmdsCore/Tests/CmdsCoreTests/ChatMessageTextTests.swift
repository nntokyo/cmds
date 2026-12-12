import XCTest
@testable import CmdsCore

final class ChatMessageTextTests: XCTestCase {
    func testPlainTextStays() {
        XCTAssertEqual(ChatMessageText.pasteable("テストを直して"), "テストを直して")
        XCTAssertEqual(ChatMessageText.pasteable("a\tb"), "a\tb")
    }

    func testNothingToSend() {
        XCTAssertNil(ChatMessageText.pasteable(""))
        XCTAssertNil(ChatMessageText.pasteable(" \n\t\r\n "))
        XCTAssertNil(ChatMessageText.pasteable("\u{1B}\u{03}"))
    }

    func testLineBreaksAreKeptAndNormalized() {
        XCTAssertEqual(ChatMessageText.pasteable("one\r\ntwo\rthree\nfour"), "one\ntwo\nthree\nfour")
        XCTAssertEqual(ChatMessageText.pasteable("one\u{2028}two\u{85}three"), "one\ntwo\nthree")
        XCTAssertEqual(ChatMessageText.pasteable("\n  \nfirst  \n\n\n  second  \n\n"), "first  \n\n\n  second")
    }

    /// Keys a terminal would act on never reach it: Esc (also the end of a bracketed paste), Ctrl+C, Ctrl+D, C1 CSI.
    func testControlCharactersAreDropped() {
        XCTAssertEqual(ChatMessageText.pasteable("safe\u{1B}[201~\u{03}rm -rf\u{04}\u{7F}"), "safe[201~rm -rf")
        XCTAssertEqual(ChatMessageText.pasteable("a\u{9B}201~b\u{0}c"), "a201~bc")
    }
}
