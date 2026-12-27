import AppKit
import WebKit
import CmdsCore

// DevTools for agents (#167; docs/guide/ai-agents.md "Browser DevTools"): the console buffer, the page tree with refs,
// click / fill / wait_for, and Safari's Web Inspector. Scripts come from CmdsCore (BrowserDevTools.swift).
//
// Pages with a strict Content Security Policy: user scripts and `callAsyncJavaScript` are compiled by WebKit, not by
// the page, so its CSP does not block them (the same reason `browser.eval` falls back to them, #88).
extension BrowserPane {
    func startDevTools() {
        let controller = webView.configuration.userContentController
        controller.add(ConsoleMessageHandler(self), contentWorld: .defaultClient, name: ConsoleCapture.handlerName)
        controller.addUserScript(WKUserScript(source: ConsoleCapture.listener(eventName: consoleEventName),
                                              injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        controller.addUserScript(WKUserScript(source: ConsoleCapture.hook(eventName: consoleEventName),
                                              injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        controller.add(NetworkMessageHandler(self), contentWorld: .defaultClient, name: NetworkCapture.handlerName)
        controller.addUserScript(WKUserScript(source: NetworkCapture.listener(eventName: networkEventName),
                                              injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        controller.addUserScript(WKUserScript(source: NetworkCapture.hook(eventName: networkEventName),
                                              injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        startPasskeyGuard()
        applyInspectable()
        NotificationCenter.default.addObserver(self, selector: #selector(inspectableSettingChanged),
                                               name: AppSettings.didChange, object: nil)
    }

    @objc private func inspectableSettingChanged() { applyInspectable() }

    func applyInspectable() {
        let on = AppSettings.shared.browserInspectable
        if webView.isInspectable != on { webView.isInspectable = on }
        for frame in responsiveView?.webViews.dropFirst() ?? [] where frame.isInspectable != on { frame.isInspectable = on }
    }

    func receiveConsole(_ messages: [[String: Any]]) {
        for message in messages {
            guard let entry = ConsoleEntry(message: message) else { continue }
            // While cmds signs in, nothing with the password in it is kept: neither texts nor the page's address then.
            if passwords.signInGuard?.hides([entry.text, entry.url, entry.location]) == true { continue }
            consoleBuffer.append(entry)
        }
        consoleDrawer?.setNeedsRefresh()
    }

    /// An entry cmds writes itself (a page's dialog, a download, #919), so agents reading `browser.console` see it.
    func noteConsole(_ source: ConsoleEntry.Source, level: ConsoleEntry.Level, _ text: String, url: URL? = nil) {
        if passwords.signInGuard?.hides([text, url?.absoluteString]) == true { return }
        consoleBuffer.append(ConsoleEntry(level: level, source: source, text: String(text.prefix(ConsoleBuffer.maxTextLength)),
                                          time: Date().timeIntervalSince1970,
                                          url: (url ?? currentURL).map { String($0.absoluteString.prefix(ConsoleBuffer.maxURLLength)) }))
        consoleDrawer?.setNeedsRefresh()
    }

    func receiveNetwork(_ records: [[String: Any]]) {
        for record in records {
            guard let entry = NetworkEntry(message: record) else { continue }
            if passwords.signInGuard?.hides([entry.url, entry.page, entry.error]) == true { continue }
            networkBuffer.append(entry)
        }
    }

    /// The error for an agent's script stopped by a dialog of the page that waits for the person (#919).
    /// `ran`: the dialog came up while the script ran (a click that opened it); else the dialog was up before, and the
    /// script was not run at all.
    func dialogWaiting(_ dialog: String?, ran: Bool) -> RPCError {
        let what = dialog ?? "a dialog"
        return RPCError(code: 409, message: ran
            ? "the page is showing \(what) and waits for an answer in the pane; the action itself ran. Ask the person to "
                + "answer it (browser_wait_for waits meanwhile); browser_console shows the answer afterwards"
            : "the page is showing \(what) and waits for an answer in the pane, so nothing was run. Ask the person to "
                + "answer it, then try again")
    }

    /// `browser.network`.
    func network(_ request: BrowserNetworkRequest) -> JSONValue {
        let result = networkBuffer.json(request)
        if request.clear { networkBuffer.clear() }
        return result
    }

    /// `browser.console`.
    func console(level: ConsoleEntry.Level?, since: Int?, limit: Int?, clear: Bool) -> JSONValue {
        let result = consoleBuffer.json(level: level, since: since, limit: limit)
        if clear {
            consoleBuffer.clear()
            consoleDrawer?.refresh()
        }
        return result
    }

    // MARK: - Page tree and actions

    /// `browser.snapshot_tree`: `{nodes, text, title, url, truncated, count}`.
    func pageTree(selector: String?, maxNodes: Int) async throws -> JSONValue {
        let result = try await runPageScript(PageScripts.tree, ["selector": selector ?? NSNull(), "maxNodes": maxNodes])
        guard case .object(var object) = result else { throw RPCError(code: 500, message: "the page gave no tree") }
        let nodes = (try? object["nodes"]?.decode([PageNode].self)) ?? []
        object["text"] = .string(PageNode.text(nodes))
        object["count"] = .number(Double(PageNode.count(nodes)))
        return .object(object)
    }

    /// `browser.click`.
    /// A file dialog the click opens is not shown (an agent cannot answer it, the user did not ask for it): the
    /// result says `fileDialog: true`, and the agent gives files with `browser.upload` instead (#540).
    func click(_ target: ElementTarget) async throws -> JSONValue {
        let started = Date()
        pageDelegate.agentClicking(for: BrowserEval.defaultTimeout + Self.clickDialogWait)
        defer { pageDelegate.agentClicking(for: nil) }
        let result = try await runPageScript(PageScripts.click, Self.arguments(target))
        try? await Task.sleep(for: .seconds(Self.clickDialogWait))
        guard let refused = pageDelegate.refusedDialogAt, refused >= started, case .object(var object) = result else { return result }
        object["fileDialog"] = .bool(true)
        return .object(object)
    }

    /// How long after a click a file dialog still counts as its own.
    static let clickDialogWait: TimeInterval = 0.4

    /// `browser.upload` (#540): through the page's file dialog for a file field or its label (`via: chooser` also for a
    /// button that opens one): cmds clicks it and answers the dialog with staged copies, so the page gets the files
    /// as a person's choice (real files, trusted events), which sites that ignore a script-set field need. A file field
    /// whose click opens no dialog is set directly; anything else gets the files dropped (`via: drop` always).
    func upload(_ target: ElementTarget, files: [BrowserUpload.File], via: BrowserUpload.Via) async throws -> JSONValue {
        let probe = try await runPageScript(PageScripts.uploadTarget, Self.arguments(target))
        let isField = probe["kind"]?.stringValue == "input"
        let name: String = {
            switch target {
            case .ref(let ref): return ref
            case .selector(let selector): return selector
            }
        }()
        // Files staged in a folder (over BrowserUpload.maxBytes, #1041) go only through the file dialog: a drop or a
        // script would load them whole into the page.
        let isStaged = files.first?.staging != nil
        if via == .drop || (via == .auto && !isField) {
            guard !isStaged else {
                throw RPCError.invalidParams(BrowserUpload.largeDropRefusal)
            }
            return try await scriptUpload(target, files: files)
        }
        if isField {
            if probe["disabled"]?.boolValue == true { throw RPCError.invalidParams("\(name) is disabled") }
            if files.count > 1, probe["multiple"]?.boolValue != true { throw RPCError.invalidParams("\(name) takes one file") }
        }
        let staged = try isStaged ? BrowserUploadStaging.take(files, pane: paneID) : BrowserUploadStaging.stage(files)
        let armed = pageDelegate.armFiles(staged.urls, page: webView.url, seconds: BrowserUpload.chooserWait)
        // Any other dialog while this runs (a second one the page opens, a frame of another site) is refused, not shown.
        pageDelegate.agentClicking(for: BrowserEval.defaultTimeout + BrowserUpload.chooserWait)
        defer { pageDelegate.agentClicking(for: nil) }
        do {
            _ = try await runPageScript(PageScripts.click, Self.arguments(target))
        } catch {
            pageDelegate.disarmFiles()
            BrowserUploadStaging.remove(staged.folder)
            throw error
        }
        switch await armed.wait() {
        case .chosen?:
            keepUploadFolder(staged.folder)
            return ["ref": probe["ref"] ?? .null, "mode": "chooser", "files": .number(Double(files.count))]
        case .takesOne?:
            BrowserUploadStaging.remove(staged.folder)
            throw RPCError.invalidParams("the file dialog \(name) opened takes one file")
        case nil:
            BrowserUploadStaging.remove(staged.folder)
            guard isField else {
                throw RPCError(code: 409, message: "clicking \(name) opened no file dialog within \(Int(BrowserUpload.chooserWait)) s: aim at the page's file field or its drop zone instead")
            }
            guard !isStaged else {
                throw RPCError(code: 409, message: "clicking \(name) opened no file dialog within \(Int(BrowserUpload.chooserWait)) s, and files over \(BrowserUpload.describe(BrowserUpload.maxBytes)) cannot be set by a script")
            }
            return try await scriptUpload(target, files: files)
        }
    }

    /// Keeps the copies a dialog got (the page reads them when it sends the form) until the pane closes, at most
    /// `BrowserUploadStaging.keptPerPane` uploads (the oldest go first); none once the pane has closed.
    private func keepUploadFolder(_ folder: URL) {
        guard !isTornDown else { return BrowserUploadStaging.remove(folder) }
        uploadFolders.append(folder)
        while uploadFolders.count > BrowserUploadStaging.keptPerPane {
            BrowserUploadStaging.remove(uploadFolders.removeFirst())
        }
    }

    /// The files set on a file field, or dropped, by a script in the page.
    private func scriptUpload(_ target: ElementTarget, files: [BrowserUpload.File]) async throws -> JSONValue {
        var arguments = Self.arguments(target)
        arguments["files"] = files.map { ["name": $0.name, "type": $0.type, "data": $0.data.base64EncodedString()] }
        return try await runPageScript(PageScripts.upload, arguments)
    }

    /// `browser.fill`.
    func fill(_ target: ElementTarget, value: String) async throws -> JSONValue {
        var arguments = Self.arguments(target)
        arguments["value"] = value
        return try await runPageScript(PageScripts.fill, arguments)
    }

    /// `browser.wait_for`: `{found: true, ref, elapsed}`, or a 408 error after `timeout` seconds (0: checks once).
    /// The page is asked in short rounds with a deadline of their own: a round lost with its document (the page
    /// navigated) is given up and the next one waits on the new page, so the reply always comes in time (#338).
    func waitFor(selector: String?, text: String?, timeout: Double) async throws -> JSONValue {
        let started = Date()
        let deadline = started.addingTimeInterval(timeout)
        repeat {
            let round = min(Self.waitRound, max(0, deadline.timeIntervalSinceNow))
            let arguments: [String: Any] = ["selector": selector ?? NSNull(), "text": text ?? NSNull(),
                                            "timeout": round * 1000]
            do {
                // A dialog of the page does not end the wait: the person answering it may be what it waits for.
                let result = try await runPageScript(PageScripts.waitFor, arguments,
                                                     until: Date(timeIntervalSinceNow: round + Self.waitRoundGrace),
                                                     abandonOnDialog: false)
                if result["found"]?.boolValue == true, case .object(var object) = result {
                    object["elapsed"] = .number((Date().timeIntervalSince(started) * 1000).rounded())
                    return .object(object)
                }
            } catch is PageScriptTimeout {
                // Lost with its document, or a page busy for a while: the next round asks again.
            }
        } while deadline.timeIntervalSinceNow > 0
        let what = selector.map { "selector \($0)" } ?? "text \"\(text ?? "")\""
        throw RPCError(code: 408, message: "timed out after \(BrowserEval.format(timeout)) s waiting for \(what)")
    }

    /// How long one round of `waitFor` polls in the page.
    static let waitRound: TimeInterval = 1
    /// How much longer than its round the page has to answer before the round counts as lost.
    static let waitRoundGrace: TimeInterval = 0.5

    private static func arguments(_ target: ElementTarget) -> [String: Any] {
        switch target {
        case .ref(let ref): ["ref": ref, "selector": NSNull()]
        case .selector(let selector): ["ref": NSNull(), "selector": selector]
        }
    }

    /// Runs a CmdsCore page script as an async function body in cmds' content world and returns its JSON value. Errors
    /// it throws become clean API errors (404 for a missing element or ref, else invalid params). Without `deadline`,
    /// a page that has not answered after `BrowserEval.defaultTimeout` gets a 408 error, and a stuck one is reloaded
    /// (`scriptTimedOut`); with one, `PageScriptTimeout` is thrown.
    /// `world`: cmds' own (nil, the default; the page cannot see or change its scripts) or `.page` (to read what the page's
    /// own scripts keep on its elements, `ElementPoint.sourceScript`).
    /// `frame`: another web view of the pane (a responsive view's frame) instead of `webView`.
    func runPageScript(_ body: String, _ arguments: [String: Any],
                       until deadline: Date? = nil, in world: WKContentWorld? = nil,
                       on frame: WKWebView? = nil, abandonOnDialog: Bool = true) async throws -> JSONValue {
        // `value` is an argument of fill, so the result has another name.
        let wrapped = "const __cmdsResult = await (async () => {\n\(body)\n})();\n"
            + "return __cmdsResult === undefined ? null : JSON.stringify(__cmdsResult);"
        let raw: Any?
        let target = frame ?? webView
        // A page blocked in its dialog would only queue the script, to run after the answer (maybe on the next page).
        if abandonOnDialog, let dialog = pageDelegate.shownDialog(in: target) { throw dialogWaiting(dialog, ran: false) }
        do {
            let until = deadline ?? Date(timeIntervalSinceNow: BrowserEval.defaultTimeout)
            var abandon: (@MainActor () -> Bool)?
            if abandonOnDialog {
                abandon = { [weak self, weak target] in
                    guard let self, let target else { return true }
                    return self.pageDelegate.shownDialog(in: target) != nil
                }
            }
            raw = try await target.callScript(wrapped, arguments: arguments, in: world ?? .defaultClient, until: until,
                                              abandonWhen: abandon)
        } catch is PageScriptCutOff {
            throw dialogWaiting(pageDelegate.shownDialog(in: target), ran: true)
        } catch is PageScriptTimeout {
            if deadline != nil { throw PageScriptTimeout() }
            throw await scriptTimedOut(after: BrowserEval.defaultTimeout)
        } catch let error as NSError {
            guard let message = error.userInfo[Self.javaScriptExceptionMessageKey] as? String else { throw error }
            let text = message.hasPrefix("Error: ") ? String(message.dropFirst(7)) : message
            if text.hasPrefix("no element") || text.contains(" is gone") { throw RPCError.notFound(text) }
            throw RPCError.invalidParams(text)
        }
        guard let json = raw as? String, let data = json.data(using: .utf8) else { return .null }
        return (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
    }
}

/// Receives the console listener's batches without the content controller keeping the pane alive.
private final class ConsoleMessageHandler: NSObject, WKScriptMessageHandler {
    weak var pane: BrowserPane?

    init(_ pane: BrowserPane) { self.pane = pane }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let batch = message.body as? [[String: Any]] else { return }
        MainActor.assumeIsolated { pane?.receiveConsole(batch) }
    }
}

/// Receives the network listener's batches without the content controller keeping the pane alive.
private final class NetworkMessageHandler: NSObject, WKScriptMessageHandler {
    weak var pane: BrowserPane?

    init(_ pane: BrowserPane) { self.pane = pane }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let batch = message.body as? [[String: Any]] else { return }
        MainActor.assumeIsolated { pane?.receiveNetwork(batch) }
    }
}
