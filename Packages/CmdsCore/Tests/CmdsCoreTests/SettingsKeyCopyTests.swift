import XCTest
@testable import CmdsCore

final class SettingsKeyCopyTests: XCTestCase {
    private var root: String!
    private let fm = FileManager.default
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        root = (NSTemporaryDirectory() as NSString).appendingPathComponent("settings-copy-\(UUID().uuidString)")
        try fm.createDirectory(atPath: root + "/a", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: root + "/b", withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? fm.removeItem(atPath: root) }

    private func write(_ relative: String, _ text: String) throws {
        try Data(text.utf8).write(to: URL(fileURLWithPath: root + "/" + relative))
    }

    private func json(_ relative: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: root + "/" + relative))) as? [String: Any])
    }

    func testDifferencesNameKeysOnly() throws {
        try write("a/settings.json", #"{"model":"opus","permissions":{"allow":["x"]},"statusLine":{"a":1},"theme":"dark"}"#)
        try write("b/settings.json", #"{"model":"sonnet","statusLine":{"b":2},"theme":"dark","only":true}"#)
        let diffs = try SettingsKeyCopy.differences(source: root + "/a", target: root + "/b")
        XCTAssertEqual(diffs.map(\.key), ["model", "only", "permissions"], "same values and statusLine left out")
        XCTAssertEqual(diffs.first { $0.key == "permissions" }?.sensitive, true)
        XCTAssertEqual(diffs.first { $0.key == "only" }?.inSource, false)
    }

    func testCopiesNamedKeysAfterSavingACopy() throws {
        try write("a/settings.json", #"{"model":"opus","env":{"K":"v"}}"#)
        let before = #"{"model":"sonnet","theme":"light","statusLine":{"cmd":"x"}}"#
        try write("b/settings.json", before)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: root + "/b/settings.json")
        let result = try SettingsKeyCopy.copy(keys: ["model"], source: root + "/a", target: root + "/b", now: now)
        XCTAssertEqual(result.copied, ["model"])
        let backup = try XCTUnwrap(result.backup)
        XCTAssertTrue(backup.hasPrefix("settings.json.before-cmds-"))
        XCTAssertEqual(try String(contentsOfFile: root + "/b/" + backup, encoding: .utf8), before)
        let after = try json("b/settings.json")
        XCTAssertEqual(after["model"] as? String, "opus")
        XCTAssertEqual(after["theme"] as? String, "light")
        XCTAssertNotNil(after["statusLine"], "the target's own status line stays")
        XCTAssertNil(after["env"], "only the named keys")
        XCTAssertEqual(try fm.attributesOfItem(atPath: root + "/b/settings.json")[.posixPermissions] as? Int, 0o600)
    }

    func testRefusalsChangeNothing() throws {
        try write("a/settings.json", #"{"model":"opus","statusLine":{}}"#)
        try write("b/settings.json", #"{"model":"sonnet"}"#)
        XCTAssertThrowsError(try SettingsKeyCopy.copy(keys: [], source: root + "/a", target: root + "/b"))
        XCTAssertThrowsError(try SettingsKeyCopy.copy(keys: ["statusLine"], source: root + "/a", target: root + "/b"))
        XCTAssertThrowsError(try SettingsKeyCopy.copy(keys: ["absent"], source: root + "/a", target: root + "/b"))
        XCTAssertThrowsError(try SettingsKeyCopy.copy(keys: ["model"], source: root + "/a", target: root + "/a"))
        try write("b/settings.json", "not json")
        XCTAssertThrowsError(try SettingsKeyCopy.copy(keys: ["model"], source: root + "/a", target: root + "/b"))
        XCTAssertEqual(try String(contentsOfFile: root + "/b/settings.json", encoding: .utf8), "not json")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root + "/b"), ["settings.json"], "no copy saved")
    }

    func testCreatesAMissingTarget() throws {
        try write("a/settings.json", #"{"model":"opus"}"#)
        let result = try SettingsKeyCopy.copy(keys: ["model"], source: root + "/a", target: root + "/b")
        XCTAssertNil(result.backup)
        XCTAssertEqual(try json("b/settings.json")["model"] as? String, "opus")
    }

    func testALinkedTargetIsLeftAlone() throws {
        try write("a/settings.json", #"{"model":"opus"}"#)
        try write("dot.json", #"{"model":"sonnet"}"#)
        try fm.createSymbolicLink(atPath: root + "/b/settings.json", withDestinationPath: root + "/dot.json")
        XCTAssertThrowsError(try SettingsKeyCopy.copy(keys: ["model"], source: root + "/a", target: root + "/b"))
        XCTAssertEqual(try String(contentsOfFile: root + "/dot.json", encoding: .utf8), #"{"model":"sonnet"}"#)
    }

    func testRepeatedKeysAndTypesAreTold() throws {
        try write("a/settings.json", #"{"model":"opus","flag":true}"#)
        try write("b/settings.json", #"{"flag":1,"x":{"model":1,"model":2}}"#)
        XCTAssertEqual(try SettingsKeyCopy.differences(source: root + "/a", target: root + "/b").map(\.key), ["flag", "model", "x"],
                       "true is not 1; a repeated key inside a value is fine")
        try write("b/settings.json", #"{"model":"a", "theme":"x", "model":"b"}"#)
        XCTAssertThrowsError(try SettingsKeyCopy.copy(keys: ["flag"], source: root + "/a", target: root + "/b"))
        XCTAssertEqual(SettingsKeyCopy.repeatedKey(Data(#"{"a\"b":1,"a\u0022b":2}"#.utf8), atAnyDepth: false), "a\"b")
        for anyDepth in [false, true] { XCTAssertNil(SettingsKeyCopy.repeatedKey(Data(#"{"a":"model","model":[{"a":1},{"a":2}],"b":{"a":["a","a"]}}"#.utf8), atAnyDepth: anyDepth)) }
        XCTAssertEqual(SettingsKeyCopy.repeatedKey(Data(#"{"a":[{"b":{}, "b":1}]}"#.utf8), atAnyDepth: true), "b")
        // Written again, it would lose one of the two.
        try write("b/settings.json", #"{"x":{"model":1,"model":2}}"#)
        XCTAssertThrowsError(try SettingsKeyCopy.copy(keys: ["flag"], source: root + "/a", target: root + "/b"))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root + "/b").sorted(), ["settings.json"], "nothing written")
    }

    /// The reading errors name the file and say what is wrong in a form the app translates (#919).
    func testReadingErrorsHaveAKind() throws {
        let target = root + "/b/settings.json"
        func kind() -> SettingsKeyCopy.SettingsError.Kind? {
            do { _ = try SettingsKeyCopy.differences(source: root + "/a", target: root + "/b"); return nil } catch {
                return (error as? SettingsKeyCopy.SettingsError)?.kind
            }
        }
        try write("b/settings.json", #"{"model":"a","model":"b"}"#)
        XCTAssertEqual(kind(), .repeatedKey("model", path: target))
        try write("b/settings.json", "[1, 2]")
        XCTAssertEqual(kind(), .notAnObject(path: target))
        try fm.removeItem(atPath: target)
        try fm.createDirectory(atPath: target, withIntermediateDirectories: false)
        XCTAssertEqual(kind(), .notAFile(path: target))
    }
}
