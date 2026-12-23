import AppKit
import CmdsCore

/// The own terminal engine (#1047, docs/internals/terminal-engine.md stage 4 step 2): `TerminalSurface` over a
/// `VTSession`, drawn by the Metal renderer, so the app's paths (agents, schedules, the phone's sync, export)
/// run on it. DEBUG builds only, with `CMDS_TERMINAL_ENGINE=cmds` (`TerminalEngineProvider`), until stage 5.
@MainActor
final class VTTerminalEngine: TerminalEngine {
    func makeSurface(config: TerminalLaunchConfig) -> TerminalSurface {
        do {
            return try VTTerminalSurface(config: config)
        } catch {
            return FallbackSurface(config: config, message: "the terminal could not start: \(error)")
        }
    }
}

@MainActor
final class VTTerminalSurface: TerminalSurface {
    weak var delegate: TerminalSurfaceDelegate?
    private let session: VTSession
    private let terminalView: VTTerminalView
    private let waitAfterCommand: Bool
    private var closed = false
    /// The program has ended (a surface launched with `waitAfterCommand` stays open after it).
    private var exited = false
    private var commandTimer = VTHostRequests.CommandTimer()
    private(set) var title: String
    private(set) var workingDirectory: String?

    var view: NSView { terminalView }
    var lastKeyDownAt: Date? { terminalView.lastKeyDownAt }
    var lastKeyWasReturn: Bool { terminalView.lastKeyWasReturn }
    var isComposing: Bool {
        guard let window = terminalView.window, window.isKeyWindow, window.firstResponder === terminalView else { return false }
        return terminalView.hasMarkedText()
    }
    func noteHumanInput() { terminalView.lastKeyDownAt = Date() }

    init(config: TerminalLaunchConfig) throws {
        let launch = Self.launch(config)
        // A first size; the view sets the real one on its first layout (SIGWINCH).
        let pty = try VTPTY(executable: launch.arguments[0], arguments: launch.arguments,
                            environment: launch.environment, workingDirectory: launch.workingDirectory,
                            size: VTPTYSize(rows: 24, columns: 80))
        session = VTSession(pty: pty, rows: 24, columns: 80,
                            scrollbackLimits: VTConfiguration.current(isDark: true).scrollback)
        waitAfterCommand = config.waitAfterCommand
        workingDirectory = launch.workingDirectory
        title = launch.title
        terminalView = VTTerminalView(session: session)
        terminalView.owner = self
        session.onOutput = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                self.terminalView.outputArrived()
            }
        }
        session.onSearchUpdate = { [weak self] total, selected in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                self.delegate?.terminalSurface(self, searchDidUpdate: total, selected: selected)
            }
        }
        session.onSearchHighlightsChange = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                self.terminalView.needsDisplay = true
            }
        }
        session.onEvents = { [weak self] events in MainActor.assumeIsolated { self?.handle(events) } }
        session.onExit = { [weak self] status in MainActor.assumeIsolated { self?.handleExit(status) } }
        // Until the view is in a window that shows; one opened in the background may never have been.
        session.show(false)
        session.start()
    }

    /// The command line, environment and folder libghostty would start for `config` (termio/Exec.zig): the login
    /// shell, or the command through bash's `exec -l`, both under login(1), with its integration's environment.
    private static func launch(_ config: TerminalLaunchConfig)
        -> (arguments: [String], environment: [String], workingDirectory: String?, title: String) {
        let base = ProcessInfo.processInfo.environment.merging(config.environment) { _, new in new }
        let shell = config.command.flatMap { $0.isEmpty ? nil : $0 } ?? base["SHELL"].flatMap { $0.isEmpty ? nil : $0 }
            ?? "/bin/zsh"
        let resources = Bundle.main.resourceURL?.appendingPathComponent("ghostty").path
        var options = VTShellEnvironment.Options(
            resourcesDirectory: resources.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil },
            executableDirectory: Bundle.main.executableURL?.deletingLastPathComponent().path,
            termProgramVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
        options.home = NSHomeDirectory()
        let built = VTShellEnvironment.build(base: base, command: shell, options: options)
        let arguments: [String]
        if let user = VTShellCommand.currentUser() {
            arguments = VTShellCommand.login(user: user.name, hushlogin: user.hushlogin, shell: built.command)
        } else {
            arguments = ["/bin/bash", "--noprofile", "--norc", "-c", "exec -l \(built.command)"]
        }
        let directory = config.workingDirectory.flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        let first = shell.split(separator: " ").first.map(String.init) ?? shell
        return (arguments, built.environment.map { "\($0.key)=\($0.value)" }, directory,
                (first as NSString).lastPathComponent)
    }

    // MARK: Input

    func sendText(_ text: String) { deliver(text, typed: false) }
    func typeText(_ text: String) { deliver(text, typed: true) }

    func pasteText(_ text: String) {
        guard !closed, !text.isEmpty else { return }
        // The session scrolls back to the output (libghostty's paste always does).
        session.paste(text)
        terminalView.needsDisplay = true
    }

    private func deliver(_ text: String, typed: Bool) {
        guard !closed else { return }
        // Text and keys from the app scroll back to the output, as libghostty's text and key input do.
        if session.scrollViewport(.active) { terminalView.needsDisplay = true }
        for piece in VTTextInput.pieces(text) {
            switch piece {
            case .text(let run):
                // Typed text never goes in a bracketed paste; sent text is pasted as libghostty's
                // `ghostty_surface_text` does (bracketed when the program asked for it).
                if typed { _ = session.send(Array(run.utf8)) } else { session.paste(run) }
            case .key(let key, let mods, let unshifted):
                _ = session.key(VTKeyEvent(key: key, mods: mods, unshiftedCodepoint: unshifted))
            case .raw(let bytes):
                _ = session.send(bytes)
            }
        }
    }

    func focus() {
        guard let window = terminalView.window else { return }
        window.makeFirstResponder(terminalView.keyboardRedirect ?? terminalView)
    }

    var keyboardRedirect: NSView? {
        get { terminalView.keyboardRedirect }
        set { terminalView.keyboardRedirect = newValue }
    }

    // MARK: Reading

    var gridSize: (rows: Int, cols: Int)? { session.gridSize }
    var cursorPosition: (row: Int, col: Int)? { session.viewportCursorPosition }
    var foregroundProcessGroupID: pid_t? { session.foregroundProcessGroupID }
    var shellPromptState: ShellPromptState? { session.shellPromptState }
    func visibleText() -> String { session.visibleText() }
    func visibleStyledRows() -> [StyledRow]? { session.visibleStyledRows() }
    func scrollbackText(maxLines: Int) -> String { session.scrollbackText(maxLines: maxLines) }
    func scrollbar() -> TerminalScrollbar? { session.scrollbar() }
    func historyRows(maxRows: Int) -> [String]? { session.historyRows(maxRows: maxRows) }
    func historyStyledRows(maxRows: Int) -> [StyledRow]? { session.historyStyledRows(maxRows: maxRows) }
    func screenRows(_ range: Range<Int>) -> [String]? { session.screenRows(range) }

    /// Plain text, or the VT form `ghostty_surface_read_text_vt` writes (Export Scrollback with colours).
    func screenText(_ rows: ClosedRange<Int>, ansi: Bool) -> String? {
        session.screenText(rows, ansi: ansi)
    }

    func cellRect(viewportRow row: Int, column: Int, width: Int) -> NSRect? {
        terminalView.cellRect(row: row, column: column, width: width)
    }

    // MARK: Search (CmdsCore's port of libghostty's search, on a queue of its own)

    func search(_ needle: String) {
        guard !closed else { return }
        session.search(needle)
        if needle.isEmpty { terminalView.needsDisplay = true }
    }

    func navigateSearch(next: Bool) {
        guard !closed else { return }
        session.navigateSearch(next: next)
    }

    func endSearch() {
        guard !closed else { return }
        session.endSearch()
        terminalView.needsDisplay = true
    }

    /// Screen row `row` at the viewport's top (libghostty's `scroll_to_row`); at or below the grid's top row the
    /// viewport follows the output. The engine's own search scrolls to its selected hit itself.
    func scroll(toRow row: Int) {
        guard !closed else { return }
        if session.scrollViewport(.row(max(0, row))) { terminalView.needsDisplay = true }
    }

    func close() {
        guard !closed else { return }
        closed = true
        terminalView.closed = true
        session.close()
        delegate?.terminalSurfaceDidClose(self)
    }

    // MARK: From the view

    func viewDidBecomeFocused() {
        guard !closed else { return }
        delegate?.terminalSurfaceDidBecomeFocused(self)
    }

    func viewDidReceiveKeyInput() {
        guard !closed else { return }
        delegate?.terminalSurfaceDidReceiveKeyInput(self)
    }

    /// ⌘-click on a link: true when the pane opened it (a file path in a preview pane, a server's localhost).
    func openLink(_ link: String) -> Bool {
        guard !closed else { return false }
        return delegate?.terminalSurface(self, openLink: link) ?? false
    }

    // MARK: From the program

    private func handle(_ events: [VTEvent]) {
        for event in events {
            guard !closed else { return }
            switch event {
            case .bell:
                delegate?.terminalSurfaceDidRingBell(self)
            case .reply:
                break // answered by the session
            case .title(let newTitle):
                guard newTitle != title else { continue }
                title = newTitle
                delegate?.terminalSurface(self, didChangeTitle: newTitle)
            case .workingDirectory(let path):
                guard path != workingDirectory else { continue }
                workingDirectory = path
                delegate?.terminalSurface(self, didChangeWorkingDirectory: path)
            case .notification(let title, let body):
                delegate?.terminalSurface(self, didPostNotification: title, body: body)
            case .progress(let state, let percent):
                delegate?.terminalSurface(self, didReportProgress: TerminalProgress.fromGhostty(state: state,
                                                                                                progress: percent ?? -1))
            case .promptMark(let kind, let exitCode):
                if let finished = commandTimer.mark(kind, exitCode: exitCode) {
                    delegate?.terminalSurface(self, commandFinishedWithExitCode: finished.exitCode,
                                              duration: finished.duration)
                }
            case .clipboardWrite(let target, let text):
                // libghostty's default (`clipboard-write = allow`); only the standard clipboard exists on macOS.
                guard VTHostRequests.Clipboard(target: target) == .standard else { continue }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            case .clipboardRead(let target):
                confirmClipboardRead(VTHostRequests.Clipboard(target: target))
            case .pointerShape(let shape):
                terminalView.showPointer(shape)
            }
        }
    }

    /// OSC 52 read: answered only after a person allows it, as `GhosttyRuntime.confirmReadClipboard` asks
    /// (`clipboard-read = ask`); denied, or without the standard clipboard, the program gets no answer. The answer
    /// goes only to the program that asked: not once the foreground process group has changed or the program ended.
    private func confirmClipboardRead(_ clipboard: VTHostRequests.Clipboard) {
        guard clipboard == .standard, !exited, let text = NSPasteboard.general.string(forType: .string) else { return }
        let asker = session.foregroundProcessGroupID
        let shown = 2000
        let detail = text.count > shown
            ? String(text.prefix(shown)) + "\n\n" + String(localized: "… and \(text.count - shown) more characters.")
            : text
        terminalView.presentConfirmation(
            message: String(localized: "A program in this terminal wants to read the clipboard. Allow it?"),
            detail: detail
        ) { [weak self] allowed in
            guard allowed, let self, !self.closed, !self.exited, self.session.foregroundProcessGroupID == asker
            else { return }
            _ = self.session.send(VTHostRequests.clipboardReply(clipboard, text: text))
        }
    }

    private func handleExit(_ status: VTPTY.ExitStatus) {
        guard !closed else { return }
        exited = true
        if waitAfterCommand {
            delegate?.terminalSurfaceChildDidExit(self)
            return
        }
        let code: Int
        switch status {
        case .exited(let value): code = Int(value)
        case .signaled(let signal): code = 128 + Int(signal)
        }
        delegate?.terminalSurface(self, shellExitedWithCode: code)
        close()
    }
}
