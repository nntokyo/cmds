import XCTest
@testable import CmdsCore

final class PreviewTextTests: XCTestCase {
    private let japanese = "日本語のメモ：設定を確認する。ｶﾀｶﾅ\n"

    func testUTF8StaysAsItIs() {
        let decoded = PreviewText.decode(Data(japanese.utf8))
        XCTAssertEqual(decoded, .init(text: japanese, encoding: nil))
    }

    func testJapaneseEncodingsAreRecognised() throws {
        for (encoding, name) in [(String.Encoding.shiftJIS, "Shift_JIS"), (.japaneseEUC, "EUC-JP"), (.iso2022JP, "ISO-2022-JP")] {
            let data = try XCTUnwrap(japanese.data(using: encoding), name)
            XCTAssertEqual(PreviewText.decode(data), .init(text: japanese, encoding: name), "#919: \(name)")
            XCTAssertTrue(PreviewText.looksLikeText(sample: data), name)
        }
    }

    func testUTF16WithByteOrderMark() throws {
        let data = try XCTUnwrap("a = 1\n日本\n".data(using: .utf16))
        XCTAssertEqual(PreviewText.decode(data), .init(text: "a = 1\n日本\n", encoding: "UTF-16"))
        XCTAssertTrue(PreviewText.looksLikeText(sample: data), "NUL bytes, but a byte order mark")
    }

    func testACutCharacterAtTheEndOfAFirstPart() throws {
        let sjis = try XCTUnwrap(japanese.data(using: .shiftJIS))
        let cut = sjis.prefix(5) // 日本 and the lead byte of の
        XCTAssertEqual(PreviewText.decode(cut, truncated: true).encoding, "Shift_JIS")
        XCTAssertEqual(PreviewText.decode(Data(japanese.utf8).prefix(4), truncated: true), .init(text: "日", encoding: nil))
    }

    func testBinaryIsNotText() {
        XCTAssertFalse(PreviewText.looksLikeText(sample: Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01])))
        XCTAssertFalse(PreviewText.looksLikeText(sample: Data((0..<256).map { UInt8($0) }.filter { $0 != 0 })),
                       "random high bytes are not Japanese text")
        XCTAssertTrue(PreviewText.looksLikeText(sample: Data()))
    }
}

final class PreviewTextReviewTests: XCTestCase {
    func testLatin1IsNotTakenForJapanese() {
        for latin1: [UInt8] in [Array("cafe ".utf8) + [0xE9, 0x33], Array("na".utf8) + [0xEF] + Array("ve".utf8),
                                Array("x ".utf8) + [0xB0, 0x43], [0x31, 0xB5, 0x73], Array("price ".utf8) + [0xA3, 0x35]] {
            XCTAssertNil(PreviewText.decode(Data(latin1)).encoding, "#919 review: \(latin1)")
        }
    }

    func testAJapaneseFileCutWhileBeingWritten() throws {
        let text = "ログ：処理を開始しました。完了。\n"
        for (encoding, name) in [(String.Encoding.shiftJIS, "Shift_JIS"), (.japaneseEUC, "EUC-JP")] {
            let data = try XCTUnwrap(text.data(using: encoding))
            for cut in 1..<data.count - 4 {
                XCTAssertEqual(PreviewText.decode(data.prefix(data.count - cut)).encoding, name, "\(name) cut \(cut)")
            }
        }
    }

    func testUTF16WithoutByteOrderMarkIsNotLabelled() throws {
        let data = try XCTUnwrap("hello 日本\n".data(using: .utf16LittleEndian))
        XCTAssertNil(PreviewText.decode(data).encoding)
    }

    func testShiftJISWithColourCodes() throws {
        var data = Data([0x1B, 0x5B, 0x33, 0x32, 0x6D]) // ESC [32m
        data += try XCTUnwrap("成功しました\n".data(using: .shiftJIS))
        XCTAssertEqual(PreviewText.decode(data).encoding, "Shift_JIS")
    }
}
