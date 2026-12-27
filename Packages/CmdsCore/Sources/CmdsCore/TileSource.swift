import Foundation

/// Which workspaces "tile all" shows, and when it may give the keyboard to another one (#1385). A change that is not the
/// person's own (a rename, a move, a group, an agent's state, by the CLI, the API or a tool) can take the shown
/// workspace's row out of the sidebar; the keyboard must not go to another workspace then, in the middle of a word. Only
/// the text the person types into the sidebar's filter moves on.
public enum TileSource {
    /// The workspaces to tile, in order: the rows the sidebar shows (`visible`) and, when it has none, the shown workspace
    /// (`shown`) in its place: after the nearest one before it in `all` (the workspaces' order) that has a row.
    public static func tiled(visible: [String], all: [String], shown: String?) -> [String] {
        guard let shown, !visible.contains(shown), let own = all.firstIndex(of: shown) else { return visible }
        let before = all[..<own].last(where: visible.contains).flatMap(visible.firstIndex)
        var tiles = visible
        tiles.insert(shown, at: before.map { $0 + 1 } ?? 0)
        return tiles
    }

    /// The workspace to show instead of `shown` after the sidebar's rows changed; nil: keep it. `filtering`: the person
    /// just changed the filter to a text (not cleared it), which left `shown` out.
    public static func next(visible: [String], shown: String?, filtering: Bool) -> String? {
        guard filtering, shown.map(visible.contains) != true else { return nil }
        return visible.first
    }
}
