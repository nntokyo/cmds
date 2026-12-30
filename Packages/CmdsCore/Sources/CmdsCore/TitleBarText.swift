/// How the title bar's width is shared between the title and the buttons at the right (#1423). The title starts at `start`,
/// or, `centred`, in the middle of the window as before macOS 27; then both places are kept free of the buttons.
public struct TitleBarRoom: Equatable, Sendable {
    public var window: Double
    public var start: Double
    /// Kept free before the buttons.
    public var margin: Double
    public var centred: Bool

    public init(window: Double, start: Double, margin: Double, centred: Bool) {
        self.window = window
        self.start = start
        self.margin = margin
        self.centred = centred
    }

    /// What the buttons may take: all but the title, of which a third of the window is kept free at most. `title` is the width
    /// of the whole title, never of a shortened one: buttons would come into the freed room and shorten it further.
    public func forButtons(title: Double) -> Double {
        let kept = min(title, window / 3)
        let beside = window - start - kept - margin
        return centred ? min(beside, (window - kept) / 2 - margin) : beside
    }

    /// What the title may take beside buttons of this width.
    public func forTitle(buttons: Double) -> Double {
        let beside = window - start - buttons - margin
        return centred ? min(beside, window - 2 * (buttons + margin)) : beside
    }
}

/// The window's title and subtitle as they fit between the start of the title and the buttons at the right of the title bar
/// (#1423). macOS writes them as one line, `title – subtitle`, and would draw a long one under the buttons.
public struct TitleBarText: Equatable, Sendable {
    public var title: String
    public var subtitle: String

    public init(title: String, subtitle: String) {
        self.title = title
        self.subtitle = subtitle
    }

    /// The line as macOS writes it.
    public var line: String { subtitle.isEmpty ? title : "\(title) – \(subtitle)" }

    /// This text, or a shorter one that ends in "…". The subtitle (the running command) gives way first, then the title.
    /// At least "…" stays. `width`: how wide a line is drawn.
    public func fitted(room: Double, width: (String) -> Double) -> TitleBarText {
        if width(line) <= room { return self }
        if !subtitle.isEmpty, let short = Self.longest(of: subtitle, where: { width("\(title) – \($0)") <= room }) {
            return TitleBarText(title: title, subtitle: short)
        }
        if width(title) <= room { return TitleBarText(title: title, subtitle: "") }
        return TitleBarText(title: Self.longest(of: title, where: { width($0) <= room }) ?? "…", subtitle: "")
    }

    /// The longest beginning of `text`, at least one character, that fits together with "…"; without a space before the "…".
    private static func longest(of text: String, where fits: (String) -> Bool) -> String? {
        let characters = Array(text)
        func short(_ count: Int) -> String {
            var part = characters.prefix(count)
            while part.count > 1, part.last?.isWhitespace == true { part.removeLast() }
            return String(part) + "…"
        }
        var low = 0, high = characters.count  // `low` characters fit (0: nothing is known to), `high` do not
        while high - low > 1 {
            let middle = (low + high) / 2
            if fits(short(middle)) { low = middle } else { high = middle }
        }
        return low == 0 ? nil : short(low)
    }
}
