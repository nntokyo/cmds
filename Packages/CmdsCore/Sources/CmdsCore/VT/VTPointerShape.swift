/// The pointer over a terminal, as OSC 22 names it: the names of CSS (libghostty's `MouseShape`).
public enum VTPointerShape: String, Sendable {
    case `default`, help, pointer, progress, wait, cell, crosshair, text, alias, copy, move, grab, grabbing
    case contextMenu = "context-menu", verticalText = "vertical-text", noDrop = "no-drop", notAllowed = "not-allowed"
    case allScroll = "all-scroll", colResize = "col-resize", rowResize = "row-resize"
    case nResize = "n-resize", eResize = "e-resize", sResize = "s-resize", wResize = "w-resize"
    case neResize = "ne-resize", nwResize = "nw-resize", seResize = "se-resize", swResize = "sw-resize"
    case ewResize = "ew-resize", nsResize = "ns-resize", neswResize = "nesw-resize", nwseResize = "nwse-resize"
    case zoomIn = "zoom-in", zoomOut = "zoom-out"

    /// A name of CSS, or one xterm and foot know from X11.
    init?(name: String) {
        guard let shape = Self(rawValue: name) ?? Self.x11[name] else { return nil }
        self = shape
    }

    private static let x11: [String: Self] = [
        "left_ptr": .default, "question_arrow": .help, "hand": .pointer, "left_ptr_watch": .progress, "watch": .wait,
        "cross": .crosshair, "xterm": .text, "dnd-link": .alias, "dnd-copy": .copy, "dnd-move": .move,
        "dnd-no-drop": .noDrop, "crossed_circle": .notAllowed, "hand1": .grab, "right_side": .eResize, "top_side": .nResize,
        "top_right_corner": .neResize, "top_left_corner": .nwResize, "bottom_side": .sResize,
        "bottom_right_corner": .seResize, "bottom_left_corner": .swResize, "left_side": .wResize, "fleur": .allScroll,
    ]

    /// What a pressed or released modifier key shows instead of the program's shape (`keyToMouseShape`): that a drag
    /// would select text, or a rectangle of it. Nil: nothing.
    public static func whileSelecting(shift: Bool, option: Bool, reportsMouse: Bool) -> Self? {
        if option, shift || !reportsMouse { return .crosshair }
        return shift ? .text : nil
    }
}
