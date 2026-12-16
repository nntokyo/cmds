import AppKit
import Combine
import WebKit
import CmdsCore

/// Socket API (docs/reference/api.md): maps JSON-RPC methods onto `AppController`.
/// Requests arrive on connection threads and are handled on the main actor in arrival order;
/// async methods (browser eval/snapshot) reply when done without blocking other requests.
/// With a `scope` (the socket an SSH pane forwards to its server) every request first goes through
/// `RemoteAPIPolicy`: only the pane's own methods, targets pinned to that pane/workspace, results filtered.
@MainActor
final class APIServer {
    private let controller: AppController
    private let server: SocketServer
    /// Its workspace changes when the SSH pane is moved (`SSHSession.updateAPIScope`, #218).
    var scope: RemoteScope?
    /// The process that sent the request being performed (local socket only; nil otherwise).
    private var requestPeer: pid_t?
    private var subscriptions: [Int: AnyCancellable] = [:]

    init(controller: AppController, path: String? = nil, scope: RemoteScope? = nil) {
        self.controller = controller
        self.scope = scope
        server = SocketServer(path: path ?? controller.socketPath)
        server.onRequest = { [weak self] request, connection in
            // A ping while the main thread hangs is answered here (busy), so a script or an agent can tell a hung cmds
            // from one that is not running (HangWatchdog).
            if request.method == "system.ping" {
                let blocked = HangWatchdog.shared.mainBlockedFor
                if blocked >= HangWatchdogPolicy.busyAfter {
                    connection.reply(id: request.id, result: [
                        "pong": true, "busy": true, "mainBlockedSeconds": .number(blocked.rounded()),
                        // An administrator password dialog of cmds' own, not a hang.
                        "waitingForPerson": .bool(HangWatchdog.shared.isWaitingForPerson),
                        "hangReport": HangWatchdog.shared.latestReport.map(JSONValue.string) ?? .null,
                    ])
                    return
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { PerfProbe.measure("api." + request.method) { self?.handle(request, from: connection) } }
            }
        }
        server.onClose = { [weak self] connection in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { _ = self?.subscriptions.removeValue(forKey: connection.id) }
            }
        }
    }

    @discardableResult
    func start() -> Bool {
        do {
            try server.start()
            return true
        } catch {
            apiLog.error("socket API unavailable at \(self.server.path, privacy: .public): \(String(describing: error), privacy: .public)")
            return false
        }
    }

    func stop() {
        server.stop()
        subscriptions.removeAll()
    }

    // MARK: - Dispatch

    private func handle(_ request: RPCRequest, from connection: SocketConnection) {
        guard !connection.closed else { return }
        let id = request.id
        if let scope {
            do {
                let params = Params(try RemoteAPIPolicy.authorize(method: request.method, params: request.params, scope: scope))
                let result = try perform(request.method, params)
                connection.reply(id: id, result: RemoteAPIPolicy.filterResult(method: request.method, result: result, scope: scope))
            } catch {
                connection.reply(id: id, error: Self.rpcError(error))
            }
            return
        }
        let params = Params(request.params)
        do {
            switch request.method {
            case "browser.eval":
                let pane = try browserPaneID(params)
                let script = try params.required("script")
                let timeout = try BrowserEval.timeout(params: params.value)
                Task { @MainActor in
                    await respond(id, to: connection) {
                        let value = try await self.controller.browserEvaluate(paneID: pane, script: script, timeout: timeout)
                        return ["value": value]
                    }
                }
            case let method where DeviceAPI.methods.contains(method):
                // Simulators and emulators (#861): the tools run off the main thread.
                Task { @MainActor in
                    await respond(id, to: connection) { try await DeviceAPI.perform(method, params) }
                }
            case "account.config_check":
                // Read only, local socket only (#858): files are read off the main thread.
                let all = try params.bool("all") ?? false
                let accounts: [(name: String, folder: String)] = controller.claudeAccounts.accounts.map { ($0.name, ClaudeAccounts.expandedPath($0.configDir)) }
                Task { @MainActor in
                    await respond(id, to: connection) {
                        // Every file check off the main thread, the home's too (a stalled mount must not hold the app).
                        let (home, findings) = await Task.detached(priority: .utility) {
                            (accounts.first { ConfigCheck.isDirectory($0.folder, .default) }?.name ?? "",
                             ConfigCheck.compare(accounts: accounts, all: all))
                        }.value
                        return try JSONValue.from(["home": .string(home), "findings": try JSONValue.from(findings)] as [String: JSONValue])
                    }
                }
            case let method where VideoAPI.methods.contains(method):
                // Video editing (#562): renders run one at a time off the main thread (VideoJobs).
                Task { @MainActor in
                    await respond(id, to: connection) { try await VideoAPI.perform(method, params) }
                }
            case "files.compare", "files.sync":
                // Compares (connecting to servers) off the main thread; FolderCompare.swift.
                let method = request.method
                Task { @MainActor in
                    await respond(id, to: connection) { try await FolderCompareAPI.perform(method, params) }
                }
            case "workspace.create" where try params.string("worktree") != nil,
                 "workspace.changes",
                 "workspace.close" where try params.bool("removeWorktree") == true:
                // git runs off the main thread (AppController+Worktrees.swift).
                let method = request.method
                Task { @MainActor in
                    await respond(id, to: connection) { try await self.worktreeRequest(method, params) }
                }
            case "pane.wait_command":
                // Waits without holding the main actor (Pane.waitForCommand).
                let paneParam = try params.string("pane")
                let openedBy = try params.string("openedBy")
                let after = try params.int("after")
                let timeout = min(max(try params.double("timeout") ?? FinishedCommand.defaultTimeout, 0), FinishedCommand.maxTimeout)
                Task { @MainActor in
                    await respond(id, to: connection) {
                        try await self.controller.waitForCommand(paneID: paneParam, after: after, timeout: timeout, openedBy: openedBy)
                    }
                }
            case "pane.export":
                // #253: read in chunks with the main actor free between them (AppController.exportScrollback). Not in
                // RemoteAPIPolicy.allowedMethods: SSH panes' sockets cannot write files on this Mac.
                let pane = try params.string("pane")
                let path = try params.required("path")
                let ansi = try params.bool("ansi") ?? false
                let force = try params.bool("force") ?? false
                Task { @MainActor in
                    await respond(id, to: connection) {
                        try await self.controller.exportScrollback(paneID: pane, path: path, ansi: ansi, force: force)
                    }
                }
            case "browser.profile_remove":
                // Deletes sign-ins: local socket only (not in RemoteAPIPolicy.allowedMethods).
                let profile = try params.required("profile")
                Task { @MainActor in
                    await respond(id, to: connection) {
                        .object(["profiles": .array(try await self.controller.removeBrowserProfile(profile).map { .string($0) })])
                    }
                }
            case "browser.upload":
                // Only into a browser pane the caller's terminal opened (`openedBy`), and every upload is noted and shown
                // (AppController.browserUpload): a page cannot have an agent send files to a page it did not open.
                let pane = try browserPaneID(params)
                guard let opener = try params.string("openedBy") else {
                    throw RPCError(code: 403, message: "browser.upload needs openedBy: the terminal pane that opened the browser pane")
                }
                let action = try BrowserPageAction(method: request.method, params: params.value)
                Task { @MainActor in
                    await respond(id, to: connection) { try await self.controller.browserUpload(paneID: pane, action, openedBy: opener) }
                }
            case "files.connect":
                // #499: mounts an SMB / WebDAV / AFP share after the user agrees in cmds (connecting can make macOS send
                // a saved password, and the caller may be an agent). Local socket only. Returns the local folder.
                let url: URL
                do { url = try NetworkShare.parse(try params.required("url")) } catch let error as NetworkShare.Invalid {
                    throw RPCError.invalidParams(error.description)
                }
                // The terminal that asked, shown in the confirmation (as browser.sign_in names it).
                let asker = try params.string("pane").flatMap { self.controller.pane(id: $0)?.title }
                Task { @MainActor in
                    await respond(id, to: connection) {
                        if NetworkShareMounter.isAsking {
                            throw RPCError(code: 409, message: "cmds is already asking about another connection")
                        }
                        guard await NetworkShareMounter.confirmConnection(to: url, asker: asker, window: self.controller.window) else {
                            throw RPCError(code: 403, message: "the user did not allow connecting to \(NetworkShare.displayName(url))")
                        }
                        do {
                            return ["path": .string(try await NetworkShareMounter.mount(url))]
                        } catch let failure as NetworkShareMounter.Failure {
                            throw RPCError.invalidParams(failure.description)
                        }
                    }
                }
            case "browser.sign_in":
                // #510: an agent signs in with a saved password after the user allows it (AppController.browserSignIn);
                // only in a browser pane the caller's terminal opened. Waits for the user (up to two minutes).
                let pane = try browserPaneID(params)
                guard let opener = try params.string("openedBy") else {
                    throw RPCError(code: 403, message: "browser.sign_in needs openedBy: the terminal pane that opened the browser pane")
                }
                Task { @MainActor in
                    await respond(id, to: connection) { try await self.controller.browserSignIn(paneID: pane, openedBy: opener) }
                }
            case "browser.navigate":
                // Answers once the page has loaded (at most 20 s), so a script run next sees it (#743).
                let pane = try browserPaneID(params)
                let url: String = try params.required("url")
                Task { @MainActor in
                    await respond(id, to: connection) {
                        let result = try await self.controller.browserNavigate(paneID: pane, url: url)
                        var object: [String: JSONValue] = ["loaded": .bool(result.problem == nil),
                                                           "url": result.url.map { .string($0) } ?? .null,
                                                           "title": .string(result.title)]
                        if let problem = result.problem { object["problem"] = .string(problem) }
                        return .object(object)
                    }
                }
            case "browser.snapshot_tree", "browser.click", "browser.fill", "browser.wait_for":
                // Page scripts that may wait (wait_for up to a minute): BrowserPane+DevTools.swift, #167.
                let pane = try browserPaneID(params)
                let action = try BrowserPageAction(method: request.method, params: params.value)
                Task { @MainActor in
                    await respond(id, to: connection) { try await self.controller.browserPageAction(paneID: pane, action) }
                }
            case "browser.point":
                // The user picks an element for the agent (BrowserPane+Point.swift); waits up to `timeout` seconds.
                let pane = try browserPaneID(params)
                let request = try ElementPoint.AgentRequest(params: params.value)
                Task { @MainActor in
                    await respond(id, to: connection) {
                        try await self.controller.browserPoint(paneID: pane, prompt: request.prompt, timeout: request.timeout)
                    }
                }
            case "browser.source", "browser.seo":
                // Page scripts (BrowserPane+WebDev.swift); `open: true` also shows the result in a preview tab.
                let pane = try browserPaneID(params)
                let method = request.method
                let rendered = try params.bool("rendered") ?? false
                let fetchAgain = try params.bool("fetch") ?? false
                let crawl = try params.int("crawl") ?? 0
                guard (0...SEOAudit.maxCrawl).contains(crawl) else {
                    throw RPCError.invalidParams("crawl must be 0 to \(SEOAudit.maxCrawl)")
                }
                let open = try params.bool("open") ?? false
                Task { @MainActor in
                    await respond(id, to: connection) {
                        let browser = try await self.controller.readyBrowser(paneID: pane)
                        if method == "browser.seo" {
                            let report: SEOReport
                            do {
                                report = try await browser.seoReport(crawl: crawl)
                            } catch where BrowserPane.isCutOffByNavigation(error) {
                                // The page changed under the check (it only reads): once more on the new page (#743).
                                await browser.waitForPendingNavigation(upTo: AppController.browserLoadWait)
                                report = try await browser.seoReport(crawl: crawl)
                            }
                            if open {
                                try self.controller.showDeveloperFile(SEOReport(facts: report.facts, pages: report.pages,
                                                                            structuredData: report.structuredData, text: .localized).markdown,
                                    name: AppController.developerFileName("seo", for: report.url, extension: "md"),
                                    format: .markdown, besideBrowser: pane, focus: false)
                            }
                            var value = try JSONValue.from(report)
                            if case .object(var object) = value {
                                object["text"] = .string(report.text)
                                value = .object(object)
                            }
                            return value
                        }
                        let source = try await browser.pageSource(rendered: rendered, fetchAgain: fetchAgain)
                        if open {
                            let header = source.notCached ? PageSource.notCachedNote
                                : PageSource.headerLine(url: source.url, status: source.status, contentType: source.contentType,
                                                        charset: source.charset, rendered: source.rendered)
                            try self.controller.showDeveloperFile(header + source.source,
                                name: AppController.developerFileName(rendered ? "dom" : "source", for: source.url, extension: "html"),
                                format: .source, besideBrowser: pane, focus: false)
                        }
                        var result: [String: JSONValue] = [
                            "url": .string(source.url), "source": .string(source.source), "rendered": .bool(source.rendered),
                            "truncated": .bool(source.truncated), "length": .number(Double(source.source.utf8.count)),
                        ]
                        if let status = source.status { result["status"] = .number(Double(status)) }
                        if source.notCached { result["notCached"] = .bool(true) }
                        return .object(result)
                    }
                }
            case "browser.find":
                // WebKit's find in page from the current match (BrowserPane+Find.swift, #338).
                let pane = try browserPaneID(params)
                let text = try params.required("text")
                guard !text.isEmpty else { throw RPCError.invalidParams("text must not be empty") }
                let backwards = try params.bool("backwards") ?? false
                let caseSensitive = try params.bool("caseSensitive") ?? false
                Task { @MainActor in
                    await respond(id, to: connection) {
                        let browser = try await self.controller.readyBrowser(paneID: pane)
                        return ["matchFound": .bool(await browser.find(text, backwards: backwards, caseSensitive: caseSensitive))]
                    }
                }
            case "browser.snapshot":
                // Unknown params are refused (BrowserSnapshotRequest.knownParams), so newer clients get a clear error.
                let request = try BrowserSnapshotRequest(params: params.value)
                let pane = try browserPaneID(params)
                Task { @MainActor in
                    await respond(id, to: connection) {
                        BrowserSnapshotImage.result(try await self.controller.browserSnapshot(paneID: pane, request: request))
                    }
                }
            case "agent.resume_notes":
                // What each remembered local Claude Code session would be told if cmds restarted now (ResumeNote):
                // transcripts read off the main thread; nothing is typed or changed.
                let only = try params.string("pane")
                Task { @MainActor in
                    await respond(id, to: connection) { try await self.controller.resumeNotesPreview(paneID: only) }
                }
            case "app.doctor":
                // What is degraded (#454); read only, local socket only. Transcripts are read off the main thread.
                Task { @MainActor in
                    await respond(id, to: connection) { try .from(await self.controller.doctorReportWithSessionJobs()) }
                }
            case "schedule.session_jobs":
                // A pane's Claude Code session's live CronCreate jobs (#458), for `cmds schedule from-session`; read only.
                let pane = try params.required("pane")
                Task { @MainActor in
                    await respond(id, to: connection) { try await self.controller.sessionJobs(paneID: pane) }
                }
            #if DEBUG
            case "debug.preview_player":
                // Tests only (#568): start a preview pane's video (`play: true`) and report whether it plays.
                guard let preview = controller.pane(id: try params.required("pane"))?.preview else {
                    throw RPCError.invalidParams("not a preview pane")
                }
                if try params.bool("play") == true { preview.debugPlayVideo() }
                connection.reply(id: id, result: ["rate": .number(Double(preview.debugVideoRate))])
            case "debug.preview_snapshot":
                // Tests only: picture of a preview pane even when the window is not on screen.
                guard let preview = controller.pane(id: try params.required("pane"))?.preview else {
                    throw RPCError.invalidParams("not a preview pane")
                }
                if try params.bool("videoEditor") == true {
                    // The video editing bar (#562), filled in, in Light or Dark.
                    guard let png = preview.debugVideoEditorSnapshot(dark: try params.bool("dark") ?? false,
                                                                     exportTo: try params.string("exportTo"),
                                                                     join: try params.string("join")) else {
                        throw RPCError.invalidParams("nothing to draw")
                    }
                    connection.reply(id: id, result: ["png_base64": .string(png.base64EncodedString())])
                    return
                }
                // `dark`: the pane in the dark appearance (pages follow it through prefers-color-scheme), then back.
                let dark = try params.bool("dark")
                Task { @MainActor in
                    let before = preview.appearance
                    if let dark { preview.appearance = NSAppearance(named: dark ? .darkAqua : .aqua) }
                    if dark != nil { try? await Task.sleep(nanoseconds: 400_000_000) }
                    await respond(id, to: connection) {
                        ["png_base64": .string(try await preview.debugSnapshot().base64EncodedString()),
                         "loads": .number(Double(preview.debugLoadCount))]
                    }
                    if dark != nil { preview.appearance = before }
                }
            case "debug.preview_er":
                // Tests only (#878): `js` run in the ER diagram script's world (its result as JSON text), or a real
                // mouse press at `x`,`y` (page coordinates) dragged through `path` [x1, y1, x2, y2, …] (`alt`, `meta`), or a
                // scroll wheel there (`wheel`: lines).
                guard let preview = controller.pane(id: try params.required("pane"))?.preview else {
                    throw RPCError.invalidParams("not a preview pane")
                }
                if try params.bool("undo") == true {
                    // As ⌘Z with the preview focused: `undo:` up the responder chain from the web view.
                    connection.reply(id: id, result: ["ok": .bool(preview.debugUndo())])
                    return
                }
                if let sheet = try params.string("sheet") {
                    // The table editor: its state, or (`sheet` a JSON object of changes) changes typed in and Save.
                    let changes = sheet == "state" ? nil : (try? JSONSerialization.jsonObject(with: Data(sheet.utf8))) as? [String: String]
                    let state = ERTableEditor.debugState(apply: changes)
                    connection.reply(id: id, result: .object(state.mapValues { .string($0) }))
                    return
                }
                if let js = try params.string("js") {
                    Task { @MainActor in
                        let result = await preview.debugEREval(js)
                        connection.reply(id: id, result: ["result": .string(result)])
                    }
                    return
                }
                let x = try params.double("x") ?? 0, y = try params.double("y") ?? 0
                let flat = try params.numbers("path") ?? []
                let path = stride(from: 0, to: flat.count - 1, by: 2).map { CGPoint(x: flat[$0], y: flat[$0 + 1]) }
                var modifiers: NSEvent.ModifierFlags = []
                if try params.bool("alt") == true { modifiers.insert(.option) }
                if try params.bool("meta") == true { modifiers.insert(.command) }
                let wheel = try params.double("wheel").map { Int32($0) }
                preview.debugMouse(at: CGPoint(x: x, y: y), path: path, modifiers: modifiers, wheel: wheel)
                connection.reply(id: id, result: ["ok": .bool(true)])
            case "debug.profiles":
                // Tests only: the Login Profiles window. `action`: `state` (rows, the selected profile's users),
                // `create` / `remove` (`profile`), `rename` (`profile`, `name`), `choose` (`workspace`, `profile`: a
                // name, "" shared, absent automatic), `sites` (`profile`: the site names with data), `clearSites`
                // (`profile`, `sites`).
                let action = try params.string("action") ?? "state"
                let profile = try params.string("profile")
                Task { @MainActor in
                    await respond(id, to: connection) {
                        let name: String? = (profile?.isEmpty ?? true) ? nil : profile
                        @MainActor func store() throws -> WKWebsiteDataStore {
                            guard let store = BrowserProfiles.existingStore(name, storeID: name.flatMap(BrowserProfiles.storeID(of:))) else {
                                throw RPCError.notFound("no profile named \"\(name ?? "")\"")
                            }
                            return store
                        }
                        switch action {
                        case "create": _ = try self.controller.createBrowserProfile(profile ?? "")
                        case "remove": _ = try await self.controller.removeBrowserProfile(profile ?? "")
                        case "rename": _ = try self.controller.renameBrowserProfile(profile ?? "", to: try params.required("name"))
                        case "choose":
                            let choice: String?? = profile.map { $0.isEmpty ? .some(nil) : .some($0) } ?? nil
                            self.controller.chooseBrowserProfile(choice, forWorkspace: try params.required("workspace"))
                        case "sites":
                            return .array(await BrowserProfiles.sites(in: try store()).map { .string($0.name) })
                        case "clearSites":
                            let sites = try params.strings("sites") ?? []
                            await BrowserProfiles.removeData(of: Set(sites), in: try store())
                        default: break
                        }
                        var state = BrowserProfilesWindowController.shared.debugState
                        if case .object(var object) = state {
                            object["workspaces"] = .object(Dictionary(uniqueKeysWithValues: self.controller.workspaces.map { workspace in
                                (workspace.id, workspace.chosenBrowserProfile.map { $0.map(JSONValue.string) ?? .string("") } ?? .null)
                            }))
                            state = .object(object)
                        }
                        return state
                    }
                }
            case "debug.passwords":
                // Tests only (#503): a browser pane's password state (user names, never a password); `action`:
                // `trust` (the capture script also takes scripted events), `submit` (`username`, `password`: as the
                // user's sign-in), `fill` (`username`, without Touch ID),
                // `save` (presses Save on the offer), `saved` (the Saved Passwords rows), `deleteAll` (this instance's
                // items only: the Keychain namespace is per support folder).
                // Password manager (Saved Passwords window), without Touch ID: `add` (`site`, `username`, `password`),
                // `edit` (also `newSite`, `newUsername`), `import` (`csv`, `replace`: counts), `export` (`path`: how
                // many; the file is 0600), `search` (`text`: the rows shown). Never returns a password.
                let action = try params.string("action") ?? "state"
                let manager = BrowserPasswordsWindowController.shared
                func record(_ siteKey: String, _ userKey: String) throws -> PasswordRecord {
                    guard let site = PasswordSite(url: URL(string: try params.required(siteKey))) else {
                        throw RPCError.invalidParams("not a site passwords are kept for")
                    }
                    return PasswordRecord(site: site, username: try params.string(userKey) ?? "", password: try params.string("password") ?? "")
                }
                switch action {
                case "saved", "deleteAll", "search":
                    if action == "deleteAll" {
                        for entry in BrowserPasswordStore.all() { BrowserPasswordStore.delete(entry) }
                        NotificationCenter.default.post(name: BrowserPane.passwordsDidChange, object: nil)
                    }
                    manager.reload()
                    manager.debugSearch(action == "search" ? try params.string("text") ?? "" : "")
                    connection.reply(id: id, result: .array(manager.debugRows.map(JSONValue.string)))
                    return
                case "add", "edit":
                    let old = try record("site", "username")
                    let new = action == "edit" ? try record(params.string("newSite") == nil ? "site" : "newSite",
                                                            params.string("newUsername") == nil ? "username" : "newUsername")
                        : old
                    let ok = BrowserPasswordStore.update(BrowserPasswordStore.Entry(site: old.site, username: old.username), to: new)
                    NotificationCenter.default.post(name: BrowserPane.passwordsDidChange, object: nil)
                    connection.reply(id: id, result: .object(["ok": .bool(ok)]))
                    return
                case "import":
                    let parsed = try PasswordCSV.parse(try params.required("csv"))
                    let plan = BrowserPasswordStore.classify(parsed.records)
                    let saved = BrowserPasswordStore.save(plan.new + (try params.bool("replace") == true ? plan.changed : []))
                    NotificationCenter.default.post(name: BrowserPane.passwordsDidChange, object: nil)
                    connection.reply(id: id, result: .object(["saved": .number(Double(saved)), "changed": .number(Double(plan.changed.count)),
                                                              "same": .number(Double(plan.same)), "skipped": .number(Double(parsed.skipped))]))
                    return
                case "export":
                    let count = try BrowserPasswordsWindowController.export(to: URL(fileURLWithPath: try params.required("path")))
                    connection.reply(id: id, result: .object(["count": .number(Double(count))]))
                    return
                default:
                    break
                }
                guard let browser = controller.pane(id: try params.required("pane"))?.browser else {
                    throw RPCError.invalidParams("not a browser pane")
                }
                let username = try params.string("username")
                let password = try params.string("password")
                // #508: `popup` true acts on the pane's first pop-up instead of its page.
                let popup = try params.bool("popup") == true ? browser.pageDelegate.debugFirstPopupWebView : nil
                Task { @MainActor in
                    await respond(id, to: connection) {
                        switch action {
                        case "trust": await browser.debugTrustScriptedPasswordEvents(in: popup)
                        case "fill": await browser.fillPassword(username: username ?? "", authenticate: false, in: popup)
                        case "save": browser.debugPressSave()
                        case "fields": return await browser.debugSignInFields(in: popup)
                        case "submit": await browser.debugSubmitSignIn(username: username ?? "", password: password ?? "", in: popup)
                        default: break
                        }
                        return browser.debugPasswordState
                    }
                }
            case "debug.browser":
                // Tests only: a browser pane's toolbar indicator and web view frame, and the pane drawn without its
                // page (WebKit content does not draw this way; `browser.snapshot` has it); its pop-ups and the sheet a
                // page waits for, answered with `answer` / `text` (BrowserPageDelegate.swift).
                guard let browser = controller.pane(id: try params.required("pane"))?.browser else {
                    throw RPCError.invalidParams("not a browser pane")
                }
                let answer = try params.string("answer")
                let text = try params.string("text")
                // #338: the load error's notice (`loadErrorAction`: `reload` / `continue` presses its button), the find
                // bar (`findAction`, `findText`: BrowserPane+Find.swift) and the WebContent process's pid.
                let loadError = browser.debugLoadFailure(action: try params.string("loadErrorAction"))
                browser.debugFindAction(try params.string("findAction"), text: try params.string("findText"))
                // `customUserAgent`: Develop › User Agent › Custom…, the text typed and OK pressed (#627).
                if let agent = try params.string("customUserAgent") { browser.debugCustomUserAgent(agent) }
                var state = browser.debugState(answer: answer, text: text)
                if case .object(var object) = state {
                    object["loadError"] = loadError
                    object["find"] = browser.debugFind
                    object["webProcessID"] = browser.debugWebProcessID
                    state = .object(object)
                }
                connection.reply(id: id, result: state)
            case "debug.files":
                // Tests only: drive a files pane (FilesPane+Debug.swift).
                guard let files = controller.pane(id: try params.required("pane"))?.files else {
                    throw RPCError.invalidParams("not a files pane")
                }
                connection.reply(id: id, result: try files.debugPerform(params.value))
            case "debug.compare":
                // Tests only: the newest Compare and Sync window (FolderCompareWindowController).
                guard let window = FolderCompareWindowController.latest else { throw RPCError.notFound("no Compare window") }
                connection.reply(id: id, result: try window.debugPerform(params))
            case "debug.transfers":
                // Tests only: the queue with every job's log (TransferCenter+API).
                connection.reply(id: id, result: TransferCenter.shared.debugState())
            case "debug.files_snapshot":
                guard let files = controller.pane(id: try params.required("pane"))?.files else {
                    throw RPCError.invalidParams("not a files pane")
                }
                connection.reply(id: id, result: ["png_base64": .string(try files.debugSnapshot().base64EncodedString())])
            case "debug.schedule_proposal":
                // Tests only (#551): agents' schedule proposals without the editor or notifications. `action`: list
                // (default; with the pending run requests), save / cancel (`id`: as the editor's Save / Cancel, the
                // proposal unchanged), run_now (`id`: a run request, as its Run Now), reset_limits (the per-pane limits).
                let proposals = ScheduleProposals.shared
                switch try params.string("action") ?? "list" {
                case "save":
                    let proposalID = try params.required("id")
                    guard let proposal = proposals.proposal(id: proposalID) else { throw RPCError.notFound("no proposal \(proposalID)") }
                    // As the editor's Save: at the limit of schedules on, Save Off (#782).
                    var draft = proposal.draft
                    let problems = controller.scheduleRunner.problems(draft, excluding: nil, full: true)
                    if draft.enabled, !problems.isEmpty, problems.allSatisfy({ $0 == .tooManySchedules }) { draft.enabled = false }
                    let schedule = try proposals.accept(proposal, draft: draft, runner: controller.scheduleRunner)
                    connection.reply(id: id, result: ["schedule": .string(schedule.id)])
                case "cancel":
                    proposals.finish(try params.required("id"))
                    connection.reply(id: id, result: [:])
                case "run_now":
                    proposals.runRequested(id: try params.required("id"), controller: controller)
                    connection.reply(id: id, result: [:])
                case "reset_limits":
                    proposals.debugResetLimits()
                    connection.reply(id: id, result: [:])
                default:
                    connection.reply(id: id, result: ["pending": .array(proposals.pending.map { proposal in
                        ["id": .string(proposal.id), "name": .string(proposal.draft.name), "pane": proposal.pane.map(JSONValue.string) ?? .null,
                         "workspace": .string(proposal.workspace)]
                    }), "runRequests": .array(proposals.debugRunRequests)])
                }
            case "debug.schedule_clock":
                // Tests only: move the schedule runner's clock by `offset` seconds (a simulated sleep), then check what
                // fell due as after a wake (catch-up or missed).
                guard case .number(let offset)? = params.value?["offset"], offset.isFinite, abs(offset) < 30 * 86400 else {
                    throw RPCError.invalidParams("offset must be a number of seconds")
                }
                controller.scheduleRunner.clockOffset = offset
                // `wake`: as after NSWorkspace.didWakeNotification; `capture`: notifications kept, not shown.
                if try params.bool("capture") == true { debugCapturesNotifications = true }
                if try params.bool("wake") == true { controller.scheduleRunner.lastWakeAt = controller.scheduleRunner.now() }
                controller.scheduleRunner.checkDue()
                connection.reply(id: id, result: ["now": .number(controller.scheduleRunner.now().timeIntervalSince1970),
                                                  "notifications": .array(debugNotifications)])
            case "debug.keep_awake":
                // Tests only: `prevent_idle` sets cmds › Prevent Idle Sleep (an isolated instance keeps it in memory);
                // the reply says which schedule assertion is held (#498).
                if let prevent = try params.bool("prevent_idle") { KeepAwakeManager.shared.preventIdleSleep = prevent }
                let manager = KeepAwakeManager.shared
                connection.reply(id: id, result: ["prevent_idle": .bool(manager.preventIdleSleep),
                                                  "schedule_assertion": manager.scheduleAssertion.map(JSONValue.string) ?? .null,
                                                  "summary": .string(manager.status.summary)])
            case "debug.power":
                // Tests only: the power source the power notice reads (`on_battery`, `percent`); `clear` reads the
                // Mac's again.
                if try params.bool("clear") == true {
                    controller.powerNotice.simulated = nil
                } else {
                    guard let onBattery = try params.bool("on_battery") else { throw RPCError.invalidParams("on_battery is required") }
                    controller.powerNotice.simulated = PowerNotice.Power(onBattery: onBattery, percent: try params.int("percent"))
                }
                connection.reply(id: id, result: try .from(controller.powerNotice.status()))
            case "debug.stall":
                // Tests only: the stall notice looks at the panes now instead of at its next minute.
                controller.stallNotice.check()
                connection.reply(id: id, result: try .from(controller.stallNotice.status()))
            case "debug.shared_signin_site":
                // Tests only: a local site (`domain`) whose cookie `cookie` counts as signed in, like X's auth_token.
                BrowserPane.testSites = [SharedSignIn.Site(name: try params.required("name"), domains: [try params.required("domain")],
                                                           cookies: [try params.required("cookie")])]
                connection.reply(id: id, result: [:])
            case "debug.browser_notice":
                // Tests only: the notice a browser pane shows (its text), and with `move` its "Use This Workspace's Profile".
                let browser = try controller.browser(paneID: try params.required("pane"))
                if try params.bool("move") == true { browser.onUseWorkspaceProfile?() }
                // `cancel`: the notice's Cancel, as a click (a download stops, #625).
                if try params.bool("cancel") == true { browser.debugCancelNotice() }
                connection.reply(id: id, result: ["notice": browser.debugNoticeText.map(JSONValue.string) ?? .null,
                                                  "profile": browser.profile.map(JSONValue.string) ?? .null])
            case "debug.account_switch_finish":
                // Tests only: the last step of an account switch for `pane` (Claude Code has quit): resume the pane's
                // session under `to` and tell it to go on, as after a real limit (`from` hit it).
                let pane = try controller.resolvePane(try params.required("pane"))
                let change = AccountSwitch(from: try params.string("from"), to: try params.required("to"),
                                           session: pane.agentSession, phase: .quitting)
                controller.finishAccountSwitch(pane, change, now: Date())
                connection.reply(id: id, result: ["account": pane.claudeAccount.map(JSONValue.string) ?? .null])
            case "debug.block_main":
                // Tests only: holds the main thread for `seconds` (at most 120), as a hang would (HangWatchdog).
                guard case .number(let seconds)? = params.value?["seconds"], seconds > 0, seconds <= 120 else {
                    throw RPCError.invalidParams("seconds must be 1 to 120")
                }
                connection.reply(id: id, result: [:])
                DispatchQueue.main.async { Thread.sleep(forTimeInterval: seconds) }
            case "debug.drop_agent_usage":
                // Tests only: the pane's agent usage goes as when a report without a pid gets too old
                // (`unwatchedAgentTimeout`): the agent may still run, the pane still remembers its session.
                let pane = try controller.resolvePane(try params.required("pane"))
                pane.agentUsage = nil
                pane.agentSource = nil
                pane.agentSignals.hasUsage = false
                connection.reply(id: id, result: ["session": pane.agentSession.map { .string($0.sessionID) } ?? .null])
            case "debug.schedule_run_now_notice":
                // Tests only: the missed notification's Run Now, as AppDelegate does it.
                controller.scheduleRunner.runFromMissedNotice(id: try params.required("id"))
                connection.reply(id: id, result: [:])
            case "debug.recent_sessions":
                // Tests only: File › Recent Agent Sessions' items, and `open` (index) as choosing one does.
                connection.reply(id: id, result: RecentAgentSessionsMenu(controller: controller).debugPerform(params.value))
            case "debug.close_alert":
                // Tests only: what closing the workspace from the sidebar asks (nil: it closes without asking about a
                // worktree), without showing it.
                let workspace = try controller.resolveWorkspace(try params.string("id"))
                guard let record = controller.worktreeToRemove(onClosing: workspace) else {
                    connection.reply(id: id, result: ["worktree": .null])
                    break
                }
                let alert = WorktreeCloseAlert.make(workspace: workspace, record: record)
                connection.reply(id: id, result: ["worktree": .string(record.path), "text": .string(alert.informativeText),
                                                  "buttons": .array(alert.buttons.map { .string($0.title) })])
            case "debug.find":
                // Tests only: drive a terminal pane's find bar (TerminalFind+Debug.swift) without UI scripting.
                let pane = try controller.resolvePane(try params.string("pane"))
                guard pane.kind == .terminal, pane.terminal != nil else { throw RPCError.invalidParams("not a terminal pane") }
                Task { @MainActor in
                    await respond(id, to: connection) { try await pane.find.debugPerform(params.value) }
                }
            case "debug.point":
                // Tests only: Point at Element in a browser pane (BrowserPane+Point.swift) without the mouse.
                guard let browser = controller.pane(id: try params.required("pane"))?.browser else {
                    throw RPCError.invalidParams("not a browser pane")
                }
                connection.reply(id: id, result: browser.debugPoint(action: try params.string("action"),
                                                                    text: try params.string("text")))
            case "debug.palette":
                // Tests only: the command palette (CommandPalette+Debug.swift).
                connection.reply(id: id, result: try CommandPalette.debugPerform(params.value, controller: controller))
            case "debug.pane_drag":
                // Tests only: drop a pane on a pane's edge or centre, a sidebar row or outside the window (#218).
                connection.reply(id: id, result: try PaneDragDebug.perform(params.value, controller: controller))
            case "debug.tab_bar":
                // Tests only: a tab bar driven with synthesized mouse events (TabBar+Debug.swift).
                connection.reply(id: id, result: try TabBarDebug.perform(params.value, controller: controller))
            case "debug.chat":
                // Tests only (#593): a Claude Code pane's chat view; `show` true/false, `click_tool` an id, `earlier`;
                // `type` into the message box, `send` it (Return), `pick` an option, `stop`.
                let paneID = try params.string("pane"), show = try params.bool("show")
                let type = try params.string("type"), send = try params.bool("send") ?? false
                let pick = try params.int("pick"), stop = try params.bool("stop") ?? false
                let clickTool = try params.string("click_tool"), earlier = try params.bool("earlier") ?? false
                let snapshot = try params.bool("snapshot") ?? false, dark = try params.bool("dark") ?? false
                // Snapshot options: `width` (pt, default 700), `top` (scrolled to the top, not the bottom), `copy`
                // (each text's selection copied through its field editor, as ⌘C does, onto a private pasteboard).
                let width = try params.int("width"), top = try params.bool("top") ?? false
                let copyTexts = try params.bool("copy") ?? false, showAll = try params.bool("show_all") ?? false
                let textSize = try params.string("text_size") // "bigger" / "smaller" / "actual", as ⌘+ / ⌘− / ⌘0
                // `find`: text typed into the chat's find bar (opened as ⌘F does); `find_next`: ⌘G presses (negative: ⇧⌘G).
                let findText = try params.string("find"), findNext = try params.int("find_next") ?? 0
                // `keys`: "esc" / "up" / "down" pressed in the chat's window, through NSApp.sendEvent (monitors, the
                // first responder's key handling), one after another.
                let keys = try params.string("keys")
                // `copy_buttons`: every copy button pressed (into a private pasteboard); `hover`: the snapshot as with
                // the pointer over every message (its copy buttons shown).
                let copyButtons = try params.bool("copy_buttons") ?? false, hover = try params.bool("hover") ?? false
                // `export`: the conversation's Markdown written to this path, as Export Chat does.
                let exportPath = try params.string("export")
                // `paste_files` (paths) or `paste_png` (base64): pasted from a private pasteboard, never the clipboard.
                let pasteFiles = try params.stringArray("paste_files"), pastePNG = try params.string("paste_png")
                Task { @MainActor in
                    await respond(id, to: connection) {
                        try await self.controller.debugChat(paneID: paneID, show: show, clickTool: clickTool, earlier: earlier,
                                                            type: type, send: send, pick: pick, stop: stop,
                                                            snapshot: snapshot, dark: dark,
                                                            pasteFiles: pasteFiles, pastePNG: pastePNG,
                                                            width: width, top: top, copyTexts: copyTexts, showAll: showAll, textSize: textSize,
                                                            findText: findText, findNext: findNext, keys: keys,
                                                            copyButtons: copyButtons, hover: hover, exportPath: exportPath)
                    }
                }
            case "debug.menubar_animation":
                // Tests only: the menu bar item's spinner and pulse; `action` sleep/wake/resign/activate (#638).
                guard let item = MenuBarStatusItem.shared else { throw RPCError.invalidParams("no menu bar item") }
                connection.reply(id: id, result: item.debugAnimation(try params.string("action")))
            case "debug.menubar_reply":
                // Tests only: the menu bar's reply panel (MenuBarReplyPanel+Debug.swift, #213).
                connection.reply(id: id, result: try MenuBarReplyPanel.debugPerform(params.value, controller: controller))
            case "debug.assistant":
                // Tests only: the voice assistant with text instead of the microphone (AssistantController+Debug.swift, #243).
                guard #available(macOS 26.0, *), let assistant = AssistantController.shared else {
                    throw RPCError.invalidParams("the assistant needs macOS 26")
                }
                connection.reply(id: id, result: try assistant.debugPerform(params.value))
            case "debug.sidebar_width":
                // Tests only: the sidebar's width after moving its divider to `width` (omitted: as it is), the
                // narrowest its content allows and its limits.
                guard let window = controller.window?.windowController as? MainWindowController else {
                    throw RPCError.notFound("no main window")
                }
                connection.reply(id: id, result: .object(window.debugSidebarWidth(set: try params.double("width")).mapValues { .number($0) }))
            case "debug.sidebar_port":
                // Tests only: a click on port `index` (default 0) of a workspace's sidebar row (#171).
                let workspace = try controller.resolveWorkspace(try params.string("workspace"))
                let sidebar = (controller.window?.windowController as? MainWindowController)?.sidebar
                guard let port = sidebar?.debugClickPort(workspaceID: workspace.id, index: try params.int("index") ?? 0) else {
                    throw RPCError.notFound("no such port shown in the sidebar row of \(workspace.id)")
                }
                connection.reply(id: id, result: ["port": .number(Double(port))])
            case "debug.project_confirm":
                // Tests only: confirm the workspace's .cmds.json as Run in Workspace › Run Project Commands would.
                let workspace = try controller.resolveWorkspace(try params.string("workspace"))
                let (path, file) = try controller.projectFile(workspace: workspace)
                AppSettings.shared.confirmedProjectFiles[path] = file.digest
                connection.reply(id: id, result: ["path": .string(path)])
            case "debug.page_snapshot":
                // Tests only: the picture a phone gets for `requestFile` with `snapshot` (off screen).
                let paneID: String = try params.required("pane")
                let size = try params.string("size") ?? SyncPageSnapshot.asShown
                Task { @MainActor in
                    await respond(id, to: connection) {
                        let png = try await self.controller.pageSnapshot(paneID: paneID, size: size)
                        return ["png_base64": .string(png.base64EncodedString())]
                    }
                }
            case "debug.open_link":
                // Tests only: a ⌘-click on `link` in a terminal pane (no click, no window brought forward).
                let pane = try controller.resolvePane(try params.required("pane"))
                guard let terminal = pane.terminal else { throw RPCError.invalidParams("not a terminal pane") }
                connection.reply(id: id, result: ["handled": .bool(pane.terminalSurface(terminal, openLink: try params.required("link")))])
            case "debug.perf":
                // Tests only (#689): section times and main-thread busy time since the last reset; `reset` starts again.
                PerfProbe.startMainObserver()
                connection.reply(id: id, result: try .from(PerfProbe.report(reset: try params.bool("reset") ?? false)))
            case "debug.key_equivalent":
                // Tests only: a key event handed to the main menu (no window brought forward); whether an item took it.
                do {
                    let pressed = try MenuShortcuts.debugPress(try params.required("keys"))
                    connection.reply(id: id, result: ["handled": .bool(pressed.handled), "item": pressed.item.map(JSONValue.string) ?? .null])
                } catch let error as MenuShortcuts.Failure {
                    throw RPCError.invalidParams(error.message)
                }
            case "debug.workspace_env":
                // Tests only: set a workspace's variables as Save in Workspace › Environment Variables… would.
                let workspace = try controller.resolveWorkspace(try params.string("workspace"))
                try controller.setWorkspaceEnvironment(try params.required("text"), workspace: workspace)
                connection.reply(id: id, result: try controller.workspaceEnvironmentInfo(workspaceID: workspace.id))
            case "debug.pull_requests":
                // Tests only: what the pull request monitor last got per worktree and branch.
                connection.reply(id: id, result: controller.pullRequests.debugState)
            case "debug.sidebar_row":
                // Tests only: a workspace's sidebar row (expanded sidebar): its branch line, tooltip and picture.
                let workspace = try controller.resolveWorkspace(try params.string("workspace"))
                let sidebar = (controller.window?.windowController as? MainWindowController)?.sidebar
                guard let shown = sidebar?.debugRow(workspaceID: workspace.id) else {
                    throw RPCError.notFound("no sidebar row for \(workspace.id)")
                }
                connection.reply(id: id, result: .object([
                    "branch": shown.branch.map(JSONValue.string) ?? .null,
                    "branchToolTip": shown.branchToolTip.map(JSONValue.string) ?? .null,
                    "notification": shown.notification.map(JSONValue.string) ?? .null,
                    "png_base64": shown.png.map { .string($0.base64EncodedString()) } ?? .null,
                ]))
            case "debug.sidebar_account":
                // Tests only (#284): the sidebar row's Claude account button and menu; `choose` picks an account,
                // `cancel` cancels a switch that waits, for `pane` (default: the row's; #296).
                let workspace = try controller.resolveWorkspace(try params.string("workspace"))
                let sidebar = (controller.window?.windowController as? MainWindowController)?.sidebar
                guard let shown = sidebar?.debugAccount(workspaceID: workspace.id, paneID: try params.string("pane"),
                                                        choose: try params.string("choose"),
                                                        cancel: try params.bool("cancel") ?? false) else {
                    throw RPCError.notFound("no sidebar row for \(workspace.id)")
                }
                connection.reply(id: id, result: .object([
                    "button": shown.button.map(JSONValue.string) ?? .null,
                    "compact": .bool(shown.compact),
                    "items": .array(shown.items.map(JSONValue.string)),
                    "problem": shown.problem.map(JSONValue.string) ?? .null,
                ]))
            case "debug.memory":
                // Tests only (#193): the "memory is short" notification text as it would be posted now, the sidebar's
                // leftover row and a workspace's top processes (its usage tooltip), without waiting for pressure.
                let leftovers = controller.leftoverProcesses()
                let text = controller.memoryWarningText(controller.systemSample)
                var result: [String: JSONValue] = [
                    "warningTitle": .string(text.title), "warningBody": .string(text.body),
                    "leftoverRow": leftovers.total == 0 ? .null : .string(LeftoverIndicator.title(leftovers)),
                ]
                if let workspaceID = try params.string("workspace") {
                    result["topProcesses"] = .array(controller.topProcessLines(workspaceID: workspaceID).map { .string($0) })
                }
                connection.reply(id: id, result: .object(result))
            case "debug.offscreen_snapshot":
                // Tests only: a window drawn off screen, never shown (nothing on the screen changes). `what`:
                // `settings` (with `tab`; `dark`: in the dark appearance), or `schedule_editor` (with `schedule`, a Schedule; none: a new one).
                let png: Data?
                switch try params.string("what") {
                case "settings":
                    guard let tab = try params.string("tab").flatMap(SettingsTab.init(rawValue:)) else {
                        throw RPCError.invalidParams("tab must be a Settings tab")
                    }
                    png = SettingsWindowController.shared.debugOffscreenSnapshot(tab: tab, dark: try params.bool("dark") ?? false)
                case "schedule_editor":
                    if let id = try params.string("proposal") {
                        // An agent's pending proposal (#551), as Review opens it.
                        guard let proposal = ScheduleProposals.shared.proposal(id: id) else { throw RPCError.notFound("no proposal \(id)") }
                        png = ScheduleEditorController.debugSnapshot(proposal: proposal, dark: try params.bool("dark") ?? false)
                        break
                    }
                    let schedule = try params.value?["schedule"].map { try $0.decode(Schedule.self) }
                    png = ScheduleEditorController.debugSnapshot(of: schedule, dark: try params.bool("dark") ?? false)
                case "passwords", "profiles":
                    // The password and login profile managers (`dark`: in the dark appearance).
                    let manager: NSWindowController = try params.string("what") == "passwords"
                        ? BrowserPasswordsWindowController.shared : BrowserProfilesWindowController.shared
                    (manager as? BrowserPasswordsWindowController)?.reload()
                    (manager as? BrowserProfilesWindowController)?.reload()
                    let dark = try params.bool("dark") ?? false
                    png = manager.window?.contentView.flatMap { OffscreenSnapshot.png(of: $0, dark: dark) }
                case "sidebar":
                    // The sidebar's rows (#525: group headers), drawn off screen (`dark`: in the dark appearance).
                    let sidebar = (controller.window?.windowController as? MainWindowController)?.sidebar
                    png = sidebar?.debugRowsSnapshot(dark: try params.bool("dark") ?? false)
                default:
                    throw RPCError.invalidParams("what must be settings, schedule_editor, passwords, profiles or sidebar")
                }
                guard let png else { throw RPCError.invalidParams("nothing to draw") }
                // `windowsShown`: windows of this instance on screen besides the main one (should stay 0).
                let shown = NSApp.windows.filter { $0.isVisible && $0 !== self.controller.window }.count
                connection.reply(id: id, result: ["png_base64": .string(png.base64EncodedString()),
                                                  "windowsShown": .number(Double(shown))])
            case "debug.settings_resize":
                // Tests only (#597): Settings resized and every tab laid out, without showing the window.
                let numbers = try params.numbers("size")
                if let numbers, numbers.count != 2 { throw RPCError.invalidParams("size is [width, height]") }
                let size = numbers.map { NSSize(width: $0[0], height: $0[1]) }
                let tabs = SettingsWindowController.shared.debugResize(to: size)
                connection.reply(id: id, result: .object(["tabs": .array(tabs.map { tab in
                    .object(["tab": .string(tab.tab), "width": .number(Double(tab.size.width)),
                             "height": .number(Double(tab.size.height)), "scrolls": .bool(tab.scrolls),
                             "ambiguous": .bool(tab.ambiguous)])
                })]))
            case "debug.show_settings":
                // Tests only: opens cmds › Settings… (screenshots without UI scripting).
                if let tab = try params.string("tab").flatMap(SettingsTab.init(rawValue:)) {
                    SettingsWindowController.shared.show(tab: tab)
                } else {
                    SettingsWindowController.shared.showSettings(nil)
                }
                // A scrolled tab's rows from the top or the bottom, and the tab drawn off screen (#264).
                if let scroll = try params.string("scroll") {
                    SettingsWindowController.shared.debugScroll(fraction: scroll == "bottom" ? 1 : Double(scroll) ?? 0)
                }
                // Settings › Assistant's Rate / Volume slider moved and let go (#634: the sample is said).
                SettingsWindowController.shared.assistantPane.debugSlide(rate: try params.double("assistantRate"),
                                                                         volume: try params.double("assistantVolume"))
                let frame = SettingsWindowController.shared.window?.frame ?? .zero
                var result: [String: JSONValue] = [
                    "window": .number(Double(SettingsWindowController.shared.window?.windowNumber ?? 0)),
                    "frame": .array([frame.minX, frame.minY, frame.width, frame.height].map { .number(Double($0)) }),
                ]
                if try params.bool("snapshot") == true {
                    result["png_base64"] = SettingsWindowController.shared.debugSnapshot().map { .string($0) } ?? .null
                }
                connection.reply(id: id, result: .object(result))
            #endif
            case "events.subscribe":
                subscribe(connection)
                connection.reply(id: id, result: ["subscribed": true])
            default:
                // The sender of this request, for the methods that ask who reports (local socket only).
                requestPeer = connection.peerPID
                defer { requestPeer = nil }
                connection.reply(id: id, result: try perform(request.method, params))
            }
        } catch {
            connection.reply(id: id, error: Self.rpcError(error))
        }
    }

    private func respond(_ id: Int, to connection: SocketConnection, _ body: () async throws -> JSONValue) async {
        do {
            connection.reply(id: id, result: try await body())
        } catch {
            connection.reply(id: id, error: Self.rpcError(error))
        }
    }

    /// Synchronous methods. Returns nil for methods without a result.
    private func perform(_ method: String, _ params: Params) throws -> JSONValue? {
        switch method {
        case "system.ping":
            return ["pong": true]
        case "app.quit":
            // Scripted quit (update with export/import): no confirmation; reply first, then quit.
            AppDelegate.quitWithoutConfirmation = true
            DispatchQueue.main.async { NSApp.terminate(nil) }
            return [:]
        case "app.login_item":
            // Open cmds at login (#451); local socket only (not in RemoteAPIPolicy.allowedMethods).
            if let enabled = try params.bool("enabled") { try LoginItem.set(enabled) }
            return try .from(LoginItem.state)
        case "system.identify":
            let info = Bundle.main.infoDictionary ?? [:]
            return [
                "version": .string(info["CFBundleShortVersionString"] as? String ?? "0"),
                "build": .string(info["CFBundleVersion"] as? String ?? "0"),
                "pid": .number(Double(getpid())),
                "socketPath": .string(controller.socketPath),
                "cliPath": BundledCLI.executablePath.map { .string($0) } ?? .null,
            ]
        case "system.stats":
            return try .from(controller.statsSnapshot())
        case "skills.list":
            // The skills cmds mcp offers (Settings › Skills). Read only: no method turns one on. Local socket only.
            return SkillSettings.list()
        case "system.processes":
            // Local socket only, like sync.status (#193): not in RemoteAPIPolicy.allowedMethods.
            return try .from(controller.processList(try ProcessListRequest(params: params.value)))
        case "system.kill_process":
            // Local socket only (#193). Only processes the scan attributed to our terminals (ProcessKillRequest.authorize).
            return try .from(controller.killProcess(try ProcessKillRequest(params: params.value)))
        case "sync.status":
            // Local socket only: not in RemoteAPIPolicy.allowedMethods, so SSH-pane sockets get 403.
            return try .from(SyncStatusReport.current())
        case "sync.devices":
            // Local socket only, like sync.status (#114).
            return try .from(SyncServer.shared.pairedDeviceReports)
        case "sync.revoke":
            // Local socket only, like sync.status (#114).
            let id = try params.required("id")
            guard SyncServer.shared.revokeDevice(id: id) else { throw RPCError.notFound("no paired device \(id)") }
            return .object(["revoked": .string(id)])

        case "agent.list":
            return try .from(controller.agentList())
        case "agent.overview":
            // #551 (`list_agents`). Local socket only (not in RemoteAPIPolicy.allowedMethods).
            return try .from(AgentOverview.info(controller))
        case "agent.notify_user":
            // #551 (`notify_user`): `notify`, then read out by the assistant. Local socket only: an SSH pane's server
            // may light its ring (`notify`) but never speak on this Mac.
            return try controller.notifyUser(paneID: try params.string("pane"), title: try params.string("title"),
                                             body: try params.required("body"), level: try notificationLevel(params),
                                             speak: try params.bool("speak") ?? true)
        case "team.status":
            // #839. Local socket only (not in RemoteAPIPolicy.allowedMethods): an SSH server's agent never reads the
            // Mac's team. `forAgent` (the MCP server) gets pane text only with the user's setting.
            return try .from(controller.teamBoard.info(all: try params.bool("all") ?? false, group: try params.string("group"),
                                                       caller: try params.string("pane"),
                                                       forAgent: try params.bool("forAgent") ?? false))
        case "team.send":
            // #846. Local socket only: a kept instruction plus its record; the queue's rules decide when it is typed.
            let (order, position) = try controller.teamBoard.send(
                text: try params.required("text"), paneID: try params.string("pane"),
                workspaceTitle: try params.string("workspace"), from: try params.string("from"),
                checkMinutes: try params.int("checkMinutes"))
            var answer = try JSONValue.from(order)
            if case .object(var fields) = answer { fields["position"] = .number(Double(position)); answer = .object(fields) }
            return answer
        case "team.orders":
            // #846. Local socket only.
            return .object(["orders": try .from(Array(controller.teamBoard.orders.orders.reversed()))])
        case "agent.idle":
            // Local socket only (not in RemoteAPIPolicy.allowedMethods).
            return try .from(controller.idlePanes(minutes: try params.int("minutes")))
        case "agent.subagents":
            // Local socket only (not in RemoteAPIPolicy.allowedMethods).
            return try .from(controller.subagentList(paneID: try params.string("pane"),
                                                     workspaceID: try params.string("workspace")))
        case "agent.report":
            guard let raw = params.value?["usage"], case .object = raw,
                  let usage = try? raw.decode(AgentUsage.self) else {
                throw RPCError.invalidParams("usage must be an AgentUsage object")
            }
            let pid = try params.int("pid")
            try controller.reportAgentUsage(paneID: try params.string("pane"), usage: usage,
                                            pid: pid.flatMap { $0 > 0 && $0 <= Int(Int32.max) ? Int32($0) : nil },
                                            configDir: try params.string("configDir"), peer: requestPeer)
        case "agent.limits":
            // Local socket only (not in RemoteAPIPolicy.allowedMethods, #290): an agent outside cmds' panes.
            guard let raw = params.value?["usage"], case .object = raw,
                  let usage = try? raw.decode(AgentUsage.self) else {
                throw RPCError.invalidParams("usage must be an AgentUsage object")
            }
            try controller.reportAgentLimits(usage)
        case "agent.claude_hook":
            try controller.claudeHook(paneID: try params.string("pane"), input: try params.json("input"))
        case "agent.codex_hook":
            // Local socket only (not in RemoteAPIPolicy.allowedMethods): Codex panes are matched by local processes.
            try controller.codexHook(paneID: try params.string("pane"), input: try params.json("input"))
        case "agent.claude_status":
            try controller.claudeStatus(paneID: try params.string("pane"), input: try params.json("input"), peer: requestPeer)
        case "agent.sessions":
            return try .from(controller.agentSessionList(paneID: try params.string("pane")))
        case "agent.history":
            // Local socket only (not in RemoteAPIPolicy.allowedMethods): it lists sessions of every pane and host.
            return try .from(controller.agentHistoryList(limit: try params.int("limit")))
        case "account.list":
            // Local socket only (not in RemoteAPIPolicy.allowedMethods), like every account.* method.
            return try .from(controller.accountList())
        case "account.add":
            try controller.addAccount(name: try params.required("name"), configDir: try params.required("configDir"))
            return try .from(controller.accountList())
        case "account.remove":
            try controller.removeAccount(name: try params.required("name"))
        case "account.move":
            guard let index = try params.int("index") else { throw RPCError.invalidParams("index is required") }
            try controller.moveAccount(name: try params.required("name"), to: index)
        case "account.set":
            if let auto = try params.bool("autoSwitch") { controller.setAccountAutoSwitch(auto) }
            return try .from(controller.accountList())
        case "account.login":
            return ["workspace": .string(try controller.signInToAccount(name: try params.required("name"), select: false).id)]
        case "account.setup":
            let result = try controller.setUpAccount(name: try params.required("name"))
            var object: [String: JSONValue] = ["statusLine": .string(result.statusLine.rawValue),
                                               "statusLineAdded": .bool(result.statusLineAdded),
                                               "hooksAdded": .array(result.hooksAdded.map(JSONValue.string))]
            if let backup = result.backup { object["backup"] = .string(backup) }
            return .object(object)
        case "account.repair_chrome":
            return ["written": .array(try controller.repairChromeHost().map(JSONValue.string))]
        case "account.clear_limit":
            try controller.clearAccountLimit(name: try params.required("name"))
        case "account.share":
            let apply = try params.bool("apply") ?? false
            let steps = apply ? try controller.shareAccountSessions() : controller.accountSharingPlan()
            return .array(steps.map(Self.shareStep))
        case "account.switch":
            let account = try controller.requestAccountSwitch(paneID: try params.string("pane"), to: try params.string("account"))
            return ["account": .string(account)]
        case "agent.resume":
            let all = try params.bool("all") ?? false
            let pane = try params.string("pane")
            if all, pane != nil { throw RPCError.invalidParams("give either pane or all, not both") }
            return try .from(controller.resumeAgentSessions(paneID: pane, all: all))
        case "state.export":
            // Local socket only (not in RemoteAPIPolicy.allowedMethods), like state.import.
            return try .from(controller.exportBundle())
        case "state.import":
            return try importState(params)
        case "remote.location":
            try controller.setRemoteLocation(paneID: try params.string("pane"), cwd: try params.string("cwd"),
                                             branch: try params.string("branch"))

        case "workspace.list":
            return try .from(controller.listWorkspaces())
        case "workspace.create":
            if let host = try params.string("ssh") {
                let launch = try SSHLaunch.checked(host: host, remoteCwd: try params.string("remoteCwd"))
                return try .from(controller.createSSHWorkspace(launch, title: try params.string("title")))
            }
            return try .from(controller.createWorkspace(title: try params.string("title"), cwd: try params.string("cwd"),
                                                        command: try params.string("command"),
                                                        account: try controller.resolveAccountParam(try params.string("account")),
                                                        select: try params.bool("select") ?? true))
        case "workspace.select":
            try controller.selectWorkspace(id: try params.required("id"))
        case "workspace.close":
            try controller.closeWorkspace(id: try params.string("id"))
        case "project.show":
            return try controller.projectShow(workspaceID: try params.string("workspace"))
        case "project.run":
            return try controller.projectRun(workspaceID: try params.string("workspace"))
        case "shortcuts.list":
            return MenuShortcuts.list()
        case "shortcuts.set":
            // `keys` absent or null: the default; "": no shortcut.
            let keys = try params.string("keys")
            do {
                return try MenuShortcuts.set(id: try params.required("id"), keys: keys)
            } catch let error as MenuShortcuts.Failure {
                throw RPCError.invalidParams(error.message)
            }
        case "shortcuts.reset":
            MenuShortcuts.resetAll()
            return MenuShortcuts.list()
        case "workspace.env":
            return try controller.workspaceEnvironmentInfo(workspaceID: try params.string("workspace"))
        case "workspace.set_secret":
            return try controller.setSecret(name: try params.required("name"), value: try params.string("value") ?? "",
                                            workspaceID: try params.string("workspace"))
        case "workspace.rename":
            try controller.renameWorkspace(id: try params.string("id"), title: try params.required("title"))

        // Groups and order (#525). Local socket only (not in RemoteAPIPolicy.allowedMethods).
        case "workspace.groups":
            return try .from(controller.groupInfos())
        case "workspace.set_group":
            // `workspaces` (not empty), else `workspace`, else the selected one.
            let ids = try params.strings("workspaces") ?? [try controller.workspaceInfo(id: try params.string("workspace")).id]
            let group: String?
            switch params.value?["group"] {
            case .null?: group = nil
            case .string(let name)?: group = name
            case nil: throw RPCError.invalidParams("missing param: group (a name, or null for none)")
            default: throw RPCError.invalidParams("group must be a name or null")
            }
            try controller.setGroup(group, for: ids)
            return try .from(controller.groupInfos())
        case "workspace.group_rename":
            try controller.renameGroup(try params.required("group"), to: try params.required("name"))
            return try .from(controller.groupInfos())
        case "workspace.group_collapse":
            guard let collapsed = try params.bool("collapsed") else { throw RPCError.invalidParams("collapsed is required") }
            try controller.setGroup(try params.required("group"), collapsed: collapsed)
            return try .from(controller.groupInfos())
        case "workspace.group_show":
            // The group's workspaces side by side (tiled view), or its only one (#543).
            try controller.showGroup(try params.required("group"), active: try params.string("workspace"))
            return try .from(controller.tileStatus)
        case "workspace.ungroup":
            try controller.removeGroup(try params.required("group"))
            return try .from(controller.groupInfos())
        case "workspace.move":
            // `index` (0-based, in the whole list) or `by` (-1 / 1: one step in the sidebar); `group` moves a group by one.
            // `by` is -1 or 1 (`Params.int` / `double` take only numbers ≥ 0).
            let by: Int?
            switch params.value?["by"] {
            case nil, .null?: by = nil
            case .number(let value)? where value == 1 || value == -1: by = Int(value)
            default: throw RPCError.invalidParams("by must be -1 or 1")
            }
            if let group = try params.string("group") {
                guard let by else { throw RPCError.invalidParams("moving a group needs by (-1 or 1)") }
                guard try controller.stepGroup(group, by: by) else { throw RPCError.invalidParams("the group cannot move further") }
            } else if let index = try params.int("index") {
                let id = try controller.workspaceInfo(id: try params.string("workspace")).id
                try controller.moveWorkspace(id: id, to: index)
            } else if let by {
                guard try controller.stepWorkspace(id: try params.string("workspace"), by: by) else {
                    throw RPCError.invalidParams("the workspace cannot move further")
                }
            } else {
                throw RPCError.invalidParams("give index or by")
            }
            return try .from(controller.listWorkspaces())

        case "view.tile":
            return try tile(params)

        case "pane.list":
            return try .from(controller.listPanes(workspaceID: try params.string("workspace")))
        case "pane.split":
            let direction = try splitDirection(params)
            let rawKind = try params.string("kind") ?? (try params.string("url") != nil ? "browser" : "terminal")
            guard let kind = PaneKind(rawValue: rawKind), kind == .terminal || kind == .browser else {
                throw RPCError.invalidParams("kind must be \"terminal\" or \"browser\" (files: pane.open_file, folders: files.open)")
            }
            let ssh = try params.string("ssh").map { try SSHLaunch.checked(host: $0, remoteCwd: try params.string("remoteCwd")) }
            return try .from(controller.split(paneID: try params.string("pane"), direction: direction, kind: kind,
                                              url: try params.string("url"), cwd: try params.string("cwd"),
                                              command: try params.string("command"),
                                              focus: try params.bool("focus") ?? true, ssh: ssh,
                                              account: try controller.resolveAccountParam(try params.string("account")),
                                              recordOpener: try params.string("pane") != nil))
        case "pane.new_tab":
            // Like pane.split (not for SSH panes' sockets): a tab beside the pane instead of a split.
            let rawKind = try params.string("kind") ?? (try params.string("url") != nil ? "browser" : nil)
            let kind = try rawKind.map { raw -> PaneKind in
                guard let kind = PaneKind(rawValue: raw), kind == .terminal || kind == .browser else {
                    throw RPCError.invalidParams("kind must be \"terminal\" or \"browser\"")
                }
                return kind
            }
            return try .from(controller.newTab(paneID: try params.string("pane"), kind: kind, url: try params.string("url"),
                                               cwd: try params.string("cwd"), focus: try params.bool("focus") ?? true,
                                               recordOpener: try params.string("pane") != nil))
        case "pane.open_file":
            let direction = try splitDirection(params)
            let format = try params.string("format").map { raw -> PreviewFormat in
                guard let format = PreviewFormat(rawValue: raw == "quicklook" ? "quickLook" : raw) else {
                    throw RPCError.invalidParams("format must be \"markdown\", \"diff\", \"source\" or \"quicklook\"")
                }
                return format
            }
            return try .from(controller.openFile(paneID: try params.string("pane"), path: try params.required("path"),
                                                 direction: direction, focus: try params.bool("focus") ?? true,
                                                 format: format, recordOpener: try params.string("pane") != nil))
        case "files.open":
            return try .from(controller.openFolder(paneID: try params.string("pane"),
                                                   path: try params.string("path") ?? (try params.string("host") == nil
                                                       ? try params.required("path") : ""),
                                                   host: try params.string("host"),
                                                   direction: try splitDirection(params),
                                                   focus: try params.bool("focus") ?? true,
                                                   tree: try params.bool("tree") ?? false,
                                                   recordOpener: try params.string("pane") != nil))
        case "pane.reconnect":
            try controller.connectSSH(paneID: try params.string("pane"))
        case "pane.tag":
            // #733: the pane's tag, made now if it has none (local terminal panes only).
            let pane = try controller.resolvePane(try params.string("pane"))
            guard AppController.isScheduleTarget(pane) else {
                throw RPCError.invalidParams("pane \(pane.id) is not a local terminal pane")
            }
            return .object(["pane": .string(pane.id), "tag": .string(controller.scheduleTag(for: pane))])
        case "pane.focus":
            try controller.focusPane(id: try params.required("pane"))
        case "pane.close":
            try controller.closePane(id: try params.string("pane"), openedBy: try params.string("openedBy"))
        case "pane.move":
            // #218. Like pane.split, not in RemoteAPIPolicy.allowedMethods: SSH-pane sockets get 403.
            let move = try PaneMoveRequest(params: params.value)
            if move.tab, let beside = move.beside {
                if let workspace = move.workspace, workspace != controller.workspaceID(forPane: beside) {
                    throw RPCError.invalidParams("pane \(beside) is not in workspace \(workspace)")
                }
                try controller.moveIntoTabs(paneID: move.pane, of: beside, focus: move.focus)
                return ["pane": .string(move.pane), "workspace": controller.workspaceID(forPane: move.pane).map(JSONValue.string) ?? .null]
            }
            let workspace = move.newWorkspace
                ? try controller.movePaneToNewWorkspace(paneID: move.pane, focus: move.focus)
                : try controller.movePane(paneID: move.pane, toWorkspace: move.workspace, beside: move.beside,
                                          side: move.side, focus: move.focus)
            return ["pane": .string(move.pane), "workspace": .string(workspace)]
        case "pane.swap":
            try controller.swapPanes(a: try params.required("a"), b: try params.required("b"))
        case "pane.send_text":
            try controller.sendText(paneID: try params.string("pane"), text: try params.required("text"),
                                    openedBy: try params.string("openedBy"), caller: try params.string("caller"))
            // The commands finished so far: `pane.wait_command` with `after` waits for the one just typed.
            return ["commandSeq": .number(Double(try controller.resolvePane(try params.string("pane")).lastCommand?.seq ?? 0))]
        case "pane.read_text":
            return ["text": .string(try controller.readText(paneID: try params.string("pane"), scrollback: try params.int("scrollback"),
                                                            openedBy: try params.string("openedBy")))]

        case "notify":
            try controller.notify(paneID: try params.string("pane"), title: try params.string("title"), body: try params.required("body"),
                                  level: try notificationLevel(params))
        case "sidebar.set_status":
            try controller.setStatus(workspaceID: try params.string("workspace"), text: try params.required("text"),
                                     level: try notificationLevel(params))

        case "browser.open":
            return try .from(controller.openBrowser(paneID: try params.string("pane"), url: try params.required("url"),
                                                    focus: try params.bool("focus") ?? true,
                                                    recordOpener: try params.string("pane") != nil,
                                                    tabs: try params.bool("tab"), reuse: try params.bool("reuse") ?? false,
                                                    profile: try profileChange(params)))
        case "browser.profile":
            // `profile` absent: just reports; "": back to the shared data.
            return try .from(controller.browserProfile(paneID: try params.string("pane"), change: try profileChange(params),
                                                       openedBy: try params.string("openedBy")))
        case "browser.get_url":
            let location = try controller.browserLocation(paneID: try browserPaneID(params))
            var result: [String: JSONValue] = ["url": location.url.map { .string($0) } ?? .null, "title": .string(location.title)]
            if let error = location.error { result["error"] = .string(error) }
            if let warning = location.warning { result["warning"] = .string(warning) }
            return .object(result)
        case "browser.console":
            let request = try BrowserConsoleRequest(params: params.value)
            let browser = try controller.browser(paneID: try browserPaneID(params))
            // `show`: open (true) or close (false) the pane's console drawer.
            if let show = try params.bool("show"), show != browser.isConsoleOpen { browser.toggleConsole(focus: false) }
            return browser.console(level: request.level, since: request.since, limit: request.limit, clear: request.clear)
        case "browser.network":
            let request = try BrowserNetworkRequest(params: params.value)
            return try controller.browser(paneID: try browserPaneID(params)).network(request)
        case "browser.set_responsive":
            return try controller.browserSetResponsive(paneID: try browserPaneID(params),
                                                       change: try BrowserResponsiveChange(params: params.value))
        case "browser.watch":
            return try controller.browserWatch(paneID: try browserPaneID(params),
                                               change: try BrowserWatchChange(params: params.value))
        case "browser.set_viewport":
            return try controller.browserSetViewport(paneID: try browserPaneID(params),
                                                     change: try BrowserViewportChange(params: params.value))

        case let method where method.hasPrefix("transfer."):
            // Local socket only (not in RemoteAPIPolicy.allowedMethods).
            return try TransferCenter.shared.perform(method, params)

        case let method where method.hasPrefix("schedule."):
            // Local socket only (not in RemoteAPIPolicy.allowedMethods; RemoteAccessTests keeps it so).
            return try ScheduleAPI.perform(method, params, runner: controller.scheduleRunner)

        case let method where method.hasPrefix("queue."):
            // Local socket only (not in RemoteAPIPolicy.allowedMethods).
            return try PaneQueueAPI.perform(method, params, runner: controller.paneQueue)

        case let method where method.hasPrefix("power."):
            // Local socket only (not in RemoteAPIPolicy.allowedMethods).
            return try PowerNoticeAPI.perform(method, params, runner: controller.powerNotice)

        case let method where method.hasPrefix("stall."):
            // Local socket only (not in RemoteAPIPolicy.allowedMethods).
            return try StallNoticeAPI.perform(method, params, runner: controller.stallNotice)

        default:
            throw RPCError.methodNotFound(method)
        }
        return nil
    }

    /// One step of `account.share`: `{account, projects, action: none|link|moveAside|skip, backup?, reason?}`.
    private static func shareStep(_ step: ClaudeSessionSharing.Step) -> JSONValue {
        var object: [String: JSONValue] = ["account": .string(step.account), "projects": .string(step.projectsPath),
                                           "action": .string(step.action.name.rawValue)]
        switch step.action {
        case .none, .createLink: break
        case .moveAsideAndLink(let backup): object["backup"] = .string(backup)
        case .skip(let reason): object["reason"] = .string(reason)
        }
        return .object(object)
    }

    /// `state.import`: a `WorkspaceBundle` (object or JSON text), `mode` (default append) and `resume`.
    private func importState(_ params: Params) throws -> JSONValue {
        let bundle: WorkspaceBundle
        do {
            bundle = try WorkspaceBundle.read(try params.json("bundle"))
        } catch let error as TransferError {
            throw RPCError.invalidParams(error.message)
        }
        let mode = try params.value("mode", as: ImportMode.self, invalid: "mode must be append or replace") ?? .append
        let resume = try params.value("resume", as: AgentResumeMode.self, invalid: "resume must be ask, always or never")
        return try .from(controller.importBundle(bundle, mode: mode, resume: resume))
    }

    /// `view.tile`. No params: report only. `off`, `all` or `workspaces` (ids, ≥ 2) switch the tiled view.
    private func tile(_ params: Params) throws -> JSONValue {
        let off = try params.bool("off") ?? false
        let all = try params.bool("all") ?? false
        let ids = try params.strings("workspaces")
        if [off, all, ids != nil].filter({ $0 }).count > 1 {
            throw RPCError.invalidParams("give one of off, all or workspaces")
        }
        if off {
            try controller.setTiling(.off)
        } else if all {
            guard controller.workspaces.count >= 2 else { throw RPCError.invalidParams("tiling needs at least two workspaces") }
            try controller.setTiling(.all, active: try params.string("active"))
        } else if let ids {
            guard Set(ids).count >= 2 else { throw RPCError.invalidParams("workspaces must name at least two workspaces") }
            // An explicit set from a script: the automatic grid (a dragged arrangement is dropped).
            try controller.setTiling(.selected(ids), active: try params.string("active"), keepArrangement: false)
        }
        if let zoom = try params.bool("zoom"), zoom != (controller.tileZoomedWorkspaceID != nil), controller.isTiling {
            controller.toggleTileZoom()
        }
        return try .from(controller.tileStatus)
    }

    /// `direction` of `pane.split` / `pane.open_file` (default right).
    private func splitDirection(_ params: Params) throws -> SplitDirection {
        try params.value("direction", as: SplitDirection.self, invalid: "direction must be \"right\" or \"down\"") ?? .right
    }

    /// `level` of `notify` / `sidebar.set_status` (#174 G21): info (default), success, warning or error.
    private func notificationLevel(_ params: Params) throws -> NotificationLevel {
        do { return try NotificationLevel.parse(try params.string("level")) } catch let error as NotificationLevel.Invalid {
            throw RPCError.invalidParams(error.description)
        }
    }

    /// `profile` of `browser.open` / `browser.profile`: absent → nil (unchanged, or the asking pane's); "" → the shared
    /// data (`.some(nil)`); a name → that profile.
    private func profileChange(_ params: Params) throws -> String?? {
        guard let raw = try params.string("profile") else { return nil }
        return .some(try BrowserProfile.change(raw))
    }

    /// `pane` if given; otherwise the focused browser pane of `workspace` (default: selected), else its first browser pane.
    private func browserPaneID(_ params: Params) throws -> String {
        if let pane = try params.string("pane") { return pane }
        let workspace: Workspace
        if let id = try params.string("workspace") {
            guard let found = controller.workspace(id: id) else { throw RPCError.notFound("workspace not found: \(id)") }
            workspace = found
        } else {
            guard let selected = controller.selectedWorkspace else { throw RPCError.notFound("no workspace") }
            workspace = selected
        }
        if let focused = workspace.focusedPane, focused.kind == .browser { return focused.id }
        // A browser on screen before a tab in the background.
        if let first = (workspace.visiblePanes + workspace.orderedPanes).first(where: { $0.kind == .browser }) { return first.id }
        throw RPCError.notFound("no browser pane in workspace \(workspace.id) (open one with `cmds browser open <url>`)")
    }

    // MARK: - Events

    private func subscribe(_ connection: SocketConnection) {
        guard subscriptions[connection.id] == nil else { return }
        let state = controller.changes.sink { [weak self, weak connection] change in
            guard let self, let connection else { return }
            if connection.closed {
                self.subscriptions[connection.id] = nil
                return
            }
            connection.send(self.event(for: change))
        }
        // Schedules have their own publisher, so the `changes` consumers (UI, session saves, sync) are unaffected.
        let schedules = controller.scheduleRunner.changes.sink { [weak self, weak connection] change in
            guard let self, let connection else { return }
            if connection.closed {
                self.subscriptions[connection.id] = nil
                return
            }
            connection.send(Self.event(for: change))
        }
        subscriptions[connection.id] = AnyCancellable {
            state.cancel()
            schedules.cancel()
        }
    }

    /// `schedule.changed` `{id?}` (re-read with schedule.list) and `schedule.run` `{run}`.
    private static func event(for change: ScheduleChange) -> RPCEvent {
        switch change {
        case .schedules(let id):
            return RPCEvent(event: "schedule.changed", params: .object(id.map { ["id": .string($0)] } ?? [:]))
        case .run(let run):
            return RPCEvent(event: "schedule.run", params: ["run": (try? .from(run)) ?? .null])
        }
    }

    private func event(for change: StateChange) -> RPCEvent {
        switch change {
        case .workspaces:
            return RPCEvent(event: "workspaces.changed", params: ["workspaces": (try? .from(controller.listWorkspaces())) ?? .array([])])
        case .workspace(let id):
            return RPCEvent(event: "workspace.changed", params: [
                "workspace": .string(id),
                "info": (try? .from(controller.workspaceInfo(id: id))) ?? .null,
            ])
        case .pane(let workspaceID, let paneID):
            return RPCEvent(event: "pane.changed", params: [
                "workspace": .string(workspaceID),
                "pane": .string(paneID),
                "info": (try? .from(controller.paneInfo(id: paneID))) ?? .null,
            ])
        case .notification(let workspaceID, let paneID, let title, let body):
            return RPCEvent(event: "notification", params: [
                "workspace": .string(workspaceID),
                "pane": .string(paneID),
                "title": title.map { .string($0) } ?? .null,
                "body": .string(body),
            ])
        }
    }

    /// Code of errors that are not `RPCError`s (controller failures, JavaScript exceptions).
    private static let internalErrorCode = 500

    /// `workspace.create` with `worktree`, `workspace.changes`, `workspace.close` with `removeWorktree`.
    private func worktreeRequest(_ method: String, _ params: Params) async throws -> JSONValue {
        switch method {
        case "workspace.create":
            if try params.string("ssh") != nil { throw RPCError.invalidParams("a worktree workspace is local (no ssh)") }
            let request = Worktrees.Request(branch: try params.required("worktree"), base: try params.string("base"),
                                            path: try params.string("worktreePath"))
            if let path = request.path, !path.hasPrefix("/") {
                throw RPCError.invalidParams("worktreePath must be absolute: \(path)")
            }
            let directory = try params.string("cwd") ?? controller.selectedWorkspace?.localWorkingDirectory
            guard let directory else { throw RPCError.invalidParams("missing param: cwd (a folder in the repository)") }
            let account = try controller.resolveAccountParam(try params.string("account"))
            let created = try await controller.createWorktreeWorkspace(
                from: directory, request: request, title: try params.string("title"),
                command: try params.string("command"), account: account)
            guard case .object(var object) = try JSONValue.from(created.info) else { return try .from(created.info) }
            if let warning = created.warning { object["warning"] = .string(warning) }
            return .object(object)
        case "workspace.changes":
            let shown = try await controller.showChanges(workspaceID: try params.string("id"))
            return ["pane": .string(shown.pane.id), "path": .string(shown.path)]
        default:  // workspace.close with removeWorktree
            let record = try await controller.closeWorkspaceRemovingWorktree(id: try params.string("id"))
            return ["removed": .string(record.path), "branch": .string(record.branch)]
        }
    }

    private static func rpcError(_ error: Error) -> RPCError {
        if let error = error as? RPCError { return error }
        if let error = error as? WorktreeError { return RPCError(code: internalErrorCode, message: error.description) }
        if error is PageScriptTimeout { return RPCError(code: 408, message: "the page did not answer in time") }
        let nsError = error as NSError
        if BrowserPane.isCutOffByNavigation(error) {
            return RPCError(code: 409, message: "the page changed while the script ran (a navigation or a reload, maybe "
                + "started by the script itself), so the script was cut off and its result is lost. Wait for the new page "
                + "(browser_wait_for), then read it with a script that does not navigate; to follow a link, return first "
                + "(setTimeout(() => link.click(), 0))")
        }
        if let message = nsError.userInfo[BrowserPane.javaScriptExceptionMessageKey] as? String {
            return RPCError(code: internalErrorCode, message: "JavaScript exception: \(message)")
        }
        return RPCError(code: internalErrorCode, message: nsError.apiMessage)
    }
}

extension NSError {
    /// The error's text for API replies: system errors' `localizedDescription` is in the app's language, API
    /// messages stay English (#338, docs/internals/localization.md).
    var apiMessage: String {
        let path = userInfo[NSFilePathErrorKey] as? String
            ?? (userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.absoluteString
        return EnglishErrorText.message(domain: domain, code: code, path: path) ?? localizedDescription
    }
}

/// Typed access to request params (also ScheduleAPI). `null` counts as absent; wrong types are `invalidParams`.
struct Params {
    let value: JSONValue?

    init(_ value: JSONValue?) { self.value = value }

    func string(_ key: String) throws -> String? {
        switch value?[key] {
        case nil, .null?: return nil
        case .string(let string)?: return string
        default: throw RPCError.invalidParams("\(key) must be a string")
        }
    }

    /// A string naming a case of `T`, or nil when absent; any other string is `invalidParams(message)`.
    func value<T: RawRepresentable>(_ key: String, as type: T.Type, invalid message: String) throws -> T? where T.RawValue == String {
        try string(key).map { raw in
            guard let value = T(rawValue: raw) else { throw RPCError.invalidParams(message) }
            return value
        }
    }

    /// An array of strings, or nil when absent.
    func stringArray(_ key: String) throws -> [String]? {
        switch value?[key] {
        case nil, .null?: return nil
        case .array(let items)?:
            return try items.map {
                guard case .string(let string) = $0 else { throw RPCError.invalidParams("\(key) must be an array of strings") }
                return string
            }
        default: throw RPCError.invalidParams("\(key) must be an array of strings")
        }
    }

    func required(_ key: String) throws -> String {

        guard let string = try string(key) else { throw RPCError.invalidParams("missing param: \(key)") }
        return string
    }

    /// Any JSON value; a string is taken as JSON text (clients that cannot embed objects).
    func json(_ key: String) throws -> JSONValue {
        switch value?[key] {
        case nil, .null?: throw RPCError.invalidParams("missing param: \(key)")
        case .string(let text)?:
            guard let parsed = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) else {
                throw RPCError.invalidParams("\(key) must be JSON")
            }
            return parsed
        case let other?: return other
        }
    }

    func strings(_ key: String) throws -> [String]? {
        switch value?[key] {
        case nil, .null?: return nil
        case .array(let items)?:
            return try items.map { item in
                guard case .string(let string) = item else { throw RPCError.invalidParams("\(key) must be an array of strings") }
                return string
            }
        default: throw RPCError.invalidParams("\(key) must be an array of strings")
        }
    }

    /// An array of numbers, or nil when absent (#579).
    func numbers(_ key: String) throws -> [Double]? {
        switch value?[key] {
        case nil, .null?: return nil
        case .array(let items)? where items.count <= 1000:
            return try items.map { item in
                guard case .number(let number) = item else { throw RPCError.invalidParams("\(key) must be an array of numbers") }
                return number
            }
        default: throw RPCError.invalidParams("\(key) must be an array of numbers")
        }
    }

    func bool(_ key: String) throws -> Bool? {
        switch value?[key] {
        case nil, .null?: return nil
        case .bool(let bool)?: return bool
        default: throw RPCError.invalidParams("\(key) must be a boolean")
        }
    }

    func int(_ key: String) throws -> Int? {
        switch value?[key] {
        case nil, .null?: return nil
        case .number(let number)? where number >= 0 && number == number.rounded() && number < 1e9: return Int(number)
        default: throw RPCError.invalidParams("\(key) must be a non-negative integer")
        }
    }

    func double(_ key: String) throws -> Double? {
        switch value?[key] {
        case nil, .null?: return nil
        case .number(let number)? where number >= 0 && number.isFinite: return number
        default: throw RPCError.invalidParams("\(key) must be a non-negative number")
        }
    }
}
