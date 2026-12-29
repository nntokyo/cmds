import AppKit
import CmdsCore
import SwiftUI

/// Help › Send Feedback… (#1352): a small window beside the work. No socket method, CLI command or MCP tool opens or sends it: an agent
/// has `track_issue`, which the user turns on.
@MainActor
final class FeedbackWindowController: NSWindowController, NSWindowDelegate {
    static let shared = FeedbackWindowController()

    private let model = FeedbackModel()

    private init() {
        let window = FeedbackWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 560),
                                    styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: true)
        window.title = String(localized: "Send Feedback", comment: "window title (#1352)")
        window.isReleasedWhenClosed = false
        window.identifier = FeedbackWindow.name
        window.contentMinSize = NSSize(width: 620, height: 500)
        let frameName = CmdsEnv.autosaveName("cmds.feedback")
        if frameName.isEmpty || !window.setFrameUsingName(frameName) { window.center() }
        window.setFrameAutosaveName(frameName)
        super.init(window: window)
        window.delegate = self
        window.contentView = NSHostingView(rootView: FeedbackView(model: model, onSend: { FeedbackWindowController.shared.send() }))
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { FeedbackWindowController.shared.model.keepDraft() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc func showFeedback(_ sender: Any?) {
        let isOpen = window?.isVisible == true
        showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        if !isOpen { model.look() }
    }

    #if DEBUG
    /// For `debug.offscreen_snapshot` `feedback`: the window's content, never shown. Nothing can be sent from it.
    func debugView(text: String?, way: FeedbackModel.Way?, mine: Bool, unsure: Bool, size: NSSize) -> NSView {
        model.debugSet(text: text, way: way, unsure: unsure)
        let view = NSHostingView(rootView: FeedbackView(model: model, onSend: {}, tab: mine ? .mine : .write))
        view.frame = NSRect(origin: .zero, size: size)
        return view
    }
    #endif

    func windowDidResignKey(_ notification: Notification) { model.keepDraft() }
    func windowWillClose(_ notification: Notification) { model.keepDraft() }

    /// Sends, after one more question when a part of the text looks private.
    private func send() {
        guard !model.isSending, model.hasText else { return }
        Task {
            if let found = await model.suspicionsNow() { ask(about: found) }
        }
    }

    private func ask(about found: [Feedback.Suspicion]) {
        guard !found.isEmpty, let window else { return go() }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Post this text in public?", comment: "Send Feedback (#1352): the text may hold something private")
        alert.informativeText = String(localized: "It seems to contain: \(found.map(\.name).formatted(.list(type: .and))). Anybody can read the issue, and a copy may stay after it is deleted.",
                                       comment: "Send Feedback (#1352); argument: what was found, such as an e-mail address")
        alert.addButton(withTitle: String(localized: "Go Back", comment: "Send Feedback (#1352): change the text")).keyEquivalent = "\r"
        alert.addButton(withTitle: String(localized: "Send Anyway", comment: "Send Feedback (#1352)")).keyEquivalent = ""
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.go() }
        }
    }

    /// Another text by now: looked at again.
    private func go() {
        if !model.send() { send() }
    }
}

/// Closing it by the keyboard or the menu closes the window, never the pane or the workspace behind it.
final class FeedbackWindow: NSWindow {
    static let name = NSUserInterfaceItemIdentifier("cmds.feedback")

    /// ⌘W and ⇧⌘W, also when the person gave Close Pane another shortcut.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags == .command || flags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// For Close Pane and Close Workspace of the menu, whose target is the main window whichever window has the keyboard. True: it was this
    /// window's, or that of a question over it, which has to be answered first.
    static func takesClose(key: NSWindow? = NSApp.keyWindow) -> Bool {
        guard let key, let window = (key as? FeedbackWindow) ?? (key.sheetParent as? FeedbackWindow) else { return false }
        if window.attachedSheet == nil { window.performClose(nil) } else { NSSound.beep() }
        return true
    }
}

private struct FeedbackView: View {
    @ObservedObject var model: FeedbackModel
    let onSend: () -> Void
    @State var tab = Tab.write
    @FocusState private var focus: Field?
    @State private var deleting: FeedbackItem?

    enum Tab { case write, mine }
    private enum Field { case text, title }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("New Feedback", comment: "Send Feedback tab (#1352)").tag(Tab.write)
                Text("My Feedback", comment: "Send Feedback tab (#1352): what was sent from this Mac").tag(Tab.mine)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .frame(maxWidth: .infinity)
            .overlay(alignment: .trailing) {
                if tab == .write, model.hasText {
                    Button(String(localized: "Write Another", comment: "Send Feedback (#1352): keeps this text and starts an empty one")) {
                        model.startNew()
                        focus = .text
                    }
                    .disabled(model.isSending)
                }
            }
            .padding(10)
            Divider()
            switch tab {
            case .write: write
            case .mine: mine
            }
        }
        .frame(minWidth: 620, minHeight: 500)
        .onAppear { focus = .text }
        .onChange(of: model.isSending) { _, sending in
            // The field lost the keyboard while it was off.
            if !sending, tab == .write, !model.isLocked { focus = .text }
        }
    }

    // MARK: New

    private var write: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                form.frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                Divider()
                preview.frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            Divider()
            footer
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker(selection: $model.item.kind) {
                ForEach(Feedback.Kind.allCases, id: \.self) { Text($0.name).tag($0) }
            } label: {
                Text("What is it about?", comment: "Send Feedback (#1352)")
            }
            .pickerStyle(.radioGroup)
            Text("What happened, or what would help?", comment: "Send Feedback (#1352): label of the text")
                .font(.headline)
            TextEditor(text: $model.item.text)
                .font(.body)
                .focused($focus, equals: .text)
                .onKeyPress(.tab) {
                    // While Japanese is being typed the key belongs to the input method.
                    if (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true { return .ignored }
                    focus = .title
                    return .handled
                }
                .accessibilityLabel(Text("What happened, or what would help?", comment: "Send Feedback (#1352): label of the text"))
                .frame(minHeight: 90)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color(nsColor: .separatorColor)))
            TextField(text: Binding(get: { model.item.title ?? "" }, set: { model.item.title = $0.isEmpty ? nil : $0 }),
                      prompt: Text(verbatim: Feedback.title(from: model.item.text))) {
                Text("Title", comment: "Send Feedback (#1352)")
            }
            .focused($focus, equals: .title)
            .disabled(model.item.commentOn != nil)
            similar
        }
        .padding(12)
        .disabled(model.isLocked)
    }

    @ViewBuilder private var similar: some View {
        let similar = model.preview.similar
        if let number = model.item.commentOn {
            HStack {
                Text("Goes to issue #\(String(number)) as a comment.", comment: "Send Feedback (#1352)")
                Button(String(localized: "New Issue Instead", comment: "Send Feedback (#1352)")) { model.item.commentOn = nil }
            }
        } else if !similar.isEmpty {
            Text("Similar open issues: add yours to one of them?", comment: "Send Feedback (#1352)").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(similar, id: \.number) { issue in
                        HStack(alignment: .firstTextBaseline) {
                            if let url = URL(string: FeedbackSender.url(issue.number)) {
                                Link(destination: url) { Text(verbatim: "#\(issue.number) \(issue.title)").lineLimit(2).multilineTextAlignment(.leading) }
                            }
                            Spacer(minLength: 8)
                            Button(String(localized: "Comment", comment: "Send Feedback (#1352): add the text to this issue")) {
                                model.item.commentOn = issue.number
                            }
                            .controlSize(.small)
                            .accessibilityLabel(Text("Add my text to issue #\(String(issue.number))", comment: "Send Feedback (#1352)"))
                        }
                    }
                }
            }
            .frame(maxHeight: 110)
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("This is what will be sent", comment: "Send Feedback (#1352): heading of the preview").font(.headline)
            Text("It goes to a public page: anybody can read it.", comment: "Send Feedback (#1352)")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if model.item.commentOn == nil { Text(model.preview.title).bold() }
                    Text(model.preview.body).font(.system(.callout, design: .monospaced))
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(8)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color(nsColor: .separatorColor)))
            if model.isCut {
                Text("Only the first \(Feedback.maxTextLength.formatted()) characters are sent.", comment: "Send Feedback (#1352): the text is too long")
                    .font(.callout)
            }
            if !model.preview.suspicions.isEmpty {
                Label {
                    Text("Marked: \(model.preview.suspicions.map(\.name).formatted(.list(type: .and)))", comment: "Send Feedback (#1352): parts that look private; argument: their kinds")
                } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                .font(.callout)
            }
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Feedback.Fact.allCases.filter { model.facts.values[$0] != nil }, id: \.self) { fact in
                        Toggle(isOn: Binding(get: { !model.item.leftOut.contains(fact) },
                                             set: { if $0 { model.item.leftOut.remove(fact) } else { model.item.leftOut.insert(fact) } })) {
                            Text(verbatim: "\(fact.name): \(model.facts.values[fact] ?? "")")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text("About This Mac", comment: "Send Feedback (#1352): the facts sent along, each can be left out")
            }
            .disabled(model.isLocked)
        }
        .padding(12)
    }

    private var footer: some View {
        HStack(alignment: .center, spacing: 10) {
            if model.isSending { ProgressView().controlSize(.small) }
            VStack(alignment: .leading, spacing: 4) {
                if let message = model.message {
                    HStack {
                        Text(message.text).foregroundStyle(message.isProblem ? Color.red : Color.primary)
                        if message.offersAgain {
                            Button(String(localized: "Write as New", comment: "Send Feedback (#1352): the same text as a new one")) { model.writeAgain() }
                        }
                        if message.offersBrowser, model.way != .browser {
                            Button(String(localized: "Continue in Browser", comment: "Send Feedback (#1352): opens the issue page with the text")) {
                                model.chooseBrowser()
                                onSend()
                            }
                        }
                        if let url = message.url { Link(String(localized: "Open on GitHub", comment: "Send Feedback (#1352)"), destination: url) }
                    }
                } else if model.item.state == .unsure {
                    Text("This may have arrived, so it cannot be changed. When you try again, cmds first checks whether it is there. For something else, use Write Another.",
                         comment: "Send Feedback (#1352): the end of an earlier try is not known")
                        .foregroundStyle(.secondary)
                }
                // Always: nothing is sent under a name that is not shown.
                Text(note).foregroundStyle(.secondary)
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(model.way == .browser ? String(localized: "Continue in Browser", comment: "Send Feedback (#1352): opens the issue page with the text")
                   : String(localized: "Send", comment: "Send Feedback (#1352)"), action: onSend)
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(!model.hasText || model.isSending || model.way == .looking)
        }
        .padding(12)
    }

    private var note: String {
        switch model.way {
        case .looking: String(localized: "Looking for the GitHub CLI…", comment: "Send Feedback (#1352)")
        case .cli(let account) where account.isEmpty:
            String(localized: "cmds could not read the name of your GitHub account. Send reads it again, and sends nothing before you have seen it.", comment: "Send Feedback (#1352): Send is the button")
        case .cli(let account): String(localized: "Will be public, from your GitHub account \(account).", comment: "Send Feedback (#1352); argument: the account's name")
        case .browser:
            String(localized: "Your browser opens a public GitHub page, and you send the text there. You need a GitHub account.", comment: "Send Feedback (#1352)")
        }
    }

    // MARK: Mine

    @ViewBuilder private var mine: some View {
        if model.items.isEmpty {
            Text("No drafts, and nothing sent from this Mac yet.", comment: "Send Feedback (#1352)")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(model.items) { item in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: item.shownTitle).lineLimit(1)
                        HStack(spacing: 6) {
                            Text(state(item))
                            Text(item.changedAt, format: .dateTime.year().month().day())
                        }
                        .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if case .sent(_, let address) = item.state, let url = URL(string: address) {
                        Link(String(localized: "Open on GitHub", comment: "Send Feedback (#1352)"), destination: url)
                    } else {
                        Button(String(localized: "Edit", comment: "Send Feedback (#1352): go on with a draft")) { model.edit(item); tab = .write }
                        Button(String(localized: "Delete…", comment: "Send Feedback (#1352): a draft on this Mac")) { deleting = item }
                    }
                }
                .padding(.vertical, 2)
                .accessibilityElement(children: .contain)
            }
            .disabled(model.isSending)
            .confirmationDialog(Text("Delete this text from this Mac?", comment: "Send Feedback (#1352): a draft"),
                                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { item in
                Button(String(localized: "Delete", comment: "Send Feedback (#1352): a draft on this Mac"), role: .destructive) { model.delete(item) }
            } message: { item in
                Text(verbatim: item.shownTitle)
            }
        }
    }

    private func state(_ item: FeedbackItem) -> String {
        switch item.state {
        case .draft: String(localized: "Draft", comment: "Send Feedback (#1352): not sent")
        case .unsure: String(localized: "Not known whether it arrived", comment: "Send Feedback (#1352)")
        case .inBrowser: String(localized: "Opened in the browser", comment: "Send Feedback (#1352)")
        case .sent(let number, _):
            switch model.states[number] {
            case .open?: "#\(number) · " + IssuesBrowser.strings.open
            case .closed?: "#\(number) · " + IssuesBrowser.strings.closed
            case nil: "#\(number)"
            }
        }
    }
}

private extension Feedback.Kind {
    var name: String {
        switch self {
        case .broken: String(localized: "Something is broken", comment: "Send Feedback (#1352): kind")
        case .hardToUse: String(localized: "Hard to use", comment: "Send Feedback (#1352): kind")
        case .wish: String(localized: "I would like…", comment: "Send Feedback (#1352): kind")
        }
    }
}

private extension Feedback.Fact {
    var name: String {
        switch self {
        case .cmdsVersion: "cmds"
        case .macOSVersion: "macOS"
        case .macModel: "Mac"
        case .memory: String(localized: "Memory", comment: "Send Feedback (#1352): the Mac's memory size")
        case .memoryPressure: String(localized: "Memory pressure", comment: "Send Feedback (#1352)")
        case .language: String(localized: "Language", comment: "Send Feedback (#1352): the app's language")
        }
    }
}

private extension Feedback.Suspicion {
    var name: String {
        switch self {
        case .secret: String(localized: "a key or password", comment: "Send Feedback (#1352): what the text seems to contain")
        case .email: String(localized: "an e-mail address", comment: "Send Feedback (#1352): what the text seems to contain")
        case .homeFolder: String(localized: "a path in a home folder", comment: "Send Feedback (#1352): what the text seems to contain")
        case .mention: String(localized: "an @name, whose GitHub account is notified", comment: "Send Feedback (#1352): what the text seems to contain")
        }
    }
}
