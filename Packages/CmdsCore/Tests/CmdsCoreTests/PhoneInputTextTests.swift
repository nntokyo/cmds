import XCTest
@testable import CmdsCore

final class PhoneInputTextTests: XCTestCase {
    func testMultiLineTextIsOnePaste() {
        XCTAssertEqual(PhoneInputText.multiLinePaste("1. one\n2. two\r\n3.\tthree\r"), "1. one\n2. two\n3.\tthree\n")
    }

    func testSingleLineIsTyped() {
        XCTAssertNil(PhoneInputText.multiLinePaste("ls -la"))
    }

    func testKeysStayKeys() {
        XCTAssertNil(PhoneInputText.multiLinePaste("\u{1b}[A\n"))
        XCTAssertNil(PhoneInputText.multiLinePaste("a\nb\u{03}"))
    }
}
