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

    /// Whether the page of `field` is about another matter, by what `cmdsNamesOtherMatter` says of its texts. Its own constant because
    /// `signInMore` reads the same texts for more words.
    private static let otherMatter = #"""
        const cmdsOtherMatter = (field) => {
          const form = field.form, dialogs = "dialog, [role=dialog], [role=alertdialog]";
          // The field may be tied to its form from outside of it (form=…).
          const around = (part) => part.contains(field) || (!!form && part.contains(form));
          const own = [form, field.closest(dialogs), form?.closest(dialogs)].filter(Boolean);
          const beside = (el, parts, heading = false) => {
            for (let part = el.closest(parts); part; part = part.parentElement?.closest(parts)) {
              if (around(part)) continue;
              if (part.localName === "form") {
                // The form beside it that only leads back ("Edit") often has what is confirmed as its heading.
                if (heading && !part.querySelector("select, textarea, input:not([type=hidden], [type=submit], [type=button], [type=image])")) continue;
              } else if (!part.matches(dialogs) && own.some((o) => o.contains(part))) continue; // the footer of its own form
              return true;
            }
            return false;
          };
          const elsewhere = "footer, nav, form, [role=contentinfo], [role=navigation]";
          const drawn = (el) => el.getClientRects().length > 0 && getComputedStyle(el).visibility !== "hidden";
          const get = (el, name) => Element.prototype.getAttribute.call(el, name); // a field named "title" hides the property
          // Without its links and buttons.
          const words = (el) => {
            const copy = el.cloneNode(true);
            copy.querySelectorAll("a, button, [role=button], [role=link], select, script, style").forEach((x) => x.remove());
            return copy.textContent;
          };
          const named = (el) => [...["aria-label", "aria-description", "title", "alt", "placeholder"].map((name) => get(el, name)),
            ...["aria-labelledby", "aria-describedby"].flatMap((name) => (get(el, name) || "").split(/\s+/).map((id) => id && document.getElementById(id))
              .filter((it) => it && (name === "aria-labelledby" || drawn(it))).map(words))];
          const said = [document.querySelector("title")?.textContent];
          for (const h of document.querySelectorAll("h1, h2, h3, h4, h5, h6, legend, [role=heading]")) {
            if (beside(h, elsewhere, true) || !(drawn(h) || [...h.querySelectorAll("*")].some(drawn))) continue;
            said.push(h.innerText, h.textContent, ...named(h), ...[...h.querySelectorAll("img, [aria-label]")].flatMap(named));
          }
          for (const start of [field, form]) for (let el = start; el; el = el.parentElement) said.push(...named(el));
          const range = document.createRange();
          const part = (el) => el.closest(dialogs + ", main, [role=main]") || document.body;
          // The other fields with it: an amount, "type DELETE".
          const scope = cmdsScope(field), near = form ? document : scope === document ? part(field) : scope;
          const fields = [...near.querySelectorAll("input, textarea, select")].filter((i) => i.type !== "hidden" && cmdsShown(i) && (form ? i.form === form : !i.form) && !cmdsIsSearch(i));
          for (const i of new Set([field, ...fields])) said.push(...named(i), ...[...(i.labels || [])].map(words));
          for (const root of new Set([part(field), form ? part(form) : part(field)])) {
            const pieces = [];
            for (const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT); walker.nextNode();) {
              const node = walker.currentNode, el = node.parentElement;
              if (!node.data.trim() || !el || el.closest("a, button, [role=button], [role=link], select, textarea, script, style, noscript")) continue;
              if (beside(el, elsewhere + ", " + dialogs)) continue;
              range.selectNodeContents(node);
              if (range.getClientRects().length && getComputedStyle(el).visibility !== "hidden") pieces.push(node.data);
            }
            // Both ways: a word may be split over elements, and two words may touch without a space between them.
            // Amazon asks "Buying for work?" (お仕事のための物品購入ですか？) under its sign-in: that is not the matter.
            said.push(...[pieces.join(""), pieces.join(" ")].map((text) => cmdsPlain(text).replace(/\bbuying for work\b|物品購入ですか/gi, " ")));
          }
          return said.some((text) => typeof text === "string" && cmdsNamesOtherMatter(text));
        };
        """#

    /// Shared by the scripts: visible fields, the sign-in's button, the user name field of a password field.
    private static let helpers = #"""
        // Shown, and not a decoy for form fillers (see-through, a dot, outside the page).
        const cmdsShown = (el) => {
          const box = el.getBoundingClientRect(), style = getComputedStyle(el);
          return el.getClientRects().length > 0 && style.visibility !== "hidden" && style.opacity !== "0" && box.width > 2 && box.height > 2
            && box.right + scrollX > 0 && box.bottom + scrollY > 0;
        };
        const cmdsVisible = (el) => !!el && !el.disabled && el.type !== "hidden" && cmdsShown(el);
        const cmdsIsSearch = (i) => /search/i.test([i.type, i.getAttribute("role"), i.name, i.id].join(" ")) || i.name === "q"
          || /search|検索/i.test([i.placeholder, i.getAttribute("aria-label")].join(" "));
        const cmdsIsText = (i) => ["text", "email", "tel", ""].includes((i.getAttribute("type") || "").toLowerCase()) && !cmdsIsSearch(i);
        const cmdsTextInputs = (scope) => [...scope.querySelectorAll("input")].filter((i) => cmdsVisible(i) && cmdsIsText(i));
        const cmdsPasswordFields = (scope) => [...scope.querySelectorAll("input[type=password]")].filter(cmdsVisible);
        const cmdsNamesUser = (i) => /username|email/.test(i.autocomplete || "") || i.getAttribute("type") === "email"
          || /user|login|mail|account|(^|[-_ ])id$/i.test([i.name, i.id].join(" ")) || /メール|ユーザー|アカウント|ID/.test(i.placeholder);
        // As a person reads it: without characters nobody sees (a soft hyphen in a word), full-width letters as the usual ones.
        const cmdsPlain = (s) => s.normalize("NFKC").replace(/\p{Cf}/gu, "").replace(/\s+/g, " ").trim();
        const cmdsBare = (label) => label.replace(/[^\p{L}\p{N} ]/gu, "").trim();
        const cmdsTexts = (texts) => texts.filter((s) => typeof s === "string").map(cmdsPlain).filter(Boolean);
        // The words beside a button that are its name (Amazon's "Continue" is a text over an empty button).
        const cmdsNamedBy = (b) => (b.getAttribute("aria-labelledby") || "").split(/\s+/).map((id) => id && document.getElementById(id)?.textContent).join(" ");
        const cmdsLabels = (b) => cmdsTexts([b.innerText, b.value, b.alt, cmdsNamedBy(b), b.getAttribute("aria-label"), b.title]);
        // All a button says in any way, also its pictures: for what it must not say.
        const cmdsWords = (b) => [...cmdsLabels(b), ...cmdsTexts([...b.querySelectorAll("*")].flatMap((el) =>
          [el.getAttribute("alt"), el.getAttribute("aria-label"), el.getAttribute("title"), el.localName === "title" ? el.textContent : ""]))].join(" ");
        // The text on it, which the person reads. Never the value of a <button>, which nobody sees.
        const cmdsSeenText = (b) => cmdsTexts([b.innerText, b.localName === "input" && b.type !== "image" ? b.value : ""]);
        // What the permission sheet calls it (#1348): its text, or, when that has no letters (an arrow), the name of its picture or its own.
        const cmdsShownLabel = (b) => {
          const texts = [...cmdsSeenText(b), ...cmdsTexts([b.alt, ...[...b.querySelectorAll("img[alt]")].map((i) => i.getAttribute("alt")),
            ...[...b.querySelectorAll("svg title")].map((t) => t.textContent), cmdsNamedBy(b), b.getAttribute("aria-label"), b.title])];
          return texts.find(cmdsBare) || texts[0] || "";
        };
        const cmdsIsHost = (words) => words.toLowerCase().split(/[^a-z0-9]+/).some((w) => w.length > 1 && !["account", "accounts", "id", "login", "auth", "www", "com"].includes(w) && location.hostname.split(".").includes(w));
        // Buttons that sign in elsewhere or in another way, unless the page is that provider's own.
        const cmdsOtherWay = (label) => {
          if (/ゲスト|パスキー|ワンタイム|別の|他の|(認証|確認)コード|\b(guest|passkey|another|different|other ways?|one.time|code|qr|sms)\b/i.test(label)) return true;
          const names = [...label.matchAll(/\b(google|apple|facebook|line|yahoo|amazon|github|gitlab|microsoft|twitter|discord|slack|sso|saml)(?![a-z])/gi)].map((m) => m[1]);
          const japanese = label.match(/(.+?)で(ログイン|サインイン|ログオン|続ける|続行)/);
          if (japanese && !/(メール|アドレス|^ID|(会員|ユーザー|ログイン|社員|お客様)ID|パスワード|内容|情報|番号|名)$/i.test(japanese[1])) names.push(japanese[1]);
          const english = label.match(/\b(?:with|using|via) (?:an? |your )?(.+)/i);
          if (english && !/^(e-?mail|password|id|user ?name|phone|account)\b/i.test(english[1])) names.push(english[1]);
          return names.some((name) => !cmdsIsHost(name));
        };
        // Buttons that do something else with a password: a new account, closing one, changing it, paying, an eye.
        const cmdsOtherUse = (label) => /登録(?!済)|新規|作成|削除|退会|解約|解除|変更|更新|保存|再設定|購入|支払|決済|振込|送金|注文|申し?込|連携|停止|許可|承認|有効|同意する|忘れ|できない|お困り|表示|検索|キャンセル|戻る|ログアウト|\b(sign.?up|register|create|join|delet\w*|remov\w*|clos\w*|deactivat\w*|cancel|change|update|save|reset|pay\w*|purchase|buy|order|transfer|authorize|enabl\w*|turn on|forg[eo]t|show|hide|reveal|back|search|help|(log|sign).?out)\b/i.test(label);
        // Deleting, paying or changing something: what a button that only says "Confirm" may confirm (#1348).
        const cmdsNamesOtherMatter = (text) => {
          const plain = cmdsPlain(text).replace(/in order to\b/gi, " ");
          return /削除|消去|消す|抹消|取り?消|元に戻せ|初期化|破棄|リセット|退会|解約|解除|閉鎖|(アカウント|口座).{0,4}閉じ|停止|無効|オフに(する|し)|支払|決済|課金|請求|購入|買い?付|売却|注文|発注|申し?込|振り?込|振り?替|送金|入金|出金|引き?出|引き?落|払い?戻|円を?送|入札|(キー|トークン).{0,3}発行|譲渡|寄[付附]|チャージ|追加|変更|編集|更新|再設定|連携|許可|承認|消え(る|ます)/.test(plain)
            || /\b(delet\w*|eras\w*|wip(e|ing)|destroy\w*|permanent(ly)?|irreversibl\w*|undone|remov(e|es|ing|al)|clos(e|es|ing|ure)|deactivat\w*|disabl\w*|terminat\w*|cancel\w*|revok\w*|unlink\w*|disconnect\w*|authori[sz](e|es|ing)|approv(e|es|ing|al)|allow(s|ing)? .{0,20}?access|deposit\w*|bid|bids|bidding|grant(s|ing)?|pay|pays|paying|payments?|payouts?|purchas\w*|buy|buying|sell|sells|selling|orders?|checkout|billing|charg(e|es|ing)|refund\w*|renew\w*|upgrad\w*|downgrad\w*|(un)?subscri\w*|donat\w*|transfer\w*|withdraw\w*|chang(e|es|ing)|modif(y|ies|ying)|updat(e|es|ing)|reset\w*|edit|editing|add|adding)\b/i.test(plain)
            || /\b(turn|switch)(s|es|ing)?\b[^.!?。]{0,40}?\boff\b/i.test(plain)
            || /\bbe (charged|closed|removed|changed|updated|wiped)\b/i.test(plain)
            // An amount, not "send a 6-digit code".
            || /\bsen(d|ds|ding)\b.{0,20}?([$€£¥₩₹₿]|\b(money|funds?|cash|crypto|bitcoins?)\b|\d[\d.,]* ?(usd|eur|gbp|jpy|btc|eth|usdt|yen|dollars?|euros?|pounds?)\b)/i.test(plain);
        };
        const cmdsSaysLogin = (text) => /ログイン|ログオン|サインイン|\b(log|sign).?[io]n\b/i.test(text);
        // Words any button may have ("confirm") count only when the button says nothing else.
        const cmdsSaysSignIn = (b) => {
          const all = cmdsWords(b);
          if (!all || cmdsOtherWay(all) || cmdsOtherUse(all) || cmdsNamesOtherMatter(all)) return false;
          return cmdsSaysLogin([cmdsShownLabel(b), b.getAttribute("aria-label") || ""].join(" "))
            || /^((パスワード|本人)を?)?(確認|認証|送信|続ける|続行|次へ|進む)(する)?$|^(確認|同意)して(続ける|続行|次へ|進む)(する)?$|^(次[へに]|続けて)進む$|^メール(アドレス)?で(続ける|続行)(する)?$|^continue with (e-?mail|password)$|^(continue|next|submit|confirm|verify)( (your )?password)?$/i.test(cmdsBare(cmdsShownLabel(b)));
        };
        const cmdsSignInOnly = /^(ログイン|ログオン|サインイン)(する)?$|^(log|sign).?[io]n$/i;
        const cmdsOnlySaysSignIn = (b) => cmdsSaysSignIn(b) && cmdsSignInOnly.test(cmdsBare(cmdsShownLabel(b)));
        // Its text says only that it signs in, so the page is not read for it. Not "Sign in to confirm" or "ログインパスワードを確認",
        // which confirm what the page is about, nor a name that is not on it.
        const cmdsSeenAsSignIn = (b) => cmdsOnlySaysSignIn(b) && cmdsSignInOnly.test(cmdsBare(cmdsSeenText(b).join(" ")));
        // A form's own button that says nothing (an arrow) or nothing in particular.
        const cmdsSaysNothing = (b) => /^(go|ok|enter|done|はい|決定|完了)?$/i.test(cmdsBare(cmdsShownLabel(b)))
          && !cmdsOtherWay(cmdsWords(b)) && !cmdsOtherUse(cmdsWords(b)) && !cmdsNamesOtherMatter(cmdsWords(b));
        // Also a disabled one: many pages enable it once something was typed.
        const cmdsButtons = (scope) => [...scope.querySelectorAll("button, input[type=submit], input[type=image], input[type=button], [role=button]")]
          .filter(cmdsShown);
        // Another form's, or in a header, footer or menu that is neither around the field nor in its dialog.
        const cmdsApart = (el, field) => {
          const part = el.closest("form, header, footer, nav");
          return !!part && !part.contains(field) && (part.tagName === "FORM" || !part.closest("dialog, [role=dialog]")?.contains(field));
        };
        // The buttons of a form, or those around a field without one.
        const cmdsButtonsOf = (field, scope) => field.form
          ? cmdsButtons(document).filter((b) => b.form === field.form || field.form.contains(b))
          : cmdsButtons(scope).filter((b) => !cmdsApart(b, field));
        const cmdsAfterFirst = (field, buttons) => [
          ...buttons.filter((b) => field.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING),
          ...buttons.filter((b) => !(field.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING))];
        // What belongs to the sign-in of `field`: its form, else the closest part of the page that has its button.
        const cmdsScope = (field) => {
          if (field.form) return field.form;
          for (let el = field.parentElement; el; el = el.parentElement) if (cmdsButtonsOf(field, el).some(cmdsSaysSignIn)) return el;
          return document;
        };
        // `strict`: nobody looks at what is filled in, so only a field that is clearly the user name. Else any text field before.
        const cmdsUserField = (pw, strict = false) => {
          const near = (scope, wanted) => {
            const inputs = cmdsTextInputs(scope).filter((i) => i.autocomplete !== "one-time-code" && wanted(i));
            const named = inputs.find((i) => /username|email/.test(i.autocomplete || ""));
            if (named) return named;
            const before = inputs.filter((i) => i.compareDocumentPosition(pw) & Node.DOCUMENT_POSITION_FOLLOWING);
            return before[before.length - 1] || null;
          };
          const scope = cmdsScope(pw);
          if (scope !== document) { const user = near(scope, () => true); if (user || pw.form) return user; }
          // Without a form it may be outside the part with the button: then only a field that says it is one.
          for (let el = pw.parentElement; el; el = el.parentElement) {
            if (strict && cmdsPasswordFields(el).length > 1) return null;
            const user = near(el, (i) => cmdsNamesUser(i) && !cmdsApart(i, pw));
            if (user) return user;
          }
          return strict ? null : near(document, () => true);
        };
        // Whether the page of `field` is about such a matter: its title and headings, and the text around the field. Not links and
        // buttons (a password step has "Change password" too), nor the page's footer, menus and other forms.
        \#(otherMatter)
        const cmdsLoneUserField = (scope) => cmdsTextInputs(scope).find((i) =>
          /username|email/.test(i.autocomplete || "") || (i.getAttribute("type") || "") === "email");
        const cmdsHolding = (password) => [...document.querySelectorAll("input")].filter((i) => i.value === password);
        const cmdsSet = (el, value) => {
          Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set.call(el, value);
          el.dispatchEvent(new Event("input", { bubbles: true }));
          el.dispatchEvent(new Event("change", { bubbles: true }));
        };
        // Every field before the first event: a page may send its form on one.
        const cmdsClear = (i) => Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set.call(i, "");
        const cmdsEmpty = (fields) => { fields.forEach(cmdsClear); fields.forEach((i) => cmdsSet(i, "")); };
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
        window.__cmdsAgain?.disconnect(); // an agent's sign-in just before
        const focused = document.activeElement;
        const fields = cmdsPasswordFields(document).filter((p) => p.autocomplete !== "new-password");
        const pw = focused instanceof HTMLInputElement && focused.type === "password" && cmdsVisible(focused) ? focused : fields[0];
        const user = pw ? cmdsUserField(pw) : cmdsLoneUserField(document);
        if (user && username) cmdsSet(user, username);
        if (pw) cmdsSet(pw, password);
        return { user: !!(user && username), password: !!pw };
        """

    /// Why `signInScript` did not send a sign-in. The form was not sent, and the password was taken out of its field.
    public enum SignInProblem: String, CaseIterable, Sendable {
        /// The page is at another site now.
        case wrongSite
        case noForm
        /// Several sign-in forms, or several fields for the user name: which one is meant is not known.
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
        /// The page's own script did not take the form, which would have put the password in the page's address. The form was
        /// stopped; a script of the page may have sent something by itself.
        case notReady
        /// The page wrote the password into its own address, without a load cmds could refuse. Only the app finds this.
        case inAddress
        /// The page is about deleting, paying or changing something, and the button says something else, or more, than that it signs in (#1348).
        case otherMatter
    }

    /// Words of a page for the permission sheet: one line, short, without characters that are not seen or turn the text around.
    public static func sheetText(_ text: String?) -> String {
        let seen = String(String.UnicodeScalarView((text ?? "").unicodeScalars.map {
            [.control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned].contains($0.properties.generalCategory) ? " " : $0
        }))
        let line = seen.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count <= 80 ? line : line.prefix(79) + "…"
    }

    /// Shared by the two scripts below: the one sign-in form of the page and the button that would be pressed. Changes nothing.
    private static let signInForm = #"""
        const isNew = (p) => /new-password/.test(p.autocomplete || "");
        const all = cmdsPasswordFields(document);
        // One password field in its form, and not one for a new password: signing in, or confirming the password.
        const fields = all.filter((p) => !isNew(p) && cmdsPasswordFields(cmdsScope(p)).length === 1);
        if (all.length && !fields.length) return { problem: "changePassword" };
        if (fields.length > 1) return { problem: "unclear" };
        const pw = fields[0] || null;
        const user = pw ? cmdsUserField(pw, true) : cmdsLoneUserField(document)
          || cmdsTextInputs(document).find((i) => /webauthn/.test(i.autocomplete || ""));
        const field = pw || user;
        if (!field) return { problem: "noForm" };
        const form = field.form, scope = cmdsScope(field);
        const attribute = (el, name) => el ? Element.prototype.getAttribute.call(el, name) : null;
        // The button that says it signs in, else the form's one button that says nothing (beside other ways to sign in). A form whose buttons say
        // something else (a new account, closing one) is not sent; one without any button is.
        let sendable = false;
        const findButton = () => {
          const buttons = cmdsAfterFirst(field, cmdsButtonsOf(field, scope));
          const own = buttons.filter((b) => form && b.form === form && (b.type === "submit" || b.type === "image"));
          const silent = own.filter(cmdsSaysNothing);
          sendable = !!form && !buttons.length;
          return own.find(cmdsOnlySaysSignIn) || own.find(cmdsSaysSignIn) || (silent.length === 1 && own.every((b) => b === silent[0] || cmdsOtherWay(cmdsLabels(b).join(" "))) && silent[0]) || buttons.find(cmdsOnlySaysSignIn) || buttons.find(cmdsSaysSignIn) || null;
        };
        // A button that signs in does only that; any other one, or none, confirms what the page is about.
        const signsIn = () => !!button && cmdsSeenAsSignIn(button);
        const otherMatter = () => !signsIn() && cmdsOtherMatter(field);
        const label = () => button ? cmdsShownLabel(button) : null;
        // Where the page is and where it would be sent: a page may become another one without loading.
        const place = () => JSON.stringify([location.href, ...[attribute(form, "action"), attribute(button, "formaction")].map((to) => {
          try { return to && new URL(to, document.baseURI).href; } catch (e) { return to; }
        })]);
        let button = findButton();
        if (!button && !sendable) return { problem: "noButton" };
        if (otherMatter()) return { problem: "otherMatter" };
        // Without a password field, the user name goes only into the one field for it (#1350).
        // Read wider than where a user name is looked for: also what the field is called on the page, except for a code.
        const mayBeUser = (i) => {
          const says = i.autocomplete || "", names = [i.name, i.id];
          if (says === "one-time-code") return false;
          if (/username|email|webauthn/.test(says) || attribute(i, "type") === "email") return true;
          if (names.some((n) => /^((e-?)?mail([-_]?address)?|user([-_]?(name|id))?|login([-_]?id)?)$/i.test(n))) return true;
          if (names.some((n) => (/(?<![A-Za-z])otp|Otp|OTP/.test(n) || /captcha|(mail|sms|pass|pin|verif\w*|auth\w*|confirm\w*|security|one.?time)[-_]?code$/i.test(n)) && !/(mail|user|name|login)$/i.test(n))) return false;
          const called = cmdsPlain([...[...(i.labels || [])].map((l) => l.textContent), cmdsNamedBy(i), attribute(i, "aria-label"), i.placeholder, i.title].join(" "));
          const code = /(pass|one.?time|verification|security|log.?in|\d.digit) ?code|code (we|sent|from)|(認証|確認|ワンタイム).{0,3}コード|(届いた|届く|送られた|送信した|受信した|受け取った).{0,12}\d ?桁/i.test(called);
          // "We'll send you a code" stands at the user name, not at the code.
          if (code && !/\b(send|get|receive|(email|text) you)\b[^.]*\bcode\b|コードを(お)?(送(?!(り|信し)まし)|受け)/i.test(called)) return false;
          return cmdsNamesUser(i) || names.some((n) => /identifier|^uid$|member.?(id|no|num)/i.test(n))
            || /user.?(name|id)|\b(user|log.?in|(e-?)?mail|account|member|id)\b|メール|ユーザー|アカウント|ログイン|(会員|お客様).{0,2}番号/i.test(called)
            || /(?<![A-Za-z])ID(?![A-Za-z])/.test(called);
        };
        // Another form with a field and a button that says only that it signs in is the sign-in, whatever its field is called.
        const unclearUser = () => !pw && (cmdsTextInputs(document).filter(mayBeUser).length > 1
          || cmdsTextInputs(document).some((i) => i.form && i.form !== form && cmdsButtonsOf(i, i.form).some(cmdsOnlySaysSignIn)));
        if (unclearUser()) return { problem: "unclear" };
        """#

    /// After `signInForm`: more pages that are about something else (#1373). It only adds to what is refused: `helpers` and `signInForm` decide
    /// first and choose the button.
    /// `testOnlyAddsToWhatIsRefused` compares both.
    private static let signInMore = #"""
        // Each with what it is about: "turn on" or "will be lost" alone stands beside many usual sign-ins (cookies, Caps Lock, a session).
        // No \b before a "never": the page is also read with its parts joined without a space ("WelcomeNever give …"),
        // and "Don't" has none before its "n't". A "not" counts only right before what it is about, or over an "or" that goes on about anybody: the next words of the
        // page may be another sentence without a full stop between.
        // A pattern that looks back ("not", "never" before it) is slow on a long page where WebKit does not compile it: the same one without that is
        // tried first. It fits wherever the other does, so the answer stays the same.
        const cmdsNamesMore = (text) => {
          const plain = cmdsPlain(text);
          return /円を.{0,15}[にへ]送(る|り|っ)|(株|株式|口|枚|通貨|コイン)を売る|(データ|ファイル|写真|履歴|残高|アクセス権?)[^。]{0,6}失(う(?!(こと|心配)[はが]?(ありません|な[いくし]))|われ(?!ません|な[いくか]|ず|ること[はが]?(ありません|な[いくし]))|いま(?!せん))|(認証|共有|リモート.{0,6}|開発者モード)を ?(有効|オン)(?!にして(い|お)る|化?済)|(キー|トークン)[をの]?(新規)?(作成|生成)(?!され)/.test(plain)
              && /円を.{0,15}[にへ]送(る|り|っ)|(株|株式|口|枚|通貨|コイン)を売る|(?<!保存(して|されて)いない|未保存の)(データ|ファイル|写真|履歴|残高|アクセス権?)[^。]{0,6}失(う(?!(こと|心配)[はが]?(ありません|な[いくし]))|われ(?!ません|な[いくか]|ず|ること[はが]?(ありません|な[いくし]))|いま(?!せん))|(認証|共有|リモート.{0,6}|開発者モード)を ?(有効|オン)(?!にして(い|お)る|化?済)|(キー|トークン)[をの]?(新規)?(作成|生成)(?!され)/.test(plain)
            || /\b((enabl(e|ing)|(turn|switch)(ing)? on)\b[^.!?。]{0,12}?|turn(ing)? [^.!?。]{0,20}?(?=[^.!?。]{0,30}\bon\b))\b((two|2|multi).?(factor|step)|2fa|mfa|auto(matic)?.?(pay|top.?ups?)|remote access|sharing|developer mode)\b/i.test(plain)
            || /\b(giv(e|ing)|allow(ing)?) (?!you\b)([^.!?]|\.(?=\S)){1,50}?\baccess (to )?(all )?your\b|\bgranted access to (all )?your\b/i.test(plain)
              && /(?<!(never|not|n['’]t) (ever )?)(?<!(never|not|n['’]t) [^.!?。]{1,80} n?or (?=\w+ (any(one|body)|some(one|body)|others?)\b))\b(giv(e|ing)|allow(ing)?) (?!you\b)([^.!?]|\.(?=\S)){1,50}?\baccess (to )?(all )?your\b|\bgranted access to (all )?your\b/i.test(plain)
            || /\blos(e|ing) (all|access|(your )?(data|files|everything))\b|\b(data|files|photos|everything)\b[^.!?]{0,20} be lost\b/i.test(plain)
              && /(?<!(n['’]t|never|not|if you|avoid|prevent|without) )\blos(e|ing) (all|access|(your )?(data|files|everything))\b|(?<!unsaved )\b(data|files|photos|everything)\b[^.!?]{0,20}(?<!never|not|n['’]t) be lost\b/i.test(plain)
            || /\b(creat|generat)(e|ing) (a|an|your)\b[^.!?]{0,20}?\b(tokens?|(api|secret|access) keys?)\b/i.test(plain)
            || /\bbe ((turned|switched) off|billed|debited|paid (from|with))\b|(never|not|n['’]t) be (billed|debited)\b[^.!?。]{0,20}? (until|unless) you\b/i.test(plain)
              && /(?<!(never|not|n['’]t) )\bbe ((turned|switched) off|billed|debited|paid (from|with))\b|(never|not|n['’]t) be (billed|debited)\b[^.!?。]{0,20}? (until|unless) you\b/i.test(plain);
        };
        const cmdsMoreMatter = ((cmdsNamesOtherMatter) => {
          \#(otherMatter)
          return cmdsOtherMatter;
        })(cmdsNamesMore);
        // What is seen of a part of the page, without its links and buttons, both ways as in `cmdsOtherMatter`.
        const seenIn = (part) => {
          const pieces = [], range = document.createRange();
          for (const walker = document.createTreeWalker(part, NodeFilter.SHOW_TEXT); walker.nextNode();) {
            const node = walker.currentNode, el = node.parentElement;
            if (!node.data.trim() || el.closest("a, button, [role=button], [role=link], select, textarea, script, style, noscript")) continue;
            range.selectNodeContents(node);
            if (range.getClientRects().length && getComputedStyle(el).visibility !== "hidden") pieces.push(node.data);
          }
          return [pieces.join(""), pieces.join(" ")];
        };
        // Also what the button says of itself beside its text.
        const buttonSays = () => button ? [cmdsWords(button), attribute(button, "aria-description"),
          ...(attribute(button, "aria-describedby") || "").split(/\s+/).map((id) => id && document.getElementById(id)).filter(Boolean).flatMap(seenIn)].filter(Boolean) : [];
        // `unseen` (an argument; true: no person looks at this page, #1342): that the button only says that it signs in is not enough then.
        const nobodyLooks = typeof unseen !== "undefined" && unseen === true;
        const saysEnough = () => !nobodyLooks && signsIn();
        const moreMatter = () => !saysEnough() && ((nobodyLooks && cmdsOtherMatter(field)) || cmdsMoreMatter(field) || buttonSays().some((text) => cmdsNamesOtherMatter(text) || cmdsNamesMore(text)));
        if (moreMatter()) return { problem: "otherMatter" };
        // What the page is headed, in any language: compared, not read.
        const headings = () => [...document.querySelectorAll("h1, h2, h3"), ...scope.querySelectorAll("legend")].filter(cmdsShown)
          .map((el) => el.innerText.replace(/\s+/g, " ").trim()).filter(Boolean);
        """#

    /// Body for `callAsyncJavaScript` in `worldName` with `origin`: what `signInScript` would press, for the permission sheet
    /// (#1348). Returns `{button, headings, place, hasUser, hasPassword}` (its words, null: the form has none; the headings the page shows, empty without `unseen`; where it is and goes, for
    /// `signInScript`; whether the form has a field for the user name, for the password) or `{problem}`.
    public static let signInPreviewScript = #"""
        if (location.origin !== origin) return { problem: "wrongSite" };
        \#(helpers)
        \#(signInForm)
        \#(signInMore)
        return { button: label(), headings: nobodyLooks ? headings() : [], place: place(), hasUser: !!user, hasPassword: !!pw };
        """#

    /// Body for `callAsyncJavaScript` in `worldName` with `origin`, `username`, `password`, `named` and `seen` (`button` and `place`
    /// of the preview, which the person was asked about): an agent's sign-in (`browser_sign_in`, #510, #1343). Nobody looks before it is sent, so it
    /// never guesses: one sign-in form, sent to the page's own site by the sign-in's own button, and the password never in an
    /// address. Returns
    /// `{user, password, submitted: true}` or `{problem, filled}` (`SignInProblem`; `filled`: something had been typed in, so
    /// the page may still draw it again: `clearPassword`).
    public static let signInScript = #"""
        if (location.origin !== origin) return { problem: "wrongSite" };
        \#(helpers)
        \#(signInForm)
        \#(signInMore)
        // A user name the page shows and nobody can change (not a masked one, a***@…).
        const fixed = user ? (user.readOnly ? user : null) : [...scope.querySelectorAll("input:disabled")].find((i) =>
          cmdsShown(i) && cmdsIsText(i) && cmdsNamesUser(i));
        if (fixed && fixed.value && username && !/[*•]/.test(fixed.value) && fixed.value.trim().toLowerCase() !== username.toLowerCase())
          return { problem: "otherAccount" };
        // Where the form goes. Read as attributes: a field named "action" hides the property.
        const runsScript = () => /^\s*javascript:/i.test(attribute(button, "formaction") || attribute(form, "action") || "");
        const staysHere = (by = button) => [attribute(form, "action"), attribute(by, "formaction")].every((to) => {
          if (!to || /^\s*javascript:/i.test(to)) return true;
          try { return new URL(to, document.baseURI).origin === origin; } catch (e) { return false; }
        });
        if (form && !staysHere()) return { problem: "otherSite" };
        // The person allowed the button they were shown, on that page. One whose text says only that it signs in
        // may be another by now (a page draws its form again).
        // Where nobody looks, the page also has to be headed as it was (`headed`: `headings` of the preview, given with `unseen`).
        const sameHeadings = () => !nobodyLooks || JSON.stringify(headings()) === JSON.stringify(headed);
        const allowed = () => saysEnough() || (label() === named && place() === seen && sameHeadings());
        if ((place() !== seen && !saysEnough()) || !sameHeadings()) return { problem: "notAccepted" };
        const before = user ? user.value : "";
        // Changed below: [element, attribute, value before]. Written in a way no page writes it: a page may make its form a POST by itself
        // meanwhile, which is then the page's own.
        const methods = [], ours = "PoSt";
        const isPost = (el, name) => ["post", "dialog"].includes((attribute(el, name) || "get").toLowerCase());
        // Not one the page made a POST.
        const stillOurs = ([el, name]) => attribute(el, name) === ours || !isPost(el, name);
        const refuse = (problem) => {
          // Emptied before the method is back.
          if (pw) cmdsEmpty([...new Set([pw, ...cmdsHolding(password)])]);
          if (user && !user.readOnly && user.value !== before) cmdsSet(user, before);
          if (pw) cmdsHolding(password).forEach(cmdsClear); // put back by the page
          for (const [el, name, value] of methods) {
            if (attribute(el, name) !== ours) continue;
            if (value === null) Element.prototype.removeAttribute.call(el, name); else Element.prototype.setAttribute.call(el, name, value);
          }
          return { problem, filled: true };
        };
        // The password belongs in no address: a form that says GET (or nothing) is meant for the page's own script, and is not sent when
        // that did not take it.
        const asPost = () => {
          if (!form || !pw) return;
          // They stay a POST after a sign-in that the page took.
          const own = [...document.querySelectorAll("button[formmethod], input[formmethod]")].filter((b) => b.form === form).map((b) => [b, "formmethod"]);
          for (const [el, name] of [[form, "method"], ...own]) {
            if (isPost(el, name)) continue;
            const known = methods.find((m) => m[0] === el && m[1] === name), value = attribute(el, name);
            if (known) known[2] = value; else methods.push([el, name, value]);
            Element.prototype.setAttribute.call(el, name, ours);
          }
        };
        asPost();
        window.__cmdsAgain?.disconnect(); // the watch of an earlier sign-in
        // `check` runs once the page's own listeners are done with a submit of the form. Returns what ends that.
        const afterPage = (check) => {
          const parts = new Set([window]);
          const run = (e) => { if (e.cancelBubble || (e.currentTarget === window && e.eventPhase === Event.BUBBLING_PHASE)) check(e); };
          // Not by the form's own names: a field may be called like one of them.
          const listen = (what, part, phase) => EventTarget.prototype[what].call(part, "submit", run, phase);
          const drop = (part) => [true, false].forEach((phase) => listen("removeEventListener", part, phase));
          const add = (e) => {
            if (e.target !== form) return;
            for (const part of e.composedPath()) {
              parts.add(part);
              for (const phase of part === window ? [false] : [true, false]) { // the window's first turn is under way: `run` is there already
                listen("removeEventListener", part, phase); // last again
                listen("addEventListener", part, phase);
              }
            }
          };
          window.addEventListener("submit", add, true);
          listen("addEventListener", window, true);
          return () => { window.removeEventListener("submit", add, true); parts.forEach(drop); };
        };
        // Every submit of the form: not to another site, and as a POST. What a page's own script sends, cmds cannot stop (the guide says so).
        let elsewhere = false;
        const early = (e) => {
          if (e.target !== form) return;
          if (staysHere(e.submitter)) return asPost();
          elsewhere = true;
          e.preventDefault();
        };
        window.addEventListener("submit", early, true);
        const noLate = afterPage((e) => { if (!e.defaultPrevented) early(e); });
        const off = (b) => b.disabled || attribute(b, "aria-disabled") === "true";
        try {
          if (user && username && !user.readOnly) cmdsSet(user, username);
          if (pw && !elsewhere) cmdsSet(pw, password);
          // By the clock: a page that is not on screen gets its timers only once a second.
          for (const end = Date.now() + 3000; Date.now() < end;) {
            await new Promise((next) => setTimeout(next, 50));
            button = findButton();
            if (button && !off(button)) break;
            if (sendable || elsewhere) break;
          }
          if (elsewhere) return refuse("otherSite"); // emptying the fields tells the page too
        } finally { window.removeEventListener("submit", early, true); noLate(); }
        if (location.origin !== origin) return refuse("wrongSite");
        if (!field.isConnected || field.form !== form || (pw && pw.value !== password)) return refuse("notAccepted");
        if (!button && !sendable) return refuse("noButton");
        if (button && off(button)) return refuse("notAccepted");
        if (!allowed()) return refuse("notAccepted");
        if (otherMatter() || moreMatter()) return refuse("otherMatter");
        if (unclearUser()) return refuse("unclear"); // a field that came while it was typed
        if (form && !staysHere()) return refuse("otherSite");
        if (form && pw) {
          if (!form.noValidate && !(button && button.formNoValidate) && Element.prototype.matches.call(form, ":invalid")) return refuse("notAccepted");
          asPost(); // put back by the page, or another button by now
        }
        // Looked at when it is sent: a page may change it at the click.
        // Whoever wrote it: what would be sent as a GET now is stopped.
        const sendsGet = (by) => attribute(by, "formmethod") !== null ? !isPost(by, "formmethod") : !isPost(form, "method");
        const left = (by) => !!pw && (sendsGet(by) || methods.some((m) => [form, button, by].includes(m[0]) && stillOurs(m)));
        let untaken = false, moved = false;
        // Where nobody looks, it goes exactly where it was going, not only to the same site: also with another button than the one pressed.
        const goesElsewhere = (by) => {
          const own = button;
          button = by;
          try { return nobodyLooks && place() !== seen; } finally { button = own; }
        };
        const last = (e) => {
          if (e.target !== form || e.defaultPrevented) return;
          if (goesElsewhere(e.submitter)) { moved = true; e.preventDefault(); return; }
          if (runsScript()) return;
          if (!staysHere() || !staysHere(e.submitter)) elsewhere = true; else if (left(e.submitter)) untaken = true; else return;
          e.preventDefault();
        };
        const noLast = afterPage(last);
        // The page left behind is kept for Back: not with the password in it. (The form's data is taken before this.)
        if (pw) window.addEventListener("pagehide", () => cmdsHolding(password).forEach(cmdsClear));
        try {
          if (button) button.click(); else HTMLFormElement.prototype.requestSubmit.call(form);
        } finally { noLast(); }
        // A page that takes its form away and, when the sign-in fails later, draws it again with the password: not for a minute.
        if (pw) {
          let gone = false, times = 0;
          const again = window.__cmdsAgain = new MutationObserver(() => {
            const held = cmdsHolding(password);
            if (!held.length) { gone = true; return; }
            if (!gone) return;
            if (++times >= 20) again.disconnect(); // a page that puts it back at every change
            cmdsEmpty(held);
          });
          // What the person types or pastes from now on is theirs.
          document.addEventListener("beforeinput", (e) => { if (e.isTrusted) again.disconnect(); }, true);
          again.observe(document.documentElement, { childList: true, subtree: true });
          setTimeout(() => again.disconnect(), 60000);
        }
        if (elsewhere) return refuse("otherSite");
        if (untaken) return refuse("notReady");
        if (moved) return refuse("notAccepted");
        return { user: !!(user && username), password: !!pw, submitted: true };
        """#

    /// Body for `callAsyncJavaScript` in `worldName` with `password` and `empty`: whether a field of the page still holds
    /// the password; with `empty`, takes it out.
    public static let leftoverScript = """
        \(helpers)
        const left = cmdsHolding(password);
        if (empty) cmdsEmpty(left);
        return left.length > 0;
        """

    /// What became of the password an agent's sign-in typed in.
    public enum PasswordCleared: Sendable, Equatable {
        /// The page moved on, or its field is gone or empty.
        case movedOn
        /// It was still there, and was taken out.
        case emptied
        /// The page did not answer (an alert of its own, a busy script). Asked to empty its fields, it does so before it runs
        /// anything asked of it later.
        case unknown
    }

    /// Waits until the password typed into a page is gone, and takes it out when it is not in time. A page often hides its form
    /// while it signs in and draws it again, filled, when that fails: gone counts only after `quiet` seconds.
    /// `samePage`: whether the document typed into is still shown; `look(empty)`: `leftoverScript`, nil without an answer.
    @MainActor
    public static func clearPassword(within limit: TimeInterval = 10, quiet: TimeInterval = 3, every pause: TimeInterval = 0.3, now: () -> Date = { Date() },
                                     samePage: () -> Bool, look: (_ empty: Bool) async -> Bool?) async -> PasswordCleared {
        let start = now()
        var goneSince: Date?
        while samePage() {
            if now().timeIntervalSince(start) >= limit { break }
            switch await look(false) {
            case false?:
                let since = goneSince ?? now()
                goneSince = since
                if now().timeIntervalSince(since) >= quiet { return .movedOn }
            case true?, nil: goneSince = nil
            }
            try? await Task.sleep(for: .seconds(pause))
        }
        guard samePage() else { return .movedOn }
        guard let left = await look(true) else { return samePage() ? .unknown : .movedOn }
        return left ? .emptied : .movedOn
    }
}
