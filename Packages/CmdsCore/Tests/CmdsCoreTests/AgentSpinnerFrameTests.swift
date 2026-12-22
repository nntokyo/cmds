import Foundation
import XCTest
@testable import CmdsCore

/// #1173: spinner frames taken without the main-queue hop, the per-report title cleaning and history update must
/// decide exactly as the long ways do.
final class AgentSpinnerFrameTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    /// The parse-based rule `spinnerFrame` stands for.
    private func reference(_ old: String, _ new: String) -> AgentTitle.Glyph? {
        let parsed = AgentTitle.parse(new), previous = AgentTitle.parse(old)
        guard let glyph = parsed.glyph, previous.glyph != nil, previous.topic == parsed.topic else { return nil }
        return glyph
    }

    func testSpinnerFrameMatchesParsing() {
        let titles = ["✻ Fix the login flow", "✶ Fix the login flow", "✳ Fix the login flow", "⠂ Fix the login flow",
                      "✻ Fix the login flow ", " ✻ Fix the login flow", "✻  Fix the login flow", "✻Fix the login flow",
                      "✻ Other topic", "✳ Claude Code", "✻ claude", "✻", "✳", "zsh", "", "~/src", "x Fix the login flow",
                      "◐ テスト作業", "◓ テスト作業", "✻\nFix the login flow", "✻ Fix the login flow\n", "* Fix"]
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
        var checked = 0
        for hook in hooks {
            for hookOffset in offsets {
                for endedOffset in offsets {
                    for changedOffset in offsets {
                        for hasUsage in [false, true] {
                            for glyph in [AgentTitle.Glyph.busy, .idle] {
                                var signals = AgentSignals()
                                signals.hook = hook
                                signals.hookAt = hookOffset.map { t0 + $0 }
                                signals.endedAt = endedOffset.map { t0 + $0 }
                                signals.titleChangedAt = changedOffset.map { t0 + $0 }
                                signals.titleGlyph = changedOffset == nil ? nil : .busy
                                signals.hasUsage = hasUsage
                                var expected = signals
                                let lastChange = expected.titleChangedAt
                                expected.titleGlyph = glyph
                                expected.titleChangedAt = t0
                                if glyph == .busy || lastChange.map({ t0.timeIntervalSince($0) < 1.5 }) == true {
                                    expected.titleAnimatedAt = t0
                                }
                                signals.noteSpinnerFrame(glyph, at: t0)
                                XCTAssertEqual(signals, expected)
                                for later in [0.0, 0.5, 3.9, 4, 10] {
                                    if signals.isSpinning(at: t0 + later) {
                                        XCTAssertEqual(signals.activity(at: t0 + later), .busy)
                                    }
                                }
                                checked += 1
                            }
                        }
                    }
                }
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

    func testTitleCleanerMatchesCleanTitle() {
        let titles: [String?] = [nil, "✳ Fix login", "✻ Fix login", "✶ Fix login", "Fix login", "✳ Claude Code", "claude",
                                 "Terminal", "~/src", "/usr/bin", "me@host:~", "cd /tmp && claude", "claude --resume x",
                                 "A=1 claude", "✳ Fix login", "  ✽ Fix login  ", "", "✳", "zsh", "✻ e\u{301}t\u{e9}",
                                 "✻ \u{e9}t\u{e9}", String(repeating: "long title ", count: 20)]
        var cleaner = AgentResume.TitleCleaner()
        for _ in 0..<2 {
            for title in titles {
                XCTAssertEqual(cleaner.clean(title), AgentResume.cleanTitle(title), String(describing: title))
            }
        }
    }

    func testHistoryUpdateInPlaceMatchesRemoveAndInsert() {
        func id(_ n: Int) -> String { String(format: "0199a1b2-c3d4-7e5f-8a9b-%012ld", n) }
        func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + seconds) }
        /// The rule before #1173: take the entry out, put it back where its `lastSeen` goes.
        func reference(_ sessions: [AgentSession], _ session: AgentSession) -> [AgentSession] {
            var sessions = sessions
            guard let index = sessions.firstIndex(where: { AgentSessionHistory.sameSession($0, session) }) else { return sessions }
            let existing = sessions[index]
            var entry = session
            if session.lastSeen >= existing.lastSeen {
                entry.cwd = existing.cwd ?? session.cwd
                entry.title = session.title ?? existing.title
                entry.model = session.model ?? existing.model
            } else {
                entry = existing
                entry.cwd = existing.cwd ?? session.cwd
                entry.title = existing.title ?? session.title
                entry.model = existing.model ?? session.model
            }
            guard entry != existing else { return sessions }
            sessions.remove(at: index)
            let position = sessions.firstIndex { $0.lastSeen < entry.lastSeen } ?? sessions.count
            guard position < AgentSessionHistory.capacity else { return sessions }
            sessions.insert(entry, at: position)
            return Array(sessions.prefix(AgentSessionHistory.capacity))
        }
        let base = [10.0, 8, 8, 5, 3].enumerated().map { AgentSession(agent: .claude, sessionID: id($0), lastSeen: at($1)) }
        for target in base.indices {
            for seen in [0.0, 3, 4, 5, 6, 8, 9, 10, 11, 20] {
                var history = AgentSessionHistory(sessions: base)
                XCTAssertEqual(history.sessions, base)
                let update = AgentSession(agent: .claude, sessionID: id(target), title: "t", lastSeen: at(seen))
                let expected = reference(history.sessions, update)
                history.record(update)
                XCTAssertEqual(history.sessions, expected, "entry \(target) seen at \(seen)")
            }
        }
    }
}
