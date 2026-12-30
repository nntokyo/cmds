import AppKit
import Combine
import CmdsCore
import os
import UserNotifications

/// Browser panes: opening, tabs, waiting for loads, and the browser API. (moved out of AppController.swift.)
extension AppController {
    /// Counts agents' tabs as they open (`Pane.agentTabOrder`).
    static var agentTabCounter = 0

    /// A page in a browser pane: with `tabs` (default: Settings › Browser › Open new pages in tabs) a new tab of the browser
    /// pane that asked, else of the workspace's browser tabs; a browser split beside the pane otherwise.
    @discardableResult
    /// `profile`: the login profile (`.some(nil)`: the shared data); nil: the asking pane's (`Pane.profileForOpenedPages`)
    /// when the request names it (`recordOpener`: `cmds browser open`, an agent's browser_open), else a browser's own.
    /// Links from other apps and port clicks thus never land in the profile an agent set for the focused terminal.
    func openBrowser(paneID: String? = nil, url: String, focus: Bool = true, recordOpener: Bool = false,
                     tabs: Bool? = nil, reuse: Bool = false, profile: String?? = nil) throws -> PaneInfo {
        // Nothing to load (`http://exa mple.com`): an error, not a blank pane. Empty input opens the start page.
        if !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, BrowserPane.url(fromUserInput: url) == nil {
            throw RPCError.invalidParams("cannot load \"\(url.prefix(200))\": not a valid URL")
        }
        let requester = try resolvePane(paneID)
        let asked = profile
        var profile: String? = asked ?? (recordOpener ? requester.profileForOpenedPages : requester.browser?.profile)
        // Nobody chose one (not asked, not a browser's tab, no profile set for the terminal): the one the workspace uses.
        if asked == nil, profile == nil, requester.kind != .browser, !(recordOpener && requester.browserProfileChosen) {
            profile = defaultBrowserProfile(for: requester.workspaceID)
        }
        if BrowserProfiles.isRemoving(profile) { throw RPCError.invalidParams("profile \"\(profile ?? "")\" is being removed") }
        // An agent (`reuse`: MCP browser_open, `cmds browser open --reuse`) opening a page it already has open (also in
        // a split): that tab again; and it keeps at most `maxAgentTabs` tabs.
        let agent = reuse && recordOpener && requester.kind == .terminal
        if agent, let reused = try reuseAgentTab(of: requester, url: url, focus: focus, profile: profile) {
            pane(id: reused.id)?.browser?.noteAgentAction()
            return reused
        }
        guard tabs ?? AppSettings.shared.browserOpensTabs, let group = browserTabGroup(for: requester) else {
            let info = try split(paneID: requester.id, direction: .right, kind: .browser, url: url, focus: focus,
                                 recordOpener: recordOpener, profile: .some(profile))
            if recordOpener { pane(id: info.id)?.browser?.noteAgentAction() }
            if agent {
                Self.agentTabCounter += 1
                pane(id: info.id)?.agentTabOrder = Self.agentTabCounter
            }
            return info
        }
        var info = try split(paneID: group.id, direction: .right, kind: .browser, url: url, focus: focus, asTab: true,
                             profile: .some(profile))
        if recordOpener { pane(id: info.id)?.browser?.noteAgentAction() }
        // The opener is the terminal that asked, not the browser tab the page joined (also for `cmds browser open`
        // without --reuse: else its uploads and other opener-only actions were refused, #540).
        if recordOpener, requester.kind == .terminal, let pane = pane(id: info.id) {
            pane.openedBy = requester.id
            info.openedBy = requester.id
        }
        if agent, let pane = pane(id: info.id) {
            Self.agentTabCounter += 1
            pane.agentTabOrder = Self.agentTabCounter
            closeOldAgentTabs(openedBy: requester.id, keeping: pane.id)
        }
        return info
    }

    /// `http://localhost:PORT` in a browser split of the workspace's focused pane, showing the workspace (a click on a
    /// port in the sidebar, the command palette; #171).
    func openPort(_ port: Int, workspaceID: String) {
        guard let workspace = workspace(id: workspaceID) else { return }
        try? selectWorkspace(id: workspaceID)
        _ = try? openBrowser(paneID: workspace.focusedPaneID, url: ListeningPort.url(port))
    }

    func browser(paneID: String) throws -> BrowserPane {
        let pane = try resolvePane(paneID)
        guard let browser = pane.browser else { throw RPCError.invalidParams("pane \(pane.id) is not a browser") }
        try browser.checkNoSignInRuns()
        // Only API calls (agents, `cmds browser`) come here: no passkey requests for a while (#162).
        browser.noteAgentAction()
        // A background tab restored with the session (or suspended): its page is needed now.
        browser.lastUsed = Date()
        browser.loadIfPending()
        return browser
    }

    /// `browser(paneID:)` for a command that needs the page itself: a background tab restored with the session is
    /// loaded first and waited for.
    func readyBrowser(paneID: String) async throws -> BrowserPane {
        let browser = try browser(paneID: paneID)
        // The wait belongs to the call (#1286).
        await browser.whileAgentWorks {
            await browser.waitForPendingLoad()
            // A navigation that has started (maybe by the agent's last click) would replace the document under the
            // script: wait for it to commit a while (#743).
            await browser.waitForPendingNavigation(upTo: Self.browserLoadWait)
            await browser.keepRenderingForAgent()
        }
        try browser.checkNoSignInRuns() // begun during the wait
        return browser
    }

    /// How long a command on a browser pane waits for a navigation to replace the page.
    static let browserLoadWait: TimeInterval = 10
    /// How long `browser.navigate` waits for the page it loads.
    static let browserNavigateWait: TimeInterval = 20

    /// Loads `url` and waits until the page has loaded or failed (at most `browserNavigateWait`), so a script run next
    /// sees it (#743). `problem`: why it has not loaded (still loading, the failure shown); nil for a link opened in its
    /// own app (`mailto:`), which does not wait.
    func browserNavigate(paneID: String, url: String) async throws -> (problem: String?, url: String?, title: String) {
        let browser = try browser(paneID: paneID)
        let failed = browser.loadFailure
        browser.pageDelegate.windowChain.acted()
        guard try browser.navigate(to: url) else { return (nil, url, "") }
        // The notice of an earlier failure goes once this load starts (`pageDidStartLoading`); a moment later than this,
        // so it would read as this load's failure.
        if failed != nil { browser.clearLoadFailure() }
        // The page loads and draws although the pane is not on screen.
        Task { await browser.keepRenderingForAgent() }
        let problem = await browser.whileAgentWorks { await browser.waitForNavigation(upTo: Self.browserNavigateWait) }
        return (problem, browser.currentURL?.absoluteString, browser.pageTitle)
    }

    /// `error`: why the page shown did not load, in English (#338).
    func browserLocation(paneID: String) throws -> (url: String?, title: String, error: String?, warning: String?) {
        let browser = try browser(paneID: paneID)
        return (browser.currentURL?.absoluteString, browser.pageTitle, browser.loadFailure?.reason, browser.sharedSignInWarning)
    }

    func browserEvaluate(paneID: String, script: String, timeout: TimeInterval = BrowserEval.defaultTimeout)
        async throws -> JSONValue {
        let browser = try await readyBrowser(paneID: paneID)
        return try await browser.whileAgentWorks { try await browser.evaluateJavaScript(script, timeout: timeout) }
    }

    /// Settings › Agents › Full-resolution screenshots for agents (off by default, #1434).
    static let fullResolutionSnapshotsKey = "agents.fullResolutionSnapshots"
    static var fullResolutionSnapshots: Bool { AppSettings.shared.defaults.bool(forKey: fullResolutionSnapshotsKey) }

    func browserSnapshot(paneID: String, request: BrowserSnapshotRequest = BrowserSnapshotRequest()) async throws
        -> [BrowserSnapshotImage] {
        let browser = try await readyBrowser(paneID: paneID)
        return try await browser.whileAgentWorks { try await browser.snapshot(request) }
    }

    /// `browser.snapshot_tree` / `click` / `fill` / `wait_for` (#167).
    func browserPageAction(paneID: String, _ action: BrowserPageAction) async throws -> JSONValue {
        let browser = try await readyBrowser(paneID: paneID)
        let result = try await browser.whileAgentWorks { try await performPageAction(browser, action) }
        // An agent acting on a page signed in through the shared data is told (`SharedSignIn`).
        if let warning = browser.sharedSignInWarning, case .object(var object) = result {
            object["warning"] = .string(warning)
            return .object(object)
        }
        return result
    }

    func performPageAction(_ browser: BrowserPane, _ action: BrowserPageAction) async throws -> JSONValue {
        switch action {
        case .tree(let selector, let maxNodes): return try await browser.pageTree(selector: selector, maxNodes: maxNodes)
        case .click(let target): return try await browser.click(target)
        case .fill(let target, let value): return try await browser.fill(target, value: value)
        case .upload(let target, let files, let via): return try await browser.upload(target, files: files, via: via)
        case .waitFor(let selector, let text, let timeout):
            return try await browser.waitFor(selector: selector, text: text, timeout: timeout)
        }
    }

    /// `browser.set_responsive`: the responsive view on, off or changed (none: just reports).
    func browserSetResponsive(paneID: String, change: BrowserResponsiveChange) throws -> JSONValue {
        try browser(paneID: paneID).applyResponsive(change)
    }

    /// `browser.set_viewport`: applies `change` (none: just reports) and returns the settings with the current `scale`.
    func browserSetViewport(paneID: String, change: BrowserViewportChange) throws -> JSONValue {
        let browser = try browser(paneID: paneID)
        let emulation = try browser.apply(change)
        guard case .object(var result) = emulation.json else { return emulation.json }
        browser.layoutSubtreeIfNeeded()
        result["scale"] = .number((browser.deviceScale * 1000).rounded() / 1000)
        return .object(result)
    }

    /// `browser.watch` (#252): reload on file changes on, off or changed (none: just reports).
    func browserWatch(paneID: String, change: BrowserWatchChange) throws -> JSONValue {
        let pane = try resolvePane(paneID)
        guard let browser = pane.browser else { throw RPCError.invalidParams("pane \(pane.id) is not a browser") }
        try browser.checkNoSignInRuns()
        return try browser.applyWatch(change, defaultFolder: defaultWatchFolder(for: pane))
    }

    /// The folder a browser pane watches when none is given: its workspace's folder on this Mac, else the folder of the
    /// `file://` page it shows.
    func defaultWatchFolder(for pane: Pane) -> String? {
        if let folder = workspace(id: pane.workspaceID)?.localWorkingDirectory, !folder.isEmpty { return folder }
        return BrowserWatch.pageFolder(pane.browser?.currentURL)
    }
}
