import Foundation

/// Why a pane calls for the person (#1358).
public enum AttentionKind: String, Codable, Sendable, CaseIterable {
    /// An agent asks something and does not go on without an answer.
    case question
    /// Something failed.
    case failure
    /// An agent finished its turn, or a long command ended well.
    case finished
    /// A bell, a notice of a program.
    case notice

    /// Not known here (a later version's): a notice.
    public init(from decoder: Decoder) throws {
        self = AttentionKind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .notice
    }

    private var rank: Int {
        switch self {
        case .question: 0
        case .failure: 1
        case .finished: 2
        case .notice: 3
        }
    }

    /// Whether looking at the pane is all it called for. A question stays until it is answered.
    public var endsWhenSeen: Bool { self != .question }

    /// Whether `new` takes the place of `old` on a pane: a bell must not hide a question.
    public static func replaces(_ old: AttentionKind?, with new: AttentionKind) -> Bool { old != .question || new == .question }

    /// Keys that only move about in a question's choices (arrows, Page Up/Down, Home, End, Tab): not an answer. macOS key codes.
    public static func answers(keyCode: UInt16) -> Bool { ![48, 115, 116, 119, 121, 123, 124, 125, 126].contains(keyCode) }

    /// The same for what is typed as text (the phone, the menu bar): the bytes of those keys alone are no answer; Esc is one.
    public static func answers(text: String) -> Bool {
        !text.replacingOccurrences(of: "\u{1B}(\\[[0-9;]*[A-DFHZ~]|O[A-DFH])|\t", with: "", options: .regularExpression).isEmpty
    }
}

/// ⇧⌘U: the panes that call, one after the other (#1358).
public struct AttentionTour: Equatable, Sendable {
    public struct Call: Equatable, Sendable {
        public var pane: String
        public var kind: AttentionKind
        public var since: Date

        public init(pane: String, kind: AttentionKind, since: Date) {
            self.pane = pane
            self.kind = kind
            self.since = since
        }
    }

    /// Where the presses have been: a pane that calls again since is gone to again.
    private var visited: [String: Date] = [:]

    public init() {}

    /// Questions first, then failures, finished work and notices; of each, the one that has waited longest.
    public static func order(_ calls: [Call]) -> [Call] {
        AttentionKind.allCases.flatMap { kind in
            calls.enumerated().filter { $0.element.kind == kind }.sorted { ($0.element.since, $0.offset) < ($1.element.since, $1.offset) }.map(\.element)
        }
    }

    /// The pane to go to. `focused`: the one the person is at. After the last it begins again with those that still call.
    public mutating func next(_ calls: [Call], focused: String?) -> String? {
        let calls = Self.order(calls)
        visited = visited.filter { id, since in calls.contains { $0.pane == id && $0.since == since } }
        if let here = calls.first(where: { $0.pane == focused }) { visited[here.pane] = here.since }
        if !calls.contains(where: { visited[$0.pane] == nil }) {
            visited = [:]
            if calls.count > 1, let here = calls.first(where: { $0.pane == focused }) { visited[here.pane] = here.since }
        }
        guard let next = calls.first(where: { visited[$0.pane] == nil }) else { return nil }
        visited[next.pane] = next.since
        return next.pane
    }
}
