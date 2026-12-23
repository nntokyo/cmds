import XCTest
@testable import CmdsCore

final class VTHeldKeysTests: XCTestCase {
    private var held = VTHeldKeys()

    private func send(_ action: VTKeyEvent.Action, _ key: VTKey, _ mods: VTKeyMods = []) -> Bool {
        held.send(VTKeyEvent(action: action, key: key, mods: mods, text: action == .release ? [] : [0x61], unshiftedCodepoint: 0x61))
    }

    private func releases() -> [String] {
        held.releaseAll().map {
            XCTAssertEqual($0.action, .release)
            XCTAssertEqual($0.text, [])
            return "\($0.key.rawValue) \($0.mods.rawValue)"
        }
    }

    func testNoReleaseOfAKeyThatDidSomethingHere() {
        held.take(.keyK)
        XCTAssertFalse(send(.release, .keyK, .command))
        XCTAssertFalse(send(.release, .keyK), "macOS may send it twice, and Command be let go first")
        XCTAssertTrue(send(.release, .keyJ))
        // The next press goes to the program, and so does its release.
        XCTAssertTrue(send(.press, .keyK))
        XCTAssertTrue(send(.release, .keyK))
        // Two of them; a repeat that goes to the program is a press too.
        held.take(.keyK)
        held.take(.keyJ)
        XCTAssertFalse(send(.release, .keyK))
        XCTAssertFalse(send(.release, .keyJ))
        XCTAssertTrue(send(.repeated, .keyJ))
        XCTAssertTrue(send(.release, .keyJ))
        // A key without a code is none in particular.
        held.take(.unidentified)
        XCTAssertTrue(send(.release, .unidentified))
    }

    func testTheInputMethodHasTheKey() {
        XCTAssertTrue(held.send(VTKeyEvent(action: .press, key: .keyK, composing: true)))
        XCTAssertFalse(send(.release, .keyK))
        XCTAssertEqual(releases(), [])
        // What it commits is of no key: Shift is still held.
        XCTAssertTrue(send(.press, .shiftLeft, .shift))
        XCTAssertTrue(send(.press, .unidentified))
        XCTAssertEqual(releases(), ["shift_left 1", "shift_right 0"])
    }

    func testAllIsReleased() {
        XCTAssertEqual(releases(), [])
        XCTAssertTrue(send(.press, .keyA))
        XCTAssertEqual(releases(), ["key_a 0"])
        XCTAssertEqual(releases(), [], "once")
        XCTAssertTrue(send(.press, .keyA))
        XCTAssertTrue(send(.release, .keyA))
        XCTAssertEqual(releases(), [])
        // Modifiers on both sides, one after the other; the key first.
        XCTAssertTrue(send(.repeated, .keyA, [.shift, .command]))
        XCTAssertEqual(releases(), ["key_a 9", "shift_right 8", "shift_left 8", "meta_right 0", "meta_left 0"])
        // A held modifier alone, and one left after its key.
        XCTAssertTrue(send(.press, .controlLeft, .ctrl))
        XCTAssertEqual(releases(), ["control_left 2", "control_right 0"])
        XCTAssertTrue(send(.press, .keyA, .alt))
        XCTAssertTrue(send(.release, .keyA, .alt))
        XCTAssertEqual(releases(), ["alt_right 0", "alt_left 0"])
        // The program hears of a letter by its character.
        XCTAssertTrue(send(.press, .keyA))
        XCTAssertTrue(held.send(VTKeyEvent(action: .release, key: .keyB, unshiftedCodepoint: 0x62)))
        XCTAssertEqual(held.releaseAll().map(\.unshiftedCodepoint), [0x61])
        // With what is left of the modifiers.
        XCTAssertTrue(send(.press, .keyA, .shift))
        XCTAssertTrue(send(.release, .shiftLeft))
        XCTAssertEqual(releases(), ["key_a 0"])
        // Another key is still down.
        XCTAssertTrue(send(.press, .keyA))
        XCTAssertTrue(send(.release, .shiftLeft))
        XCTAssertEqual(releases(), ["key_a 0"])
    }
}

final class VTMacKeysTests: XCTestCase {
    func testModifierFlags() {
        XCTAssertEqual(VTKeyMods(macFlags: 0), [])
        XCTAssertEqual(VTKeyMods(macFlags: 1 << 16 | 1 << 17 | 1 << 18 | 1 << 19 | 1 << 20 | 1 << 21 | 0x2B),
                       [.capsLock, .shift, .ctrl, .alt, .command], "left ones and the keypad's flag say nothing more")
        XCTAssertEqual(VTKeyMods(macFlags: 1 << 17 | 0x4), [.shift, .rightShift])
        XCTAssertEqual(VTKeyMods(macFlags: 1 << 18 | 0x2000), [.ctrl, .rightCtrl])
        XCTAssertEqual(VTKeyMods(macFlags: 1 << 19 | 0x40), [.alt, .rightAlt])
        XCTAssertEqual(VTKeyMods(macFlags: 1 << 20 | 0x10), [.command, .rightCommand])
    }

    func testModifierKeys() {
        // The key, the modifier's flag, its own bit and the other side's.
        let keys: [(UInt16, VTKey, UInt, UInt, UInt)] = [
            (0x38, .shiftLeft, 1 << 17, 0x2, 0x4), (0x3C, .shiftRight, 1 << 17, 0x4, 0x2), (0x3B, .controlLeft, 1 << 18, 0x1, 0x2000),
            (0x3E, .controlRight, 1 << 18, 0x2000, 0x1), (0x3A, .altLeft, 1 << 19, 0x20, 0x40), (0x3D, .altRight, 1 << 19, 0x40, 0x20),
            (0x37, .metaLeft, 1 << 20, 0x8, 0x10), (0x36, .metaRight, 1 << 20, 0x10, 0x8),
        ]
        for (code, key, held, own, other) in keys {
            XCTAssertTrue(key.isModifier)
            func action(_ flags: UInt) -> VTKeyEvent.Action? { VTKeyEvent.modifierKey(macKeyCode: code, flags: flags)?.action }
            XCTAssertEqual(action(held | own), .press)
            XCTAssertEqual(action(held | own | other), .press)
            XCTAssertEqual(action(held), .press, "no side said")
            XCTAssertEqual(action(held | other), .release, "the other one is still held")
            XCTAssertEqual(action(0), .release)
            let press = VTKeyEvent.modifierKey(macKeyCode: code, flags: held | own)
            XCTAssertEqual(press?.key, key)
            XCTAssertEqual(press?.mods, VTKeyMods(macFlags: held | own))
        }
        XCTAssertEqual(VTKeyEvent.modifierKey(macKeyCode: 0x39, flags: 1 << 16)?.action, .press)
        XCTAssertEqual(VTKeyEvent.modifierKey(macKeyCode: 0x39, flags: 0)?.action, .release)
        XCTAssertFalse(VTKey.capsLock.isModifier)
        XCTAssertNil(VTKeyEvent.modifierKey(macKeyCode: 0, flags: 1 << 17))
        XCTAssertFalse(VTKey.keyA.isModifier)
    }

    func testArrowsAfterACommit() {
        for key in [VTKey.arrowUp, .arrowDown, .arrowRight] { XCTAssertTrue(key.goesOnAfterCommit([])) }
        XCTAssertFalse(VTKey.arrowLeft.goesOnAfterCommit(.capsLock))
        for mod in [VTKeyMods.shift, .ctrl, .alt, .command] { XCTAssertTrue(VTKey.arrowLeft.goesOnAfterCommit(mod)) }
        XCTAssertFalse(VTKey.enter.goesOnAfterCommit([]))
    }

    func testOptionAsAlt() {
        typealias Option = VTKeyOptions.OptionAsAlt
        XCTAssertEqual(Option.standard(layout: "com.apple.keylayout.US"), .yes)
        XCTAssertEqual(Option.standard(layout: "com.apple.keylayout.USInternational"), .yes)
        for other in ["com.apple.keylayout.ABC", "com.apple.keylayout.German", nil] { XCTAssertEqual(Option.standard(layout: other), .no) }
        let left: VTKeyMods = .alt, right: VTKeyMods = [.alt, .rightAlt]
        XCTAssertEqual([Option.no, .yes, .left, .right].map { $0.isAlt(left) }, [false, true, true, false])
        XCTAssertEqual([Option.no, .yes, .left, .right].map { $0.isAlt(right) }, [false, true, false, true])
        for option in [Option.yes, .left, .right] { XCTAssertFalse(option.isAlt([.command, .rightAlt])) }
        for (value, option) in [("false", Option.no), ("true", .yes), ("left", .left), ("right", .right)] {
            var config = VTUserConfig()
            config.set("macos-option-as-alt", value)
            XCTAssertEqual(config.optionAsAlt, option)
            config.set("macos-option-as-alt", "")
            XCTAssertNil(config.optionAsAlt)
        }
    }
}
