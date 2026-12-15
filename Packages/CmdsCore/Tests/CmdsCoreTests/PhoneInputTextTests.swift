import XCTest
@testable import CmdsCore

final class PhoneInputTextTests: XCTestCase {
    func testMultiLineTextIsOnePaste() {
        let split = PhoneInputText.multiLinePaste("1. one\n2. two\r\n3.\tthree\r")
        XCTAssertEqual(split?.paste, "1. one\n2. two\n3.\tthree")
        XCTAssertEqual(split?.keys, "\r")
        XCTAssertEqual(PhoneInputText.multiLinePaste("a\nb")?.keys, "")
    }

    func testSingleLineIsTyped() {
        XCTAssertNil(PhoneInputText.multiLinePaste("ls -la"))
        XCTAssertNil(PhoneInputText.multiLinePaste("\n"))  // the keyboard's Return stays Return
        XCTAssertNil(PhoneInputText.multiLinePaste("ls\r\n"))
    }

    func testKeysStayKeys() {
        XCTAssertNil(PhoneInputText.multiLinePaste("\u{1b}[A\n"))
        XCTAssertNil(PhoneInputText.multiLinePaste("a\nb\u{03}"))
    }
}
