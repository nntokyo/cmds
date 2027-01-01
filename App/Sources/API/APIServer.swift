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
    let controller: AppController
    private let server: SocketServer
    /// Its workspace changes when the SSH pane is moved (`SSHSession.updateAPIScope`, #218).
    var scope: RemoteScope?
    /// The process that sent the request being performed (local socket only; nil otherwise).
    private var requestPeer: pid_t?
    private var subscriptions: [Int: AnyCancellable] = [:]

    init(controller: AppController, path: String? = nil, scope: RemoteScope? = nil) {
        self.controller = controller
        self.scope = scope
        server = SocketServer(path: path ?? controller.socketPath, maxRequestLength: JSONLineBuffer.requestLimit(remote: scope != nil))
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
                MainActor.assumeIsolated {
                    HangWatchdog.work(MainThreadStalls.apiWork(request.method)) {
                        PerfProbe.measure(unrecorded: "api." + request.method) { self?.handle(request, from: connection) }
                    }
                }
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
        controller.lastAPIRequestAt = ProcessInfo.processInfo.systemUptime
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
            #if DEBUG
            if try handleDebug(request.method, id: id, params: params, connection: connection) { return }
            #endif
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
                // Simulators and emulators (#861): the tools run off the main thread. `from` (the CLI's and MCP
                // server's CMDS_PANE_ID) counts only when the caller really runs in that pane, for the team board.
                let caller = callerPane(try params.string("from"), connection)
                Task { @MainActor in
                    await respond(id, to: connection) { try await DeviceAPI.perform(method, params, caller: caller) }
                }
            case "team.answer":
                // #838. Local socket only: a manager answers Claude Code's question (never a permission prompt). `from`
                // counts only when the caller really runs in that pane.
                let pane = try params.required("pane"), question = try params.required("question")
                let choice = try params.int("choice"), text = try params.string("text"), label = try params.string("label")
                guard (choice == nil) != (text == nil) else { throw RPCError.invalidParams("give choice or text (one of them)") }
                let caller = callerPane(try params.string("from"), connection), peer = connection.peerPID
                Task { @MainActor in
                    await respond(id, to: connection) {
                        try await self.controller.teamAnswer(paneID: pane, question: question, choice: choice, label: label,
                                                             text: text, from: caller, peer: peer)
                    }
                }
            case "account.config_check":
                // Read only, local socket only (#858): files are read off the main thread.
                let all = try params.bool("all") ?? false
                let homeName = try params.string("home")
                let accounts: [(name: String, folder: String)] = controller.claudeAccounts.accounts.map { ($0.name, ClaudeAccounts.expandedPath($0.configDir)) }
                Task { @MainActor in
                    await respond(id, to: connection) {
                        // Every file check off the main thread, the home's too (a stalled mount must not hold the app).
                        let (home, findings) = try await Task.detached(priority: .utility) {
                            // Compared with the home Share Configuration uses (`home`, else the account at ~/.claude,
                            // else the first).
                            let home: (name: String, folder: String)?
                            do {
                                home = try ConfigSharing.home(accounts: accounts, named: homeName)
                            } catch {
                                throw RPCError.invalidParams("\(error)")
                            }
                            let ordered = home.map { home in [home] + accounts.filter { $0.name != home.name } } ?? accounts
                            return (home?.name ?? "", ConfigCheck.compare(accounts: ordered, all: all))
                        }.value
                        return try JSONValue.from(["home": .string(home), "findings": try JSONValue.from(findings)] as [String: JSONValue])
                    }
                }
            case "account.copy_settings":
                // Local socket only (#858): the settings.json keys that differ between two accounts (names only), and
                // with `apply` the named keys copied after the target's copy is saved (SettingsKeyCopy).
                let apply = try params.bool("apply") ?? false
                let keys = try params.stringArray("keys") ?? []
                let names = (try params.required("from"), try params.required("to"))
                let folders = try [names.0, names.1].map { name -> String in
                    guard let account = controller.claudeAccounts.accounts.first(where: { $0.hasName(name) }) else {
                        throw RPCError.invalidParams("no account named \(name)")
                    }
                    return ClaudeAccounts.expandedPath(account.configDir)
                }
                Task { @MainActor in
                    await respond(id, to: connection) {
                        try await Task.detached(priority: .utility) { () -> JSONValue in
                            do {
                                if apply {
                                    return try JSONValue.from(SettingsKeyCopy.copy(keys: keys, source: folders[0], target: folders[1]))
                                }
                                return try JSONValue.from(["differences": try JSONValue.from(SettingsKeyCopy.differences(source: folders[0], target: folders[1]))] as [String: JSONValue])
                            } catch let error as SettingsKeyCopy.SettingsError {
                                throw RPCError.invalidParams(error.description)
                            }
                        }.value
                    }
                }
            case "account.share_config":
                // Local socket only (#858): plans, and with apply links instruction folders to the home's and adds
                // CLAUDE.md imports; never deletes or overwrites (ConfigSharing). Files off the main thread.
                let apply = try params.bool("apply") ?? false
                let addImport = try params.bool("addImport") ?? false
                let homeName = try params.string("home")
                let accounts: [(name: String, folder: String)] = controller.claudeAccounts.accounts.map { ($0.name, ClaudeAccounts.expandedPath($0.configDir)) }
                Task { @MainActor in
                    await respond(id, to: connection) {
                        let result: (ConfigSharing.Plan, String?)? = try await Task.detached(priority: .utility) {
                            let found: (name: String, folder: String)?
                            do {
                                found = try ConfigSharing.home(accounts: accounts, named: homeName)
                            } catch {
                                throw RPCError.invalidParams("\(error)")
                            }
                            guard let home = found else { return nil }
                            var plan = ConfigSharing.plan(accounts: accounts, home: home, addImport: addImport)
                            var failure: String?
                            if apply {
                                // The steps done before a failure are returned with it, so the person sees what changed.
                                let outcome = ConfigSharing.apply(plan)
                                plan.steps = outcome.done
                                failure = outcome.failure
                            }
                            return (plan, failure)
                        }.value
                        guard let (plan, failure) = result else { throw RPCError.invalidParams("no account folder exists; sign in with claude first") }
                        var object = try JSONValue.from(plan)
                        if let failure, case .object(var fields) = object {
                            fields["failure"] = .string(failure)
                            object = .object(fields)
                        }
                        return object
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
            case "browser.upload_folder":
                // Large files (#1041): an empty private folder the caller copies them into, then names in browser.upload.
                // Handed out only for a browser pane the caller's terminal opened, as uploads are.
                let pane = try browserPaneID(params)
                guard let opener = try params.string("openedBy") else {
                    throw RPCError(code: 403, message: "browser.upload_folder needs openedBy: the terminal pane that opened the browser pane")
                }
                Task { @MainActor in
                    await respond(id, to: connection) { try self.controller.browserUploadFolder(paneID: pane, openedBy: opener) }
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
                // Without `openedBy` (outside cmds' terminals) only where the user allowed that once (#1342).
                let opener = try params.string("openedBy"), caller = callerPane(opener, connection)
                Task { @MainActor in
                    await respond(id, to: connection) { try await self.controller.browserSignIn(paneID: pane, openedBy: opener, caller: caller) }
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
                                report = try await browser.whileAgentWorks { try await browser.seoReport(crawl: crawl) }
                            } catch where BrowserPane.isCutOffByNavigation(error) {
                                // The page changed under the check (it only reads): once more on the new page (#743).
                                await browser.waitForPendingNavigation(upTo: AppController.browserLoadWait)
                                report = try await browser.whileAgentWorks { try await browser.seoReport(crawl: crawl) }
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
                        let source = try await browser.whileAgentWorks {
                            try await browser.pageSource(rendered: rendered, fetchAgain: fetchAgain)
                        }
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
                        let found = await browser.whileAgentWorks {
                            await browser.find(text, backwards: backwards, caseSensitive: caseSensitive)
                        }
                        return ["matchFound": .bool(found)]
                    }
                }
            case "browser.snapshot":
                // Unknown params are refused (BrowserSnapshotRequest.knownParams), so newer clients get a clear error.
                let request = try BrowserSnapshotRequest(params: params.value)
                let pane = try browserPaneID(params)
                Task { @MainActor in
                    await respond(id, to: connection) {
                        BrowserSnapshotImage.result(try await self.controller.browserSnapshot(paneID: pane, request: request),
                                                    fullResolution: AppController.fullResolutionSnapshots)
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
            case "agent.notify_user":
                // #551 (`notify_user`): `notify`, then read out by the assistant. Local socket only: an SSH pane's
                // server may light its ring (`notify`) but never speak on this Mac. macOS's notification setting is
                // read first, so the reply says whether a banner could appear (#919).
                let pane = try params.string("pane"), title = try params.string("title")
                let body: String = try params.required("body"), level = try notificationLevel(params)
                let speak = try params.bool("speak") ?? true, show = try params.string("show")
                // Pointing the user to another pane (#1385) is for the agent in `pane` itself.
                if show != nil, let pane {
                    _ = try controller.resolvePane(pane)  // unknown or closed: says so
                    guard callerPane(pane, connection) != nil else {
                        throw RPCError.invalidParams("nothing was shown: cmds could not confirm that this call comes from a program in "
                            + "pane \(pane)'s own terminal (it never can inside tmux, screen or zellij). Tell the user in your reply "
                            + "which pane to look at")
                    }
                }
                Task { @MainActor in
                    let bannersOff = await NotificationPermission.shared.bannersOff()
                    await respond(id, to: connection) {
                        try self.controller.notifyUser(paneID: pane, title: title, body: body, level: level, speak: speak,
                                                       show: show, bannersOff: bannersOff)
                    }
                }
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

    /// `from` when the connection's process runs in that local pane's terminal (an agent there, its MCP server or a
    /// command it started); nil otherwise.
    private func callerPane(_ from: String?, _ connection: SocketConnection) -> String? {
        guard let from, let pane = try? controller.resolvePane(from), let peer = connection.peerPID,
              PaneProcessProbe.runs(peer, inTerminalOf: pane) else { return nil }
        return pane.id
    }

    func respond(_ id: Int, to connection: SocketConnection, _ body: () async throws -> JSONValue) async {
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
            // Not in a block of the main queue: AppKit may wait in there for `.terminateLater` (#1314), and the queue with it.
            RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { NSApp.terminate(nil) } }
            CFRunLoopWakeUp(CFRunLoopGetMain())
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
        case "team.status":
            // #839. Local socket only (not in RemoteAPIPolicy.allowedMethods): an SSH server's agent never reads the
            // Mac's team. `forAgent` (the MCP server) gets pane text only with the user's setting.
            return try .from(controller.teamBoard.info(all: try params.bool("all") ?? false, group: try params.string("group"),
                                                       caller: try params.string("pane"),
                                                       forAgent: try params.bool("forAgent") ?? false))
        case "team.send":
            // #846. Local socket only: a kept instruction plus its record; the queue's rules decide when it is typed.
            let (text, shell) = try PaneQueueAPI.instructionOrCommand(params)
            let (order, position) = try controller.teamBoard.send(
                text: text, paneID: try params.string("pane"),
                workspaceTitle: try params.string("workspace"),
                // Without `from` (CMDS_PANE_ID unset): the agent's pane the calling process runs in, if any (#993), so
                // its check-back has someone to tell. Only a record: `from` does not change what may be typed.
                from: try params.string("from") ?? requestPeer.flatMap { controller.agentPane(runningProcess: $0) }
                    .flatMap { AppController.isScheduleTarget($0) ? $0.id : nil },
                checkMinutes: try params.int("checkMinutes"), shell: shell)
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
            // Decoded from the parsed request directly (#1165), not encoded to JSON and decoded again.
            guard let raw = params.value?["usage"], case .object = raw,
                  let usage = try? JSONValueDecoder.decode(AgentUsage.self, from: raw) else {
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
        case "account.switch_cancel":
            let all = try params.bool("all") ?? false
            let pane = try params.string("pane")
            if all, pane != nil { throw RPCError.invalidParams("give either pane or all, not both") }
            return ["cancelled": .array(try controller.cancelAccountSwitches(paneID: pane, all: all).map(JSONValue.string))]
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
                    throw RPCError.invalidParams("format must be \"markdown\", \"diff\", \"source\", \"quicklook\" or \"issues\"")
                }
                return format
            }
            return try .from(controller.openFile(paneID: try params.string("pane"), path: try params.required("path"),
                                                 direction: direction, focus: try params.bool("focus") ?? true,
                                                 format: format, recordOpener: try params.string("pane") != nil))
        case "mail.open":
            return try .from(controller.openMail(paneID: try params.string("pane"), direction: try splitDirection(params),
                                                 focus: try params.bool("focus") ?? true, recordOpener: try params.string("pane") != nil))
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
                                    openedBy: try params.string("openedBy"), caller: try params.string("caller"),
                                    peer: requestPeer,
                                    gate: (ifEmpty: try params.bool("ifEmpty") == true, answer: try params.bool("answer") == true))
            // The commands finished so far: `pane.wait_command` with `after` waits for the one just typed.
            return ["commandSeq": .number(Double(try controller.resolvePane(try params.string("pane")).lastCommand?.seq ?? 0))]
        case "pane.read_text":
            let pane = try params.string("pane"), scrollback = try params.int("scrollback")
            var result: [String: JSONValue] = [
                "text": .string(try controller.readText(paneID: pane, scrollback: scrollback, openedBy: try params.string("openedBy"))),
            ]
            // Asked for (`withHistory`) with scrollback: the rows above the screen, so a reader can say why it got only a
            // screenful (#969). Only on request: the SSH helper's sed fallback reads `text` as the result's last key.
            if try params.bool("withInput") == true {
                let target = try controller.resolvePane(pane)
                if let terminal = target.terminal {
                    let input = target.inputState(terminal, now: Date())
                    result["input"] = ["state": .string(input.state.rawValue), "personTyping": .bool(input.personTyping)]
                }
            }
            if scrollback != nil, try params.bool("withHistory") == true, let history = try controller.historyRowCount(paneID: pane) { result["history"] = .number(Double(history)) }
            return .object(result)

        case "notify":
            try controller.notify(paneID: try params.string("pane"), title: try params.string("title"), body: try params.required("body"),
                                  level: try notificationLevel(params))
        case "sidebar.set_status":
            try controller.setStatus(workspaceID: try params.string("workspace"), text: try params.required("text"),
                                     level: try notificationLevel(params))

        case "browser.open":
            return try withCreatedProfile(params) { profile in
                try .from(controller.openBrowser(paneID: try params.string("pane"), url: try params.required("url"),
                                                 focus: try params.bool("focus") ?? true,
                                                 recordOpener: try params.string("pane") != nil,
                                                 tabs: try params.bool("tab"), reuse: try params.bool("reuse") ?? false,
                                                 profile: profile))
            }
        case "browser.profile":
            // `profile` absent: just reports; "": back to the shared data.
            return try withCreatedProfile(params) { change in
                try .from(controller.browserProfile(paneID: try params.string("pane"), change: change,
                                                    openedBy: try params.string("openedBy")))
            }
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
    /// data (`.some(nil)`); a name → that profile; `temporary` → new temporary data; `newProfile: false` refuses a name no
    /// profile has (#1331).
    private func profileChange(_ params: Params) throws -> String?? {
        try BrowserProfile.requested(try params.string("profile"), temporary: try params.bool("temporary") ?? false,
                                     newProfile: try params.bool("newProfile"), isKnown: BrowserProfiles.names.contains)
    }

    /// `call` with the profile asked for; its answer says when that made a new profile (`createdProfile`: its name).
    private func withCreatedProfile(_ params: Params, _ call: (String??) throws -> JSONValue) throws -> JSONValue {
        let change = try profileChange(params)
        let before = BrowserProfiles.names
        let result = try call(change)
        guard case .some(.some(let name)) = change, !before.contains(name), BrowserProfiles.names.contains(name),
              case .object(var object) = result else { return result }
        object["createdProfile"] = .string(name)
        return .object(object)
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

    /// An integer that may be negative (`debug.chat`'s `find_next`: negative presses ⇧⌘G).
    func signedInt(_ key: String) throws -> Int? {
        switch value?[key] {
        case nil, .null?: return nil
        case .number(let number)? where number == number.rounded() && abs(number) < 1e9: return Int(number)
        default: throw RPCError.invalidParams("\(key) must be an integer")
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
