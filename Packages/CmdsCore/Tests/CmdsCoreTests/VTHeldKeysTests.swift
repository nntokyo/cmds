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
        // A key without a code is none in particular.
        held.take(.unidentified)
        XCTAssertTrue(send(.release, .unidentified))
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
        let keys: [(UInt16, VTKey, VTKeyMods, VTKeyMods)] = [
            (0x38, .shiftLeft, .shift, []), (0x3C, .shiftRight, .shift, .rightShift), (0x3B, .controlLeft, .ctrl, []),
            (0x3E, .controlRight, .ctrl, .rightCtrl), (0x3A, .altLeft, .alt, []), (0x3D, .altRight, .alt, .rightAlt),
            (0x37, .metaLeft, .command, []), (0x36, .metaRight, .command, .rightCommand), (0x39, .capsLock, .capsLock, []),
        ]
        for (code, key, mod, side) in keys {
            XCTAssertTrue(key.isModifier)
            let press = VTKeyEvent.modifierKey(macKeyCode: code, mods: mod.union(side))
            XCTAssertEqual(press?.action, .press)
            XCTAssertEqual(press?.key, key)
            XCTAssertEqual(press?.mods, mod.union(side))
            XCTAssertEqual(VTKeyEvent.modifierKey(macKeyCode: code, mods: [])?.action, .release)
            // Let go while the left one is still held.
            if !side.isEmpty { XCTAssertEqual(VTKeyEvent.modifierKey(macKeyCode: code, mods: mod)?.action, .release) }
        }
        XCTAssertNil(VTKeyEvent.modifierKey(macKeyCode: 0, mods: .shift))
        XCTAssertFalse(VTKey.keyA.isModifier)
    }

    func testOptionAsAlt() {
        typealias Option = VTKeyOptions.OptionAsAlt
        XCTAssertEqual(Option.standard(layout: "com.apple.keylayout.US"), .yes)
        XCTAssertEqual(Option.standard(layout: "com.apple.keylayout.USInternational"), .yes)
        for other in ["com.apple.keylayout.ABC", "com.apple.keylayout.German", nil] { XCTAssertEqual(Option.standard(layout: other), .no) }
        let left: VTKeyMods = .alt, right: VTKeyMods = [.alt, .rightAlt]
        XCTAssertEqual([Option.no, .yes, .left, .right].map { $0.isAlt(left) }, [false, true, true, false])
        XCTAssertEqual([Option.no, .yes, .left, .right].map { $0.isAlt(right) }, [false, true, false, true])
        XCTAssertFalse(Option.yes.isAlt(.command))
    }
}
