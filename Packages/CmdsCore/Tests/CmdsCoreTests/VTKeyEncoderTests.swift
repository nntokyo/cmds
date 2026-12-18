@testable import CmdsCore
import Foundation
import XCTest

/// The key encoder (#1047 stage 3) against libghostty's own key encoder tests (VTFixtures/key-encode.json, made by
/// scripts/vt/convert-key-encode-tests.py from ghostty's input/key_encode.zig), plus the modes the terminal keeps.
final class VTKeyEncoderTests: XCTestCase {
    private struct Fixture: Decodable {
        let cases: [Case]
    }

    /// One call from the Zig tests. Values are the Zig literal as JSON: structs as objects, enum literals as
    /// `{"enum": name}`, strings as `{"bytes": [...]}`.
    private struct Case: Decodable {
        let test: String
        let kind: String
        let event: [String: JSON]?
        let options: [String: JSON]?
        let sequence: [String: JSON]?
        let key: JSON?
        let utf8: JSON?
        let unshifted: JSON?
        let mods: JSON?
        let expected: JSON?
        /// The test compares the output from this byte on (`actual[1..]`).
        let skip: Int?
    }

    private indirect enum JSON: Decodable {
        case object([String: JSON]), array([JSON]), string(String), number(Int), bool(Bool), null

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                self = .null
            } else if let value = try? container.decode(Bool.self) {
                self = .bool(value)
            } else if let value = try? container.decode(Int.self) {
                self = .number(value)
            } else if let value = try? container.decode(String.self) {
                self = .string(value)
            } else if let value = try? container.decode([JSON].self) {
                self = .array(value)
            } else {
                self = .object(try container.decode([String: JSON].self))
            }
        }

        var object: [String: JSON] { if case .object(let value) = self { return value }; return [:] }
        var int: Int { if case .number(let value) = self { return value }; return 0 }
        var bool: Bool { if case .bool(let value) = self { return value }; return false }
        /// An enum literal (`.tab`): its name.
        var enumName: String? { if case .string(let name) = object["enum"] ?? .null { return name }; return nil }
        /// A string (`{"bytes": [...]}`) or a byte list.
        var bytes: [UInt8] {
            switch self {
            case .object(let fields): return fields["bytes"]?.bytes ?? []
            case .array(let values): return values.map { UInt8($0.int) }
            default: return []
            }
        }
    }

    private static let fixture: Fixture = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("VTFixtures/key-encode.json")
        // swiftlint:disable:next force_try
        return try! JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }()

    func testLibghosttyKeyEncoderCases() throws {
        let cases = Self.fixture.cases
        XCTAssertGreaterThanOrEqual(cases.count, 161, "the fixture lost cases")
        var failures: [String] = []
        for item in cases {
            var got: [UInt8]?
            let want: [UInt8]?
            switch item.kind {
            case "kitty", "legacy", "encode":
                let event = try Self.event(item.event ?? [:]), options = try Self.options(item.options ?? [:])
                got = item.kind == "kitty" ? VTKeyEncoder.kitty(event, options)
                    : item.kind == "legacy" ? VTKeyEncoder.legacy(event, options) : VTKeyEncoder.encode(event, options)
                want = item.expected?.bytes
                if let skip = item.skip, let bytes = got { got = Array(bytes.dropFirst(skip)) }
            case "sequence":
                got = try Self.sequence(item.sequence ?? [:]).encoded()
                want = item.expected?.bytes
            case "ctrlSeq":
                let byte = VTKeyEncoder.ctrlSequence(try Self.key(item.key), item.utf8?.bytes ?? [],
                                                     UInt32(item.unshifted?.int ?? 0), try Self.mods(item.mods))
                got = byte.map { [$0] }
                if case .number(let value) = item.expected { want = [UInt8(value)] } else { want = nil }
            default:
                XCTFail("unknown kind \(item.kind)")
                continue
            }
            if got != want { failures.append("\(item.test): got \(Self.show(got)), want \(Self.show(want))") }
        }
        XCTAssert(failures.isEmpty, "\(failures.count) of \(cases.count):\n" + failures.joined(separator: "\n"))
    }

    // MARK: Terminal modes

    func testTerminalKeepsTheModesTheEncoderReads() {
        var terminal = VTTerminal(rows: 4, columns: 10)
        var options = terminal.keyOptions(optionAsAlt: .left)
        XCTAssertTrue(options.ignoreKeypadWithNumlock, "1035 starts on, as libghostty")
        XCTAssertTrue(options.altEscPrefix, "1036 starts on, as libghostty")
        XCTAssertFalse(options.backarrowKeyMode)
        XCTAssertEqual(options.optionAsAlt, .left)

        _ = terminal.feed(Array("\u{1B}[?1h\u{1B}[?66h\u{1B}[?67h\u{1B}[?1035l\u{1B}[?1036l\u{1B}[>4;2m\u{1B}[>5u".utf8))
        options = terminal.keyOptions(optionAsAlt: .no)
        XCTAssertTrue(options.cursorKeyApplication)
        XCTAssertTrue(options.keypadKeyApplication)
        XCTAssertTrue(options.backarrowKeyMode)
        XCTAssertFalse(options.ignoreKeypadWithNumlock)
        XCTAssertFalse(options.altEscPrefix)
        XCTAssertTrue(options.modifyOtherKeysState2)
        XCTAssertEqual(options.kittyFlags, 5)

        let replies = terminal.feed(Array("\u{1B}[?67$p\u{1B}[?1035$p".utf8))
        XCTAssertEqual(replies.compactMap { if case .reply(let bytes) = $0 { return String(decoding: bytes, as: UTF8.self) }; return nil },
                       ["\u{1B}[?67;1$y", "\u{1B}[?1035;2$y"])

        // Any other XTMODKEYS form, or CSI > n, ends state 2; a malformed one changes nothing.
        _ = terminal.feed(Array("\u{1B}[>4;2;9m".utf8))
        XCTAssertTrue(terminal.keyOptions(optionAsAlt: .no).modifyOtherKeysState2)
        _ = terminal.feed(Array("\u{1B}[>4m".utf8))
        XCTAssertFalse(terminal.keyOptions(optionAsAlt: .no).modifyOtherKeysState2)
        _ = terminal.feed(Array("\u{1B}[>4;2m\u{1B}[>4n".utf8))
        XCTAssertFalse(terminal.keyOptions(optionAsAlt: .no).modifyOtherKeysState2)

        // RIS: all back to the start.
        _ = terminal.feed(Array("\u{1B}[>4;2m\u{1B}c".utf8))
        XCTAssertEqual(terminal.keyOptions(optionAsAlt: .no), {
            var start = VTKeyOptions()
            start.ignoreKeypadWithNumlock = true
            start.altEscPrefix = true
            return start
        }())
    }

    func testEncodingFollowsTheTerminal() {
        var terminal = VTTerminal(rows: 4, columns: 10)
        let up = VTKeyEvent(key: .arrowUp)
        XCTAssertEqual(VTKeyEncoder.encode(up, terminal.keyOptions(optionAsAlt: .no)), Array("\u{1B}[A".utf8))
        _ = terminal.feed(Array("\u{1B}[?1h".utf8))
        XCTAssertEqual(VTKeyEncoder.encode(up, terminal.keyOptions(optionAsAlt: .no)), Array("\u{1B}OA".utf8))
        _ = terminal.feed(Array("\u{1B}[>1u".utf8))
        let ctrlC = VTKeyEvent(key: .keyC, mods: .ctrl, text: Array("c".utf8), unshiftedCodepoint: 0x63)
        XCTAssertEqual(VTKeyEncoder.encode(ctrlC, terminal.keyOptions(optionAsAlt: .no)), Array("\u{1B}[99;5u".utf8))
        _ = terminal.feed(Array("\u{1B}[<u".utf8))
        XCTAssertEqual(VTKeyEncoder.encode(ctrlC, terminal.keyOptions(optionAsAlt: .no)), [0x03])
    }

    // MARK: Fixture mapping

    private struct Unknown: Error, CustomStringConvertible {
        let description: String
    }

    private static func key(_ value: JSON?) throws -> VTKey {
        guard let name = value?.enumName, let key = VTKey(rawValue: name) else { throw Unknown(description: "key \(String(describing: value))") }
        return key
    }

    private static func mods(_ value: JSON?) throws -> VTKeyMods {
        var mods = VTKeyMods()
        for (name, flag) in value?.object ?? [:] {
            let pairs: [String: VTKeyMods] = ["shift": .shift, "ctrl": .ctrl, "alt": .alt, "super": .command,
                                              "caps_lock": .capsLock, "num_lock": .numLock]
            if let mod = pairs[name] {
                if flag.bool { mods.insert(mod) }
            } else if name == "sides" {
                let rights: [String: VTKeyMods] = ["shift": .rightShift, "ctrl": .rightCtrl, "alt": .rightAlt,
                                                   "super": .rightCommand]
                for (side, which) in flag.object {
                    guard let right = rights[side] else { throw Unknown(description: "side \(side)") }
                    if which.enumName == "right" { mods.insert(right) }
                }
            } else {
                throw Unknown(description: "mod \(name)")
            }
        }
        return mods
    }

    private static func event(_ fields: [String: JSON]) throws -> VTKeyEvent {
        var event = VTKeyEvent()
        for (name, value) in fields {
            switch name {
            case "action":
                switch value.enumName {
                case "press": event.action = .press
                case "release": event.action = .release
                case "repeat": event.action = .repeated
                default: throw Unknown(description: "action \(String(describing: value.enumName))")
                }
            case "key": event.key = try key(value)
            case "mods": event.mods = try mods(value)
            case "consumed_mods": event.consumedMods = try mods(value)
            case "composing": event.composing = value.bool
            case "utf8": event.text = value.bytes
            case "unshifted_codepoint": event.unshiftedCodepoint = UInt32(value.int)
            default: throw Unknown(description: "event field \(name)")
            }
        }
        return event
    }

    private static func options(_ fields: [String: JSON]) throws -> VTKeyOptions {
        var options = VTKeyOptions()
        for (name, value) in fields {
            switch name {
            case "cursor_key_application": options.cursorKeyApplication = value.bool
            case "keypad_key_application": options.keypadKeyApplication = value.bool
            case "backarrow_key_mode": options.backarrowKeyMode = value.bool
            case "ignore_keypad_with_numlock": options.ignoreKeypadWithNumlock = value.bool
            case "alt_esc_prefix": options.altEscPrefix = value.bool
            case "modify_other_keys_state_2": options.modifyOtherKeysState2 = value.bool
            case "kitty_flags":
                let bits = ["disambiguate": 1, "report_events": 2, "report_alternates": 4, "report_all": 8,
                            "report_associated": 16]
                for (flag, on) in value.object {
                    guard let bit = bits[flag] else { throw Unknown(description: "kitty flag \(flag)") }
                    if on.bool { options.kittyFlags |= bit }
                }
            case "macos_option_as_alt":
                let values: [String: VTKeyOptions.OptionAsAlt] = ["false": .no, "true": .yes, "left": .left,
                                                                  "right": .right]
                guard let choice = value.enumName.flatMap({ values[$0] }) else { throw Unknown(description: "option as alt") }
                options.optionAsAlt = choice
            default: throw Unknown(description: "option \(name)")
            }
        }
        return options
    }

    private static func sequence(_ fields: [String: JSON]) throws -> KittySequence {
        var sequence = KittySequence(key: UInt32(fields["key"]?.int ?? 0), final: UInt8(fields["final"]?.int ?? 0))
        for (name, value) in fields {
            switch name {
            case "key", "final": break
            case "text": sequence.text = value.bytes
            case "event":
                let events: [String: KittySequence.Event] = ["none": .none, "press": .press, "repeat": .repeated,
                                                             "release": .release]
                guard let event = value.enumName.flatMap({ events[$0] }) else { throw Unknown(description: "event") }
                sequence.event = event
            case "mods":
                let bits: [String: KittyMods] = ["shift": .shift, "alt": .alt, "ctrl": .ctrl, "super": .command,
                                                 "hyper": .hyper, "meta": .meta, "caps_lock": .capsLock,
                                                 "num_lock": .numLock]
                for (mod, on) in value.object {
                    guard let bit = bits[mod] else { throw Unknown(description: "kitty mod \(mod)") }
                    if on.bool { sequence.mods.insert(bit) }
                }
            default: throw Unknown(description: "sequence field \(name)")
            }
        }
        return sequence
    }

    private static func show(_ bytes: [UInt8]?) -> String {
        guard let bytes else { return "nil" }
        return "\"" + bytes.map { (0x21...0x7E).contains($0) ? String(UnicodeScalar($0)) : String(format: "\\x%02X", $0) }
            .joined() + "\""
    }

    func testKittyFlagsOutsideTheProtocolAreIgnored() {
        var options = VTKeyOptions()
        options.kittyFlags = 0x20
        XCTAssertEqual(VTKeyEncoder.encode(VTKeyEvent(key: .escape), options), [0x1B])
        options.kittyFlags = 0x21
        XCTAssertEqual(VTKeyEncoder.encode(VTKeyEvent(key: .escape), options), Array("\u{1B}[27u".utf8))
    }
}
