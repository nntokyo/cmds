import AppKit
import CmdsCore

/// Agents on a local model (#1121 step 4): File › New Agent on Local Model… asks for an agent (Claude Code, Codex,
/// OpenCode or Qwen Code, those installed), one of the model server's models (not Ollama's cloud ones) and a folder,
/// then opens a workspace whose shell is typed `ollama launch <agent> --model <model>` (`LocalModelLaunch.command`).
/// While that agent runs the pane is marked local (`Pane.localModel`): no cost, no account limits, its model shown,
/// and its conversation is never remembered for resuming (`localModelSessionIDs`).
extension AppController {
    /// What a launch keeps in the pane queue (`PaneQueue.Item.from`).
    static let localModelLaunchSource = "local-model.launch"
    /// A launch not typed by then is taken out: the new shell never got ready, and an agent must not start later by
    /// itself.
    static let localModelLaunchDeadline: TimeInterval = 30
    /// How long after the launch was typed the pane's processes may still be only its shell (Ollama starting).
    static let localModelStartGrace: TimeInterval = 10

    /// Why a launch could not start (said in a sheet).
    enum LocalModelLaunchFailure: LocalizedError {
        case launch(LocalModelLaunch.LaunchError)
        case noFolder(String)
        case notQueued(String)

        var errorDescription: String? {
            switch self {
            case .launch(.unsafeModel(let model)):
                String(localized: "“\(model)” is not a model name Ollama uses.", comment: "New Agent on Local Model (#1121)")
            case .launch(.unsafeServer(let address)):
                String(localized: "The model server's address cannot be handed to Ollama: \(address)", comment: "New Agent on Local Model (#1121)")
            case .launch(.cloudServer):
                String(localized: "Ollama's cloud service is not a local model server: set your own in Settings › Agents",
                       comment: "dashboard › Local models (#1121): the server set is ollama.com")
            case .launch(.unsafeExecutable(let path)):
                "CMDS_DEBUG_OLLAMA is not a plain absolute path: \(path)"
            case .noFolder(let folder):
                String(localized: "The folder \(folder) does not exist.", comment: "New Agent on Local Model (#1121)")
            case .notQueued(let reason):
                reason
            }
        }
    }

    /// `ollama` as the shell finds it (nil); DEBUG builds take a stand-in's path from `CMDS_DEBUG_OLLAMA` (tests never
    /// run a real `ollama launch`: it may change the agent's settings). A bad path is refused, not replaced.
    static var ollamaForLaunch: String? {
        #if DEBUG
        ProcessInfo.processInfo.environment["CMDS_DEBUG_OLLAMA"]
        #else
        nil
        #endif
    }

    /// Opens a workspace in `folder` and types the launch into its shell once it waits at an empty prompt. The
    /// workspace's pane id.
    @discardableResult
    func startLocalModelAgent(_ launch: LocalModelLaunch, folder: String) throws -> String {
        let command: String
        do {
            command = try launch.command(executable: Self.ollamaForLaunch)
        } catch let error as LocalModelLaunch.LaunchError {
            throw LocalModelLaunchFailure.launch(error)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw LocalModelLaunchFailure.noFolder(folder)
        }
        let info = createWorkspace(title: "\(launch.agent.displayName) · \(launch.model)", cwd: folder)
        guard let pane = workspace(id: info.id)?.focusedPane else {
            try? closeWorkspace(id: info.id, keepsToReopen: false)
            throw LocalModelLaunchFailure.notQueued("The new workspace has no terminal.")
        }
        // Marked now (its reports are never an account's), counted from when the launch is typed (`since`).
        pane.localModel = (launch, nil)
        do {
            try paneQueue.add(text: command, paneID: pane.id, from: Self.localModelLaunchSource, shell: true,
                              expiresAt: Date().addingTimeInterval(Self.localModelLaunchDeadline))
        } catch {
            pane.localModel = nil
            try? closeWorkspace(id: info.id, keepsToReopen: false)
            throw LocalModelLaunchFailure.notQueued((error as? RPCError)?.message ?? error.localizedDescription)
        }
        emit(.pane(workspaceID: pane.workspaceID, paneID: pane.id))
        return pane.id
    }

    /// The pane's local agent ended: its reports are an account's again (its sessions stay out,
    /// `localModelSessionIDs`).
    func endLocalModel(_ pane: Pane) {
        guard pane.localModel != nil else { return }
        // Its sessions stay local, also one whose first report comes after this (Codex's session file is read on the
        // scan that sees the agent gone, after this ran).
        if let id = pane.agentUsage?.sessionID { noteLocalModelSession(id) }
        if let path = pane.codexRolloutPath, let id = CodexRollout.sessionID(fromPath: path) { noteLocalModelSession(id) }
        pane.localModel = nil
        emit(.pane(workspaceID: pane.workspaceID, paneID: pane.id))
    }

    /// A session that ran on a local model: kept (and saved at once: rare, and it must hold after a crash).
    func noteLocalModelSession(_ id: String) {
        guard AgentResume.isValidSessionID(id), localModelSessionIDs.insert(id) else { return }
        do {
            try localModelSessionIDs.save(to: LocalModelSessions.url())
        } catch {
            NSLog("cmds: failed to save the local model sessions: \(error)")
        }
    }

    func isLocalModelSession(_ id: String) -> Bool { localModelSessionIDs.contains(id) }

    /// The pane queue's end and lapse reports, for the console's Starts (#1118) and the launches here.
    func installPaneQueueStarts() {
        ConsoleWorkspaces.installStartHandling(self)
        // A launch left by a cmds that quit is not typed later either.
        paneQueue.cancelWaiting(from: Self.localModelLaunchSource)
        paneQueue.cancelWaiting(from: CheckRun.queueSource)
        paneQueue.onLapsed = { [weak self] item in
            guard let self else { return }
            switch item.from {
            case Self.localModelLaunchSource: localModelLaunchLapsed(item)
            case CheckRun.queueSource: checkLapsed(item)
            case ConsoleWorkspaces.startSource: ConsoleWorkspaces.startLapsed(item, controller: self)
            default: break
            }
        }
        paneQueue.onEnded = { [weak self] item, outcome, typedAt in
            guard let self else { return }
            switch item.from {
            case Self.localModelLaunchSource: localModelLaunchEnded(item, outcome, typedAt: typedAt)
            case CheckRun.queueSource: checkTypingEnded(item, outcome, typedAt: typedAt)
            case ConsoleWorkspaces.startSource: ConsoleWorkspaces.startEnded(item, outcome, controller: self)
            default: break
            }
        }
    }

    private func localModelPane(_ item: PaneQueue.Item) -> Pane? {
        workspaces.lazy.flatMap(\.orderedPanes).first { $0.scheduleTag == item.paneTag && $0.localModel != nil }
    }

    /// The launch's typing ended (`PaneQueueRunner.onEnded`): typed, the mark counts from its Return; not typed, the
    /// pane is not local and the reason is said; typed, and it already finished before this was told (Ollama refused at
    /// once), the mark ends.
    func localModelLaunchEnded(_ item: PaneQueue.Item, _ outcome: PaneQueue.Outcome, typedAt: Date?) {
        guard let pane = localModelPane(item), let local = pane.localModel else { return }
        if outcome == .failed || outcome == .cancelled {
            endLocalModel(pane)
            if outcome == .failed {
                LocalAgentSheet.explain(String(localized: "The agent did not start", comment: "New Agent on Local Model (#1121)"),
                                        String(localized: "The launch could not be typed into the new workspace's terminal. Run it there yourself: \(item.text)",
                                               comment: "New Agent on Local Model (#1121): the typed command follows"), window: window)
            }
            return
        }
        let since = typedAt ?? Date()
        pane.localModel = (local.launch, since)
        if let finished = pane.lastCommand, finished.shellExited != true,
           LocalModelLaunch.launchEnded(since: since, commandFinishedAt: finished.finishedAt, duration: finished.seconds) {
            endLocalModel(pane)
        }
    }

    /// The launch ran out of time before its shell was ready: said, and the pane is an ordinary terminal.
    func localModelLaunchLapsed(_ item: PaneQueue.Item) {
        guard let pane = localModelPane(item) else { return }
        endLocalModel(pane)
        LocalAgentSheet.explain(String(localized: "The agent did not start", comment: "New Agent on Local Model (#1121)"),
                                String(localized: "The new workspace's terminal was not ready within 30 seconds. Run the launch there yourself: \(item.text)",
                                       comment: "New Agent on Local Model (#1121): the typed command follows"), window: window)
    }

    /// A shell command finished in `pane` (shell integration): the launch, or one after it, so its agent has ended,
    /// unless an agent still runs on the terminal (a job stopped with Ctrl-Z, which ends the command as the shell sees it).
    func localModelCommandFinished(_ pane: Pane, duration: TimeInterval) {
        guard let local = pane.localModel, let since = local.since,
              LocalModelLaunch.launchEnded(since: since, commandFinishedAt: Date(), duration: duration),
              !agentStillOnTerminal(pane) else { return }
        endLocalModel(pane)
    }

    /// Without shell integration (or when a command's end was missed): the terminal shows its own shell again and no
    /// agent runs on it any more (`localModelStartGrace` after the launch was typed). Called on each agent scan.
    func checkLocalModelEnded(_ pane: Pane, now: Date) {
        guard let local = pane.localModel, let since = local.since, now.timeIntervalSince(since) >= Self.localModelStartGrace,
              let leader = pane.terminal?.foregroundProcessGroupID else { return }
        let front = PaneProcessProbe.frontProcess(ofGroup: leader)
        guard PaneProcessProbe.foreground(of: front) == .shell, PaneProcessProbe.isOwnShell(front),
              !PaneProcessProbe.agentOnTerminal(of: front) else { return }
        endLocalModel(pane)
    }

    private func agentStillOnTerminal(_ pane: Pane) -> Bool {
        guard let group = pane.terminal?.foregroundProcessGroupID else { return false }
        return PaneProcessProbe.agentOnTerminal(of: group)
    }

    // MARK: File › New Agent on Local Model…

    /// Where a new local agent works by default: the focused terminal's folder on this Mac, else the home folder.
    var localAgentDefaultFolder: String {
        if let pane = focusedPane, pane.kind == .terminal, pane.ssh == nil, let folder = pane.workingDirectory { return folder }
        return NSHomeDirectory()
    }

    /// File › New Agent on Local Model…: checks that Ollama and an agent are installed and reads the model server's
    /// models (in the background, at most `LocalModelsMonitor.readLimit`), then asks (`LocalAgentSheet`). Says why
    /// when one of them is missing. A second press while it reads or asks does nothing.
    func newAgentOnLocalModel() {
        guard LocalAgentSheet.begin() else { return }
        let endpoint = LocalModelsMonitor.currentEndpoint()
        let place = LocalModelsMonitor.place(of: endpoint)
        let folders = LocalModelLaunch.searchFolders(home: NSHomeDirectory(), path: ProcessInfo.processInfo.environment["PATH"])
        let runs: (String) -> Bool = { path in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
                && FileManager.default.isExecutableFile(atPath: path)
        }
        if endpoint.isOllamaCloud {
            return LocalAgentSheet.explain(String(localized: "Ollama's cloud service is not a local model server: set your own in Settings › Agents",
                                                  comment: "dashboard › Local models (#1121): the server set is ollama.com"),
                                           "", window: window)
        }
        guard LocalModelLaunch.find("ollama", in: folders, isExecutable: runs) != nil else {
            return LocalAgentSheet.explain(String(localized: "Ollama is not installed", comment: "New Agent on Local Model (#1121)"),
                                           String(localized: "Agents run on a local model through Ollama's ollama launch. Install Ollama from ollama.com, then try again.",
                                                  comment: "New Agent on Local Model (#1121): ollama missing"), window: window)
        }
        let agents = LocalModelLaunch.installedAgents(in: folders, isExecutable: runs)
        guard !agents.isEmpty else {
            return LocalAgentSheet.explain(String(localized: "No agent to run on a local model", comment: "New Agent on Local Model (#1121)"),
                                           String(localized: "Install Claude Code, Codex, OpenCode or Qwen Code, then try again.",
                                                  comment: "New Agent on Local Model (#1121): no agent CLI found"), window: window)
        }
        let folder = localAgentDefaultFolder
        Task { [weak self] in
            let client = OllamaClient(endpoint: endpoint)
            let result: Result<(installed: [OllamaModel], loaded: [OllamaLoadedModel]), any Error>
            do {
                result = .success(try await OllamaClient.within(LocalModelsMonitor.readLimit, address: place) {
                    async let installed = client.models()
                    async let loaded = client.loaded()
                    return (try await installed, try await loaded)
                })
            } catch {
                result = .failure(error)
            }
            guard let self else { return LocalAgentSheet.end() }
            switch result {
            case .failure(let error):
                LocalAgentSheet.explain(String(localized: "Cannot read the models", comment: "New Agent on Local Model (#1121)"),
                                        LocalModelsMonitor.problem(error, place: place, worthSaying: true) ?? "", window: self.window)
            case .success(let read):
                let local = LocalModelLaunch.localModels(read.installed)
                guard !local.isEmpty else {
                    return LocalAgentSheet.explain(
                        String(localized: "No local model on \(place)", comment: "New Agent on Local Model (#1121): place is 'this Mac' or a host"),
                        String(localized: "Download one in a terminal with ollama pull and a model name, then try again. Ollama's cloud models are not offered: their prompts leave your computers.",
                               comment: "New Agent on Local Model (#1121): only cloud models or none"), window: self.window)
                }
                // The models in memory first (they answer at once), the first of them chosen.
                let inMemory = Set(read.loaded.map(\.name))
                let models = local.filter { inMemory.contains($0) } + local.filter { !inMemory.contains($0) }
                LocalAgentSheet.ask(agents: agents, models: models, folder: folder, place: place,
                                    window: self.window) { [weak self] agent, model, folder in
                    guard let self else { return }
                    do {
                        try self.startLocalModelAgent(LocalModelLaunch(agent: agent, model: model, endpoint: endpoint), folder: folder)
                    } catch {
                        LocalAgentSheet.explain(String(localized: "The agent did not start", comment: "New Agent on Local Model (#1121)"),
                                                error.localizedDescription, window: self.window)
                    }
                }
            }
        }
    }
}

/// The question File › New Agent on Local Model… asks, and what it says when it cannot ask.
@MainActor
enum LocalAgentSheet {
    /// The sheet shown now (tests read and answer it, `debug.local_agent`).
    private(set) static var current: (alert: NSAlert, agent: NSPopUpButton, model: NSPopUpButton, folder: NSTextField)?
    /// The menu item is reading the models.
    private static var reading = false
    /// Explanations shown and not dismissed yet (a lapse or a typing failure can come while another one, or the
    /// question, is shown).
    private static var explaining = 0
    /// The menu item's work is under way (reading the models, or a sheet is shown): another press does nothing.
    private static var busy: Bool { reading || explaining > 0 || current != nil }
    #if DEBUG
    /// The last explanation shown (tests).
    private(set) static var lastExplanation: String?
    #endif

    /// Starts the menu item's work; false while one is under way.
    static func begin() -> Bool {
        guard !busy else { return false }
        reading = true
        #if DEBUG
        lastExplanation = nil
        #endif
        return true
    }

    /// The models were read (or the controller went).
    static func end() { reading = false }

    /// Says why the agent cannot be started (on the window once it shows no other sheet); the menu item's work ends.
    static func explain(_ message: String, _ detail: String, window: NSWindow?) {
        reading = false
        explaining += 1
        #if DEBUG
        lastExplanation = message + "\n" + detail
        #endif
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        // After a sheet that is closing (its completion runs while it is still attached).
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if let window, window.attachedSheet == nil {
                    alert.beginSheetModal(for: window) { _ in explaining -= 1 }
                } else {
                    alert.ask(then: { _ in explaining -= 1 })
                }
            }
        }
    }

    static func ask(agents: [LocalModelLaunch.Agent], models: [String], folder: String, place: String, window: NSWindow?,
                    start: @escaping (LocalModelLaunch.Agent, String, String) -> Void) {
        let alert = NSAlert()
        alert.messageText = String(localized: "New Agent on Local Model", comment: "New Agent on Local Model (#1121): sheet title")
        alert.informativeText = String(localized: "The agent runs in a new workspace through ollama launch, on a model of \(place). Its turns cost nothing and use no account. Answer in the terminal what Ollama asks (it may offer to change the agent's settings).",
                                       comment: "New Agent on Local Model (#1121): place is 'this Mac' or a host")
        let agentPopUp = NSPopUpButton()
        for agent in agents {
            agentPopUp.addItem(withTitle: agent.displayName)
            agentPopUp.lastItem?.representedObject = agent.rawValue
        }
        let modelPopUp = NSPopUpButton()
        modelPopUp.addItems(withTitles: models)
        let folderField = NSTextField(labelWithString: folder)
        folderField.lineBreakMode = .byTruncatingMiddle
        folderField.toolTip = folder
        folderField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let choose = NSButton(title: String(localized: "Choose…", comment: "New Agent on Local Model (#1121): pick another folder"),
                              target: nil, action: nil)
        let chooser = FolderChooser(field: folderField)
        choose.target = chooser
        choose.action = #selector(FolderChooser.choose(_:))
        let folderRow = NSStackView(views: [folderField, choose])
        folderRow.spacing = 8
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: String(localized: "Agent:", comment: "New Agent on Local Model (#1121)")), agentPopUp],
            [NSTextField(labelWithString: String(localized: "Model:", comment: "New Agent on Local Model (#1121)")), modelPopUp],
            [NSTextField(labelWithString: String(localized: "Folder:", comment: "New Agent on Local Model (#1121)")), folderRow],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 8
        grid.frame = NSRect(x: 0, y: 0, width: 420, height: 92)
        grid.widthAnchor.constraint(equalToConstant: 420).isActive = true
        alert.accessoryView = grid
        alert.addButton(withTitle: String(localized: "Start", comment: "New Agent on Local Model (#1121): start the agent"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        current = (alert, agentPopUp, modelPopUp, folderField)
        reading = false
        let handle: (NSApplication.ModalResponse) -> Void = { response in
            withExtendedLifetime(chooser) {}
            current = nil
            guard response == .alertFirstButtonReturn,
                  let raw = agentPopUp.selectedItem?.representedObject as? String, let agent = LocalModelLaunch.Agent(rawValue: raw),
                  let model = modelPopUp.titleOfSelectedItem else { return }
            start(agent, model, folderField.stringValue)
        }
        if let window, window.attachedSheet == nil {
            alert.beginSheetModal(for: window, completionHandler: handle)
        } else {
            alert.ask(then: handle)
        }
    }

    /// Choose… beside the folder: an open panel on the sheet, folders only.
    private final class FolderChooser: NSObject {
        let field: NSTextField
        init(field: NSTextField) { self.field = field }

        @MainActor @objc func choose(_ sender: NSButton) {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = false
            panel.directoryURL = URL(fileURLWithPath: field.stringValue)
            let apply: (NSApplication.ModalResponse) -> Void = { [field] response in
                guard response == .OK, let url = panel.url else { return }
                field.stringValue = url.path
                field.toolTip = url.path
            }
            if let window = sender.window { panel.beginSheetModal(for: window, completionHandler: apply) } else { apply(panel.runModal()) }
        }
    }

    #if DEBUG
    /// `debug.local_agent`: the sheet's choices and texts, `pick` (agent/model titles), `answer` (button index).
    static func debugState(pick agent: String?, model: String?, folder: String?, answer: Int?, window: NSWindow?) -> JSONValue {
        if let current {
            if let agent { current.agent.selectItem(withTitle: agent) }
            if let model { current.model.selectItem(withTitle: model) }
            if let folder { current.folder.stringValue = folder }
            if let answer, let window, let sheet = window.attachedSheet {
                window.endSheet(sheet, returnCode: NSApplication.ModalResponse(
                    rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + answer))
            }
        } else if answer != nil, let window, let sheet = window.attachedSheet {
            window.endSheet(sheet)
        }
        guard let current else {
            return .object(["sheet": .bool(false), "explanation": lastExplanation.map(JSONValue.string) ?? .null,
                            "busy": .bool(busy),
                            "attached": .bool(window?.attachedSheet != nil)])
        }
        return .object([
            "sheet": .bool(true),
            "title": .string(current.alert.messageText),
            "text": .string(current.alert.informativeText),
            "agents": .array(current.agent.itemTitles.map(JSONValue.string)),
            "agent": current.agent.titleOfSelectedItem.map(JSONValue.string) ?? .null,
            "models": .array(current.model.itemTitles.map(JSONValue.string)),
            "model": current.model.titleOfSelectedItem.map(JSONValue.string) ?? .null,
            "folder": .string(current.folder.stringValue),
            "buttons": .array(current.alert.buttons.map { .string($0.title) }),
        ])
    }
    #endif
}
