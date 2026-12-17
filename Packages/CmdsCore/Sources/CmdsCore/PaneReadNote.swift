/// What `cmds read --lines N` and the MCP tool `terminal_read` add when they return fewer lines than asked because
/// the pane has no rows above its screen (#969): full-screen programs (Claude Code, vim, less) draw on the alternate
/// screen, which keeps no scrollback, so a reader asking for 3000 lines gets one screenful without knowing why.
public enum PaneReadNote {
    /// The note, or nil when nothing needs saying: no lines asked for, the app did not report `history` (an older
    /// app), rows exist above the screen, or the text already has the lines asked for.
    public static func noScrollback(asked: Int?, history: Int?, text: String) -> String? {
        guard let asked, history == 0 else { return nil }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let count = text.hasSuffix("\n") ? lines.count - 1 : lines.count
        guard count < asked else { return nil }
        return "\(count) of \(asked) lines: the pane has no rows above its screen (nothing has scrolled off yet, or "
            + "a full-screen program such as Claude Code, vim or less is running; those keep no scrollback)"
    }
}
