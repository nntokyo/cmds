import Foundation

// Passwords of browser panes kept in the login Keychain (#503; docs/guide/workspaces-and-panes.md "Passwords"). The
// rules decided here (which sites, what is saved, what the page scripts do) are kept apart from the app so they can be
// tested; the Keychain and the UI are in App/Sources/Browser/BrowserPane+Passwords.swift. Security model in #503:
// capture only on the user's own (trusted) events, in a content world of its own, exact origins, https only.

/// The site a password belongs to: its origin (scheme, host, port). Only https sites, and http on this Mac's own loopback
/// names (a dev server); passwords are never saved for, or filled into, a page that would send them unencrypted.
public struct PasswordSite: Hashable, Codable, Sendable, Comparable {
    public let scheme: String
    /// Lowercased.
    public let host: String
    /// Always set (443 / 80 when the URL has none), so a Keychain query never matches another port.
    public let port: Int

    public init?(scheme: String, host: String, port: Int?) {
        let scheme = scheme.lowercased()
        let host = host.lowercased()
        guard !host.isEmpty, host.count <= 253 else { return nil }
        switch scheme {
        case "https": break
        case "http": guard PortForward.isLoopback(host) else { return nil }
        default: return nil
        }
        let port = port ?? (scheme == "https" ? 443 : 80)
        guard (1...65535).contains(port) else { return nil }
        self.scheme = scheme
        self.host = host
        self.port = port
    }

    /// The site of a page; nil for pages passwords are never kept for (other schemes, http on the internet).
    public init?(url: URL?) {
        guard let url, let scheme = url.scheme, let host = url.host(percentEncoded: false) else { return nil }
        self.init(scheme: scheme, host: host, port: url.port)
    }

    private var defaultPort: Bool { port == (scheme == "https" ? 443 : 80) }

    /// `https://example.com`, `http://localhost:3000`: what `location.origin` says on the page.
    public var origin: String {
        let host = self.host.contains(":") ? "[\(self.host)]" : self.host
        return "\(scheme)://\(host)" + (defaultPort ? "" : ":\(port)")
    }

    /// For people: `example.com`, `localhost:3000`.
    public var display: String {
        (host.contains(":") ? "[\(host)]" : host) + (defaultPort ? "" : ":\(port)")
    }

    public static func < (a: PasswordSite, b: PasswordSite) -> Bool { (a.host, a.port, a.scheme) < (b.host, b.port, b.scheme) }
}

/// A sign-in the user submitted on a page (the capture script's `submit` message).
public struct CapturedPassword: Equatable, Sendable {
    public let site: PasswordSite
    public let username: String
    public let password: String

    public init?(site: PasswordSite, username: String, password: String) {
        let username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !password.isEmpty, password.count <= BrowserPasswords.maxPasswordLength,
              username.count <= BrowserPasswords.maxUsernameLength,
              !password.contains("\0"), !username.contains("\0") else { return nil }
        self.site = site
        self.username = username
        self.password = password
    }
}

public enum BrowserPasswords {
    public static let maxPasswordLength = 4096
    public static let maxUsernameLength = 512
    /// How long a submitted password waits for Save / Not Now before it is dropped.
    public static let offerLifetime: TimeInterval = 120
    /// How long a user name typed on its own page (a two-step sign-in) is kept for the password page that follows.
    public static let usernameLifetime: TimeInterval = 600
    /// The content world of the capture and fill scripts: not the page's, not the one agent tools use.
    public static let worldName = "cmds-passwords"
    public static let handlerName = "cmdsPasswords"

    /// What to offer for a submitted sign-in, given the user names saved for its site and the password saved for its
    /// user name (nil: none).
    public enum Offer: Equatable, Sendable { case save, update, nothing }

    public static func offer(_ captured: CapturedPassword, savedPassword: String?) -> Offer {
        guard let saved = savedPassword else { return .save }
        return saved == captured.password ? .nothing : .update
    }

    /// The user name a password page is saved with: the page's own, else one typed on the site's previous page (a
    /// two-step sign-in) within `usernameLifetime`.
    public static func username(_ captured: String, remembered: (site: PasswordSite, name: String, at: Date)?,
                                site: PasswordSite, now: Date = Date()) -> String {
        guard captured.isEmpty, let remembered, remembered.site == site,
              now.timeIntervalSince(remembered.at) <= usernameLifetime else { return captured }
        return remembered.name
    }

    // MARK: - Page scripts (run in `worldName`)

    /// Shared by the scripts: visible fields, the sign-in's button, the user name field of a password field.
    private static let helpers = #"""
        const cmdsVisible = (el) => !!el && !el.disabled && el.type !== "hidden" && el.getClientRects().length > 0
          && getComputedStyle(el).visibility !== "hidden";
        const cmdsIsSearch = (i) => /search/i.test([i.type, i.getAttribute("role"), i.name, i.id].join(" ")) || i.name === "q"
          || /search|検索/i.test([i.placeholder, i.getAttribute("aria-label")].join(" "));
        const cmdsTextInputs = (scope) => [...scope.querySelectorAll("input")].filter((i) =>
          cmdsVisible(i) && ["text", "email", "tel", ""].includes((i.getAttribute("type") || "").toLowerCase()) && !cmdsIsSearch(i));
        const cmdsLabel = (b) => [b.innerText, b.value, b.alt, b.getAttribute("aria-label"), b.title]
          .filter((s) => typeof s === "string").join(" ").trim();
        // Buttons beside a password that are not the sign-in: another account's sign-in, a new account, help, an eye.
        const cmdsOtherButton = (b) => /で(ログイン|サインイン|続ける|続行)|登録|新規|忘れ|できない|お困り|表示|キャンセル|戻る|(log|sign).?in with|continue with|(log|sign).?up|register|create|forg[eo]t|reset|show|hide|reveal|cancel|back|google|apple|facebook|passkey|パスキー/i.test(cmdsLabel(b));
        const cmdsSaysSignIn = (b) => !cmdsOtherButton(b)
          && /ログイン|サインイン|認証|確認|続ける|続行|次へ|進む|送信|log.?in|sign.?in|continue|confirm|verify|next|submit/i.test(cmdsLabel(b));
        // Also a disabled one: many pages enable it once something was typed.
        const cmdsButtons = (scope) => [...scope.querySelectorAll("button, input[type=submit], input[type=image], input[type=button], [role=button]")]
          .filter((b) => b.getClientRects().length > 0 && getComputedStyle(b).visibility !== "hidden");
        const cmdsAfterFirst = (field, buttons) => [
          ...buttons.filter((b) => field.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING),
          ...buttons.filter((b) => !(field.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING))];
        // What belongs to the sign-in of `field`: its form, else the closest part of the page that has its button.
        const cmdsScope = (field) => {
          if (field.form) return field.form;
          for (let el = field.parentElement; el; el = el.parentElement) if (cmdsButtons(el).some(cmdsSaysSignIn)) return el;
          return document;
        };
        const cmdsUserField = (pw) => {
          const inputs = cmdsTextInputs(cmdsScope(pw)).filter((i) => i.autocomplete !== "one-time-code");
          const named = inputs.find((i) => /username|email/.test(i.autocomplete || ""));
          if (named) return named;
          const before = inputs.filter((i) => i.compareDocumentPosition(pw) & Node.DOCUMENT_POSITION_FOLLOWING);
          return before[before.length - 1] || null;
        };
        const cmdsPasswordFields = (scope) => [...scope.querySelectorAll("input[type=password]")].filter(cmdsVisible);
        const cmdsLoneUserField = (scope) => cmdsTextInputs(scope).find((i) =>
          /username|email/.test(i.autocomplete || "") || (i.getAttribute("type") || "") === "email");
        const cmdsSet = (el, value) => {
          Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set.call(el, value);
          el.dispatchEvent(new Event("input", { bubbles: true }));
          el.dispatchEvent(new Event("change", { bubbles: true }));
        };
        """#

    /// Watches the main frame for the user's sign-ins and tells the app (`handlerName`): `form` (whether the page has a
    /// password or user name field, for the key button), `username` (a user name submitted on its own) and `submit`
    /// (a password submitted). Only events the user made (`isTrusted`) count, so a page's or an agent's scripted
    /// clicks never offer to save. `trustScripted` is for tests (DEBUG builds only).
    public static func captureScript(trustScripted: Bool = false) -> String {
        """
        (() => {
          if (window.__cmdsPasswords) return;
          window.__cmdsPasswords = true;
          const trusted = (e) => e.isTrusted || \(trustScripted ? "true" : "false");
          const post = (m) => { try { webkit.messageHandlers.\(handlerName).postMessage(m); } catch (e) {} };
          \(helpers)
          const capture = (scope) => {
            const fields = cmdsPasswordFields(scope).filter((p) => p.value);
            if (!fields.length) {
              const user = cmdsPasswordFields(document).length ? null : cmdsLoneUserField(scope);
              if (user && user.value) post({ kind: "username", username: user.value });
              return;
            }
            const pw = fields.find((p) => p.autocomplete === "new-password") || fields[0];
            const user = cmdsUserField(pw);
            post({ kind: "submit", username: user ? user.value : "", password: pw.value });
          };
          document.addEventListener("submit", (e) => { if (trusted(e)) capture(e.target); }, true);
          document.addEventListener("keydown", (e) => {
            if (trusted(e) && e.key === "Enter" && e.target instanceof HTMLInputElement) capture(e.target.form || document);
          }, true);
          document.addEventListener("click", (e) => {
            if (!trusted(e) || !(e.target instanceof Element)) return;
            const button = e.target.closest("button, input[type=submit], input[type=button], [role=button]");
            if (button) capture(button.form || button.closest("form") || document);
          }, true);
          let timer = null;
          let last = "";
          const report = () => {
            clearTimeout(timer);
            timer = setTimeout(() => {
              const state = JSON.stringify([cmdsPasswordFields(document).length > 0, !!cmdsLoneUserField(document)]);
              if (state === last) return;
              last = state;
              const [password, user] = JSON.parse(state);
              post({ kind: "form", password, user });
            }, 300);
          };
          new MutationObserver(report).observe(document.documentElement, { childList: true, subtree: true, attributes: true,
                                                                          attributeFilter: ["type", "style", "class", "hidden"] });
          report();
        })();
        """
    }

    /// Body for `callAsyncJavaScript` in `worldName` with `origin`, `username` and `password`: fills the sign-in form of
    /// the page for the person, who sends it (the focused password field, else the first visible one, and its user name
    /// field; on a page with only a user name field, that one), if the page is still at `origin`. Returns
    /// `{user, password}` or `{wrongSite: true}`.
    public static let fillScript = """
        if (location.origin !== origin) return { wrongSite: true };
        \(helpers)
        const focused = document.activeElement;
        const fields = cmdsPasswordFields(document).filter((p) => p.autocomplete !== "new-password");
        const pw = focused instanceof HTMLInputElement && focused.type === "password" && cmdsVisible(focused) ? focused : fields[0];
        const user = pw ? cmdsUserField(pw) : cmdsLoneUserField(document);
        if (user && username) cmdsSet(user, username);
        if (pw) cmdsSet(pw, password);
        return { user: !!(user && username), password: !!pw };
        """

    /// Why `signInScript` did not send a sign-in. Nothing was sent, and the password is in no field.
    public enum SignInProblem: String, CaseIterable, Sendable {
        /// The page is at another site now.
        case wrongSite
        case noForm
        /// Several sign-in forms: which one is meant is not known.
        case unclear
        /// The page asks for a new password.
        case changePassword
        /// The page shows another user name that cannot be changed.
        case otherAccount
        /// The form would send the password to another site.
        case otherSite
        case noButton
        /// The button stayed off, the page refused the values, or it changed under the script.
        case notAccepted
        /// The page's own script did not take the form, which would have put the password in the page's address.
        case notReady
    }

    /// Body for `callAsyncJavaScript` in `worldName` with `origin`, `username` and `password`: an agent's sign-in
    /// (`browser_sign_in`, #510, #1343). Nobody looks before it is sent, so it never guesses: one sign-in form, sent to the
    /// page's own site by the sign-in's own button, and the password never in an address. Returns
    /// `{user, password, submitted: true}` or `{problem}` (`SignInProblem`).
    public static let signInScript = #"""
        if (location.origin !== origin) return { problem: "wrongSite" };
        \#(helpers)
        const isNew = (p) => /new-password/.test(p.autocomplete || "");
        const all = cmdsPasswordFields(document);
        // One password field in its form, and not one for a new password: signing in, or confirming the password.
        const fields = all.filter((p) => !isNew(p) && cmdsPasswordFields(cmdsScope(p)).length === 1);
        if (all.length && !fields.length) return { problem: "changePassword" };
        if (fields.length > 1) return { problem: "unclear" };
        const pw = fields[0] || null;
        const user = pw ? cmdsUserField(pw) : cmdsLoneUserField(document)
          || cmdsTextInputs(document).find((i) => /webauthn/.test(i.autocomplete || ""));
        const field = pw || user;
        if (!field) return { problem: "noForm" };
        if (user && user.readOnly && user.value && username && user.value.trim().toLowerCase() !== username.toLowerCase())
          return { problem: "otherAccount" };
        const form = field.form, scope = cmdsScope(field);
        const attribute = (el, name) => el ? Element.prototype.getAttribute.call(el, name) : null;
        const findButton = () => {
          const buttons = cmdsAfterFirst(field, cmdsButtons(scope));
          const sends = (b) => form && b.form === form && (b.type === "submit" || b.type === "image") && !cmdsOtherButton(b);
          return buttons.find((b) => sends(b) && cmdsSaysSignIn(b)) || buttons.find(sends) || buttons.find(cmdsSaysSignIn) || null;
        };
        let button = findButton();
        if (!button && !form) return { problem: "noButton" };
        // Where the form goes. Read as attributes: a field named "action" hides the property.
        const staysHere = () => [attribute(form, "action"), attribute(button, "formaction")].every((to) => {
          if (!to || /^\s*javascript:/i.test(to)) return true;
          try { return new URL(to, document.baseURI).origin === origin; } catch (e) { return false; }
        });
        if (form && !staysHere()) return { problem: "otherSite" };
        const before = user ? user.value : "";
        const refuse = (problem) => {
          if (pw) cmdsSet(pw, "");
          if (user && !user.readOnly && user.value !== before) cmdsSet(user, before);
          return { problem };
        };
        if (user && username && !user.readOnly) cmdsSet(user, username);
        if (pw) cmdsSet(pw, password);
        const off = (b) => b.disabled || attribute(b, "aria-disabled") === "true";
        // By the clock: a page that is not on screen gets its timers only once a second.
        for (const end = Date.now() + 3000; Date.now() < end;) {
          await new Promise((next) => setTimeout(next, 50));
          button = findButton();
          if (button && !off(button)) break;
          if (!button && form) break;
        }
        if (location.origin !== origin) return refuse("wrongSite");
        if (!field.isConnected || field.form !== form || (pw && pw.value !== password)) return refuse("notAccepted");
        if (!button && !form) return refuse("noButton");
        if (button && off(button)) return refuse("notAccepted");
        if (form && !staysHere()) return refuse("otherSite");
        let left = false;
        if (form && pw) {
          if (!form.noValidate && !(button && button.formNoValidate) && Element.prototype.matches.call(form, ":invalid")) return refuse("notAccepted");
          // The password belongs in no address: a form that says GET (or nothing) is meant for the page's own script. When
          // that did not take it, it is not sent. As a second guard it would go as POST.
          for (const [el, name] of [[form, "method"], [button, "formmethod"]]) {
            if (!el || (name === "formmethod" && !el.hasAttribute(name))) continue;
            if ((attribute(el, name) || "get").trim().toLowerCase() !== "post") {
              left = true;
              Element.prototype.setAttribute.call(el, name, "post");
            }
          }
        }
        let untaken = false, elsewhere = false;
        const last = (e) => {
          if (e.target !== form || e.defaultPrevented) return;
          if (!staysHere()) elsewhere = true; else if (left) untaken = true; else return;
          e.preventDefault();
        };
        window.addEventListener("submit", last);
        try {
          if (button) button.click(); else HTMLFormElement.prototype.requestSubmit.call(form);
        } finally { window.removeEventListener("submit", last); }
        if (elsewhere) return refuse("otherSite");
        if (untaken) return refuse("notReady");
        return { user: !!(user && username), password: !!pw, submitted: true };
        """#

    /// How long a page gets to move on after the form was sent, before the password is taken out of its field.
    public static let signInMovesOnWithin: TimeInterval = 10

    /// Body for `callAsyncJavaScript` in `worldName` with `password` and `empty`: whether a field of the page still holds
    /// the password; with `empty`, takes it out.
    public static let leftoverScript = """
        \(helpers)
        const left = [...document.querySelectorAll("input")].filter((i) => i.value === password);
        if (empty) left.forEach((i) => cmdsSet(i, ""));
        return left.length > 0;
        """
}
