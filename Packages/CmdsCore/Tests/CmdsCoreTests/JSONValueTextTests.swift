import XCTest
@testable import CmdsCore

/// The socket's answers written without `JSONEncoder` (#1155) read back as what that encoder's text reads back as.
final class JSONValueTextTests: XCTestCase {
    private struct Other<T: Encodable>: Encodable {  // not `JSONTextWritable`: goes through `JSONEncoder`
        let value: T
        func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
    }

    private func check<T: Codable>(_ message: T, file: StaticString = #filePath, line: UInt = #line) throws {
        let text = try JSONLineBuffer.encodeLine(message), reference = try JSONLineBuffer.encodeLine(Other(value: message))
        XCTAssertEqual(text.last, 0x0A, file: file, line: line)
        XCTAssertEqual(text.filter { $0 == 0x0A }.count, 1, "one line", file: file, line: line)
        XCTAssertEqual(try JSONDecoder().decode(JSONValue.self, from: text), try JSONDecoder().decode(JSONValue.self, from: reference),
                       file: file, line: line)
        XCTAssertEqual(text.count, reference.count, String(decoding: text, as: UTF8.self) + String(decoding: reference, as: UTF8.self),
                       file: file, line: line)
    }

    func testStrings() throws {
        let control = String(String.UnicodeScalarView((0..<0x20).compactMap(Unicode.Scalar.init)))
        for string in ["", "plain", "a \"quoted\" \\ path/with/slashes", "line\nline\r\n\ttab", "\u{7f}\u{2028}\u{0}", "日本語 👩‍👩‍👧 é",
                       "\"", "\\", "end\n"] {
            try check(RPCResponse(id: 1, result: .string(string)))
            try check(RPCResponse(id: 1, result: .object([string: .string(string)])))
        }
        let line = try JSONLineBuffer.encodeLine(RPCResponse(id: 1, result: .string(control)))
        XCTAssertEqual(try JSONDecoder().decode(RPCResponse.self, from: line).result?.stringValue, control)
        XCTAssertEqual(line.filter { $0 < 0x20 }.count, 1, "only the newline at the end")
        let bridged = NSString(string: "bridged 日本 \"x\"") as String
        try check(RPCResponse(id: 1, result: .string(bridged)))
    }

    func testNumbers() throws {
        for number in [0, -0.0, 1, -1, 0.1, -2.5, 1e-7, 1e15, 9_007_199_254_740_991, 9_007_199_254_740_993, 1e16, 1e21, 1.7e308, 5e-324,
                       1_798_097_885.123, Double(Int64.max), Double(Int64.min)] {
            let line = try JSONLineBuffer.encodeLine(RPCResponse(id: 1, result: .number(number)))
            let back = try XCTUnwrap(JSONDecoder().decode(RPCResponse.self, from: line).result?.doubleValue)
            XCTAssertEqual(back.bitPattern, number.bitPattern, "\(number)")
            try check(RPCResponse(id: 1, result: .number(number)))  // as long as JSONEncoder's: no ".0"
        }
        XCTAssertEqual(String(decoding: try JSONLineBuffer.encodeLine(RPCResponse(id: 7, result: 42)), as: UTF8.self),
                       "{\"id\":7,\"result\":42}\n")
        for number in [Double.nan, .infinity, -.infinity] {
            XCTAssertThrowsError(try JSONLineBuffer.encodeLine(RPCResponse(id: 1, result: [.number(number)])))
        }
    }

    /// A field added to one of these must be written as well.
    func testEveryFieldIsWritten() throws {
        func fields(_ message: Any) -> Set<String> { Set(Mirror(reflecting: message).children.compactMap(\.label)) }
        func keys(_ value: JSONValue?) -> Set<String> {
            if case .object(let object)? = value { Set(object.keys) } else { [] }
        }
        func written<T: Encodable>(_ message: T) throws -> JSONValue {
            try JSONDecoder().decode(JSONValue.self, from: JSONLineBuffer.encodeLine(message))
        }
        let response = RPCResponse(id: 1, result: 1, error: .notFound("x")), event = RPCEvent(event: "e", params: 1)
        XCTAssertEqual(try keys(written(response)), fields(response))
        XCTAssertEqual(try keys(written(response)["error"]), fields(RPCError.notFound("x")))
        XCTAssertEqual(try keys(written(event)), fields(event))
    }

    func testMessages() throws {
        let nested: JSONValue = ["empty": [:], "none": .null, "list": [], "deep": [["a": [1, 2.5, true, false, .null, "x"]], []]]
        try check(RPCResponse(id: 1, result: nested))
        try check(RPCResponse(id: 2))
        try check(RPCResponse(id: -3, error: .notFound("no pane \"x\"\n")))
        try check(RPCEvent(event: "workspaces.changed", params: ["workspaces": nested]))
        try check(RPCEvent(event: "notification"))
    }
}
