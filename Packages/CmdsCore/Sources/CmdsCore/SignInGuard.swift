import Foundation

/// What cmds lets a page load while it signs in for an agent (`browser_sign_in`): asked for every load of the pane, from the moment
/// the form is filled in until the page has moved on. Never logged, and never says an address or the password.
public struct SignInGuard: Sendable {
    /// The longest it lasts, whatever the page does.
    public static let longest: TimeInterval = 60

    /// Where a load goes. A server's redirect stays where its form went.
    public enum Place: Hashable, Sendable { case page, frame, window }

    private let site: PasswordSite
    /// The password as pages in the usual encodings write it.
    private let passwords: [[UInt8]]
    /// Long enough not to be found within other words by chance: 8 letters.
    private let isLong: Bool
    /// Has a letter that separates the parts of an address, so that it may lie across several.
    private let hasSeparator: Bool
    /// Words of the path that say nothing there though the password is the same: those of the page's own path before anything was
    /// filled in (`login`), and the user name (`/users/demo`).
    private let usualSteps: Set<[UInt8]>
    /// What stood after `?` and `#` before anything was filled in, name and value (`next=/admin/`): the same again says nothing.
    private let ownPairs: Set<[UInt8]>
    /// A value that is the user name as a whole says nothing either (`login_hint=me@example.com`).
    private let username: [UInt8]?
    private let end: Date
    /// Until the next page comes, a form goes to the site alone, also when the server passes it on (cmds' own page, #1342).
    private let onlySite: Bool
    /// Where a form was posted to the site itself: a form to another site at that place is the server passing the sign-in on.
    private var posted: Set<Place> = []
    /// The page that was filled in has gone: what the next one sends is its own (the server's answer that hands the sign-in over).
    private var isPageGone = false
    /// Why a load was refused, the first time.
    public private(set) var refusal: BrowserPasswords.SignInProblem?

    public init(site: PasswordSite, page: URL? = nil, username: String? = nil, password: String, onlySite: Bool = false, now: Date = Date()) {
        self.site = site
        self.onlySite = onlySite
        var all: [[UInt8]] = []
        for encoding in [String.Encoding.utf8, .shiftJIS, .japaneseEUC, .isoLatin1] {
            guard let data = password.data(using: encoding), !data.isEmpty else { continue }
            // Also as it is read when the page wrote it without escapes: `%20` in a password is a space then.
            for bytes in Self.readings(Array(data)[...]) where !bytes.isEmpty && !all.contains(bytes) { all.append(bytes) }
        }
        passwords = all
        isLong = password.count >= 8
        hasSeparator = password.contains { "/?#&;=%".contains($0) }
        let steps = page.map { Self.steps(of: $0.absoluteString).map { Self.decoded(Array($0.utf8)[...], plusIsSpace: false) } } ?? []
        self.username = username.flatMap { $0.isEmpty ? nil : Array($0.utf8) }
        let after = page.map { Self.afterPath($0.absoluteString) }
        let route = Self.routeAndRest(after?.fragment ?? "").route.split(separator: "/").map { Self.decoded(Array($0.utf8)[...], plusIsSpace: false) }
        usualSteps = Set(steps + route + (self.username.map { [$0] } ?? []))
        ownPairs = Set([after?.query, after?.fragment].compactMap { $0 }.flatMap(Self.pairs).map { Self.decoded(Array($0.utf8)[...], plusIsSpace: true) })
        end = now.addingTimeInterval(Self.longest)
    }

    /// Whether the load may go on. `isForm`: a form was sent, or the server answered one with another address.
    public mutating func allows(_ url: URL, method: String?, isForm: Bool, place: Place = .page, now: Date = Date()) -> Bool {
        guard now < end else { return true }
        if holdsPassword(url) {
            refusal = refusal ?? .notReady
            return false
        }
        // Without the password in the address only a POST can carry it.
        guard isForm, !isPageGone, method?.uppercased() == "POST" else { return true }
        if PasswordSite(url: url) == site {
            posted.insert(place)
        } else if onlySite || !posted.contains(place) {
            refusal = refusal ?? .otherSite
            return false
        }
        return true
    }

    /// Another page has taken the place of the one that was filled in.
    public mutating func pageCame() { isPageGone = true }

    /// Whether a part of the address is the password: a value or a name of the query or the fragment, or a step of the path. From 8
    /// letters on also when it is within such a part; a shorter one is too often a usual word.
    public func holdsPassword(_ url: URL) -> Bool {
        // `data:` goes nowhere, and may be megabytes long.
        guard !passwords.isEmpty, url.scheme?.lowercased() != "data" else { return false }
        let address = url.absoluteString, after = Self.afterPath(address)
        let query = after.query.map(withoutUsualPairs), fragment = after.fragment.map(withoutUsualPairs)
        if isLong, hasSeparator {
            // `://` only before the path: a text or an address within the address may have one later.
            let place = Self.place(of: address), path = place.range(of: "://").map { place[$0.upperBound...].drop { $0 != "/" } } ?? ""
            let all = String(path) + (query.map { "?" + $0 } ?? "") + (fragment.map { "#" + $0 } ?? "")
            if isPassword(all[...]) { return true }
        }
        // `#/admin/home`: a page that keeps its place after `#` has steps there as in a path.
        let (route, rest) = Self.routeAndRest(fragment ?? "")
        func isNew(_ step: Substring) -> Bool { !usualSteps.contains(Self.decoded(Array(step.utf8)[...], plusIsSpace: false)) }
        // A step there may hold names and values too (`#/home;p=1`).
        let steps = Self.steps(of: address).filter(isNew) + route.split(separator: "/").filter(isNew).flatMap(Self.parts)
        return (steps + Self.signInParts(of: address) + [query ?? "", rest].flatMap(Self.parts)).contains(where: isPassword)
    }

    /// Whether a record of the page's console or requests has the password in it, in an address or in a text: it is not kept then.
    public func hides(_ texts: [String?]) -> Bool {
        texts.contains { text in
            guard let text, !text.isEmpty else { return false }
            return URL(string: text).map(holdsPassword) == true || (isLong && isPassword(text[...]))
        }
    }

    /// Whether a cookie's name or value is the password, or holds a long one, as it is or written for an address.
    public func holdsPassword(_ cookie: HTTPCookie) -> Bool {
        [cookie.name, cookie.value].contains { isPassword($0[...]) || Self.parts($0[...]).contains(where: isPassword) }
    }

    /// Words of the page for a dialog: with the password in them, nothing of them is shown.
    public func hidden(_ text: String) -> Bool { !passwords.isEmpty && (isPassword(text[...]) || Self.words(text).contains(where: isPassword)) }

    private static func words(_ text: String) -> [Substring] { text.split { $0.isWhitespace || "\"'“”‘’「」『』()（）:：,、。".contains($0) } }

    /// A query or fragment without the pairs that say nothing. What separates the others stays: a password may contain it.
    private func withoutUsualPairs(_ text: Substring) -> Substring {
        // What stays of a pair: all, nothing of one that was there before, the name of one with the user name as its value.
        func left(of pair: Substring) -> Substring {
            if ownPairs.contains(Self.decoded(Array(pair.utf8)[...], plusIsSpace: true)) { return "" }
            let start = pair.firstIndex(of: "=").map { pair.index(after: $0) } ?? pair.startIndex, value = Array(pair[start...].utf8)
            return username != nil && [true, false].contains { Self.decoded(value[...], plusIsSpace: $0) == username } ? pair[..<start] : pair
        }
        var result = "", rest = text
        while true {
            let pair = rest.prefix { !"&;?".contains($0) }
            result += left(of: pair)
            rest = rest[pair.endIndex...]
            guard let separator = rest.popFirst() else { return result[...] }
            result.append(separator)
        }
    }

    private func isPassword(_ part: Substring) -> Bool {
        Self.readings(Array(part.utf8)[...]).contains { bytes in
            passwords.contains { bytes == $0 || (isLong && $0.count >= 8 && Self.contains(bytes, $0)) }
        }
    }

    /// As it is written, and with its escapes read up to 3 times (an address within an address within an address).
    private static func readings(_ bytes: ArraySlice<UInt8>) -> [[UInt8]] {
        var all = [Array(bytes)]
        for plusIsSpace in [true, false] {
            var last = Array(bytes)
            for _ in 0..<3 {
                let next = decoded(last[...], plusIsSpace: plusIsSpace)
                guard next != last else { break }
                all.append(next)
                last = next
            }
        }
        return all
    }

    /// Whether a frame with this origin is another site's. A sandboxed frame has none (no host): then the address it was loaded from
    /// says whose it is, and one without such an address (`srcdoc`) is the page's own.
    func isAnotherSite(scheme: String, host: String, port: Int, loadedFrom address: URL?) -> Bool {
        guard host.isEmpty else {
            // An IPv6 address comes in brackets.
            return PasswordSite(scheme: scheme, host: host.trimmingCharacters(in: ["[", "]"]), port: port == 0 ? nil : port) != site
        }
        return PasswordSite(url: address).map { $0 != site } ?? false
    }

    /// The site and path of an address, without its query and fragment.
    private static func place(of address: String) -> Substring { address.prefix { $0 != "#" && $0 != "?" } }

    /// The steps of the path, without the site.
    private static func steps(of address: String) -> [Substring] {
        let place = place(of: address)
        guard let start = place.range(of: "://") else { return place.split(separator: "/") }
        return place[start.upperBound...].split(separator: "/", omittingEmptySubsequences: false).dropFirst().filter { !$0.isEmpty }
    }

    /// A user name and password written before the site.
    private static func signInParts(of address: String) -> [Substring] {
        let place = place(of: address)
        guard let start = place.range(of: "://") else { return [] }
        let host = place[start.upperBound...].prefix { $0 != "/" }
        return host.lastIndex(of: "@").map { host[..<$0].split(separator: ":") } ?? []
    }

    private static func afterPath(_ address: String) -> (query: Substring?, fragment: Substring?) {
        let rest = address.prefix { $0 != "#" }
        return (rest.firstIndex(of: "?").map { rest[rest.index(after: $0)...] },
                address.firstIndex(of: "#").map { address[address.index(after: $0)...] })
    }

    /// A fragment that is a place within the page (`/admin/users?id=1`, `!/admin`): its path, and what follows. Else no path.
    private static func routeAndRest(_ fragment: Substring) -> (route: Substring, rest: Substring) {
        guard fragment.hasPrefix("/") || fragment.hasPrefix("!/") else { return ("", fragment) }
        let route = fragment.prefix { $0 != "?" }
        return (route.drop { $0 == "!" }, fragment[route.endIndex...].dropFirst())
    }

    private static func pairs(_ text: Substring) -> [Substring] { text.split { "&;?".contains($0) } }

    /// The names and values in a query or fragment, their steps, and all of it as a whole, as a page may write the password there
    /// without the usual escapes.
    private static func parts(_ text: Substring) -> [Substring] {
        var parts = [text]
        for piece in pairs(text).flatMap({ [$0] + $0.split(separator: "/") }) {
            parts.append(piece)
            if let equals = piece.firstIndex(of: "=") { parts += [piece[..<equals], piece[piece.index(after: equals)...]] }
        }
        return parts
    }

    private static func decoded(_ slice: ArraySlice<UInt8>, plusIsSpace: Bool) -> [UInt8] {
        let bytes = Array(slice)
        var out: [UInt8] = [], i = 0
        out.reserveCapacity(bytes.count)
        func digit(_ byte: UInt8) -> UInt8? { Character(UnicodeScalar(byte)).hexDigitValue.map(UInt8.init) }
        while i < bytes.count {
            if bytes[i] == UInt8(ascii: "%"), i + 2 < bytes.count, let high = digit(bytes[i + 1]), let low = digit(bytes[i + 2]) {
                out.append(high << 4 | low)
                i += 3
            } else {
                out.append(plusIsSpace && bytes[i] == UInt8(ascii: "+") ? UInt8(ascii: " ") : bytes[i])
                i += 1
            }
        }
        return out
    }

    private static func contains(_ bytes: [UInt8], _ part: [UInt8]) -> Bool {
        guard bytes.count >= part.count else { return false }
        return (0...(bytes.count - part.count)).contains { bytes[$0..<($0 + part.count)].elementsEqual(part) }
    }
}

#if os(macOS)
import WebKit

extension SignInGuard {
    /// The address the view shows and those its Back and Forward lead to.
    @MainActor
    public static func addresses(of view: WKWebView) -> Set<URL> {
        let list = view.backForwardList, items = list.backList + list.forwardList + [list.currentItem].compactMap { $0 }
        return Set(([view.url] + items.flatMap { [$0.url, $0.initialURL] }).compactMap { $0 })
    }

    /// Whether the password is in one of them that was not there `before` anything was filled in: `history.pushState` and
    /// `replaceState` change the address without a load that could be refused.
    @MainActor
    public func isPasswordInAddresses(of view: WKWebView, before: Set<URL>) -> Bool {
        Self.addresses(of: view).subtracting(before).contains(where: holdsPassword)
    }

    /// Asked by the pane's navigation delegate. `page`: the web view that is signed in to; its popups share the delegate.
    @MainActor
    public mutating func allows(_ action: WKNavigationAction, in view: WKWebView, page: WKWebView?) -> Bool {
        guard let url = action.request.url else { return true }
        let place: Place = view !== page ? .window : action.targetFrame.map { $0.isMainFrame ? .page : .frame } ?? .window
        // A frame or popup of another site sends its own: a risk check, a sign-in kept alive. Not the form that was filled in.
        let source = action.sourceFrame, from = source.securityOrigin
        let isForeign = !(view === page && source.isMainFrame)
            && isAnotherSite(scheme: from.protocol, host: from.host, port: from.port, loadedFrom: source.request.url)
        return allows(url, method: action.request.httpMethod,
                      isForm: !isForeign && [.formSubmitted, .formResubmitted].contains(action.navigationType), place: place)
    }
}
#endif
