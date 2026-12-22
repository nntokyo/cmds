import Foundation
import XCTest
@testable import CmdsCore

/// #1173: spinner frames taken without the main-queue hop must decide exactly as the pane's usual path does.
final class AgentSpinnerFrameTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    /// The parse-based rule `spinnerFrame` stands for. `spinnerFrame` falls back to this same comparison when its quick
    /// check does not apply, so the pairs below test the quick check against it.
    private func reference(_ old: String, _ new: String) -> AgentTitle.Glyph? {
        let parsed = AgentTitle.parse(new), previous = AgentTitle.parse(old)
        guard let glyph = parsed.glyph, previous.glyph != nil, previous.topic == parsed.topic else { return nil }
        return glyph
    }

    func testSpinnerFrameMatchesParsing() {
        let titles = ["✻ Fix the login flow", "✶ Fix the login flow", "✳ Fix the login flow",
                      "⠂ Fix the login flow", "✻ Fix the login flow ", " ✻ Fix the login flow",
                      "✻  Fix the login flow", "✻Fix the login flow", "✻ Other topic", "✳ Claude Code", "✻ claude",
                      "✻", "✳", "zsh", "", "~/src", "x Fix the login flow", "◐ テスト作業", "◓ テスト作業",
                      "✻\nFix the login flow", "✻ Fix the login flow\n", "* Fix"]
        for old in titles {
            for new in titles {
                XCTAssertEqual(AgentTitle.spinnerFrame(from: old, to: new), reference(old, new), "\(old) → \(new)")
            }
        }
        XCTAssertEqual(AgentTitle.spinnerFrame(from: "✻ Fix", to: "✳ Fix"), .idle)
        XCTAssertEqual(AgentTitle.spinnerFrame(from: "✳ Fix", to: "✶ Fix"), .busy)
        XCTAssertNil(AgentTitle.spinnerFrame(from: "✻ Fix", to: "✻ Other"))
    }

    /// `noteSpinnerFrame` is what the pane did with a frame before; `isSpinning` agrees with `activity(at:)`.
    func testNoteSpinnerFrameAndIsSpinningAgreeWithActivity() {
        let hooks: [AgentSignals.HookState?] = [nil, .busy, .needsInput, .finished]
        let offsets: [TimeInterval?] = [nil, -30, -5, -1, 0, 1]
        var starts: [AgentSignals] = []
        for hook in hooks {
            for hookOffset in offsets {
                for endedOffset in offsets {
                    for changedOffset in offsets {
                        for hasUsage in [false, true] {
                            for animating in [false, true] {
                                var signals = AgentSignals()
                                signals.hook = hook
                                signals.hookAt = hookOffset.map { t0 + $0 }
                                signals.endedAt = endedOffset.map { t0 + $0 }
                                signals.titleChangedAt = changedOffset.map { t0 + $0 }
                                signals.titleGlyph = changedOffset == nil ? nil : .busy
                                signals.hasUsage = hasUsage
                                if animating {
                                    // Already spinning, with the other evidence a working agent has.
                                    signals.titleAnimatedAt = t0 - 0.25
                                    signals.keyInputAt = t0 - 2
                                    signals.reportChangedAt = t0 - 1
                                    signals.workingHookAt = t0 - 10
                                }
                                starts.append(signals)
                            }
                        }
                    }
                }
            }
        }
        var checked = 0
        for start in starts {
            for glyph in [AgentTitle.Glyph.busy, .idle] {
                var signals = start
                var expected = start
                let lastChange = expected.titleChangedAt
                expected.titleGlyph = glyph
                expected.titleChangedAt = t0
                if glyph == .busy || lastChange.map({ t0.timeIntervalSince($0) < 1.5 }) == true {
                    expected.titleAnimatedAt = t0
                }
                signals.noteSpinnerFrame(glyph, at: t0)
                XCTAssertEqual(signals, expected)
                for later in [0.0, 0.5, 3.9, 4, 10] where signals.isSpinning(at: t0 + later) {
                    XCTAssertEqual(signals.activity(at: t0 + later), .busy)
                }
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 1000)
        // A frame right after a busy title spins; one an hour after an idle one does not count as animation.
        var signals = AgentSignals()
        signals.noteSpinnerFrame(.busy, at: t0)
        XCTAssertTrue(signals.isSpinning(at: t0 + 1))
        XCTAssertFalse(signals.isSpinning(at: t0 + AgentSignals.animationWindow))
        signals = AgentSignals()
        signals.titleChangedAt = t0 - 3600
        signals.noteSpinnerFrame(.idle, at: t0)
        XCTAssertNil(signals.titleAnimatedAt)
        XCTAssertFalse(signals.isSpinning(at: t0))
        // A notification after the last frame: not spinning.
        signals = AgentSignals()
        signals.noteSpinnerFrame(.busy, at: t0)
        signals.hook = .needsInput
        signals.hookAt = t0 + 1
        XCTAssertFalse(signals.isSpinning(at: t0 + 2))
        XCTAssertEqual(signals.activity(at: t0 + 2), .needsInput)
    }
}
