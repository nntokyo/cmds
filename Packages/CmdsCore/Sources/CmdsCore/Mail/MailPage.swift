import Foundation

/// A mail as a web page that reaches nothing (#1444). The web view that shows it has JavaScript off, keeps nothing, and follows no
/// navigation; this is the part that holds without it: a policy that loads nothing from the network, and none of the tags that act
/// outside a policy (`link` can open a connection ahead of time, `meta` can reload).
public struct MailPage: Equatable, Sendable {
    public var html: String
    /// There are pictures on servers, not shown: loading one tells the sender that the mail was read, when and where.
    public var hidesRemotePictures = false
    /// The HTML is too large to be shown as a page: its text, or its beginning, stands here instead.
    public var isIncomplete = false

    /// Pictures in the mail itself that are put into the page.
    static let maxPictureBytes = 20 * 1024 * 1024
    static let maxHTMLBytes = 5 * 1024 * 1024

    /// `showsHTML` false: the text, also when there is HTML.
    public init(_ content: MailPart.Content, showsHTML: Bool = true, remotePictures: Bool = false) {
        guard showsHTML || content.text == nil, let mail = content.html, mail.utf8.count <= Self.maxHTMLBytes else {
            isIncomplete = showsHTML && content.html != nil
            let text = content.text ?? content.html.map { String($0.prefix(Self.maxHTMLBytes)) } ?? ""
            html = Self.page("<pre>\(PreviewHTML.escape(text))</pre>", remotePictures: false)
            return
        }
        var body = Self.withoutActiveTags(mail)
        hidesRemotePictures = !remotePictures && Self.asksServers(body)
        body = Self.withPictures(body, content.attachments)
        html = Self.page(body, remotePictures: remotePictures)
    }

    private static func page(_ body: String, remotePictures: Bool) -> String {
        """
        <!DOCTYPE html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(policy(remotePictures: remotePictures))">
        <meta name="referrer" content="no-referrer"><meta name="color-scheme" content="light">
        <style>body{margin:16px;font:13px -apple-system,sans-serif;background:#fff;color:#1d1d1f;overflow-wrap:anywhere}
        pre{white-space:pre-wrap;font:inherit;margin:0}img{max-width:100%;height:auto}</style></head><body>\(body)</body></html>
        """
    }

    /// Inline styles only: a style can name a picture, which `img-src` decides on.
    static func policy(remotePictures: Bool) -> String {
        "default-src 'none'; img-src data:\(remotePictures ? " https:" : ""); style-src 'unsafe-inline'; form-action 'none'; base-uri 'none'; frame-src 'none'"
    }

    /// The same once more, for the web view (WebKit's content rules know no `|`): every request is blocked, but for the page itself and,
    /// once asked for, pictures.
    public static func contentRules(remotePictures: Bool) -> String {
        func pass(_ filter: String, _ more: String = "") -> String {
            #",{"trigger":{"url-filter":"\#(filter)"\#(more)},"action":{"type":"ignore-previous-rules"}}"#
        }
        return #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}}"# + pass("^about:") + pass("^data:")
            + (remotePictures ? pass("^https://", #","resource-type":["image"]"#) : "") + "]"
    }

    /// A tag begins with `<` and its name, wherever it stands: each such place becomes a tag that no browser knows.
    private static let active = regex(
        #"<(/?)(script|link|meta|base|iframe|frame|frameset|object|embed|applet|form|input|button|textarea|select|video|audio|source|track|portal|noscript|template|plaintext|dialog)(?=[\s/>])"#)
    /// Only for the offer to load them. No repeat runs into the next one: a mail made of `src=` or spaces must not take minutes.
    private static let remote = regex(#"(?:src|srcset|background|poster|data)\s{0,20}=\s{0,20}["']?[^"'>=]*?//|(?:url|image-set)\(\s{0,20}["']?\s{0,20}(?:https?:)?//|@import"#)
    private static let picture = regex(#"cid:([^"'\s>)]{1,300})"#)

    static func withoutActiveTags(_ html: String) -> String {
        active.stringByReplacingMatches(in: html, range: NSRange(html.startIndex..., in: html), withTemplate: "<$1x-$2")
    }

    static func asksServers(_ html: String) -> Bool {
        remote.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)) != nil
    }

    /// `cid:` names a picture of the same mail. An SVG is left out: it is a document of its own.
    private static func withPictures(_ html: String, _ attachments: [MailPart]) -> String {
        var pictures: [String: MailPart] = [:]
        for part in attachments where ["image/png", "image/jpeg", "image/gif", "image/webp", "image/jpg"].contains(part.type) {
            if let id = part.contentID { pictures[id] = pictures[id] ?? part }
        }
        guard !pictures.isEmpty else { return html }
        var out = "", from = html.startIndex, left = maxPictureBytes, made: [String: String] = [:]
        for match in picture.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let whole = Range(match.range, in: html), let name = Range(match.range(at: 1), in: html) else { continue }
            let id = html[name].removingPercentEncoding ?? String(html[name])
            if made[id] == nil, let part = pictures[id] { made[id] = "data:\(part.type);base64," + part.data.base64EncodedString() }
            guard let data = made[id], data.utf8.count <= left else { continue }
            left -= data.utf8.count
            out += html[from..<whole.lowerBound] + data
            from = whole.upperBound
        }
        return out + html[from...]
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }

    // MARK: Attachments

    /// Endings Quick Look may be given besides pictures, PDF, text, sound and films. No Word, Excel, PowerPoint, Pages or Markdown file: they can name
    /// pictures on a server, and whether the reader of the Mac asks for them is not known.
    public static let previewedEndings: Set<String> = ["csv"]
    public static let unpreviewedEndings: Set<String> = ["md", "markdown", "mdown", "doc", "docx", "docm", "dot", "dotx", "xls", "xlsx", "xlsm", "ppt", "pptx", "pps", "pages",
                                                        "numbers", "key", "odt", "ods", "odp", "m3u", "m3u8", "pls"]

    /// Rich text by its first bytes: a web page named `.rtf` would be shown as a page.
    public static func isWhatItsEndingSays(_ data: Data, ending: String) -> Bool { ending.lowercased() != "rtf" || data.starts(with: Data("{\\rtf".utf8)) }

    // MARK: Links

    /// What a click on a link may open, after the person saw the address: a web page, or a new mail.
    public static func opens(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "mailto" || (["http", "https"].contains(scheme) && url.host?.isEmpty == false)
    }
}
