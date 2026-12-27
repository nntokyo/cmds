if (location.origin !== origin) return { problem: "wrongSite" };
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
return { button: label(), place: place() };