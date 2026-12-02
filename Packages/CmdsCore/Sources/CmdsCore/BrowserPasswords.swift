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

    /// Shared by both scripts: visible fields, the user name field of a password field.
    private static let helpers = """
        const cmdsVisible = (el) => !!el && !el.disabled && el.type !== "hidden" && el.getClientRects().length > 0
          && getComputedStyle(el).visibility !== "hidden";
        const cmdsTextInputs = (scope) => [...scope.querySelectorAll("input")].filter((i) =>
          cmdsVisible(i) && ["text", "email", "tel", ""].includes((i.getAttribute("type") || "").toLowerCase()));
        const cmdsUserField = (pw) => {
          const inputs = cmdsTextInputs(pw.form || document);
          const named = inputs.find((i) => /username|email/.test(i.autocomplete || ""));
          if (named) return named;
          const before = inputs.filter((i) => i.compareDocumentPosition(pw) & Node.DOCUMENT_POSITION_FOLLOWING);
          return before[before.length - 1] || null;
        };
        const cmdsPasswordFields = (scope) => [...scope.querySelectorAll("input[type=password]")].filter(cmdsVisible);
        const cmdsLoneUserField = (scope) => cmdsTextInputs(scope).find((i) =>
          /username|email/.test(i.autocomplete || "") || (i.getAttribute("type") || "") === "email");
        """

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

    /// Body for `callAsyncJavaScript` in `worldName` with `origin`, `username`, `password` and `submit`: fills the
    /// sign-in form of the page (the focused password field, else the first visible one, and its user name field; on a
    /// page with only a user name field, that one), if the page is still at `origin`; with `submit` (an agent's
    /// `browser_sign_in`, #510) it then sends the form as its submit button would. Returns `{user, password, submitted}`
    /// or `{wrongSite: true}`.
    public static let fillScript = """
        if (location.origin !== origin) return { wrongSite: true };
        \(helpers)
        const set = (el, value) => {
          Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set.call(el, value);
          el.dispatchEvent(new Event("input", { bubbles: true }));
          el.dispatchEvent(new Event("change", { bubbles: true }));
        };
        const focused = document.activeElement;
        const fields = cmdsPasswordFields(document).filter((p) => p.autocomplete !== "new-password");
        const pw = focused instanceof HTMLInputElement && focused.type === "password" && cmdsVisible(focused) ? focused : fields[0];
        const user = pw ? cmdsUserField(pw) : cmdsLoneUserField(document);
        if (user && username) set(user, username);
        if (pw) set(pw, password);
        let submitted = false;
        if (submit && (pw || user)) {
          const form = (pw || user).form;
          const button = form ? form.querySelector("button[type=submit], input[type=submit], button:not([type])")
            : [...document.querySelectorAll("button, input[type=submit], [role=button]")].find(cmdsVisible);
          if (form && form.requestSubmit) { form.requestSubmit(button && button.form === form ? button : undefined); submitted = true; }
          else if (button) { button.click(); submitted = true; }
        }
        return { user: !!(user && username), password: !!pw, submitted };
        """
}
