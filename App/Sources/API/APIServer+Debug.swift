import AppKit
import Combine
import WebKit
import CmdsCore
import GhosttyKit

#if DEBUG
/// The DEBUG-only `debug.*` methods: hooks for tests that drive the app without UI scripting (testing.md).
extension APIServer {
    private func closeConfirmDebug(_ params: Params) throws -> JSONValue {
        guard let delegate = NSApp.delegate as? AppDelegate, let window = delegate.windowController.window else {
            throw RPCError.invalidParams("no main window")
        }
        switch try params.string("action") ?? "state" {
        case "state": break
        case "pane": delegate.router.closePane(nil)
        case "workspace": delegate.router.closeWorkspace(nil)
        case "answer":
            guard let sheet = window.attachedSheet else { throw RPCError.invalidParams("no question is shown") }
            let button = try params.int("button") ?? 0
            window.endSheet(sheet, returnCode: NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + button))
        default: throw RPCError.invalidParams("action must be state, pane, workspace or answer")
        }
        func texts(_ view: NSView) -> [String] {
            ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(texts)
        }
        let panes = controller.workspaces.flatMap(\.orderedPanes).map { pane in
            JSONValue.object(["id": .string(pane.id), "busy": .bool(pane.closingEndsWork)])
        }
        return .object([
            "sheet": window.attachedSheet?.contentView.map { .array(texts($0).filter { !$0.isEmpty }.map(JSONValue.string)) } ?? .null,
            "panes": .array(panes),
            "workspaces": .number(Double(controller.workspaces.count)),
            "quit": .array(delegate.quitEnds().map(JSONValue.string)),
        ])
    }

    /// Handles `method` if it is one of them; false otherwise.
    func handleDebug(_ method: String, id: Int, params: Params, connection: SocketConnection) throws -> Bool {
        switch method {
        case "debug.preview_player":
            // Tests only (#568): start a preview pane's video (`play: true`) and report whether it plays.
            guard let preview = controller.pane(id: try params.required("pane"))?.preview else {
                throw RPCError.invalidParams("not a preview pane")
            }
            if try params.bool("play") == true { preview.debugPlayVideo() }
            connection.reply(id: id, result: ["rate": .number(Double(preview.debugVideoRate))])
        case "debug.preview_find":
            // Tests only (#1374): Find in a preview pane, with `text` and the selection `location`, `length` typed first.
            guard let preview = controller.pane(id: try params.required("pane"))?.preview else {
                throw RPCError.invalidParams("not a preview pane")
            }
            let selection = NSRange(location: try params.int("location") ?? 0, length: try params.int("length") ?? 0)
            connection.reply(id: id, result: .object(["field": preview.debugFind(try params.string("text"), selection: selection)]))
        case "debug.changes_since_prompt":
            // Tests only: Workspace › Show Changes Since the Last Prompt (#1366), with the reason it gives when it cannot.
            let workspace = try params.required("workspace")
            Task { @MainActor in
                await respond(id, to: connection) {
                    do {
                        let shown = try await self.controller.showChanges(workspaceID: workspace, .lastPrompt)
                        return ["pane": .string(shown.pane.id), "path": .string(shown.path)]
                    } catch { return ["reason": .string(worktreeErrorText(error))] }
                }
            }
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
                return true
            }
            // `imageZoom` (#919): "bigger" / "smaller" / "actual" as the View menu, "double" as a double-click on the
            // picture; the reply adds the picture's magnification.
            let imageZoom = try params.string("imageZoom")
            if let imageZoom { preview.debugZoomImage(imageZoom) }
            // `pressNotice` (#919): presses the button of the line under the header (a stopped live view's Resume).
            let pressed = try params.bool("pressNotice") == true ? preview.noticeBar.debugPress() : nil
            // `find` (#1367): opens the find bar as ⌘F and types the text; `next: true` / `false` goes on, `closeFind` is Esc.
            if let text = try params.string("find") {
                preview.openFind()
                preview.pageFind.bar?.field.stringValue = text
                preview.pageFind.changed()
            }
            if let next = try params.bool("next") { preview.pageFind.navigate(forward: next) }
            if try params.bool("closeFind") == true { preview.pageFind.close() }
            // `dark`: the pane in the dark appearance (pages follow it through prefers-color-scheme), then back.
            let dark = try params.bool("dark")
            Task { @MainActor in
                let before = preview.appearance
                if let dark { preview.appearance = NSAppearance(named: dark ? .darkAqua : .aqua) }
                if dark != nil { try? await Task.sleep(nanoseconds: 400_000_000) }
                await respond(id, to: connection) {
                    var result: [String: JSONValue] = [
                        "png_base64": .string(try await preview.debugSnapshot().base64EncodedString()),
                        "loads": .number(Double(preview.debugLoadCount))]
                    if let notice = preview.noticeBar.text { result["notice"] = .string(notice) }
                    if let pressed { result["pressed"] = .bool(pressed) }
                    if let bar = preview.pageFind.bar {
                        result["find"] = .object(["text": .string(bar.field.stringValue), "status": .string(bar.countLabel.stringValue), "keyboard": .bool(bar.fieldHasKeyboard)])
                    }
                    if let zoom = preview.debugImageMagnification {
                        result["magnification"] = .number(Double(zoom.magnification))
                        result["fits"] = .bool(zoom.fits)
                    }
                    return .object(result)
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
                return true
            }
            if let sheet = try params.string("sheet") {
                // The table editor: its state, or (`sheet` a JSON object of changes) changes typed in and Save.
                let changes = sheet == "state" ? nil : (try? JSONSerialization.jsonObject(with: Data(sheet.utf8))) as? [String: String]
                let state = ERTableEditor.debugState(apply: changes)
                connection.reply(id: id, result: .object(state.mapValues { .string($0) }))
                return true
            }
            if let js = try params.string("js") {
                Task { @MainActor in
                    let result = await preview.debugEREval(js)
                    connection.reply(id: id, result: ["result": .string(result)])
                }
                return true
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
        case "debug.mail":
            guard CmdsEnv.supportDirectoryOverride() != nil else { throw RPCError.methodNotFound("debug.mail") }
            let values = try ["action", "name", "address", "user", "password", "imap", "smtp", "starttls", "certificate", "uid", "to", "subject", "text", "file"]
                .reduce(into: [String: String]()) { $0[$1] = try params.string($1) }
            Task { @MainActor in
                await respond(id, to: connection) { try await MailDebug.run(values) }
            }
        case "debug.mail_pane":
            // Tests only (#1444), an isolated instance alone: what the pane `pane` shows, after one action of a person: `open` (a row's number), `back`,
            // `pictures`, `folder` (its name), `search`, `older`, `refresh`, `mailto` (a link); of the composer (#1445) `write` (the text; `answer`, `to`, `subject`), `type`
            // (more text), `slowfile` (attaches one that takes so many seconds to read), `send`, `undosend`, `close`, `resume`.
            guard CmdsEnv.supportDirectoryOverride() != nil else { throw RPCError.methodNotFound("debug.mail_pane") }
            guard let model = try controller.resolvePane(try params.required("pane")).mail?.model else { throw RPCError.invalidParams("not a mail pane") }
            let actions = try ["open", "back", "pictures", "folder", "search", "older", "refresh", "account", "on", "move", "mark", "unmark", "undomove", "mailto", "write", "answer", "to", "subject", "type", "slowfile", "send", "toserver", "undosend", "close", "resume", "ask", "hand", "noask"].reduce(into: [String: String]()) { $0[$1] = try params.string($1) }
            connection.reply(id: id, result: MailDebug.pane(model, actions))
        case "debug.standing_sign_in":
            // Tests only (#1342), an isolated instance alone: `allow` (`pane`: the key button's Confirm Password Without Asking…), `add` (`page`, `username`, `password`, `profile`, `workspace`, `outside`, `button`) as if a
            // person had allowed it, for a made-up site on this Mac; `resume`; `remove`; always the entries' states.
            guard CmdsEnv.supportDirectoryOverride() != nil else { throw RPCError.methodNotFound("debug.standing_sign_in") }
            StandingSignIn.testsAllowLoopback = true
            let action = try params.string("action") ?? "state"
            if action == "add" {
                guard let page = URL(string: try params.required("page")), let site = PasswordSite(url: page),
                      let store = BrowserProfiles.storeID(of: try params.required("profile")) else { throw RPCError.invalidParams("page or profile") }
                let user: String = try params.required("username"), workspace = try controller.resolveWorkspace(try params.required("workspace"))
                workspace.standingSignInID = workspace.standingSignInID ?? UUID().uuidString
                guard let captured = CapturedPassword(site: site, username: user, password: try params.required("password")), BrowserPasswordStore.save(captured),
                      let entry = StandingSignIn(page: page, username: user, profile: store, workspaces: [workspace.standingSignInID ?? ""],
                                                 outsideTerminals: try params.bool("outside") ?? false, title: "", button: try params.string("button"), route: .init(page: page.path, sendsTo: page.path)),
                      StandingSignIns.shared.add(entry) else { throw RPCError.invalidParams("not taken") }
            } else if action == "allow" {
                try controller.resolvePane(try params.string("pane")).browser?.allowStandingSignIn()
            } else if action == "answer", let sheet = controller.window?.attachedSheet {
                // `ok`, `outside`: what the person would press in the question; it answers with its words.
                func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
                let all = sheet.contentView.map(views) ?? []
                if try params.bool("outside") ?? false { (all.first { $0.accessibilityIdentifier() == "cmds.standingSignIn.outside" } as? NSButton)?.state = .on }
                controller.window?.endSheet(sheet, returnCode: try params.bool("ok") ?? false ? .alertFirstButtonReturn : .alertSecondButtonReturn)
                connection.reply(id: id, result: .array(all.compactMap { ($0 as? NSTextField)?.stringValue }.filter { !$0.isEmpty }.map(JSONValue.string)))
                return true
            } else if let entry = StandingSignIns.shared.entries.first {
                if action == "resume" { _ = StandingSignIns.shared.resume(entry.id) }
                if action == "remove" { _ = StandingSignIns.shared.remove(entry.id) }
            }
            connection.reply(id: id, result: .array(StandingSignIns.shared.entries.map { .string("\($0.site.origin) \($0.state) genuine=\(StandingSignIns.isGenuine($0) == true) done=\($0.lastDone != nil) unsure=\($0.lastUnsure != nil) outside=\($0.outsideTerminals)") }))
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
                return true
            case "add", "edit":
                let old = try record("site", "username")
                let new = action == "edit" ? try record(params.string("newSite") == nil ? "site" : "newSite",
                                                        params.string("newUsername") == nil ? "username" : "newUsername")
                    : old
                let ok = BrowserPasswordStore.update(BrowserPasswordStore.Entry(site: old.site, username: old.username), to: new)
                NotificationCenter.default.post(name: BrowserPane.passwordsDidChange, object: nil)
                connection.reply(id: id, result: .object(["ok": .bool(ok)]))
                return true
            case "import":
                let parsed = try PasswordCSV.parse(try params.required("csv"))
                let plan = BrowserPasswordStore.classify(parsed.records)
                let saved = BrowserPasswordStore.save(plan.new + (try params.bool("replace") == true ? plan.changed : []))
                NotificationCenter.default.post(name: BrowserPane.passwordsDidChange, object: nil)
                connection.reply(id: id, result: .object(["saved": .number(Double(saved)), "changed": .number(Double(plan.changed.count)),
                                                          "same": .number(Double(plan.same)), "skipped": .number(Double(parsed.skipped))]))
                return true
            case "export":
                let count = try BrowserPasswordsWindowController.export(to: URL(fileURLWithPath: try params.required("path")))
                connection.reply(id: id, result: .object(["count": .number(Double(count))]))
                return true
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
            browser.debugEdit(try params.string("editField"), text: try params.string("editText") ?? "",
                              selection: NSRange(location: try params.int("editLocation") ?? 0, length: try params.int("editLength") ?? 0))
            // `customUserAgent`: Develop › User Agent › Custom…, the text typed and OK pressed (#627).
            if let agent = try params.string("customUserAgent") { browser.debugCustomUserAgent(agent) }
            var state = browser.debugState(answer: answer, text: text)
            if case .object(var object) = state {
                object["loadError"] = loadError
                object["find"] = browser.debugFind
                object["field"] = browser.debugEditedField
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
        case "debug.recovery":
            // The recovery rule's view (#904): whether it is on, each pane's error record, the lines it queued.
            connection.reply(id: id, result: .object(controller.recovery.debugState()))
        case "debug.stall":
            // Tests only: the stall notice looks at the panes now instead of at its next minute.
            controller.stallNotice.check()
            connection.reply(id: id, result: try .from(controller.stallNotice.status()))
        case "debug.input_box_notice":
            // Tests only: the bar about a missing input box in `pane` (#1320). `dismiss`: its button; `width`: the same bar
            // drawn off screen that wide (`dark`: in the dark appearance).
            guard let pane = controller.pane(id: try params.required("pane")) else { throw RPCError.notFound("no such pane") }
            let bar = pane.container.banner as? InputBoxWaitBannerView
            var png: Data?
            if let bar, let width = try params.int("width") {
                let copy = InputBoxWaitBannerView(text: bar.text)
                copy.widthAnchor.constraint(equalToConstant: CGFloat(width)).isActive = true
                png = OffscreenSnapshot.png(of: copy, dark: try params.bool("dark") ?? false)
            }
            if try params.bool("dismiss") == true { bar?.onDismiss?() }
            connection.reply(id: id, result: ["text": bar.map { .string($0.text) } ?? .null,
                                              "png": png.map { .string($0.base64EncodedString()) } ?? .null])
        case "debug.shared_signin_site":
            // Tests only: a local site (`domain`) whose cookie `cookie` counts as signed in, like X's auth_token.
            BrowserPane.testSites = [SharedSignIn.Site(name: try params.required("name"), domains: [try params.required("domain")],
                                                       cookies: [try params.required("cookie")])]
            connection.reply(id: id, result: [:])
        case "debug.browser_notice":
            // Tests only: the notice a browser pane shows (its text), and with `move` its "Use This Workspace's Profile".
            let browser = try controller.browser(paneID: try params.required("pane"))
            if try params.bool("move") == true { browser.onUseWorkspaceProfile?() }
            // `switch`: "Switch Profile" of the notice shown, as a click (#1314).
            if try params.bool("switch") == true { browser.debugMoveNotice() }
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
        case "debug.carry_on":
            // Tests only (#1434), an isolated instance alone: `press`: "Carry On Anew…" in the pane's bar, as a click. The sheet's texts; `text` types into
            // it, `start` clicks Start, `cancel` Cancel.
            guard CmdsEnv.supportDirectoryOverride() != nil else { throw RPCError.methodNotFound("debug.carry_on") }
            let pane = try controller.resolvePane(try params.required("pane"))
            if try params.bool("press") ?? false { controller.openCarryOn(pane) }
            let sheet = controller.window?.attachedSheet?.windowController as? SessionHandoverController
            if let text = try params.string("text") { sheet?.debugType(text) }
            if try params.bool("start") ?? false { sheet?.debugClick(start: true) }
            if try params.bool("cancel") ?? false { sheet?.debugClick(start: false) }
            connection.reply(id: id, result: ["sheet": sheet.map { .array($0.debugTexts.map(JSONValue.string)) } ?? .null,
                                              "offers": .bool(pane.accountSwitch.map(controller.canCarryOn) ?? false)])
        case "debug.account_continue":
            // Tests only: a press on the button of a limit's notification that named `account` (none: one of an older
            // cmds). `to`: the account the pane's offer or switch names after it. `press` false: only that (#1385).
            // `declined`: first, the pane's offer becomes the one after Exit at Claude Code's account question.
            let pane = try controller.resolvePane(try params.required("pane"))
            let named = try params.string("account")
            if try params.bool("declined") ?? false { pane.accountSwitch?.phase = .offered(problem: .resumeDeclined) }
            // `quitting`: first, the switch is quitting Claude Code (#1389).
            if try params.bool("quitting") ?? false { pane.accountSwitch?.phase = .quitting }
            if try params.bool("press") ?? true { controller.continueAccountSwitch(pane, named: named) }
            var problem: AccountSwitchProblem?
            if case .offered(let why)? = pane.accountSwitch?.phase { problem = why }
            connection.reply(id: id, result: ["to": pane.accountSwitch?.to.map(JSONValue.string) ?? .null,
                                              "switching": .bool(pane.accountSwitch?.isBusy == true),
                                              "problem": (problem?.english).map(JSONValue.string) ?? .null])
        case "debug.notification_click":
            // Tests only: what a click on a notification about `pane` shows, without bringing cmds forward: the pane, or
            // a sheet that says why not (#1389), closed again here unless `keep`.
            let delegate = NSApp.delegate as? AppDelegate
            delegate?.showPane(ofNotification: try params.required("pane"))
            let sheet = controller.window?.attachedSheet
            func texts(_ view: NSView) -> [String] {
                ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(texts)
            }
            let told = sheet?.contentView.map(texts) ?? []
            if let sheet, try params.bool("keep") != true { controller.window?.endSheet(sheet) }
            connection.reply(id: id, result: ["told": .array(told.map(JSONValue.string)),
                                              "pane": controller.focusedPane.map { .string($0.id) } ?? .null])
        case "debug.paste_check":
            // Tests only: whether Paste is possible where the keyboard is, asked as macOS does for its menus and shortcuts, and
            // how long the answer took; `paste`: pastes there. With CMDS_TEST_PASTEBOARD, never from the clipboard.
            guard NSPasteboard.forPaste.name != .general else { throw RPCError.invalidParams("start it with CMDS_TEST_PASTEBOARD") }
            guard let view = controller.window?.firstResponder as? NSView else { throw RPCError.invalidParams("the keyboard is in no view") }
            let action = #selector(NSText.paste(_:)), start = ContinuousClock.now
            var isPossible: Bool?
            if try params.bool("paste") ?? false {
                // Any other view pastes from the clipboard itself.
                guard view is GhosttySurfaceView || view is VTTerminalView || view is ComposerTextView || view is FilesTableView else {
                    throw RPCError.invalidParams("this view does not paste from the private pasteboard")
                }
                NSApp.sendAction(action, to: view, from: nil)
            } else {
                let item = NSMenuItem(title: "Paste", action: action, keyEquivalent: "v")
                isPossible = (view as? NSMenuItemValidation)?.validateMenuItem(item)
                    ?? (view as? NSUserInterfaceValidations)?.validateUserInterfaceItem(item)
            }
            let took = (ContinuousClock.now - start) / .milliseconds(1)
            connection.reply(id: id, result: ["view": .string(String(describing: type(of: view))), "ms": .number(took),
                                              "possible": isPossible.map(JSONValue.bool) ?? .null])
        case "debug.block_main":
            // Tests only: holds the main thread for `seconds` (at most 120), as a hang would (HangWatchdog).
            guard case .number(let seconds)? = params.value?["seconds"], seconds > 0, seconds <= 120 else {
                throw RPCError.invalidParams("seconds must be more than 0, at most 120")
            }
            connection.reply(id: id, result: [:])
            // `dialog`: as a dialog opened from a block of the main queue does, the run loop goes round in it.
            let dialog = try params.bool("dialog") ?? false
            DispatchQueue.main.async {
                guard dialog else { return Thread.sleep(forTimeInterval: seconds) }
                let end = Date(timeIntervalSinceNow: seconds)
                while Date() < end { RunLoop.main.run(mode: .modalPanel, before: end) }
            }
        case "debug.drop_agent_usage":
            // Tests only: the pane's agent usage goes as when a report without a pid gets too old
            // (`unwatchedAgentTimeout`): the agent may still run, the pane still remembers its session.
            let pane = try controller.resolvePane(try params.required("pane"))
            pane.agentUsage = nil
            pane.agentSource = nil
            pane.agentSignals.hasUsage = false
            connection.reply(id: id, result: ["session": pane.agentSession.map { .string($0.sessionID) } ?? .null])
        case "debug.codex_hooks":
            // Tests only (#1162): Codex hook events waiting for their pane, the panes the last scan saw running Codex
            // (folder, start of their Codex as seconds since 1970) and the panes Codex services (app-server daemon)
            // were started from.
            let panes: [JSONValue] = controller.codexPanes.values.sorted { $0.paneID < $1.paneID }.map { pane in
                .object(["pane": .string(pane.paneID), "cwd": pane.cwd.map(JSONValue.string) ?? .null,
                         "started": pane.started.map { .number($0.timeIntervalSince1970) } ?? .null])
            }
            connection.reply(id: id, result: ["parked": .number(Double(controller.codexHookParking.parked.count)),
                                              "panes": .array(panes),
                                              "servicePanes": .array(controller.codexServicePanes.sorted()
                                                                        .map(JSONValue.string))])
        case "debug.schedule_run_now_notice":
            // Tests only: the missed notification's Run Now, as AppDelegate does it.
            controller.scheduleRunner.runFromMissedNotice(id: try params.required("id"))
            connection.reply(id: id, result: [:])
        case "debug.recent_sessions":
            // Tests only: File › Recent Agent Sessions' items, and `open` (index) as choosing one does.
            connection.reply(id: id, result: RecentAgentSessionsMenu(controller: controller).debugPerform(params.value))
        case "debug.local_agent":
            // Tests only (#1121): `open` runs File › New Agent on Local Model…; the sheet's choices and texts (or what
            // was said instead), `agent`/`model`/`folder` set, `answer` (0 Start, 1 Cancel) presses a button.
            if try params.bool("open") == true { controller.newAgentOnLocalModel() }
            let local = controller.workspaces.flatMap(\.orderedPanes).compactMap { pane -> JSONValue? in
                guard let local = pane.localModel else { return nil }
                return .object(["pane": .string(pane.id), "model": .string(local.launch.model),
                                "agent": .string(local.launch.agent.rawValue),
                                "cost": pane.agentUsage?.costUSD.map(JSONValue.number) ?? .null,
                                "limits": .number(Double(pane.agentUsage?.limits.count ?? 0))])
            }
            var state = LocalAgentSheet.debugState(pick: try params.string("agent"), model: try params.string("model"),
                                                   folder: try params.string("folder"), answer: try params.int("answer"),
                                                   window: controller.window)
            if case .object(var fields) = state {
                // `png`: the sheet's choices drawn off screen (its accessory view, over the sheet's background
                // colour: the alert's own material does not draw this way), to check both appearances.
                if let path = try params.string("png"), let view = LocalAgentSheet.current?.alert.accessoryView,
                   let drawn = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.effectiveAppearance.performAsCurrentDrawingAppearance {
                        NSGraphicsContext.saveGraphicsState()
                        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: drawn)
                        NSColor.windowBackgroundColor.setFill()
                        NSRect(x: 0, y: 0, width: drawn.pixelsWide, height: drawn.pixelsHigh).fill()
                        NSGraphicsContext.restoreGraphicsState()
                    }
                    view.cacheDisplay(in: view.bounds, to: drawn)
                    try drawn.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    fields["png"] = .string(path)
                }
                fields["local_panes"] = .array(local)
                fields["queue"] = .array(controller.paneQueue.queue.items.filter { $0.from == AppController.localModelLaunchSource }
                    .map { .string($0.text) })
                state = .object(fields)
            }
            connection.reply(id: id, result: state)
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
        case "debug.close_confirm":
            // Tests only (#919): run ⌘W / ⌘⇧W through the menu commands, read and answer the question they show, and
            // the list the quit question would show. `action`: state (default), pane, workspace, answer (`button`).
            connection.reply(id: id, result: try closeConfirmDebug(params))
        case "debug.divider":
            // Tests only (#919): Pane › Move Divider for `direction`, `press` to run it.
            guard let delegate = NSApp.delegate as? AppDelegate else { throw RPCError.invalidParams("no app delegate") }
            connection.reply(id: id, result: try delegate.router.debugDivider(try params.required("direction"),
                                                                              press: try params.bool("press") ?? false))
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
            let later = try params.bool("later") ?? false // Show Later (#1280)
            let snapshot = try params.bool("snapshot") ?? false, dark = try params.bool("dark") ?? false
            // Snapshot options: `width` (pt, default 700), `top` (scrolled to the top, not the bottom), `copy`
            // (each text's selection copied through its field editor, as ⌘C does, onto a private pasteboard).
            let width = try params.int("width"), top = try params.bool("top") ?? false
            let copyTexts = try params.bool("copy") ?? false, showAll = try params.bool("show_all") ?? false
            let textSize = try params.string("text_size") // "bigger" / "smaller" / "actual", as ⌘+ / ⌘− / ⌘0
            // `find`: text typed into the chat's find bar (opened as ⌘F does); `find_next`: ⌘G presses (negative: ⇧⌘G).
            let findText = try params.string("find"), findNext = try params.signedInt("find_next") ?? 0
            // `keys`: "esc" / "up" / "down" / "tab" / "pageup" / "pagedown" / "home" / "end" / "1"…"9" pressed in the chat's window, through NSApp.sendEvent (monitors, the
            // first responder's key handling), one after another; also "space", "shift-space", "left", "right", "cmd-a", letters "a"…"z",
            // and "select" (not a key: the last text's first 4 characters selected, as a drag does, #1028).
            let keys = try params.string("keys")
            // `copy_buttons`: every copy button pressed (into a private pasteboard); `hover`: the snapshot as with
            // the pointer over every message (its copy buttons shown).
            let copyButtons = try params.bool("copy_buttons") ?? false, hover = try params.bool("hover") ?? false
            // `export`: the conversation's Markdown written to this path, as Export Chat does.
            let exportPath = try params.string("export")
            // `context_menu`: a right-click on the shown message at this index of the shown ones (the view's menu, as
            // the click gets it); returns its titles and, with `context_pick` (a title), what that item copied
            // (into a private pasteboard).
            let contextMenu = try params.int("context_menu"), contextPick = try params.string("context_pick")
            // `paste_files` (paths) or `paste_png` (base64): pasted from a private pasteboard, never the clipboard.
            let pasteFiles = try params.stringArray("paste_files"), pastePNG = try params.string("paste_png")
            Task { @MainActor in
                await respond(id, to: connection) {
                    try await self.controller.debugChat(paneID: paneID, show: show, clickTool: clickTool, earlier: earlier, later: later,
                                                        type: type, send: send, pick: pick, stop: stop,
                                                        snapshot: snapshot, dark: dark,
                                                        pasteFiles: pasteFiles, pastePNG: pastePNG,
                                                        width: width, top: top, copyTexts: copyTexts, showAll: showAll, textSize: textSize,
                                                        findText: findText, findNext: findNext, keys: keys,
                                                        copyButtons: copyButtons, hover: hover, exportPath: exportPath,
                                                        contextMenu: contextMenu, contextPick: contextPick)
                }
            }
        case "debug.menubar_animation":
            // Tests only: the menu bar item's spinner and pulse; `action` sleep/wake/resign/activate/lock/unlock/saver/
            // saverStop (#638), front/back/menu/auto (the pace), open/close (the menu's own calls without showing it,
            // #1236) and compare with `dir` (the cached frames, #1157).
            guard let item = MenuBarStatusItem.shared else { throw RPCError.invalidParams("no menu bar item") }
            connection.reply(id: id, result: item.debugAnimation(try params.string("action"), dir: try params.string("dir")))
        case "debug.menubar_reply":
            // Tests only: the menu bar's reply panel (MenuBarReplyPanel+Debug.swift, #213).
            connection.reply(id: id, result: try MenuBarReplyPanel.debugPerform(params.value, controller: controller))
        case "debug.assistant":
            // Tests only: the voice assistant with text instead of the microphone (AssistantController+Debug.swift, #243).
            guard #available(macOS 26.0, *), let assistant = AssistantController.shared else {
                throw RPCError.invalidParams("the assistant needs macOS 26")
            }
            connection.reply(id: id, result: try assistant.debugPerform(params.value))
        case "debug.console":
            // Tests only (#1118): shows or hides the console at the right of the main window (`show`; omitted: as it
            // is) and gives whether it is shown, its width and, with `png`, the console drawn. `tab`: "overview" or
            // "chat"; `pane`: the agent pane the chat talks to; `type`/`send`: text into its message box and Return;
            // `pick`: an option of the question it shows, as its button; `dark`: false draws `png` in the Light appearance.
            // The overview's workspaces (#1152; `tab: "workspaces"`, the tab of before, selects the overview):
            // `ws_do` (go, group, ungroup, new_group, rename, close, start, talk, show_pane, stop, reopen) on the
            // workspace `ws`, the agent pane `ws_pane` or the closed workspace `ws_closed` (reopen; omitted: the
            // newest, as the menu), with `ws_group` / `ws_command`; `dismiss_sheet` cancels the sheet an action opened
            // (after saying it opened). The workspaces come back as `workspaces` and `closed` while the overview
            // shows.
            // Timeline tab: `tl_add` logs turns for open panes, `tl_open` begins one under way, `tl_span` picks the span,
            // `tl_select` a turn (as a click on its bar); `timeline` gives what it shows.
            // Chat with a local model (#1121): `llm_pick` a model of the menu (the console read first), `llm_send` text to
            // it, `llm_stop` / `llm_new` as their buttons, `llm_draft` text into its box and `llm_key` ("return", "option-return") typed; `chat.local` gives the conversation.
            guard let window = controller.window?.windowController as? MainWindowController else {
                throw RPCError.notFound("no main window")
            }
            // `window_width`: the main window's width first; `console_width`: its edge dragged to that width after.
            let show = try params.bool("show"), png = try params.bool("png") ?? false, tab = try params.string("tab")
            let pane = try params.string("pane"), type = try params.string("type"), send = try params.bool("send") ?? false
            let windowWidth = try params.double("window_width"), consoleWidth = try params.double("console_width")
            let pick = try params.int("pick"), dark = try params.bool("dark") ?? true
            let choose = try params.string("choose"), showPane = try params.bool("show_pane") ?? false
            let escape = try params.bool("escape") ?? false
            let workspaceAction = MainWindowController.DebugWorkspaceAction(
                action: try params.string("ws_do"), workspace: try params.string("ws"), pane: try params.string("ws_pane"),
                group: try params.string("ws_group"), command: try params.string("ws_command"),
                dismissSheet: try params.bool("dismiss_sheet") ?? false, closed: try params.int("ws_closed"))
            let timeline = MainWindowController.DebugTimeline(add: params.value?["tl_add"], open: try params.string("tl_open"),
                                                              span: try params.string("tl_span"), select: try params.string("tl_select"))
            let llmPick = try params.string("llm_pick"), llmSend = try params.string("llm_send")
            let llmStop = try params.bool("llm_stop") ?? false, llmNew = try params.bool("llm_new") ?? false
            let llmKey = try params.string("llm_key"), llmDraft = try params.string("llm_draft")
            let local = llmPick != nil || llmSend != nil || llmStop || llmNew || llmKey != nil || llmDraft != nil
                ? MainWindowController.DebugLocal(pick: llmPick, send: llmSend, stop: llmStop, new: llmNew, key: llmKey,
                                                  draft: llmDraft) : nil
            Task { @MainActor in
                await respond(id, to: connection) {
                    .object(try await window.debugConsole(show: show, png: png, windowWidth: windowWidth, consoleWidth: consoleWidth,
                                                          tab: tab, pane: pane, type: type, send: send, pick: pick, dark: dark,
                                                          choose: choose, showPane: showPane, escape: escape,
                                                          workspaceAction: workspaceAction, timeline: timeline, local: local))
                }
            }
        case "debug.sidebar_width":
            // Tests only: the sidebar's width after moving its divider to `width` (omitted: as it is), the
            // narrowest its content allows and its limits.
            guard let window = controller.window?.windowController as? MainWindowController else {
                throw RPCError.notFound("no main window")
            }
            connection.reply(id: id, result: .object(window.debugSidebarWidth(set: try params.double("width")).mapValues { .number($0) }))
        case "debug.sidebar_filter":
            // Tests only: `key` in the sidebar's filter (begin, return, escape), `text` typed into it ("" clears it), as a
            // person does; who has the keyboard now (#1385).
            guard let sidebar = (controller.window?.windowController as? MainWindowController)?.sidebar else {
                throw RPCError.notFound("no main window")
            }
            if let key = try params.string("key") { sidebar.debugFilterKey(key) }
            if let text = try params.string("text") { sidebar.debugFilter(text) }
            let responder = sidebar.view.window?.firstResponder as? NSView
            let pane = controller.focusedPane.flatMap { responder?.isDescendant(of: $0.container) == true ? $0.id : nil }
            connection.reply(id: id, result: ["rows": .array(sidebar.visibleWorkspaceIDs.map(JSONValue.string)),
                                              "typing": .bool(sidebar.filterHasKeyboard),
                                              "pane": pane.map(JSONValue.string) ?? .null])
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
        case "debug.vt_replay":
            // Tests only (#1047 corpus): output bytes replayed into an off-screen libghostty surface; returns its
            // screen as the corpus's libghostty.json holds it. `parts`: absolute paths of raw output files, `sizes`:
            // columns and rows for each part (the surface takes that size before the part is written).
            let parts = try params.strings("parts") ?? []
            let sizes = (try params.numbers("sizes") ?? []).map { Int(exactly: $0) }
            guard !parts.isEmpty, sizes.count == parts.count * 2,
                  sizes.allSatisfy({ $0.map { (1...4096).contains($0) } ?? false }) else {
                throw RPCError.invalidParams("parts: one file per part; sizes: whole columns and rows (1-4096) per part")
            }
            let grid = sizes.compactMap { $0 }
            Task { @MainActor in
                await respond(id, to: connection) {
                    try await VTReplay.run(parts: parts, sizes: stride(from: 0, to: grid.count, by: 2).map {
                        (columns: grid[$0], rows: grid[$0 + 1])
                    })
                }
            }
        case "debug.perf":
            // Tests only (#689): section times and main-thread busy time since the last reset; `reset` starts again.
            PerfProbe.startMainObserver()
            connection.reply(id: id, result: try .from(PerfProbe.report(reset: try params.bool("reset") ?? false)))
        case "debug.terminal_key":
            // Tests only (#919): a key press in a terminal pane through its view's own `keyDown` (`key`: "return",
            // "tab", "up", "down", "left", "right", "home", "end", "pageup", "pagedown" or one character, with `mods`; with
            // `release` also let go; none: only report). Returns whether the SSH no-answer bar is up. `compose` (#1305): what
            // an input method would hold (""; ends it), `commit`: what it would insert.
            guard let pane = controller.pane(id: try params.required("pane")), let terminal = pane.terminal else {
                throw RPCError.invalidParams("not a terminal pane")
            }
            if let client = terminal.view as? NSTextInputClient {
                let none = NSRange(location: NSNotFound, length: 0)
                if let held = try params.string("compose") {
                    if held.isEmpty { client.unmarkText() } else {
                        client.setMarkedText(held, selectedRange: NSRange(location: (held as NSString).length, length: 0), replacementRange: none)
                    }
                }
                if let text = try params.string("commit") { client.insertText(text, replacementRange: none) }
            }
            if let key = try params.string("key"), let window = terminal.view.window {
                let function = { (scalar: Int) in String(Character(UnicodeScalar(scalar)!)) }
                let (code, text): (UInt16, String) = switch key {
                case "return": (36, "\r")
                case "tab": (48, "\t")
                // #1047: the viewport keys.
                case "up": (126, function(NSUpArrowFunctionKey))
                case "down": (125, function(NSDownArrowFunctionKey))
                case "left": (123, function(NSLeftArrowFunctionKey))
                case "right": (124, function(NSRightArrowFunctionKey))
                case "home": (115, function(NSHomeFunctionKey))
                case "end": (119, function(NSEndFunctionKey))
                case "pageup": (116, function(NSPageUpFunctionKey))
                case "pagedown": (121, function(NSPageDownFunctionKey))
                case "j": (38, "j")
                case "x": (7, "x")
                default: (0, key)
                }
                // `mods`: "cmd", "shift", "ctrl", "alt", joined with "+".
                var flags: NSEvent.ModifierFlags = []
                for mod in (try params.string("mods") ?? "").split(separator: "+") {
                    switch mod {
                    case "cmd": flags.insert(.command)
                    case "shift": flags.insert(.shift)
                    case "ctrl": flags.insert(.control)
                    case "alt": flags.insert(.option)
                    default: throw RPCError.invalidParams("mods: cmd, shift, ctrl or alt joined with +")
                    }
                }
                let releases = try params.bool("release") == true
                for type in releases ? [NSEvent.EventType.keyDown, .keyUp] : [.keyDown] {
                    guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                       windowNumber: window.windowNumber, context: nil,
                                                       // As macOS sends it: Ctrl-X carries the control character.
                                                       characters: flags.contains(.control) && text.count == 1 && text.first!.isLetter
                                                           ? String(UnicodeScalar(text.uppercased().utf8.first! & 0x1F)) : text,
                                                       charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) else { continue }
                    if type == .keyDown { terminal.view.keyDown(with: event) } else { terminal.view.keyUp(with: event) }
                }
            }
            // `reconnect`: presses the bar's Reconnect.
            if try params.bool("reconnect") == true { (pane.container.banner as? SSHNoAnswerBannerView)?.onReconnect?() }
            connection.reply(id: id, result: .object(["noAnswerBar": .bool(pane.container.banner is SSHNoAnswerBannerView),
                                                      "watching": .bool(pane.sshAnswer.since != nil),
                                                      "composing": .bool((terminal.view as? NSTextInputClient)?.hasMarkedText() == true)]))
        case "debug.terminal_latency":
            // Tests only (#1047): types `count` characters into a terminal of either engine, `gap_ms` apart, and answers
            // the milliseconds from each `keyDown` to the first image with other pixels on the view's layer. The
            // program must echo, and nothing else may change the screen (no blinking cursor).
            guard let pane = controller.pane(id: try params.required("pane")), let terminal = pane.terminal,
                  let window = terminal.view.window else { throw RPCError.invalidParams("not a terminal pane") }
            let count = try params.int("count") ?? 50, gap = try params.int("gap_ms") ?? 100
            Task { @MainActor in
                await respond(id, to: connection) {
                    var times: [JSONValue] = [], missed = 0
                    for i in 0..<count {
                        try await Task.sleep(for: .milliseconds(gap))
                        let before = VTReplay.shownSurface(of: terminal.view).map(VTReplay.pixels)
                        let text = String(Character(UnicodeScalar(UInt8(97 + i % 26))))
                        guard let event = NSEvent.keyEvent(
                            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                            windowNumber: window.windowNumber, context: nil, characters: text,
                            charactersIgnoringModifiers: text, isARepeat: false, keyCode: 0) else { continue }
                        var last = VTReplay.shownSurface(of: terminal.view)
                        let start = ContinuousClock.now
                        terminal.view.keyDown(with: event)
                        var took: Duration?
                        while took == nil, ContinuousClock.now - start < .seconds(1) {
                            try await Task.sleep(for: .microseconds(100))
                            guard let now = VTReplay.shownSurface(of: terminal.view), now !== last else { continue }
                            let elapsed = ContinuousClock.now - start
                            last = now
                            if VTReplay.pixels(now) != before { took = elapsed }
                        }
                        if let took { times.append(.number(took / .milliseconds(1))) } else { missed += 1 }
                    }
                    return .object(["ms": .array(times), "missed": .number(Double(missed))])
                }
            }
        case "debug.terminal_frames":
            // Tests only (#1047): how many images a terminal's layer got in `seconds`.
            guard let pane = controller.pane(id: try params.required("pane")), let terminal = pane.terminal else {
                throw RPCError.invalidParams("not a terminal pane")
            }
            let seconds = try params.int("seconds") ?? 5
            Task { @MainActor in
                await respond(id, to: connection) {
                    var last = VTReplay.shownSurface(of: terminal.view), frames = 0
                    let end = ContinuousClock.now + .seconds(seconds)
                    while ContinuousClock.now < end {
                        try await Task.sleep(for: .milliseconds(1))
                        let now = VTReplay.shownSurface(of: terminal.view)
                        if now !== last { frames += 1; last = now }
                    }
                    return .object(["frames": .number(Double(frames))])
                }
            }
        case "debug.terminal_image":
            // Tests only (#1047): draws a terminal of either engine once, also in a window nobody sees, and writes its
            // image to `path` as a PNG (Display P3).
            guard let pane = controller.pane(id: try params.required("pane")), let terminal = pane.terminal,
                  terminal.view.layer != nil else { throw RPCError.invalidParams("not a terminal pane") }
            let url = URL(fileURLWithPath: try params.required("path"))
            let surface = (terminal.view as? GhosttySurfaceView)?.surface
            if let surface { ghostty_surface_set_occlusion(surface, true) }
            (terminal.view as? VTTerminalView)?.drawImage()
            Task { @MainActor in
                await respond(id, to: connection) {
                    try await Task.sleep(for: .milliseconds(400))
                    if let surface, terminal.view.window?.occlusionState.contains(.visible) != true {
                        ghostty_surface_set_occlusion(surface, false)
                    }
                    var shown: IOSurface?
                    for _ in 0..<30 { // the first image of an instance takes longer: the shaders are compiled
                        shown = VTReplay.shownSurface(of: terminal.view)
                        if shown != nil { break }
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    guard let shown else { throw RPCError.invalidParams("no image yet") }
                    let image = CIImage(ioSurface: unsafeBitCast(shown, to: IOSurfaceRef.self))
                    try CIContext().writePNGRepresentation(of: image, to: url, format: .RGBA8,
                                                           colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
                    return .object(["width": .number(Double(shown.width)), "height": .number(Double(shown.height))])
                }
            }
        case "debug.terminal_mouse":
            // Tests only (#1047): a mouse event at a terminal cell of the cmds engine through its view's own handlers
            // (`action`: "move", "down", "up", "flags" (modifiers changed with the pointer there) or "rightdown" (the
            // right click's selection only: the context menu would wait for a person); `row`, `col`; `mods` as for
            // debug.terminal_key). Returns the cursor the view's cursor rect shows ("pointer" over a link with ⌘ held)
            // and the selected text.
            guard let pane = controller.pane(id: try params.required("pane")), let terminal = pane.terminal,
                  let window = terminal.view.window else { throw RPCError.invalidParams("not a terminal pane") }
            guard let rect = terminal.cellRect(viewportRow: try params.int("row") ?? 0, column: try params.int("col") ?? 0,
                                               width: 1) else { throw RPCError.invalidParams("row/col off the grid") }
            var flags: NSEvent.ModifierFlags = []
            for mod in (try params.string("mods") ?? "").split(separator: "+") {
                switch mod {
                case "cmd": flags.insert(.command)
                case "shift": flags.insert(.shift)
                case "ctrl": flags.insert(.control)
                case "alt": flags.insert(.option)
                default: throw RPCError.invalidParams("mods: cmd, shift, ctrl or alt joined with +")
                }
            }
            guard let view = terminal.view as? VTTerminalView else { throw RPCError.invalidParams("not the cmds engine") }
            let location = view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            let action = try params.string("action") ?? "move"
            let type: NSEvent.EventType? = switch action {
            case "move": .mouseMoved
            case "down": .leftMouseDown
            case "up": .leftMouseUp
            case "rightdown": .rightMouseDown
            case "flags": nil
            default: throw RPCError.invalidParams("action: move, down, up, rightdown or flags")
            }
            let time = ProcessInfo.processInfo.systemUptime
            if let type {
                guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: flags, timestamp: time,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                     clickCount: type == .mouseMoved ? 0 : 1, pressure: 1) else {
                    throw RPCError.invalidParams("no event")
                }
                switch type {
                case .mouseMoved: view.mouseMoved(with: event)
                case .leftMouseDown: view.mouseDown(with: event)
                case .leftMouseUp: view.mouseUp(with: event)
                default: view.selectForContextMenu(event)
                }
            } else {
                view.debugFlagsChanged(flags, at: view.convert(location, from: nil))
            }
            // `png`: the view's own drawing written there (drawn offscreen, nothing on screen changes).
            if let png = try params.string("png") {
                guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                    throw RPCError.invalidParams("the view has nothing to draw")
                }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                guard let data = bitmap.representation(using: .png, properties: [:]) else {
                    throw RPCError.invalidParams("no PNG")
                }
                try data.write(to: URL(fileURLWithPath: png))
            }
            connection.reply(id: id, result: ["cursor": .string(view.debugCursor), "selection": .string(view.debugSelection)])
        case "debug.key_equivalent":
            // Tests only: a key event handed to the main menu (no window brought forward); whether an item took it. `feedback`: first to the
            // Send Feedback window, opened behind all others; `menu`: as if Close Pane were chosen in the menu over it; `open`: whether it still is.
            do {
                let window = try params.bool("feedback") == true ? FeedbackWindowController.shared.window : nil
                window?.orderBack(nil)
                defer { window?.orderOut(nil) }
                let pressed = if let window, try params.bool("menu") == true { (handled: FeedbackWindow.takesClose(key: window), item: nil as String?) }
                    else { try MenuShortcuts.debugPress(try params.required("keys"), in: window) }
                connection.reply(id: id, result: ["handled": .bool(pressed.handled), "item": pressed.item.map(JSONValue.string) ?? .null,
                                                  "open": .bool(window?.isVisible ?? false)])
            } catch let error as MenuShortcuts.Failure {
                throw RPCError.invalidParams(error.message)
            }
        case "debug.workspace_env":
            // Tests only: set a workspace's variables as Save in Workspace › Environment Variables… would.
            let workspace = try controller.resolveWorkspace(try params.string("workspace"))
            try controller.setWorkspaceEnvironment(try params.required("text"), workspace: workspace)
            connection.reply(id: id, result: try controller.workspaceEnvironmentInfo(workspaceID: workspace.id))
        case "debug.check":
            // Tests only: sets a workspace's check command as Save in Workspace › Check Command… would (`command`), runs it (`run`), and tells its state.
            let workspace = try controller.resolveWorkspace(try params.string("workspace"))
            if let command = try params.string("command") { try controller.setCheckCommand(command, workspace: workspace) }
            if try params.bool("run") == true { controller.runCheck(workspace) }
            let pane = controller.checkPane(of: workspace)
            connection.reply(id: id, result: .object(["command": workspace.checkCommand.map(JSONValue.string) ?? .null, "pane": pane.map { .string($0.id) } ?? .null,
                                                      "check": pane?.check.map { .string("\($0)") } ?? .null, "line": workspace.statusLine.map { .string($0.text) } ?? .null]))
        case "debug.phone_workspaces":
            // Tests only: the workspaces as a paired phone gets them (an issues pane as a page on GitHub, #1119).
            connection.reply(id: id, result: try .from(SyncServer.issuesAsPages(controller.listWorkspaces())))
        case "debug.pull_requests":
            // Tests only: what the pull request monitor last got per worktree and branch.
            connection.reply(id: id, result: controller.pullRequests.debugState)
        case "debug.mac_appearance":
            // Tests only (#1288): this instance as if the Mac were switched to `look` (`light` / `dark`; none: the Mac's own);
            // `font_size`: the terminal font size as Settings sets it.
            if let size = try params.double("font_size") { AppSettings.shared.terminalFontSize = size }
            let look = try params.string("look")
            guard look == nil || look == "light" || look == "dark" else { throw RPCError.invalidParams("look must be light or dark") }
            NSApp.appearance = look.flatMap { NSAppearance(named: $0 == "dark" ? .darkAqua : .aqua) }
            // `contrast`: as if Increase Contrast were switched, for cmds' own colours and told as the system tells it (#1498).
            if let contrast = try params.bool("contrast") {
                ChromeColors.testContrast = contrast
                NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: NSWorkspace.shared)
            }
            connection.reply(id: id, result: .bool(true))
        case "debug.operations":
            // Tests only (#1488): `enabled` as the setting, `on` as the switch, `seen` as if no window covered it; `menu`: the titles of the commands that
            // can be used now.
            if let enabled = try params.bool("enabled") { controller.setOperationsEnabled(enabled) }
            if let seen = try params.bool("seen") { (controller.window?.windowController as? MainWindowController)?.operations?.debugSeen = seen }
            if let on = try params.bool("on") { controller.setOperationsShown(on) }
            // `click_x`, `click_y` (from the top left): a click as the mouse would make, through the app's own monitors.
            if let x = try params.int("click_x"), let y = try params.int("click_y"), let window = controller.window {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    NSEvent.mouseEvent(with: type, location: NSPoint(x: Double(x), y: window.frame.height - Double(y)), modifierFlags: [],
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                       eventNumber: 0, clickCount: 1, pressure: 1).map { NSApp.postEvent($0, atStart: false) }
                }
            }
            var state = (controller.window?.windowController as? MainWindowController)?.operations?.debugState ?? [:]
            state["drawn"] = .array(controller.workspaces.flatMap { $0.panes.values }
                .filter { $0.container.window != nil && !$0.container.isHiddenOrHasHiddenAncestor }.map(\.id).sorted().map { .string($0) })
            // `steal`: what a program behind the view may try: the focused terminal asks for the keyboard; whether it got it.
            if try params.bool("steal") == true, let view = controller.focusedPane?.terminal?.view { state["stolen"] = .bool(controller.window?.makeFirstResponder(view) ?? false) }
            state["window"] = .string(controller.window.map { NSStringFromRect($0.frame) } ?? "")
            if try params.bool("menu") == true {
                func usable(_ menu: NSMenu) -> [String] {
                    menu.update()
                    return menu.items.flatMap { item -> [String] in
                        if let submenu = item.submenu { return submenu === NSApp.servicesMenu ? [] : usable(submenu) }
                        return item.isEnabled && !item.isHidden && !item.isSeparatorItem ? [item.title] : []
                    }
                }
                state["menu"] = .array((NSApp.mainMenu.map(usable) ?? []).map { .string($0) })
            }
            connection.reply(id: id, result: .object(state))
        case "debug.window_png":
            // Tests only (#1129): the main window drawn off screen as it is, written to `png` (nothing on the screen
            // changes), to check the whole window with the app in Light and in Dark. Terminals (Metal) and the
            // sidebar's material come out empty; `background` (hex, "1e1e1e", "#1E1E1E" or "0x1e1e1e") is drawn
            // under it. `look` (`light` / `dark` / `system`): chooses that in Settings › General (#1106);
            // the window follows a moment later, so its picture takes a second call.
            // `sheet`: the sheet on it instead (#1434).
            let sheet = try params.bool("sheet") == true
            guard let path = try params.string("png"), let view = sheet ? controller.window?.attachedSheet?.contentView : controller.window?.contentView else {
                throw RPCError.invalidParams("png must be a file path")
            }
            var hex = 0x1E1E1E
            if let text = try params.string("background") {
                var digits = Substring(text.trimmingCharacters(in: .whitespaces))
                if digits.hasPrefix("#") { digits = digits.dropFirst() }
                if digits.lowercased().hasPrefix("0x") { digits = digits.dropFirst(2) }
                guard digits.count == 6, let value = Int(digits, radix: 16) else {
                    throw RPCError.invalidParams("background must be a hex colour such as 1e1e1e")
                }
                hex = value
            }
            if let look = try params.string("look") {
                guard let look = WindowAppearance(rawValue: look) else { throw RPCError.invalidParams("look must be light, dark or system") }
                AppSettings.shared.windowAppearance = look  // the instance's own setting, as Settings › General sets it
            }
            // `frame`: with the title bar and its buttons. `pages`: web pages too, each from its own snapshot (#1410).
            let whole = try params.bool("frame") == true ? view.superview ?? view : view
            let pages = try params.bool("pages") ?? false
            Task { @MainActor [hex] in
                await respond(id, to: connection) {
                    let (png, points, pixels) = try await OffscreenSnapshot.window(whole, background: hex, pages: pages)
                    try png.write(to: URL(fileURLWithPath: path))
                    let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                    return .object([
                        "width": .number(Double(points.width)), "height": .number(Double(points.height)),
                        "pixels_wide": .number(Double(pixels.width)), "pixels_high": .number(Double(pixels.height)),
                        "app_dark": .bool(dark),
                    ])
                }
            }
        case "debug.leftover":
            // Tests only: the Leftover Processes popover (#1155), opened or closed with `press`; `stop` double-clicks Stop of a pid.
            connection.reply(id: id, result: LeftoverIndicator.Opener.shared.debugState(press: try params.bool("press") == true, stop: try params.int("stop"), in: controller.window))
        case "debug.sidebar_row":
            // Tests only: a workspace's sidebar row (expanded sidebar): its branch line, tooltip and picture.
            let workspace = try controller.resolveWorkspace(try params.string("workspace"))
            let sidebar = (controller.window?.windowController as? MainWindowController)?.sidebar
            if let press = try params.string("press") { // `changes`, `pull_request`, `row` or `row_again`, as a click
                guard (press.hasPrefix("row") ? sidebar?.debugClickRow(workspaceID: workspace.id, again: press == "row_again") : sidebar?.debugPress(press, workspaceID: workspace.id)) == true else { throw RPCError.notFound("\(press) cannot be pressed") }
            }
            guard let shown = sidebar?.debugRow(workspaceID: workspace.id) else {
                throw RPCError.notFound("no sidebar row for \(workspace.id)")
            }
            connection.reply(id: id, result: .object([
                "branch": shown.branch.map(JSONValue.string) ?? .null,
                "branchToolTip": shown.branchToolTip.map(JSONValue.string) ?? .null,
                "agentToolTip": shown.agentToolTip.map(JSONValue.string) ?? .null,
                "notification": shown.notification.map(JSONValue.string) ?? .null,
                "missed": .bool(sidebar?.debugLastPress.missed ?? false),
                "pressed": sidebar?.debugLastPress.workspaceID.map(JSONValue.string) ?? .null,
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
        case "debug.schedules_key":
            // Tests only (#1045): a key pressed in the Schedules window's list, off screen (SchedulesWindowController.debugKey).
            let key = try params.string("key") ?? "", row = try params.int("row")
            connection.reply(id: id, result: .object(SchedulesWindowController.shared.debugKey(key, row: row)))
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
            case "standing_sign_in", "standing_sign_ins":
                // Confirm Password Without Asking (#1342): the question with made-up words, and the list in Settings.
                let dark = try params.bool("dark") ?? false
                if try params.string("what") == "standing_sign_ins" {
                    StandingSignInsWindowController.shared.reload()
                    png = StandingSignInsWindowController.shared.window?.contentView.flatMap { OffscreenSnapshot.png(of: $0, dark: dark) }
                    break
                }
                let page = URL(string: "https://example.com/settings/confirm?next=payout")!
                let alert = BrowserPane.standingSignInAlert(site: PasswordSite(url: page)!, page: page, title: try params.string("title") ?? "Example", button: try params.string("button"),
                                                            workspaces: "web, api", profile: "work", usernames: ["me@example.com", "other@example.com"]).alert
                alert.layout()
                png = alert.window.contentView.flatMap { OffscreenSnapshot.png(of: $0, dark: dark) }
            case "permission_questions":
                // Window › Permission Questions (#1363): ask twice, the rows are read on the way; `row`: one to select.
                let dark = try params.bool("dark") ?? false
                png = PermissionQuestionsWindowController.shared.debugView(select: try params.int("row")).flatMap { OffscreenSnapshot.png(of: $0, dark: dark) }
            case "marks":
                png = OffscreenSnapshot.png(of: MarksWindowController.debugView(), dark: try params.bool("dark") ?? false)
            case "feedback":
                // Help › Send Feedback (#1352) with `text`; `way`: browser or an account's name for the GitHub CLI; `mine`: the second tab;
                // `unsure`: may have arrived. The preview comes a moment after a new `text`: ask twice.
                let way = try params.string("way").map { $0 == "browser" ? FeedbackModel.Way.browser : .cli(account: $0) }
                let size = NSSize(width: try params.double("width") ?? 820, height: try params.double("height") ?? 560)
                png = OffscreenSnapshot.png(of: FeedbackWindowController.shared.debugView(text: try params.string("text"), way: way,
                                                                                          mine: try params.bool("mine") ?? false,
                                                                                          unsure: try params.bool("unsure") ?? false, size: size),
                                            dark: try params.bool("dark") ?? false)
            case "schedules":
                // Window › Schedules (#1045), drawn off screen.
                let dark = try params.bool("dark") ?? false
                SchedulesWindowController.shared.refresh()
                png = SchedulesWindowController.shared.window?.contentView.flatMap { OffscreenSnapshot.png(of: $0, dark: dark) }
            case "dashboard":
                // Window › Dashboard (#1036), drawn off screen at its current size (or `width` × `height`, to see all
                // of it or how it fits a narrower window; `compact`: as the console's overview lays it out, #1152).
                let dark = try params.bool("dark") ?? false
                let width = try params.double("width"), height = try params.double("height")
                let size = width.map { NSSize(width: $0, height: height ?? 760) } ?? height.map { NSSize(width: 1000, height: $0) }
                png = OffscreenSnapshot.png(of: DashboardWindowController.shared.debugView(size: size, compact: try params.bool("compact") ?? false),
                                         dark: dark)
            case "agent_turns":
                // Window › Agent Turns (#1096), drawn off screen.
                let dark = try params.bool("dark") ?? false
                AgentTurnsWindowController.shared.refresh()
                png = AgentTurnsWindowController.shared.window?.contentView.flatMap { OffscreenSnapshot.png(of: $0, dark: dark) }
            case "claude_accounts", "share_config", "copy_settings":
                // Settings › Claude Accounts' window, or its Share Configuration or Copy Settings sheet (#858), drawn
                // off screen.
                let shots = ClaudeAccountsWindowController.shared.debugSnapshots(dark: try params.bool("dark") ?? false)
                switch try params.string("what") {
                case "share_config": png = shots.sheet
                case "copy_settings": png = shots.copySettings
                default: png = shots.window
                }
            case "own_status_line":
                // #919: the explanation for a Claude Code folder whose own status line does not report.
                let dark = try params.bool("dark") ?? false
                let alert = AppController.ownStatusLineAlert(place: "web", folder: "~/.claude-work", script: "~/.claude-work/statusline.sh")
                alert.layout()
                png = alert.window.contentView.flatMap { OffscreenSnapshot.png(of: $0, dark: dark) }
            case "menubar_reply":
                // The menu bar's reply panel for `workspace` (#213, #962: a question's options), never shown.
                png = MenuBarReplyPanel.debugOffscreenSnapshot(workspaceID: try params.required("workspace"),
                                                               controller: controller, dark: try params.bool("dark") ?? false,
                                                               screenHeight: try params.int("screenHeight").map { CGFloat($0) })
            case "sidebar":
                // The sidebar's rows (#525: group headers), drawn off screen (`dark`: in the dark appearance; `as_is`:
                // without reloading every row first, as the state changes left them, #1170).
                let sidebar = (controller.window?.windowController as? MainWindowController)?.sidebar
                png = sidebar?.debugRowsSnapshot(dark: try params.bool("dark") ?? false,
                                                 asIs: try params.bool("as_is") ?? false)
            default:
                throw RPCError.invalidParams("what must be settings, schedule_editor, passwords, profiles, claude_accounts, share_config, copy_settings, own_status_line, menubar_reply or sidebar")
            }
            guard let png else { throw RPCError.invalidParams("nothing to draw") }
            // `windowsShown`: windows of this instance on screen besides the main one (should stay 0).
            let shown = NSApp.windows.filter { $0.isVisible && $0 !== self.controller.window }.count
            connection.reply(id: id, result: ["png_base64": .string(png.base64EncodedString()),
                                              "windowsShown": .number(Double(shown))])
        case "debug.device_pointer":
            // Tests only (#861): a press on a device live view's picture at pixel (x, y), released at (x2, y2)
            // (default: the same point, a tap), sent as window events through the picture's own mouse handling.
            // Returns whether the picture takes clicks for a device.
            guard let preview = controller.pane(id: try params.required("pane"))?.preview else {
                throw RPCError.invalidParams("not a preview pane")
            }
            if let x = try params.int("x"), let y = try params.int("y") {
                let start = CGPoint(x: x, y: y)
                let end = CGPoint(x: try params.int("x2") ?? x, y: try params.int("y2") ?? y)
                preview.debugPress(from: start, to: end)
            }
            connection.reply(id: id, result: .object(["takesPointer": .bool(preview.debugTakesPointer),
                                                      "lastGesture": .string(debugLastGesture)]))
        case "debug.map_action":
            // Tests only (#852 phase 4): clicks the `index`-th `cmds-map-action` link of a preview pane's page with a
            // real DOM click (the navigation path a mouse click takes); read and answer the sheet with
            // `debug.close_confirm`. Returns the actions of the page shown.
            guard let preview = controller.pane(id: try params.required("pane"))?.preview else {
                throw RPCError.invalidParams("not a preview pane")
            }
            // `order`: the `order`-th team order link instead (its read-only record sheet).
            if let index = try params.int("index") {
                preview.debugClickMapAction(index)
            } else if let index = try params.int("order") {
                preview.debugClickMapAction(index, order: true)
            }
            connection.reply(id: id, result: .object(["actions": .array(preview.mapActions.map {
                .object(["text": .string($0.text), "tag": .string($0.tag), "line": .number(Double($0.line))])
            }), "orders": .array(preview.shownMap.orders.map { .string($0) })]))
        case "debug.title_buttons":
            // Tests only (#953): the focused pane's buttons in the title bar as they are now (title, enabled, on),
            // the commands moved to the … menu, and the row drawn off screen.
            guard let buttons = (controller.window?.windowController as? MainWindowController)?.paneButtons else {
                throw RPCError.notFound("no title bar buttons")
            }
            // `width`: the room the window would give the buttons (as if it were narrower), else the window's.
            // `press`: clicks the shown button with that title first.
            let state = buttons.debugState(width: try params.int("width").map { CGFloat($0) }, press: try params.string("press"))
            connection.reply(id: id, result: .object([
                "shown": .array(state.shown.map {
                    .object(["title": .string($0.title), "enabled": .bool($0.enabled), "on": .bool($0.on)])
                }),
                "overflow": .array(state.overflow.map { .string($0) }),
                "more": .array(state.more.map { .string($0) }),
                "png_base64": state.png.map { .string($0.base64EncodedString()) } ?? .null,
                // The window's name in the title bar and in the Window menu (#1432).
                "window_title": .string(controller.window?.title ?? ""),
                "menu_title": NSApp.windowsMenu?.items.first { $0.target === controller.window }.map { .string($0.title) } ?? .null,
            ]))
        case "debug.limit_warning":
            // Tests only (#1434): the text of the last early limit warning; an isolated instance posts no notification for it.
            connection.reply(id: id, result: controller.lastLimitWarning.map {
                .object(["title": .string($0.title), "body": .string($0.body)])
            } ?? .null)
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
            // Its NVIDIA key and Voice list (#1413: what is sent, and when).
            if let step = try params.string("nvidia") { SettingsWindowController.shared.assistantPane.debugNvidia(step) }
            let frame = SettingsWindowController.shared.window?.frame ?? .zero
            let nvidia = SettingsWindowController.shared.assistantPane.debugNvidiaState
            var result: [String: JSONValue] = [
                "nvidia": .object(["note": .string(nvidia.note), "removable": .bool(nvidia.removable), "voices": .array(nvidia.voices.map { .string($0) })]),
                "window": .number(Double(SettingsWindowController.shared.window?.windowNumber ?? 0)),
                "frame": .array([frame.minX, frame.minY, frame.width, frame.height].map { .number(Double($0)) }),
            ]
            if try params.bool("snapshot") == true {
                result["png_base64"] = SettingsWindowController.shared.debugSnapshot().map { .string($0) } ?? .null
            }
            connection.reply(id: id, result: .object(result))
        default:
            return false
        }
        return true
    }
}
/// `debug.vt_replay` (#1047): the corpus read from libghostty. The surface runs a `/bin/sh` script (a file, so the
/// user's login shell, which `/usr/bin/login` starts, only sees a plain path) that puts the pty in raw mode (no CR added,
/// nothing echoed), clears the login banner, and writes each part with `cat` once the app has given the surface that
/// part's size (the app creates a `go` file per part, 150 ms after the resize: libghostty applies a resize after 25 ms of
/// gathering). After each part it asks for a device status report and reads
/// the answer: libghostty answers only after it has parsed every byte before the question, so the part is on the
/// screen when the script creates its `done` file.
@MainActor
enum VTReplay {
    struct Screen: Encodable {
        struct Row: Encodable {
            var text: String
            var runs: [StyleRun]
        }
        var rows: [Row]
        var history: [Row]
        var cursor: [Int]
        /// libghostty's cell in pixels and the backing scale it was made for (#1047 stage 4: font metrics).
        var cell: [Int]
        var scale: Double
    }

    final class Delegate: TerminalSurfaceDelegate {
        func terminalSurface(_ surface: TerminalSurface, didChangeTitle title: String) {}
        func terminalSurface(_ surface: TerminalSurface, didChangeWorkingDirectory path: String) {}
        func terminalSurfaceDidRingBell(_ surface: TerminalSurface) {}
        func terminalSurface(_ surface: TerminalSurface, didPostNotification title: String, body: String) {}
        func terminalSurfaceDidBecomeFocused(_ surface: TerminalSurface) {}
        func terminalSurfaceDidClose(_ surface: TerminalSurface) {}
    }

    static func run(parts: [String], sizes: [(columns: Int, rows: Int)]) async throws -> JSONValue {
        for part in parts {
            var isDirectory: ObjCBool = false
            guard part.hasPrefix("/"), FileManager.default.fileExists(atPath: part, isDirectory: &isDirectory),
                  !isDirectory.boolValue, FileManager.default.isReadableFile(atPath: part) else {
                throw RPCError.invalidParams("not a readable file at an absolute path: \(part)")
            }
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-vt-replay-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = { (name: String) in folder.appendingPathComponent(name).path }
        func quoted(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        var script = "stty raw -echo\nprintf '\\033c\\033[3J'\n"
        for (i, part) in parts.enumerated() {
            script += """
            while [ ! -e \(quoted(file("go\(i)"))) ]; do sleep 0.02; done
            cat -- \(quoted(part)) 2>/dev/null || { : > \(quoted(file("failed"))); exit 1; }
            printf '\\033[5n'; head -c 4 > /dev/null
            : > \(quoted(file("done\(i)")))

            """
        }
        script += "exec sleep 600\n"
        try script.write(toFile: file("run.sh"), atomically: true, encoding: .utf8)
        guard !folder.path.contains(where: { " '\"\\$`!*?[]{}()<>|&;#~\n".contains($0) }) else {
            throw RPCError.invalidParams("the temporary folder's path has shell characters: \(folder.path)")
        }
        var config = TerminalLaunchConfig()
        config.command = "/bin/sh " + file("run.sh")
        config.waitAfterCommand = true
        let surface = TerminalEngineProvider.shared.makeSurface(config: config)
        let delegate = Delegate()
        surface.delegate = delegate
        // Off screen: a window that is never ordered in.
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 800, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        surface.view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView?.addSubview(surface.view)
        defer {
            withExtendedLifetime(delegate) { surface.close() }
            surface.view.removeFromSuperview()
            window.close()
        }

        for (i, size) in sizes.enumerated() {
            try await fit(surface, columns: size.columns, rows: size.rows)
            // libghostty's I/O thread applies a resize after gathering resizes for 25 ms (termio/Thread.zig,
            // `Coalesce.min_ms`); the part waits well past that. (This build does not answer CSI 18 t, which would
            // have told the size in band.)
            try await Task.sleep(for: .milliseconds(150))
            FileManager.default.createFile(atPath: file("go\(i)"), contents: nil)
            try await wait(seconds: 30, "part \(i) was not written") {
                if FileManager.default.fileExists(atPath: file("failed")) {
                    throw RPCError.invalidParams("part \(i) could not be read: \(parts[i])")
                }
                return FileManager.default.fileExists(atPath: file("done\(i)"))
            }
        }
        guard let rows = surface.visibleStyledRows(), let history = surface.historyStyledRows(maxRows: 1000) else {
            throw RPCError.invalidParams("the surface's screen could not be read")
        }
        let row = { (r: StyledRow) in Screen.Row(text: r.text, runs: r.runs) }
        let cursor = surface.cursorPosition.map { [$0.row, $0.col] } ?? []
        var cell: [Int] = []
        if let ghostty = (surface.view as? GhosttySurfaceView)?.surface {
            let size = ghostty_surface_size(ghostty)
            cell = [Int(size.cell_width_px), Int(size.cell_height_px)]
        }
        let scale = Double(window.backingScaleFactor)
        return try .from(Screen(rows: rows.map(row), history: history.map(row), cursor: cursor, cell: cell, scale: scale))
    }

    /// Resizes the surface's view until libghostty's grid is `columns` × `rows`, from libghostty's cell size; after
    /// each step it waits for the grid to change, so a late update is not taken for the old size.
    static func fit(_ surface: TerminalSurface, columns: Int, rows: Int) async throws {
        let view = surface.view as? GhosttySurfaceView
        // libghostty's cell size in points (`cellSize` comes with drawing, which an off-screen surface never does).
        func cellSize() -> NSSize? {
            guard let view, let ghostty = view.surface else { return nil }
            let size = ghostty_surface_size(ghostty)
            guard size.cell_width_px > 0, size.cell_height_px > 0 else { return nil }
            return view.convertFromBacking(NSSize(width: Int(size.cell_width_px), height: Int(size.cell_height_px)))
        }
        try await wait(seconds: 10, "the surface has no grid or cell size") { surface.gridSize != nil && cellSize() != nil }
        for _ in 0..<20 {
            guard let grid = surface.gridSize, let cell = cellSize() else { break }
            if grid.cols == columns, grid.rows == rows { return }
            let frame = surface.view.frame
            let size = NSSize(width: max(cell.width, frame.width + CGFloat(columns - grid.cols) * cell.width),
                              height: max(cell.height, frame.height + CGFloat(rows - grid.rows) * cell.height))
            surface.view.window?.setContentSize(size)
            surface.view.frame = NSRect(origin: .zero, size: size)
            // Until libghostty reports the new grid (or 1 s: the size gave the same grid).
            let end = Date().addingTimeInterval(1)
            while let now = surface.gridSize, now.cols == grid.cols, now.rows == grid.rows, Date() < end {
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        if let grid = surface.gridSize, grid.cols == columns, grid.rows == rows { return }
        let grid = surface.gridSize
        throw RPCError.invalidParams("the surface is \(grid?.cols ?? 0)x\(grid?.rows ?? 0), not \(columns)x\(rows)")
    }

    /// The image a terminal of either engine shows.
    static func shownSurface(of view: NSView) -> IOSurface? {
        guard let layer = view.layer else { return nil }
        return ([layer] + (layer.sublayers ?? [])).lazy.compactMap { $0.contents as? IOSurface }.first
    }

    static func pixels(_ surface: IOSurface) -> Data {
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        return Data(bytes: surface.baseAddress, count: surface.bytesPerRow * surface.height)
    }

    static func wait(seconds: Double, _ failure: @autoclosure () -> String, until done: () throws -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while try !done() {
            guard Date() < end else { throw RPCError.invalidParams(failure()) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
#endif
