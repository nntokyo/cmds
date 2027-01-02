/// The ways a pane can be arranged, and what each kind of pane answers to them (#1480).
///
/// The table with how each case was checked is in docs/internals/pane-arrangement.md; `PaneArrangementTests` compares it
/// with this file. There is no `default` here on purpose: a new kind of pane does not build until it has an answer.
public enum PaneArrangement: String, CaseIterable, Sendable {
    case dropOnEdge = "Drop on an edge"
    case swap = "Swap two panes"
    case joinTabs = "Make it a tab"
    case reorderTabs = "Reorder tabs"
    case leaveTabs = "Tab to a split"
    case hideAndShow = "Show another tab, and back"
    case zoom = "Zoom"
    case tiledView = "Tiled view"
    case otherWorkspace = "To another workspace"
    case newWorkspace = "To a new workspace"
    case resize = "Narrow and wide again"
    case restart = "Order after a restart"
    case phone = "Order on the phone"
    case duplicateTab = "Duplicate Tab"
    case export = "Export Workspaces"

    public enum Answer: Equatable, Sendable {
        case works
        /// The menus do not offer it, or the guide says what happens instead.
        case notApplicable
    }

    public func answer(for kind: PaneKind) -> Answer {
        switch kind {
        case .terminal, .browser, .preview, .files:
            return .works
        case .mail:
            switch self {
            // A workspace opens one mail pane: each has a connection of its own. Accounts stay on this Mac.
            case .duplicateTab, .export: return .notApplicable
            case .dropOnEdge, .swap, .joinTabs, .reorderTabs, .leaveTabs, .hideAndShow, .zoom, .tiledView, .otherWorkspace,
                 .newWorkspace, .resize, .restart, .phone: return .works
            }
        }
    }
}
