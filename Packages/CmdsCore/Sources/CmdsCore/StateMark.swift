import Foundation

/// What a pane or a workspace shows of its state, the same everywhere (#1364): the sidebar, the tabs, the rings, the menu bar, the widget and the phone.
/// In the order of what matters most to the person.
public enum StateMark: Int, CaseIterable, Comparable, Sendable {
    /// The person is needed: nothing goes on without an answer.
    case question
    case failure
    /// Done, and not seen yet.
    case finished
    /// A bell or a program's notice, not seen yet.
    case notice
    case working
    case idle
    case stopped

    public static func < (lhs: StateMark, rhs: StateMark) -> Bool { lhs.rawValue < rhs.rawValue }

    /// What an agent does, as far as a mark needs it.
    /// `failing`: its turn runs, but only repeats a request that fails (#1481).
    public enum Activity: Sendable { case asks, failing, working, idle, stopped }

    /// `calls`: the kinds of attention its panes ask for. Nil: nothing to show (a plain shell).
    public static func of(calls: [AttentionKind], activity: Activity?) -> StateMark? {
        let called = calls.map { kind -> StateMark in
            switch kind {
            case .question: .question
            case .failure: .failure
            case .finished: .finished
            case .notice: .notice
            }
        }.min()
        let own: StateMark? = switch activity {
        case .asks: .question
        case .failing: .failure
        case .working: .working
        case .idle: .idle
        case .stopped: .stopped
        case nil: nil
        }
        return [called, own].compactMap(\.self).min()
    }

    /// Colours by meaning. Orange says one thing only: you are needed.
    public enum Ink: Sendable, CaseIterable { case orange, red, green, blue, accent, grey }

    public var ink: Ink {
        switch self {
        case .question: .orange
        case .failure: .red
        case .finished: .green
        case .notice: .blue
        case .working: .accent
        case .idle, .stopped: .grey
        }
    }

    /// Its shape (an SF Symbol), different for each: the state is told apart without the colour.
    public var symbol: String {
        switch self {
        case .question: "questionmark.circle.fill"
        case .failure: "xmark.octagon.fill"
        case .finished: "checkmark.circle.fill"
        case .notice: "bell.circle.fill"
        case .working: "circle.dotted"
        case .idle: "circle.fill"
        case .stopped: "circle"
        }
    }

    /// Whether the person has something to look at: the mark is shown strongly, with a ring.
    public var calls: Bool { self <= .notice }
}
