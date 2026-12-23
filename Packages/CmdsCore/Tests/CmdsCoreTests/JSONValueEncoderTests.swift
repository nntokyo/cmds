import XCTest
@testable import CmdsCore

/// `JSONValueEncoder` gives what encoding to JSON text and decoding that as a `JSONValue` gives (#1223).
final class JSONValueEncoderTests: XCTestCase {
    private func throughText<T: Encodable>(_ value: T) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
    }

    /// Both ways give the same value, or both fail.
    private func assertSame<T: Encodable>(_ value: T, file: StaticString = #filePath, line: UInt = #line) {
        let old = try? throughText(value), new = try? JSONValueEncoder.encode(value)
        XCTAssertEqual(old, new, "\(value)", file: file, line: line)
    }

    func testScalars() {
        for value in [0, 1.5, -0.0, 1e300, 5e-324, 0.1, 1_793_258_595.123, .infinity, .nan] as [Double] {
            assertSame(value); assertSame([value]); assertSame(["a": value]); assertSame(Date(timeIntervalSinceReferenceDate: value))
        }
        for value in [0, 0.1, 1.1, 16_777_217, -3.4e38, .infinity] as [Float] { assertSame(value); assertSame([value]); assertSame(["a": value]) }
        assertSame(Int.max); assertSame(Int.min); assertSame(9_007_199_254_740_993); assertSame([Int64.max]); assertSame(UInt64.max)
        assertSame([Int8.min]); assertSame([UInt8.max]); assertSame(["a": Int32.min]); assertSame(["a": UInt16.max])
        for value in ["", "é\u{0}\n\"\\/✳ 👩‍👩‍👧", "e\u{301}"] { assertSame(value); assertSame([value: value]) }
        assertSame(true); assertSame([false]); assertSame(Data([0, 1, 255])); assertSame(["d": Data()])
        assertSame(URL(string: "https://example.com/a?b=1#c")!); assertSame(URL(fileURLWithPath: "/tmp/a b"))
        assertSame(URL(string: "x", relativeTo: URL(string: "https://example.com/")!)!)
        assertSame(Decimal(string: "12345678901234567890.125")!); assertSame([Decimal(string: "0.1")!])
        assertSame(UUID()); assertSame(Date())
    }

    func testCollectionsAndOptionals() {
        assertSame([Int]()); assertSame([String: Int]()); assertSame(Int?.none); assertSame([1, nil, 3]); assertSame(["a": Int?.none])
        assertSame([1: "a", 2: "b"]); assertSame([[1], []]); assertSame(["a": ["b": [true]]]); assertSame(Set(["one"]))
        assertSame(1 ..< 5); assertSame(CGRect(x: 1, y: 2.5, width: 3, height: 4))
        enum Colour: String, Codable, CodingKeyRepresentable { case red }
        assertSame([Colour.red]); assertSame([Colour.red: 1])
        struct Pair: Hashable, Codable { var a = 1 }
        assertSame([Pair(): "x"])
    }

    func testJSONValuePassesAsItIs() {
        let value: JSONValue = ["a": [1, 2.5, nil, "x", ["b": true]], "e": [:], "l": []]
        assertSame(value); assertSame([value]); assertSame(["v": value]); assertSame(JSONValue.null)
        assertSame(JSONValue.array([.object(["n": .number(.nan)])]))
    }

    func testOptionalAndCustomShapes() {
        struct Shape: Encodable {
            var name = "a"
            var size: Int?
            var date: Date? = Date(timeIntervalSinceReferenceDate: 5.25)
            var inner: [String: [Double?]]? = ["k": [1, nil]]
            var link: URL? = URL(string: "https://example.com")
            var small: Float = 0.1
        }
        enum Choice: Codable { case none, some(Int, label: String) }
        struct Nothing: Encodable { func encode(to encoder: Encoder) {} }
        struct Holder: Encodable { var nothing = Nothing() }
        assertSame(Shape()); assertSame([Shape(size: 3, date: nil)])
        assertSame(Choice.none); assertSame([Choice.some(1, label: "x")])
        assertSame(Nothing()); assertSame([Nothing()]); assertSame(Holder())
    }

    func testNestedContainersAndSuperEncoders() {
        class Base: Encodable { var base = 1 }
        final class Derived: Base {
            enum Keys: String, CodingKey { case own, nested, list, again }
            override func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: Keys.self)
                var nested = c.nestedContainer(keyedBy: Keys.self, forKey: .nested)
                var list = c.nestedUnkeyedContainer(forKey: .list)
                try super.encode(to: c.superEncoder())
                try c.encode("x", forKey: .own)
                // Written into after the outer container went on, and a key written twice.
                try nested.encode(2, forKey: .own)
                try list.encode(1)
                var deep = list.nestedContainer(keyedBy: Keys.self)
                var row = list.nestedUnkeyedContainer()
                try deep.encodeNil(forKey: .own)
                try row.encodeNil()
                try super.encode(to: list.superEncoder())
                try super.encode(to: c.superEncoder(forKey: .again))
                try c.encode("y", forKey: .own)
                // The same container asked for again.
                var second = encoder.container(keyedBy: Keys.self)
                try second.encode(true, forKey: .again)
            }
        }
        assertSame(Derived()); assertSame([Derived()])
    }

    /// What the API answers with.
    func testAgentUsage() throws {
        let json = #"{"agent":"claude","model":"Opus","contextUsedPercent":53.25,"costUSD":117.99,"updatedAt":788000000.25,"limits":[{"id":"five_hour","usedPercent":40,"resetsAt":1793258595}],"steps":[{"tool":"Edit","target":"main.swift","at":1793258595123}]}"#
        let usage = try JSONDecoder().decode(AgentUsage.self, from: Data(json.utf8))
        XCTAssertEqual(usage.limits.count, 1)
        assertSame(usage); assertSame([usage, usage])
    }

    /// Prints how long both ways take (no assertion: the machine may be busy).
    func testTimeOfBothWays() throws {
        let json = #"{"agent":"claude","model":"Opus","contextUsedPercent":53.25,"costUSD":117.99,"updatedAt":788000000.25,"limits":[{"id":"five_hour","usedPercent":40,"resetsAt":1793258595}]}"#
        let list = Array(repeating: try JSONDecoder().decode(AgentUsage.self, from: Data(json.utf8)), count: 20)
        func time(_ work: () throws -> Void) rethrows -> Double {
            let start = clock(); for _ in 0..<50 { try work() }
            return Double(clock() - start) / Double(CLOCKS_PER_SEC) * 1000 / 50
        }
        let old = try time { _ = try throughText(list) }, new = try time { _ = try JSONValueEncoder.encode(list) }
        print(String(format: "JSONValue of 20 agents: %.3f ms through text, %.3f ms directly", old, new))
    }
}
