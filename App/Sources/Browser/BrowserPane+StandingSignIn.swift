import AppKit
import CmdsCore
import LocalAuthentication
import WebKit

/// The key button's "Confirm Password Without Asking…" (#1342): a person, looking at a page that asks for the password again, allows cmds to answer it with a
/// saved password whenever an agent asks for that. Nothing else makes such an entry.
extension BrowserPane {
    @objc func allowStandingSignIn() {
        Task { await askForStandingSignIn() }
    }

    func askForStandingSignIn() async {
        guard let window = webView.windowForQuestions, let site = passwordSite, let address = webView.url else { return NSSound.beep() }
        func say(_ text: String) {
            let alert = NSAlert()
            alert.messageText = String(localized: "cmds cannot confirm the password without asking here.", comment: "Confirm Password Without Asking (#1342)")
            alert.informativeText = text
            alert.beginSheetModal(for: window)
        }
        guard let profile, !BrowserProfile.isTemporary(profile), let storeID = BrowserProfiles.storeID(of: profile), let store = BrowserProfiles.openStore(withID: storeID),
              let workspace = AppController.shared.workspaces.first(where: { $0.orderedPanes.contains { $0.browser === self } }) else {
            return say(String(localized: "This works only in a login profile of its own, not with the shared or temporary data. Choose one with the person button first.", comment: "Confirm Password Without Asking (#1342)"))
        }
        guard !agentRendering.isActive else { return say(String(localized: "An agent is working in this pane: do this when it is done.", comment: "Confirm Password Without Asking (#1342)")) }
        let usernames = BrowserPasswordStore.usernames(for: site)
        guard !usernames.isEmpty else { return say(String(localized: "No password is saved for this site. Sign in once and save it.", comment: "Confirm Password Without Asking (#1342)")) }
        // A longer one would push out of sight what the question says.
        guard address.absoluteString.count <= 300, let page = URL(string: String(address.absoluteString.prefix { $0 != "#" })),
              let draft = StandingSignIn(page: page, username: "", profile: storeID, workspaces: ["draft"], title: "", button: nil, route: .init(page: "", sendsTo: "")) else {
            return say(String(localized: "cmds does not do this for this address or service.", comment: "Confirm Password Without Asking (#1342)"))
        }

        // The page cmds would use, looked at once: what counts is what it shows there.
        let shown = webView
        showNotice(.passwordProblem(text: String(localized: "cmds opens this page once by itself to see whether it asks for the password there…", comment: "Confirm Password Without Asking (#1342): up to 12 seconds")))
        let look = await StandingSignInPage.look(at: draft, store: store, userAgent: webView.customUserAgent)
        guard !isTornDown else { return }
        showNotice(nil)
        guard case .confirms(let title, let button, let headings, let place) = look else {
            return say(String(localized: "cmds opened the address itself and did not find a page that asks for the password alone. This works only for a page that asks for the password again (“Confirm your password”), not for a sign-in with a user name. If the site asked for it a short time ago, try again when it asks the next time.", comment: "Confirm Password Without Asking (#1342)"))
        }

        guard let route = StandingSignIn.route(ofPlace: place), let asks = StandingSignIn.address(ofPlace: place), asks.absoluteString.count <= 300, StandingSignIn.canKeep(headings) else {
            return say(String(localized: "cmds does not do this for this address or service.", comment: "Confirm Password Without Asking (#1342)"))
        }

        // The workspaces it was allowed for before stay.
        let earlier = usernames.compactMap { StandingSignIns.shared.existing(page: page, username: $0, profile: storeID) }.filter { StandingSignIns.isGenuine($0) == true }.flatMap(\.workspaces)
        let here = workspace.standingSignInID ?? UUID().uuidString
        let others = AppController.shared.workspaces.filter { $0 !== workspace && $0.standingSignInID.map(earlier.contains) == true }
        let workspaces = Set(others.compactMap(\.standingSignInID)).union([here])
        let names = ([workspace] + others).map(\.displayTitle).sorted().formatted(.list(type: .and))
        let question = Self.standingSignInAlert(site: site, page: asks, title: title, button: button.map { BrowserPasswords.sheetText($0) }, workspaces: names, profile: profile, usernames: usernames)
        guard await question.alert.beginSheetModal(for: window) == .alertFirstButtonReturn, let username = question.accounts.selectedItem?.representedObject as? String else { return }
        guard let entry = StandingSignIn(page: page, username: username, profile: storeID, workspaces: workspaces, outsideTerminals: question.outside.state == .on, title: title, button: button.map { BrowserPasswords.sheetText($0) }, headings: headings, route: route) else { return NSSound.beep() }
        guard await Self.confirmStandingSignIn(site) else { return }
        // The page the person looked at, still.
        guard !isTornDown, webView === shown, webView.url == address else { return say(String(localized: "The page changed meanwhile. Try again.", comment: "Confirm Password Without Asking (#1342)")) }
        // Saved first: an id only the entry knows would allow nothing after a restart.
        workspace.standingSignInID = here
        AppController.shared.scheduleSave()
        if !StandingSignIns.shared.add(entry) { say(String(localized: "The Keychain did not save it.", comment: "Confirm Password Without Asking (#1342)")) }
    }

    /// The question of `askForStandingSignIn`: what is allowed, for whom, and what follows from it.
    static func standingSignInAlert(site: PasswordSite, page: URL, title: String, button: String?, workspaces names: String, profile: String,
                                    usernames: [String]) -> (alert: NSAlert, accounts: NSPopUpButton, outside: NSButton) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Let agents confirm your password at \(site.display) without asking you?", comment: "Confirm Password Without Asking (#1342); argument: the site")
        let press = switch button {
        case nil: String(localized: "The form has no button: cmds sends it.", comment: "browser_sign_in sheet")
        case "": String(localized: "cmds presses a button without words.", comment: "browser_sign_in sheet")
        case let words?: String(localized: "cmds presses the button “\(words)”.", comment: "browser_sign_in sheet; argument: the words on the page's button")
        }
        alert.informativeText = [
            String(localized: "Page: “\(title)”", comment: "browser_sign_in sheet; argument: the page's title"),
            String(localized: "Address: \(page.absoluteString)", comment: "Confirm Password Without Asking (#1342)"),
            press,
            String(localized: "Workspaces: \(names)", comment: "Confirm Password Without Asking (#1342)"),
            String(localized: "Login profile: \(profile)", comment: "Confirm Password Without Asking (#1342)"),
        ].joined(separator: "\n") + "\n\n"
            + String(localized: "Agents of these workspaces, and any program that runs as your Mac user and controls cmds, then get past this page without you, and can use what the site protects with it, such as payments or account settings. cmds never gives them the password. cmds stops after one try that does not get through. When it cannot tell whether a try got through, it sends the password again the next time it is asked, an hour later at the earliest, and stops after three such tries in a row. Of the address the password is sent to, it compares the path and the names of the items after “?”, not their values. You can take this back at any time in Settings › Browser.", comment: "Confirm Password Without Asking (#1342)")
        alert.addButton(withTitle: String(localized: "Allow…", comment: "Confirm Password Without Asking (#1342): Touch ID follows"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let accounts = NSPopUpButton(frame: .zero, pullsDown: false)
        for name in usernames {
            accounts.addItem(withTitle: name.isEmpty ? String(localized: "(no user name)") : name)
            accounts.lastItem?.representedObject = name
        }
        accounts.setAccessibilityLabel(String(localized: "User Name"))
        let outside = NSButton(checkboxWithTitle: String(localized: "Also for programs outside cmds' terminals", comment: "Confirm Password Without Asking (#1342)"), target: nil, action: nil)
        outside.setAccessibilityIdentifier("cmds.standingSignIn.outside")
        let warning = NSTextField(wrappingLabelWithString: String(localized: "With this, any program can ask directly. Without it, one can still have cmds open a terminal and ask from there. None of them gets the password from cmds.", comment: "Confirm Password Without Asking (#1342): under the checkbox"))
        warning.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        warning.textColor = .secondaryLabelColor
        let width: CGFloat = 300
        warning.preferredMaxLayoutWidth = width
        let fields = NSStackView(views: [accounts, outside, warning])
        fields.orientation = .vertical
        fields.alignment = .leading
        fields.widthAnchor.constraint(equalToConstant: width).isActive = true
        accounts.widthAnchor.constraint(equalToConstant: width).isActive = true
        fields.frame = NSRect(origin: .zero, size: fields.fittingSize)
        alert.accessoryView = fields
        return (alert, accounts, outside)
    }

    /// Every time, whatever the fill setting. Tests only: as in `confirmAgentSignIn`.
    static func confirmStandingSignIn(_ site: PasswordSite) async -> Bool {
        #if DEBUG
        if CmdsEnv.supportDirectoryOverride() != nil, AppSettings.shared.defaults.bool(forKey: "DebugAgentSignInSkipsAuth") { return true }
        #endif
        let reason = String(localized: "let agents confirm your password at \(site.display) without asking you", comment: "Touch ID prompt (#1342); macOS shows it after “cmds is trying to”")
        return (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true
    }
}
