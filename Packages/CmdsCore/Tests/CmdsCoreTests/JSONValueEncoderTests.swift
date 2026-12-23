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

    func testWorkspacesAndSchedules() throws {
        let panes = (1...2).map { PaneInfo(id: "p\($0)", kind: .terminal, title: "é \($0)", focused: $0 == 1, attention: false) }
        assertSame([WorkspaceInfo(id: "w1", title: "a", selected: true, attention: false, panes: panes)])
        let draft = ScheduleDraft(name: "again", trigger: .once(at: Date(timeIntervalSinceReferenceDate: 788_000_000.123)),
                                  action: .continueSession(ContinueSession(sessionID: "6f1c2d3e", cwd: "/tmp/app")))
        assertSame([Schedule(id: "s00000001", draft: draft, origin: .api(pane: "p3"), createdAt: Date())])
    }

    func testEveryNumberTypeAsAField() {
        struct Numbers: Encodable {
            var i = Int.min, i8 = Int8.min, i16 = Int16.min, i32 = Int32.min, i64 = Int64.min
            var u = UInt.max, u8 = UInt8.max, u16 = UInt16.max, u32 = UInt32.max, u64 = UInt64.max
            var float: Float = 0.1, double = 0.1, yes = true
        }
        assertSame(Numbers()); assertSame([Numbers()])
        assertSame(Numbers(float: .nan)); assertSame(Numbers(double: .infinity))
        assertSame([Int.max]); assertSame([Int16.max]); assertSame([UInt.max]); assertSame([UInt32.max])
    }

    func testSingleValueContainers() {
        struct Single: Encodable {
            var write: (inout SingleValueEncodingContainer) throws -> Void
            func encode(to encoder: Encoder) throws {
                var container = encoder.singleValueContainer()
                try write(&container)
            }
        }
        struct Nothing: Encodable { func encode(to encoder: Encoder) {} }
        for single in [Single { try $0.encode(true) }, .init { try $0.encode(3) }, .init { try $0.encode(UInt(4)) },
                       .init { try $0.encode(Int16(5)) }, .init { try $0.encode(UInt32(6)) }, .init { try $0.encode("x") },
                       .init { try $0.encodeNil() }, .init { try $0.encode([1]) }, .init { try $0.encode(Nothing()) }] {
            assertSame(single); assertSame([single]); assertSame(["a": single])
        }
    }

    func testContainersAskedForAgainOrLeftEmpty() {
        struct Again: Encodable {
            enum Keys: String, CodingKey { case a, b, c, d }
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: Keys.self)
                var first = c.nestedContainer(keyedBy: Keys.self, forKey: .a)
                try first.encode(1, forKey: .a)
                var second = c.nestedContainer(keyedBy: Keys.self, forKey: .a)
                try second.encode(2, forKey: .b)
                _ = c.nestedContainer(keyedBy: Keys.self, forKey: .b)
                _ = c.nestedUnkeyedContainer(forKey: .c)
                _ = c.superEncoder(forKey: .d)
            }
        }
        struct List: Encodable {
            func encode(to encoder: Encoder) throws {
                var first = encoder.unkeyedContainer()
                try first.encode(1)
                var second = encoder.unkeyedContainer()
                try second.encode(2)
                try first.encode(3)
                _ = second.superEncoder()
            }
        }
        assertSame(Again()); assertSame(List()); assertSame(["x": List()])
    }

    func testAnErrorSaysWhere() {
        struct Row: Encodable { var value = Double.nan }
        XCTAssertThrowsError(try JSONValueEncoder.encode(["rows": [Row()]])) { error in
            guard case EncodingError.invalidValue(_, let context) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(context.codingPath.map(\.stringValue), ["rows", "Index 0", "value"])
        }
    }
}
