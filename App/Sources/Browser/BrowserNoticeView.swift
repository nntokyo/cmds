import AppKit
import CmdsCore

/// The notice at the bottom of a browser pane: a download (BrowserDownloads.swift) or a passkey request (#336). Same
/// look as the agent banners; never takes the keyboard.
final class BrowserNoticeView: NSVisualEffectView {
    enum State {
        case downloading(name: String)
        case finished(name: String, file: URL)
        case failed(name: String, reason: String)
        /// The page asked for a passkey (#336): `page` opens in Safari. `refused`: cmds turned it down (#162).
        case passkey(host: String, page: URL, refused: PasskeyRequestCapture.Refusal?)
        /// Point at Element: the report was typed into the agent's terminal named `target`.
        case pointSent(target: String)
        /// Point at Element: no terminal could take it; the prompt is on the clipboard.
        case pointCopied(reason: String)
        /// Point at Element: the agent `target` works on the report.
        case pointWorking(target: String)
        /// Point at Element: the agent asks a question while on the report.
        case pointAsking(target: String)
        /// Point at Element: the agent finished its turn; `summary` is the first line of its reply when known.
        case pointDone(target: String, summary: String?)
        /// `browser.point`: an agent waits for the user to click an element; `prompt` is what it asks for.
        case agentPointing(prompt: String?)
        /// The page uses the shared sign-ins, and `site` is signed in there (`SharedSignIn`): maybe as another
        /// workspace's account. `canMove`: the workspace has a profile of its own to move to.
        case sharedSignIn(site: String, canMove: Bool)
        /// `site` is signed out in the pane's profile and signed in in `profile` (nil: the shared data), #1314.
        case signedInElsewhere(site: String, profile: String?)
        /// The user submitted a sign-in (#503): save its password (`update`: replace the one saved for `user`).
        case savePassword(site: String, user: String, update: Bool)
        /// A fill was refused or failed (#503); `text` says why.
        case passwordProblem(text: String)
        /// The page opened windows again and again by itself (#1230).
        case windowsHeld
    }

    /// `savePassword`'s Save / Update and Never for This Site.
    var onSave: (() -> Void)?
    var onNever: (() -> Void)?

    /// `sharedSignIn`'s "Use This Workspace's Profile", `signedInElsewhere`'s "Switch Profile".
    var onMove: (() -> Void)?

    /// Point at Element notices: "Show Terminal" focuses the agent's terminal.
    var onShowTerminal: (() -> Void)?

    var onCancel: (() -> Void)?
    var onDismiss: (() -> Void)?
    let notice: State

    init(state: State) {
        self.notice = state
        super.init(frame: .zero)
        material = .popover
        blendingMode = .withinWindow
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        LayerColors.set(self, border: .separatorColor)
        setAccessibilityIdentifier("cmds.browserDownloadBanner")

        let symbol: String
        let tint: NSColor
        let text: String
        var buttons: [NSButton] = []
        switch state {
        case .downloading(let name):
            symbol = "arrow.down.circle"
            tint = ChromeColors.horizon
            text = String(localized: "Downloading “\(name)”…")
            buttons.append(button(String(localized: "Cancel"), #selector(cancelClicked)))
        case .finished(let name, _):
            symbol = "checkmark.circle"
            tint = ChromeColors.done
            text = String(localized: "Downloaded “\(name)” to Downloads")
            buttons.append(button(String(localized: "Show in Finder"), #selector(showClicked), primary: true))
            buttons.append(button(String(localized: "Dismiss"), #selector(dismissClicked)))
        case .failed(let name, let reason):
            symbol = "exclamationmark.triangle"
            tint = ChromeColors.caution
            text = name.isEmpty ? String(localized: "Download failed: \(reason)")
                : String(localized: "Download of “\(name)” failed: \(reason)")
            buttons.append(button(String(localized: "Dismiss"), #selector(dismissClicked)))
        case .sharedSignIn(let site, let canMove):
            symbol = "person.2.badge.key"
            tint = ChromeColors.caution
            text = String(localized: "Shared sign-ins: \(site) is signed in here for every workspace, maybe as another workspace's account.",
                          comment: "browser pane notice; site is e.g. X or Amazon")
            if canMove {
                buttons.append(button(String(localized: "Use This Workspace's Profile"), #selector(moveClicked), primary: true))
            }
            buttons.append(button(String(localized: "Dismiss"), #selector(dismissClicked)))
        case .signedInElsewhere(let site, let profile):
            symbol = "person.2.badge.key"
            tint = ChromeColors.horizon
            text = profile.map { String(localized: "\(site) is signed in in the login profile “\($0)”, not in this pane's.",
                                        comment: "browser pane notice (#1314); arguments: a site such as X, a profile's name") }
                ?? String(localized: "\(site) is signed in in the shared sign-ins, not in this pane's login profile.",
                          comment: "browser pane notice (#1314); argument: a site such as X")
            buttons.append(button(String(localized: "Switch Profile", comment: "browser pane notice (#1314)"), #selector(moveClicked), primary: true))
            buttons.append(button(String(localized: "Dismiss"), #selector(dismissClicked)))
        case .savePassword(let site, let user, let update):
            symbol = "key"
            tint = ChromeColors.horizon
            let who = user.isEmpty ? site : "\(site) (\(user))"
            text = update ? String(localized: "Update the saved password for \(who)?", comment: "browser pane notice; argument: site and user name")
                : String(localized: "Save the password for \(who) in the Keychain?", comment: "browser pane notice; argument: site and user name")
            buttons.append(button(update ? String(localized: "Update Password") : String(localized: "Save Password"),
                                  #selector(saveClicked), primary: true))
            if !update { buttons.append(button(String(localized: "Never for This Site"), #selector(neverClicked))) }
            buttons.append(button(String(localized: "Not Now"), #selector(dismissClicked)))
        case .windowsHeld:
            symbol = "macwindow.badge.plus"
            tint = ChromeColors.caution
            text = String(localized: "This page keeps opening new windows by itself, so cmds opens no more. Click in the page to allow them again.",
                          comment: "browser pane notice (#1230)")
            buttons.append(button(String(localized: "Dismiss"), #selector(dismissClicked)))
        case .passwordProblem(let problem):
            symbol = "key"
            tint = ChromeColors.caution
            text = problem
            buttons.append(button(String(localized: "Dismiss"), #selector(dismissClicked)))
        case .passkey(let host, _, let refused):
            symbol = "person.badge.key"
            tint = ChromeColors.caution
            switch refused {
            case .agentWorking:
                text = String(localized: "\(host) asked for a passkey while an agent was working here, so cmds refused. Sign in yourself.",
                              comment: "browser pane notice; host is the site, e.g. github.com")
            case .notShown:
                text = String(localized: "\(host) asked for a passkey while this pane was not in front, so cmds refused.",
                              comment: "browser pane notice; host is the site, e.g. github.com")
            case .noUserAction:
                text = String(localized: "\(host) asked for a passkey without your click, so cmds refused. Use the site's passkey button yourself.",
                              comment: "browser pane notice; host is the site, e.g. github.com")
            case nil:
                text = String(localized: "\(host) asks for a passkey. Browser panes cannot use passkeys yet.",
                              comment: "browser pane notice; host is the site, e.g. github.com")
            }
            buttons.append(button(String(localized: "Open in Safari"), #selector(openInSafariClicked), primary: true))
            buttons.append(button(String(localized: "Dismiss"), #selector(dismissClicked)))
        case .pointSent(let target):
            symbol = "paperplane"
            tint = ChromeColors.done
            text = String(localized: "Sent to \(target)", comment: "Point at Element notice; the argument is the terminal's name")
            buttons.append(button(String(localized: "Dismiss"), #selector(dismissClicked)))
        case .pointCopied(let reason):
            symbol = "doc.on.clipboard"
            tint = ChromeColors.caution
            text = String(localized: "Copied the report: \(reason)",
                          comment: "Point at Element notice when no agent terminal took the report")
            buttons.append(button(String(localized: "Dismiss"), #selector(dismissClicked)))
        case .pointWorking(let target):
            symbol = "hammer"
            tint = ChromeColors.horizon
            text = String(localized: "\(target) is working on it…",
                          comment: "Point at Element notice while the agent works on the report; argument: the terminal's name")
            buttons.append(button(String(localized: "Show Terminal"), #selector(showTerminalClicked)))
            buttons.append(button(String(localized: "Dismiss"), #selector(dismissClicked)))
        case .pointAsking(let target):
            symbol = "questionmark.bubble"
            tint = ChromeColors.caution
            text = String(localized: "\(target) asks you something",
                          comment: "Point at Element notice when the agent needs an answer; argument: the terminal's name")
            buttons.append(button(String(localized: "Show Terminal"), #selector(showTerminalClicked), primary: true))
            buttons.append(button(String(localized: "Dismiss"), #selector(dismissClicked)))
        case .pointDone(let target, let summary):
            symbol = "checkmark.circle"
            tint = ChromeColors.done
            text = summary.map { String(localized: "\(target) finished: \($0)",
                                        comment: "Point at Element notice; arguments: the terminal's name, the first line of its reply") }
                ?? String(localized: "\(target) finished", comment: "Point at Element notice; argument: the terminal's name")
            buttons.append(button(String(localized: "Show Terminal"), #selector(showTerminalClicked)))
            buttons.append(button(String(localized: "Dismiss"), #selector(dismissClicked)))
        case .agentPointing(let prompt):
            symbol = "scope"
            tint = ChromeColors.failed
            text = prompt.map { String(localized: "The agent asks: \($0) — click the element",
                                       comment: "browser.point notice; argument: the agent's request") }
                ?? String(localized: "The agent asks you to click an element",
                          comment: "browser.point notice without a request text")
            buttons.append(button(String(localized: "Cancel"), #selector(cancelClicked)))
        }
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        icon.contentTintColor = tint
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        toolTip = text

        let stack = NSStackView(views: [icon, label] + buttons)
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { false }

    private func button(_ title: String, _ action: Selector, primary: Bool = false) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        button.refusesFirstResponder = true
        if primary { button.bezelColor = .controlAccentColor }
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    @objc private func cancelClicked() { onCancel?() }
    /// Tests (`debug.browser_notice` `cancel`): the Cancel button, as a click.
    func debugCancel() { cancelClicked() }

    @objc private func showTerminalClicked() {
        onShowTerminal?()
        onDismiss?()
    }
    @objc private func dismissClicked() { onDismiss?() }

    @objc private func saveClicked() {
        onSave?()
        onDismiss?()
    }

    @objc private func neverClicked() {
        onNever?()
        onDismiss?()
    }

    @objc private func moveClicked() {
        onMove?()
        onDismiss?()
    }

    @objc private func openInSafariClicked() {
        if case .passkey(_, let page, _) = notice { Self.openInSafari(page) }
        onDismiss?()
    }

    /// Safari, else the default browser when it is not cmds itself (passkeys work there).
    static func openInSafari(_ url: URL) {
        let workspace = NSWorkspace.shared
        if let safari = workspace.urlForApplication(withBundleIdentifier: "com.apple.Safari") {
            workspace.open([url], withApplicationAt: safari, configuration: NSWorkspace.OpenConfiguration())
        } else if let browser = workspace.urlForApplication(toOpen: url),
                  Bundle(url: browser)?.bundleIdentifier != Bundle.main.bundleIdentifier {
            workspace.open([url], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    @objc private func showClicked() {
        if case .finished(_, let file) = notice { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        onDismiss?()
    }
}
