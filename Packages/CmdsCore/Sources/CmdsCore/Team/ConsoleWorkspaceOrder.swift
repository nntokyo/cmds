import Foundation

/// How the dashboard's Workspaces section (#1118, #1152) arranges what it lists: workspaces in runs of one group as the
/// sidebar keeps them, a workspace's agents with the ones that need the person first, and folders by a short name.
public enum ConsoleWorkspaceOrder {
    /// `items` cut into runs of consecutive items of one group (nil: none), in their order. A group whose workspaces are
    /// apart (not kept together) gives a run for each part.
    public static func runs<Item>(_ items: [Item], group: (Item) -> String?) -> [(group: String?, items: [Item])] {
        var runs: [(group: String?, items: [Item])] = []
        for item in items {
            let name = group(item)
            if let last = runs.last, last.group == name {
                runs[runs.count - 1].items.append(item)
            } else {
                runs.append((name, [item]))
            }
        }
        return runs
    }

    /// An agent's place in its workspace's list: asking or failed (it needs the person) first, then working, idle,
    /// stopped.
    public static func rank(_ state: MemberState) -> Int {
        switch state {
        case .asks, .error: 0
        case .working, .background, .switching: 1
        case .idle: 2
        case .stopped: 3
        }
    }

    /// `items` by `rank` of their state, the longest in it first (the earliest `since`); the order is kept among equals.
    public static func agents<Item>(_ items: [Item], state: (Item) -> MemberState, since: (Item) -> Date) -> [Item] {
        items.enumerated().sorted { a, b in
            let rankA = rank(state(a.element)), rankB = rank(state(b.element))
            if rankA != rankB { return rankA < rankB }
            let sinceA = since(a.element), sinceB = since(b.element)
            return sinceA != sinceB ? sinceA < sinceB : a.offset < b.offset
        }.map(\.element)
    }

    /// A folder as a card names it: its last component; `~` for the home folder (not the user's name).
    public static func folderName(_ path: String, home: String = NSHomeDirectory()) -> String {
        let standard = (path as NSString).standardizingPath
        if standard == (home as NSString).standardizingPath { return "~" }
        let name = (standard as NSString).lastPathComponent
        return name.isEmpty ? standard : name
    }
}
