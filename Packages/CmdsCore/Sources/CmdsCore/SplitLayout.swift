import CoreGraphics

/// Where a workspace's split tree puts its panes (origin top-left, y down). The split and tab views lay out with these
/// functions, and panes that are not on screen take their size from `paneFrames` (#1175): a terminal in a workspace
/// that is not shown gets the columns and rows it will have when shown, so nothing is resized or redrawn then.
public enum SplitLayout {
    /// What the sizes of panes that are not on screen follow, one value after the other: equal lists give equal
    /// sizes, so panes sized for one need no new pass for the other (#1182). A flat list, cheaper to make and compare
    /// than a text of every tree.
    public enum Input: Equatable, Sendable {
        case workspace(id: String, zoomedPaneID: String?, hasSubagents: Bool)
        case split(SplitAxis, ratio: Double)
        case leaf(shown: String, tabs: Int)
        /// The size of a pane's view and of the terminal in it.
        case pane(id: String, size: CGSize, terminal: CGSize)
    }

    /// Adds `root` to `inputs` in preorder: its splits, leaves and every pane (background tabs too) with its `sizes`.
    public static func appendInputs(of root: SplitNode, to inputs: inout [Input],
                                    sizes: (String) -> (pane: CGSize, terminal: CGSize)) {
        switch root.content {
        case .leaf(let shown):
            inputs.append(.leaf(shown: shown, tabs: root.tabs.count))
            for id in root.tabs {
                let size = sizes(id)
                inputs.append(.pane(id: id, size: size.pane, terminal: size.terminal))
            }
        case .split(let axis, let first, let second):
            inputs.append(.split(axis, ratio: root.ratio))
            appendInputs(of: first, to: &inputs, sizes: sizes)
            appendInputs(of: second, to: &inputs, sizes: sizes)
        }
    }

    /// The two children of a split of `bounds`: `ratio` of the length less the gap to the first (whole points), the
    /// rest after the gap to the second.
    public static func split(_ bounds: CGRect, axis: SplitAxis, ratio: Double, gap: CGFloat) -> (first: CGRect, second: CGRect) {
        switch axis {
        case .horizontal:
            let available = max(bounds.width - gap, 0)
            let firstWidth = (available * CGFloat(ratio)).rounded()
            return (CGRect(x: bounds.minX, y: bounds.minY, width: firstWidth, height: bounds.height),
                    CGRect(x: bounds.minX + firstWidth + gap, y: bounds.minY, width: available - firstWidth,
                           height: bounds.height))
        case .vertical:
            let available = max(bounds.height - gap, 0)
            let firstHeight = (available * CGFloat(ratio)).rounded()
            return (CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: firstHeight),
                    CGRect(x: bounds.minX, y: bounds.minY + firstHeight + gap, width: bounds.width,
                           height: available - firstHeight))
        }
    }

    /// The tab bar along the top of a tab group and the shown pane under it.
    public static func tabGroup(_ bounds: CGRect, barHeight: CGFloat) -> (bar: CGRect, content: CGRect) {
        (CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: barHeight),
         CGRect(x: bounds.minX, y: bounds.minY + barHeight, width: bounds.width,
                height: max(bounds.height - barHeight, 0)))
    }

    /// The frame of every pane of `root` (background tabs too: the place of their group) in `bounds`. The zoomed pane
    /// fills `bounds`; the others get the place they have once the workspace is unzoomed.
    public static func paneFrames(_ root: SplitNode, in bounds: CGRect, zoomedPaneID: String? = nil, gap: CGFloat,
                                  tabBarHeight: CGFloat) -> [String: CGRect] {
        var frames: [String: CGRect] = [:]
        func place(_ node: SplitNode, in rect: CGRect) {
            switch node.content {
            case .leaf:
                let content = node.isTabGroup ? tabGroup(rect, barHeight: tabBarHeight).content : rect
                for id in node.tabs { frames[id] = content }
            case .split(let axis, let first, let second):
                let frames = split(rect, axis: axis, ratio: node.ratio, gap: gap)
                place(first, in: frames.first)
                place(second, in: frames.second)
            }
        }
        place(root, in: bounds)
        if let zoomedPaneID, frames[zoomedPaneID] != nil { frames[zoomedPaneID] = bounds }
        return frames
    }
}
