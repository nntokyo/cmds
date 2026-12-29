import Foundation

/// How a preview pane shows a file: rendered by cmds (Markdown, diffs) or by Quick Look.
public enum PreviewFormat: String, Sendable {
    case markdown
    case diff
    case quickLook
    /// Source code with line numbers (`SourceHTML`): a browser pane's page source.
    case source
    /// A GitHub repository's issues (`IssuesHTML`, #1119): the pane's path is a folder of the repository.
    case issues

    /// From the file name: `.md`/`.markdown` → markdown, `.diff`/`.patch` → diff, anything else Quick Look.
    public static func forFile(_ path: String) -> PreviewFormat {
        switch (path as NSString).pathExtension.lowercased() {
        case "md", "markdown", "mdown", "mkd": return .markdown
        case "diff", "patch": return .diff
        default: return .quickLook
        }
    }

    /// Text formats are read (and capped) by cmds itself.
    public static let maxRenderedBytes = 8 * 1024 * 1024
}

/// Shared page shell, escaping and link policy for the HTML that preview panes render.
public enum PreviewHTML {
    public static func escape(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&#39;"
            default: result.append(character)
            }
        }
        return result
    }

    /// Link/image targets allowed in rendered documents: http(s), mailto, file, and scheme-less (relative paths,
    /// `#anchors`). Anything else (`javascript:`, `data:`…) is dropped (nil).
    public static func safeURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Control characters (tab, newline, C0, DEL) anywhere: the browser drops them from a URL, so `\u{1}javascript:`
        // or `cmds-map-\naction:` would pass the scheme check below as a relative link and then become that scheme.
        guard !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return nil }
        if let colon = trimmed.firstIndex(of: ":"),
           trimmed[..<colon].range(of: #"^[A-Za-z][A-Za-z0-9+.-]*$"#, options: .regularExpression) != nil {
            let scheme = trimmed[..<colon].lowercased()
            return ["http", "https", "mailto", "file"].contains(scheme) ? trimmed : nil
        }
        return trimmed
    }

    /// The page laid out for a phone's screen width (the pages are made for a Mac window): a viewport tag in its head.
    public static func forPhoneScreen(_ page: String) -> String {
        guard let head = page.range(of: "<head>") else { return page }
        return page.replacingCharacters(
            in: head, with: #"<head><meta name="viewport" content="width=device-width, initial-scale=1">"#)
    }

    /// `media`: where pictures and videos may load from (a local document's: anywhere; text from other people, as an
    /// issue's: only its own site, so an address in it cannot tell anyone the page was read).
    public static func page(title: String, bodyClass: String, body: String, extraCSS: String = "",
                            media: String = "*") -> String {
        """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src \(escape(media)) data: blob:; style-src 'unsafe-inline'; media-src \(escape(media))">
        <meta name="color-scheme" content="light dark">
        <title>\(escape(title))</title>
        <style>\(css)\(extraCSS)</style>
        </head><body class="\(bodyClass)">
        \(body)
        </body></html>
        """
    }

    /// GitHub-like styling, light and dark.
    public static let css = """
        :root { color-scheme: light dark; --fg:#1f2328; --muted:#59636e; --bg:#ffffff; --border:#d1d9e0; --code-bg:#f6f8fa;
          --link:#0969da; --add-bg:#dafbe1; --add-fg:#116329; --del-bg:#ffebe9; --del-fg:#a40e26; --hunk-bg:#ddf4ff;
          --hunk-fg:#0550ae; --meta-bg:#f6f8fa; }
        @media (prefers-color-scheme: dark) { :root { --fg:#e6edf3; --muted:#9198a1; --bg:#0d1117; --border:#3d444d;
          --code-bg:#151b23; --link:#4493f8; --add-bg:rgba(46,160,67,0.18); --add-fg:#3fb950; --del-bg:rgba(248,81,73,0.18);
          --del-fg:#f85149; --hunk-bg:rgba(56,139,253,0.15); --hunk-fg:#79c0ff; --meta-bg:#151b23; } }
        html { background: var(--bg); }
        body { margin: 0; color: var(--fg); background: var(--bg);
          font: 14px/1.6 -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; -webkit-text-size-adjust: 100%; }
        body.markdown { padding: 20px 28px 40px; max-width: 900px; }
        a { color: var(--link); text-decoration: none; } a:hover { text-decoration: underline; }
        h1, h2, h3, h4, h5, h6 { margin: 24px 0 12px; font-weight: 600; line-height: 1.25; }
        h1 { font-size: 2em; padding-bottom: .3em; border-bottom: 1px solid var(--border); }
        h2 { font-size: 1.5em; padding-bottom: .3em; border-bottom: 1px solid var(--border); }
        h3 { font-size: 1.25em; } h4 { font-size: 1em; } h5 { font-size: .875em; } h6 { font-size: .85em; color: var(--muted); }
        body > :first-child { margin-top: 0; }
        p, ul, ol, blockquote, pre, table { margin: 0 0 16px; }
        ul, ol { padding-left: 2em; } li + li { margin-top: .25em; } li > ul, li > ol { margin-bottom: 0; }
        li.task { list-style: none; } li.task input { margin: 0 .3em 0 -1.4em; vertical-align: middle; }
        blockquote { padding: 0 1em; color: var(--muted); border-left: .25em solid var(--border); }
        code, pre { font: 12px/1.45 ui-monospace, "SF Mono", Menlo, monospace; }
        code { padding: .2em .4em; background: var(--code-bg); border-radius: 6px; font-size: 85%; }
        pre { padding: 16px; overflow: auto; background: var(--code-bg); border-radius: 6px; }
        pre code { padding: 0; background: none; font-size: 100%; }
        hr { height: .25em; padding: 0; margin: 24px 0; background: var(--border); border: 0; }
        table { border-collapse: collapse; display: block; overflow: auto; }
        th, td { padding: 6px 13px; border: 1px solid var(--border); } th { font-weight: 600; }
        tr:nth-child(2n) td { background: var(--code-bg); }
        img { max-width: 100%; }
        body.diff { padding: 0; }
        .file { margin: 12px; border: 1px solid var(--border); border-radius: 6px; overflow: hidden; }
        .files { margin: 12px; font-size: 12px; } .files summary { font-weight: 600; cursor: pointer; }
        .files ul { max-height: 40vh; overflow-y: auto; margin: 6px 0 0; padding: 4px 12px; border: 1px solid var(--border); border-radius: 6px; list-style: none; }
        .files li { margin: 0; overflow-wrap: anywhere; font-family: ui-monospace, "SF Mono", Menlo, monospace; } .files .stat { font-weight: 400; white-space: nowrap; }
        .files a:focus-visible, .files summary:focus-visible { outline: 2px solid var(--link); outline-offset: 1px; }
        [tabindex="-1"]:focus { outline: none; }
        .file-name { margin: 0; padding: 8px 12px; background: var(--meta-bg); border-bottom: 1px solid var(--border);
          font: 600 12px ui-monospace, "SF Mono", Menlo, monospace; }
        .file-name .stat { float: right; font-weight: 400; } .stat .a { color: var(--add-fg); } .stat .d { color: var(--del-fg); }
        table.diff { display: table; width: 100%; margin: 0; border: 0; font: 12px/1.5 ui-monospace, "SF Mono", Menlo, monospace; }
        table.diff td { border: 0; padding: 0 8px; white-space: pre-wrap; word-break: break-all; background: none; vertical-align: top; }
        table.diff td.ln { width: 1%; min-width: 3ch; text-align: right; color: var(--muted); user-select: none; white-space: nowrap; }
        table.diff tr.add td { background: var(--add-bg); } table.diff tr.del td { background: var(--del-bg); }
        table.diff tr.add td.code::before { content: "+"; color: var(--add-fg); }
        table.diff tr.del td.code::before { content: "-"; color: var(--del-fg); }
        table.diff tr.ctx td.code::before { content: " "; }
        table.diff tr.hunk td { background: var(--hunk-bg); color: var(--hunk-fg); }
        table.diff tr.meta td { color: var(--muted); }
        figure.cmds-map { margin: 0 0 16px; overflow-x: auto; }
        figure.cmds-map svg { max-width: none; font: 13px -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; }
        figure.cmds-map.mindmap svg { max-width: 100%; height: auto; }
        figure.cmds-map text { fill: var(--fg); }
        figure.cmds-map a text { fill: var(--link); }
        .cmds-map .edge { fill: none; stroke-width: 2; opacity: .7; }
        .cmds-map .node rect, .cmds-map .node circle, .cmds-map .node path { stroke-width: 1.5; }
        .cmds-map .node .under { fill: none; }
        .cmds-map .root text { font-weight: 600; }
        .cmds-map { --danger: #cf222e; }
        .cmds-map .l0 { --hue: #8250df; } .cmds-map .l1 { --hue: #0969da; } .cmds-map .l2 { --hue: #1a7f37; }
        .cmds-map .l3 { --hue: #9a6700; } .cmds-map .l4 { --hue: #cf222e; } .cmds-map .l5 { --hue: #bf3989; }
        @media (prefers-color-scheme: dark) {
          .cmds-map { --danger: #f85149; }
          .cmds-map .l0 { --hue: #a371f7; } .cmds-map .l1 { --hue: #4493f8; } .cmds-map .l2 { --hue: #3fb950; }
          .cmds-map .l3 { --hue: #d29922; } .cmds-map .l4 { --hue: #f85149; } .cmds-map .l5 { --hue: #db61a2; } }
        .cmds-map .edge { stroke: var(--hue); }
        .cmds-map .node > rect, .cmds-map .node > circle, .cmds-map .node > path { fill: var(--code-bg); stroke: var(--hue); }
        .cmds-map .gantt-title, .cmds-map .title { font-weight: 600; font-size: 15px; }
        .cmds-map .section { font-weight: 600; fill: var(--muted); }
        .cmds-map .axis { fill: var(--muted); font-size: 11px; }
        .cmds-map .tick { stroke: var(--border); stroke-width: 1; }
        .cmds-map .today { stroke: var(--danger); stroke-width: 2; }
        .cmds-map .task rect, .cmds-map .task path { stroke-width: 1.5; }
        .cmds-map .task.planned rect, .cmds-map .task.planned path { fill: var(--bg); stroke: var(--link); }
        .cmds-map .task.active rect, .cmds-map .task.active path { fill: var(--link); stroke: var(--link); }
        .cmds-map .task.done rect, .cmds-map .task.done path { fill: var(--muted); stroke: var(--muted); opacity: .55; }
        .cmds-map .task.crit rect, .cmds-map .task.crit path { stroke: var(--danger); }
        .cmds-map .task.crit rect.edge { fill: var(--danger); stroke: none; opacity: 1; }
        .cmds-map .entity rect { fill: var(--code-bg); stroke: var(--muted); stroke-width: 1.2; }
        .cmds-map .entity rect.head { fill: var(--border); }
        .cmds-map .entity .name { font-weight: 600; }
        .cmds-map .entity .row { stroke: var(--border); stroke-width: 1; }
        .cmds-map .entity .type, .cmds-map .entity .keys, .cmds-map .entity .comment { fill: var(--muted); font-size: 12px; }
        .cmds-map .entity .attr { font-size: 12px; }
        .cmds-map .rel { fill: none; stroke: var(--fg); stroke-width: 1.3; opacity: .75; }
        .cmds-map .rel.dashed { stroke-dasharray: 6 4; }
        .cmds-map .mark path { fill: none; stroke: var(--fg); stroke-width: 1.3; }
        .cmds-map .mark circle { fill: var(--bg); stroke: var(--fg); stroke-width: 1.3; }
        .cmds-map .rel-label rect { fill: var(--bg); }
        .cmds-map .rel-label text { font-size: 12px; }
        figure.cmds-map.er[data-ready] { overflow: visible; }
        .er-bar { display: flex; align-items: center; gap: 4px; margin-bottom: 4px; font-size: 12px; color: var(--muted); }
        .er-bar button { flex: none; white-space: nowrap; font: inherit; color: var(--fg); background: var(--code-bg); border: 1px solid var(--border); border-radius: 5px; padding: 1px 8px; min-width: 26px; }
        .er-bar button:hover { border-color: var(--muted); }
        .er-bar button:focus-visible, .cmds-map .entity:focus-visible { outline: 2px solid var(--link); outline-offset: 2px; }
        .er-pct { min-width: 40px; text-align: center; font-variant-numeric: tabular-nums; }
        .er-hint { min-width: 0; margin-left: 8px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
        .er-view { overflow: auto; max-height: 75vh; border: 1px solid var(--border); border-radius: 6px; cursor: grab; }
        .er-view.panning { cursor: grabbing; }
        .er-view svg { display: block; }
        figure.er[data-ready] .entity { cursor: pointer; }
        figure.er.dragging .entity { cursor: grabbing; }
        .cmds-map .moving { opacity: .15; }
        figure.er.focused svg [data-e]:not(.on), figure.er.focused svg [data-r]:not(.on) { opacity: .18; }
        .cmds-map .entity.chosen > rect:first-of-type { stroke: var(--link); stroke-width: 2.5; }
        .cmds-map .rel.on { stroke: var(--link); stroke-width: 2; }
        .er-detail { position: relative; margin-top: 8px; padding: 8px 32px 8px 12px; border: 1px solid var(--border); border-radius: 6px; background: var(--code-bg); font-size: 13px; }
        .er-detail table { margin: 0 0 6px; }
        .er-detail caption { text-align: left; font-weight: 600; padding-bottom: 4px; }
        .er-detail ul { margin: 4px 0 0; }
        .er-edit { float: right; margin: 0 0 4px 8px; font: inherit; color: var(--fg); background: var(--bg); border: 1px solid var(--border); border-radius: 5px; padding: 1px 10px; }
        .er-close { position: absolute; top: 4px; right: 6px; border: none; background: none; color: var(--muted); font-size: 16px; }
        .cmds-map-text { position: absolute; width: 1px; height: 1px; overflow: hidden; clip: rect(0 0 0 0); white-space: nowrap; }
        .cmds-map-note { color: var(--muted); font-size: 12px; margin-top: -10px; }
        @media print { figure.cmds-map { overflow: visible; } figure.cmds-map svg { max-width: 100%; min-width: 0 !important; height: auto; } .er-bar, .er-detail { display: none; } .er-view { max-height: none; overflow: visible; border: none; } }
        """
}
