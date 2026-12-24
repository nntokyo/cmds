import AppKit

/// The conversation's rows, one below the other (#1280). A stack view ties all of them together with constraints: with
/// some hundred long messages Auto Layout then takes seconds for one change, again when the chat comes back into its
/// window. Here each row lies in a box with a plain frame, so a row's constraints reach no further than its box, and
/// the boxes are placed by adding up their heights.
@MainActor
final class ChatRows: NSView {
    private let spacing: CGFloat = 10
    var edgeInsets = NSEdgeInsets() { didSet { needsLayout = true } }
    private var boxes: [Box] = []
    /// `layout` runs: the rows it measures need no second one.
    private var placing = false
    private lazy var height = heightAnchor.constraint(equalToConstant: 0)

    override var isFlipped: Bool { true }

    var rows: [NSView] { boxes.map(\.row) }

    /// The width a row has; 0 before the chat has one.
    var rowWidth: CGFloat { max(0, bounds.width - edgeInsets.left - edgeInsets.right) }

    /// Adds `row` at `index` (the end when nil). `fills`: as wide as the chat, otherwise as wide as it wants to be.
    func insert(_ row: NSView, at index: Int? = nil, fills: Bool = true) {
        let index = index ?? boxes.count
        let box = Box(row, fills: fills)
        box.frame = NSRect(x: edgeInsets.left, y: 0, width: rowWidth, height: 0)
        box.changed = { [weak self] in if self?.placing == false { self?.stackUp() } }
        // Subviews in reading order, for VoiceOver and the Tab key.
        if index < boxes.count { addSubview(box, positioned: .below, relativeTo: boxes[index]) } else { addSubview(box) }
        boxes.insert(box, at: index)
        needsLayout = true
    }

    func remove(_ row: NSView) {
        guard let index = boxes.firstIndex(where: { $0.row === row }) else { return }
        row.removeFromSuperview()
        boxes.remove(at: index).removeFromSuperview()
        needsLayout = true
    }

    /// Where `row` is, from the top of the conversation.
    func frame(of row: NSView) -> NSRect { row.superview?.frame ?? .zero }

    /// Lays out now what `root` (which holds the rows) needs, until this view is as high as its rows: that takes a second
    /// pass, a row with a new height or a scroll bar that narrows the rows a third.
    func layOut(in root: NSView) {
        for _ in 0..<4 {
            let width = bounds.width
            root.layoutSubtreeIfNeeded()
            if !needsLayout, bounds.width == width, !height.isActive || abs(bounds.height - height.constant) < 1 { return }
        }
    }

    override func layout() {
        super.layout()
        let width = rowWidth
        guard width > 0 else { return }
        placing = true
        for box in boxes {
            if box.frame.width != width { box.setFrameSize(NSSize(width: width, height: box.frame.height)) }
            box.layoutSubtreeIfNeeded()
        }
        placing = false
        stackUp()
    }

    /// Places the boxes, each as high as its row is now.
    private func stackUp() {
        var y = edgeInsets.top
        for (index, box) in boxes.enumerated() {
            if index > 0 { y += spacing }
            let frame = NSRect(x: edgeInsets.left, y: y, width: box.frame.width, height: box.row.frame.height)
            if box.frame != frame { box.frame = frame }
            y = frame.maxY
        }
        y += edgeInsets.bottom
        if height.constant != y { height.constant = y }
        if !height.isActive { height.isActive = true }
    }

    /// Holds one row at its top; its frame is set by `ChatRows`, so nothing in the row can widen the chat.
    private final class Box: NSView {
        let row: NSView
        var changed: () -> Void = {}

        override var isFlipped: Bool { true }

        init(_ row: NSView, fills: Bool) {
            self.row = row
            super.init(frame: .zero)
            row.translatesAutoresizingMaskIntoConstraints = false
            addSubview(row)
            let width = fills ? row.widthAnchor.constraint(equalTo: widthAnchor) : row.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor)
            // Above a bubble's preferred width, so a long prompt wraps; below required, for the moment the chat has no
            // width yet.
            width.priority = NSLayoutConstraint.Priority(999)
            NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: leadingAnchor), row.topAnchor.constraint(equalTo: topAnchor), width])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        /// The row's own change (a tool call opened, a reply drawn again): the rows below move.
        override func layout() {
            super.layout()
            if row.superview === self, row.frame.height != frame.height { changed() }
        }
    }
}
