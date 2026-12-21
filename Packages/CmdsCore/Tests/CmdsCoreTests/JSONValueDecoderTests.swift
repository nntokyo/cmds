import XCTest
@testable import CmdsCore

/// `JSONValueDecoder` gives what `JSONValue.decode` (encode to JSON, decode with `JSONDecoder`) gives (#1165).
final class JSONValueDecoderTests: XCTestCase {
    private func parsed(_ json: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
    }

    /// Both ways give the same value, or both fail.
    private func assertSame<T: Decodable & Equatable>(_ type: T.Type, _ value: JSONValue,
                                                      file: StaticString = #filePath, line: UInt = #line) {
        let old = try? value.decode(type)
        let new = try? JSONValueDecoder.decode(type, from: value)
        XCTAssertEqual(old, new, "\(value)", file: file, line: line)
    }

    private let report = #"""
    {"agent":"claude","model":"Opus \"4\" \\ \u00e9 \n✳","effort":7,"sessionID":"0b8f-ab",
     "contextUsedPercent":"53.25",
     "contextTokens":527000.0,"contextWindow":1000000,"contextOver200k":"yes","costUSD":117.99,"sessionDurationMs":1.5,
     "apiDurationMs":null,"linesAdded":"17","linesRemoved":-3,"cacheHitRatio":0.98,"cacheWarm":1,
     "inputTokens":9007199254740991,"outputTokens":1e3,"reasoningTokens":"x","plan":"max","updatedAt":788000000.25,
     "stale":false,"unknown":{"nested":[1,2.5,null,{"deep":"\t"}],"flag":true},
     "limits":[{"id":"five_hour","usedPercent":40,"resetsAt":1793258595},{"id":"seven_day","usedPercent":"12.5",
       "resetsAt":"2026-11-02T00:00:00Z","windowMinutes":10080},{"id":"bad"},null,7,
       {"id":"spend","usedPercent":24,"usedUSD":12,"limitUSD":50,"period":"monthly","extra":{"a":null}}],
     "turnError":{"kind":"exit","exitCode":2,"line":"a \"quoted\" line"},
     "steps":[{"tool":"Edit","target":"main.swift","at":1793258595123},{"tool":""},{"tool":3,"target":null},
       {"tool":"Bash","at":"2026-11-02T00:00:00.5Z"}]}
    """#

    func testAgentUsageMatchesTheEncodedRoundTrip() throws {
        let value = try parsed(report)
        let new = try JSONValueDecoder.decode(AgentUsage.self, from: value)
        XCTAssertEqual(new, try value.decode(AgentUsage.self))
        XCTAssertEqual(new.limits.map(\.id), ["five_hour", "seven_day", "spend"])
        XCTAssertEqual(new.steps?.count, 3)
        XCTAssertEqual(new.turnError?.exitCode, 2)
        XCTAssertEqual(new.contextOver200k, true)
        // What the CLI sends: an `AgentUsage` turned into a `JSONValue`.
        let sent = try JSONValue.from(new)
        XCTAssertEqual(try JSONValueDecoder.decode(AgentUsage.self, from: sent), try sent.decode(AgentUsage.self))
    }

    func testAgentUsageWithFieldsOfTheWrongShape() throws {
        // A turn error whose exit code is not whole, an unknown kind, steps that are not a list, no agent.
        let variants = [
            #"{"agent":"claude","turnError":{"kind":"exit","exitCode":1.5}}"#,
            #"{"agent":"nobody","turnError":{"kind":"later"},"steps":{"tool":"Edit"}}"#,
            #"{"limits":"none","updatedAt":"yesterday","steps":null,"turnError":null}"#,
            #"{"agent":null,"limits":[{"usedPercent":true}],"steps":[null,{"tool":{"a":1}}]}"#,
        ]
        for json in variants {
            let value = try parsed(json)
            var old = try value.decode(AgentUsage.self)
            var new = try JSONValueDecoder.decode(AgentUsage.self, from: value)
            // No `updatedAt` (or an unreadable one) means now: the two decodes run at different moments.
            if value["updatedAt"]?.doubleValue == nil { (old.updatedAt, new.updatedAt) = (.distantPast, .distantPast) }
            XCTAssertEqual(new, old, json)
        }
        XCTAssertThrowsError(try JSONValueDecoder.decode(AgentUsage.self, from: .array([])))
        XCTAssertThrowsError(try JSONValueDecoder.decode(AgentUsage.self, from: .null))
    }

    func testScalarsFollowJSONDecoder() throws {
        let values: [JSONValue] = [.null, .bool(true), .bool(false), .number(0), .number(1), .number(-1), .number(1.5),
                                   .number(3e9), .number(-0.0), .number(1e300), .number(255), .number(256),
                                   .string(""), .string("1"), .string("true"), .string("aGk="),
                                   .string("https://example.com/a?b=1"), .array([.number(1)]), .object(["a": .null])]
        for value in values {
            assertSame(Bool.self, value)
            assertSame(String.self, value)
            assertSame(Double.self, value)
            assertSame(Float.self, value)
            assertSame(Int.self, value)
            assertSame(Int32.self, value)
            assertSame(UInt8.self, value)
            assertSame(UInt64.self, value)
            assertSame(Date.self, value)
            assertSame(Data.self, value)
            assertSame(URL.self, value)
            assertSame(JSONValue.self, value)
            assertSame(Bool?.self, value)
            assertSame([Int].self, value)
            assertSame([String: Double?].self, value)
        }
    }

    func testNestedContainersAndMissingKeys() throws {
        struct Shape: Codable, Equatable {
            var name: String
            var size: Int?
            var tags: [String]
            var inner: [String: [Int?]]?
        }
        let shapes = [
            #"{"name":"a","tags":["x","y\u0000"],"inner":{"k":[1,null,3]},"extra":[{}]}"#,
            #"{"name":"a","size":null,"tags":[]}"#,
            #"{"name":"a","tags":["x",1]}"#,
            #"{"tags":[]}"#,
            #"{"name":"a","size":2.5,"tags":[]}"#,
            #"{"name":"a","tags":[],"inner":{"k":"no"}}"#,
        ]
        for json in shapes { assertSame(Shape.self, try parsed(json)) }
        assertSame([Shape].self, try parsed("[" + shapes.joined(separator: ",") + "]"))
    }
}
