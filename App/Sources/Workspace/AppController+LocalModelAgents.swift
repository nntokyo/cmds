import AppKit
import CmdsCore

/// Agents on a local model (#1121 step 4): File › New Agent on Local Model… asks for an agent (Claude Code, Codex,
/// OpenCode or Qwen Code, those installed), one of the model server's models (not Ollama's cloud ones) and a folder,
/// then opens a workspace whose shell is typed `ollama launch <agent> --model <model>` (`LocalModelLaunch.command`).
/// While that agent runs the pane is marked local (`Pane.localModel`): no cost, no account limits, its model shown.
extension AppController {
    /// What a launch keeps in the pane queue (`PaneQueue.Item.from`).
    static let localModelLaunchSource = "local-model.launch"
    /// A launch not typed by then is taken out: the new shell never got ready, and an agent must not start later by
    /// itself.
    static let localModelLaunchDeadline: TimeInterval = 30

    /// `ollama` as the shell finds it; DEBUG builds take a stand-in's path from `CMDS_DEBUG_OLLAMA` (tests never run a
    /// real `ollama launch`: it may change the agent's settings).
    static var ollamaForLaunch: String {
        #if DEBUG
        ProcessInfo.processInfo.environment["CMDS_DEBUG_OLLAMA"] ?? "ollama"
        #else
        "ollama"
        #endif
    }

    /// Opens a workspace in `folder` and types the launch into its shell once it waits at an empty prompt. The
    /// workspace's pane id.
    @discardableResult
    func startLocalModelAgent(_ launch: LocalModelLaunch, folder: String) throws -> String {
        let command: String
        do {
            command = try launch.command(executable: Self.ollamaForLaunch)
        } catch LocalModelLaunch.LaunchError.unsafeModel(let model) {
            throw RPCError.invalidParams("not a model name Ollama uses: \(model)")
        } catch LocalModelLaunch.LaunchError.unsafeServer(let address) {
            throw RPCError.invalidParams("the model server's address cannot be handed to Ollama: \(address)")
        } catch {
            throw RPCError.invalidParams("Ollama's cloud service is not a local model server")
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw RPCError.invalidParams("no such folder: \(folder)")
        }
        let info = createWorkspace(title: "\(launch.agent.displayName) · \(launch.model)", cwd: folder)
        guard let pane = workspace(id: info.id)?.focusedPane else { throw RPCError.notFound("the new workspace has no pane") }
        pane.localModel = (launch, Date())
        do {
            try paneQueue.add(text: command, paneID: pane.id, from: Self.localModelLaunchSource, shell: true,
                              expiresAt: Date().addingTimeInterval(Self.localModelLaunchDeadline))
        } catch {
            pane.localModel = nil
            throw error
        }
        emit(.pane(workspaceID: pane.workspaceID, paneID: pane.id))
        return pane.id
    }

    /// The pane's local agent ended: its reports are an account's again.
    func endLocalModel(_ pane: Pane) {
        guard pane.localModel != nil else { return }
        pane.localModel = nil
        emit(.pane(workspaceID: pane.workspaceID, paneID: pane.id))
    }

    private func localModelPane(_ item: PaneQueue.Item) -> Pane? {
        workspaces.lazy.flatMap(\.orderedPanes).first { $0.scheduleTag == item.paneTag && $0.localModel != nil }
    }

    /// The launch's typing ended (`PaneQueueRunner.onEnded`): not typed, the pane is not local; typed, and it already
    /// finished before this was told (Ollama refused at once), likewise.
    func localModelLaunchEnded(_ item: PaneQueue.Item, _ outcome: PaneQueue.Outcome) {
        guard let pane = localModelPane(item), let local = pane.localModel else { return }
        if outcome == .failed || outcome == .cancelled {
            endLocalModel(pane)
        } else if let finished = pane.lastCommand, finished.shellExited != true,
                  LocalModelLaunch.launchEnded(since: local.since, commandFinishedAt: finished.finishedAt,
                                               duration: finished.seconds) {
            endLocalModel(pane)
        }
    }

    /// The launch ran out of time before its shell was ready: a beep, and the pane is an ordinary terminal.
    func localModelLaunchLapsed(_ item: PaneQueue.Item) {
        guard let pane = localModelPane(item) else { return }
        NSSound.beep()
        endLocalModel(pane)
    }

    // MARK: File › New Agent on Local Model…

    /// Where a new local agent works by default: the focused terminal's folder on this Mac, else the home folder.
    var localAgentDefaultFolder: String {
        if let pane = focusedPane, pane.kind == .terminal, pane.ssh == nil, let folder = pane.workingDirectory { return folder }
        return NSHomeDirectory()
    }

    /// File › New Agent on Local Model…: checks that Ollama and an agent are installed and reads the model server's
    /// models (in the background, at most `LocalModelsMonitor.readLimit`), then asks (`LocalAgentSheet`). Says why
    /// when one of them is missing.
    func newAgentOnLocalModel() {
        let endpoint = LocalModelsMonitor.currentEndpoint()
        let place = LocalModelsMonitor.place(of: endpoint)
        let folders = LocalModelLaunch.searchFolders(home: NSHomeDirectory(), path: ProcessInfo.processInfo.environment["PATH"])
        let runs: (String) -> Bool = { path in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
                && FileManager.default.isExecutableFile(atPath: path)
        }
        if endpoint.isOllamaCloud {
            return LocalAgentSheet.explain(String(localized: "Ollama's cloud service is not a local model server",
                                                  comment: "New Agent on Local Model (#1121): the server set is ollama.com"),
                                           String(localized: "Set your own model server in Settings › Agents › Local models.",
                                                  comment: "New Agent on Local Model (#1121)"), window: window)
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
            guard let self else { return }
            switch result {
            case .failure(let error):
                LocalAgentSheet.explain(String(localized: "Cannot read the models", comment: "New Agent on Local Model (#1121)"),
                                        LocalModelsMonitor.problem(error, place: place, worthSaying: true) ?? "", window: self.window)
            case .success(let read):
                let models = LocalModelLaunch.localModels(read.installed)
                guard !models.isEmpty else {
                    return LocalAgentSheet.explain(
                        String(localized: "No local model on \(place)", comment: "New Agent on Local Model (#1121): place is 'this Mac' or a host"),
                        String(localized: "Download one in a terminal with ollama pull and a model name, then try again. Ollama's cloud models are not offered: their prompts leave your computers.",
                               comment: "New Agent on Local Model (#1121): only cloud models or none"), window: self.window)
                }
                // A model in memory first: it answers at once.
                let inMemory = models.first { name in read.loaded.contains { $0.name == name } }
                LocalAgentSheet.ask(agents: agents, models: models, preferredModel: inMemory, folder: folder, place: place,
                                    window: self.window) { [weak self] agent, model, folder in
                    guard let self else { return }
                    do {
                        try self.startLocalModelAgent(LocalModelLaunch(agent: agent, model: model, endpoint: endpoint), folder: folder)
                    } catch {
                        NSSound.beep()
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
    /// The last explanation shown (tests).
    private(set) static var lastExplanation: String?

    static func explain(_ message: String, _ detail: String, window: NSWindow?) {
        lastExplanation = message + "\n" + detail
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        if let window, window.attachedSheet == nil { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    static func ask(agents: [LocalModelLaunch.Agent], models: [String], preferredModel: String?, folder: String,
                    place: String, window: NSWindow?,
                    start: @escaping (LocalModelLaunch.Agent, String, String) -> Void) {
        guard current == nil else { return NSSound.beep() }
        lastExplanation = nil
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
        if let preferredModel { modelPopUp.selectItem(withTitle: preferredModel) }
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
            handle(alert.runModal())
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
