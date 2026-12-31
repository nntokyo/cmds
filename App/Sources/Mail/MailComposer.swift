import AppKit
import CmdsCore
import SwiftUI
import UniformTypeIdentifiers

/// A mail being written (#1445). It is saved on the Mac a second after each change. Nothing leaves before the person pressed Send and
/// `undoTime` went by; a pane that closes or a cmds that quits before that leaves a draft.
@MainActor
final class MailComposer: ObservableObject {
    enum Phase: Equatable { case writing, waiting, sending, looking }

    static let undoTime: Double = 6
    nonisolated static let drafts = MailDrafts(support: CmdsEnv.supportDirectoryURL())
    /// One for all panes: it knows what is on its way.
    static let sender = MailSender(drafts, connect: MailModel.connect)
    /// Open in a pane: two would write over each other.
    private(set) static var open: Set<UUID> = []

    let account: MailAccount
    @Published var draft: MailDraft { didSet { if draft != oldValue, phase == .writing { changed() } } }
    @Published private(set) var phase = Phase.writing
    @Published var problem: String?
    /// To be answered before it goes.
    @Published var asks: [MailDraft.Warning]?
    @Published var asksAgain = false

    private let first: MailDraft
    private var saving: Task<Void, Never>?
    private var soon: Task<Void, Never>?
    private var sending: Task<Void, Never>?
    /// It is over: sent, deleted, or put aside.
    var onEnd: (() -> Void)?
    /// Put aside, and on the disk: the list of drafts can show it.
    var onFree: (() -> Void)?

    init(_ draft: MailDraft, from account: MailAccount) {
        self.draft = draft
        self.account = account
        first = draft
        Self.open.insert(draft.id)
    }

    // MARK: The draft

    private func changed() {
        problem = nil
        soon?.cancel()
        soon = Task { [weak self] in
            guard (try? await Task.sleep(nanoseconds: 1_000_000_000)) != nil else { return }
            self?.save()
        }
    }

    /// One after the other: an older text must not come last.
    private func save() {
        soon?.cancel()
        let before = saving
        // Read once it is its turn: a file that was being attached is in it. It holds the composer until the text is on the disk.
        saving = Task {
            await before?.value
            let draft = draft
            do { try await Task.detached { try Self.drafts.save(draft) }.value } catch {
                problem = String(localized: "The draft could not be saved on this Mac.", comment: "mail composer (#1445)")
            }
        }
    }

    func add(_ urls: [URL]) {
        guard phase == .writing else { return }
        for url in urls {
            attach(name: url.lastPathComponent, type: UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream") { try Data(contentsOf: url) }
        }
    }

    func attach(name: String, type: String, _ data: @escaping @Sendable () throws -> Data) {
        soon?.cancel()
        let before = saving
        saving = Task { [weak self] in
            await before?.value
            guard let draft = self?.draft else { return }
            do {
                let files = try await Task.detached { () -> [MailDraft.File] in
                    var draft = draft
                    try Self.drafts.add(try data(), name: name, type: type, to: &draft)
                    return draft.files
                }.value
                self?.draft.files = files
            } catch MailDrafts.Problem.tooLarge {
                self?.problem = String(localized: "“\(name)” was not attached: all files together may be 18 MB.", comment: "mail composer (#1445)")
            } catch {
                self?.problem = String(localized: "“\(name)” could not be attached.", comment: "mail composer (#1445)")
            }
        }
    }

    func remove(_ file: MailDraft.File) {
        guard phase == .writing else { return }
        soon?.cancel()
        let before = saving
        saving = Task {
            await before?.value
            let draft = draft
            do {
                self.draft.files = try await Task.detached {
                    var draft = draft
                    try Self.drafts.remove(file, from: &draft)
                    return draft.files
                }.value
            } catch { problem = String(localized: "The draft could not be saved on this Mac.", comment: "mail composer (#1445)") }
        }
    }

    func chooseFiles(in window: NSWindow?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { [weak self] answer in if answer == .OK { self?.add(panel.urls) } }
    }

    // MARK: Send

    /// `asked`: the person saw the warnings, or what is said of one that was perhaps sent.
    func send(asked: Bool = false) {
        guard phase == .writing else { return }
        problem = nil
        if let mistake = draft.mistakes.first {
            problem = switch mistake {
            case .noRecipient: String(localized: "Enter a recipient.", comment: "mail composer (#1445)")
            case .address(let text): String(localized: "“\(text)” is not an address cmds can send to.", comment: "mail composer (#1445)")
            }
            return
        }
        if !asked {
            if draft.state == .perhapsSent { asksAgain = true; return }
            let warnings = draft.warnings
            if !warnings.isEmpty { asks = warnings; return }
        }
        phase = .waiting
        save()
        sending = Task { [weak self] in
            // Cancelled by Undo, or the pane's end.
            guard (try? await Task.sleep(nanoseconds: UInt64(Self.undoTime * 1_000_000_000))) != nil else { return }
            await self?.sendNow()
        }
    }

    func undo() {
        guard phase == .waiting else { return }
        sending?.cancel()
        phase = .writing
    }

    private func sendNow() async {
        guard phase == .waiting else { return }
        phase = .sending
        await saving?.value
        // Not saved, not sent: what the server gets is what is on the disk.
        guard problem == nil else { return phase = .writing }
        let id = draft.id
        do {
            guard let password = try await MailAccountStore.password(of: account) else {
                problem = String(localized: "No password is saved for this account. Add the account again.", comment: "mail pane (#1444)")
                return phase = .writing
            }
            switch try await Self.sender.send(id, from: account, password: password, again: draft.state == .perhapsSent) {
            case .sent(isCopied: true): return end()
            case .sent(isCopied: false), .perhapsSent: break
            }
        } catch {
            problem = if case MailProblem.recipients(let refused) = error {
                String(localized: "Not sent: the server refused \(refused.joined(separator: ", ")).", comment: "mail composer (#1445)")
            } else {
                String(localized: "Not sent.", comment: "mail composer (#1445)") + " " + MailProblem.text(of: error)
            }
        }
        // Gone: its account was removed meanwhile.
        guard let saved = await Task.detached(operation: { Self.drafts.draft(id) }).value else { return end() }
        draft = saved
        phase = .writing
    }

    /// Of one that was perhaps sent: what the account's Sent folder says.
    func look() {
        guard phase == .writing, draft.state == .perhapsSent else { return }
        phase = .looking
        problem = nil
        Task {
            var answer: Bool?
            if let password = try? await MailAccountStore.password(of: account) { answer = await Self.sender.isInSent(draft.id, from: account, password: password) }
            phase = .writing
            switch answer {
            case true?:
                told = String(localized: "It was sent: it is in the Sent folder.", comment: "mail composer (#1445)")
            case false?:
                problem = String(localized: "It is not in the Sent folder. It may have arrived nevertheless: ask the recipient before you send it again.", comment: "mail composer (#1445)")
            case nil:
                problem = String(localized: "The Sent folder could not be looked at.", comment: "mail composer (#1445)")
            }
        }
    }

    /// The end of the matter: nothing is left to do but to close.
    @Published private(set) var told: String?

    /// Only the copy in the Sent folder.
    func copyAgain() {
        guard phase == .writing, draft.state == .sent else { return }
        phase = .sending
        Task {
            if let password = try? await MailAccountStore.password(of: account), await Self.sender.copyAgain(draft.id, from: account, password: password) { return end() }
            problem = String(localized: "The copy could not be made.", comment: "mail composer (#1445)")
            phase = .writing
        }
    }

    // MARK: The end

    private func end() {
        soon?.cancel()
        Self.open.remove(draft.id)
        onEnd?()
    }

    /// Kept for later; one that nobody wrote in goes.
    func close() {
        guard phase != .sending else { return }
        if told != nil { return end() }
        undo()
        if draft == first, draft.state == .writing, !isKept { return delete() }
        save()
        let saving = saving
        // Free for another pane once it is on the disk.
        Task { [id = draft.id] in
            await saving?.value
            Self.open.remove(id)
            onFree?()
        }
        onEnd?()
    }

    /// All that was to be written is on the disk.
    func settled() async { await saving?.value }

    /// It was a draft before it was opened here.
    var isKept = false

    func delete() {
        guard phase != .sending else { return }
        undo()
        soon?.cancel()
        let (id, before) = (draft.id, saving)
        Task {
            await before?.value
            await Task.detached { try? Self.drafts.remove(id) }.value
            Self.open.remove(id)
        }
        onEnd?()
    }
}

struct MailComposerView: View {
    @ObservedObject var composer: MailComposer
    @State private var asksDelete = false
    @State private var showsCopies = false

    var body: some View {
        // One that was perhaps sent goes again as it was, or not at all: the same mail twice, not two different ones.
        let isLocked = composer.phase != .writing || composer.draft.state != .writing || composer.told != nil
        VStack(spacing: 0) {
            bar(isLocked)
            Divider()
            if let told = composer.told { note(told) } else if let notice { note(notice) }
            if let problem = composer.problem { note(problem) }
            VStack(spacing: 6) {
                field(String(localized: "To", comment: "mail composer (#1445)"), $composer.draft.to)
                if showsCopies || !composer.draft.cc.isEmpty || !composer.draft.bcc.isEmpty {
                    field(String(localized: "Cc", comment: "mail composer (#1445)"), $composer.draft.cc)
                    field(String(localized: "Bcc", comment: "mail composer (#1445)"), $composer.draft.bcc)
                }
                field(String(localized: "Subject", comment: "mail composer (#1445)"), $composer.draft.subject)
            }
            .padding(10).disabled(isLocked)
            Divider()
            TextEditor(text: $composer.draft.text).font(.body).scrollContentBackground(.hidden).padding(6).disabled(isLocked)
                .accessibilityLabel(String(localized: "Text of the mail", comment: "mail composer (#1445)"))
            if !composer.draft.files.isEmpty { files(isLocked) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            composer.add(urls.filter(\.isFileURL))
            return !isLocked
        }
        .confirmationDialog(String(localized: "Send it like this?", comment: "mail composer (#1445)"), isPresented: .init(get: { composer.asks != nil }, set: { if !$0 { composer.asks = nil } }),
                            presenting: composer.asks) { _ in
            Button(String(localized: "Send", comment: "mail composer (#1445)")) { composer.send(asked: true) }
        } message: { Text($0.map(\.text).joined(separator: "\n")) }
        .confirmationDialog(String(localized: "Send it again?", comment: "mail composer (#1445)"), isPresented: $composer.asksAgain) {
            Button(String(localized: "Send It a Second Time", comment: "mail composer (#1445)"), role: .destructive) { composer.send(asked: true) }
        } message: { Text(String(localized: "It may have arrived already. Then its recipients get it twice.", comment: "mail composer (#1445)")) }
        .confirmationDialog(String(localized: "Delete this draft?", comment: "mail composer (#1445)"), isPresented: $asksDelete) {
            Button(String(localized: "Delete"), role: .destructive) { composer.delete() }
        }
    }

    private var notice: String? {
        switch composer.draft.state {
        case .perhapsSent: String(localized: "Perhaps sent already: the connection ended before the server answered. Look in the Sent folder before you do anything else. cmds does not send it again by itself.", comment: "mail composer (#1445)")
        case .sent: String(localized: "Sent. Its copy in the Sent folder could not be made.", comment: "mail composer (#1445)")
        case .writing, .sending: nil
        }
    }

    private func bar(_ isLocked: Bool) -> some View {
        HStack(spacing: 8) {
            Button { composer.close() } label: { Image(systemName: "chevron.left") }
                .help(String(localized: "Keep as a draft and close", comment: "mail composer (#1445)"))
                .accessibilityLabel(String(localized: "Keep as a draft and close", comment: "mail composer (#1445)")).disabled(composer.phase == .sending)
            Text(String(localized: "From: \(composer.account.address)", comment: "mail composer (#1445)")).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            switch composer.phase {
            case .writing where composer.told != nil:
                Button(String(localized: "Done")) { composer.close() }
            case .writing where composer.draft.state == .perhapsSent:
                Button { asksDelete = true } label: { Image(systemName: "trash") }
                    .help(String(localized: "Delete the draft", comment: "mail composer (#1445)")).accessibilityLabel(String(localized: "Delete the draft", comment: "mail composer (#1445)"))
                Button(String(localized: "Send Again…", comment: "mail composer (#1445)")) { composer.send() }
                // The one that stands out sends nothing.
                Button(String(localized: "Look in the Sent Folder", comment: "mail composer (#1445)")) { composer.look() }.buttonStyle(.borderedProminent)
            case .looking: ProgressView().controlSize(.small)
            case .writing where composer.draft.state == .sent:
                Button(String(localized: "Make the Copy Again", comment: "mail composer (#1445)")) { composer.copyAgain() }
                Button(String(localized: "Done")) { composer.delete() }
            case .writing:
                Toggle(String(localized: "Cc/Bcc", comment: "mail composer (#1445)"), isOn: $showsCopies).toggleStyle(.button)
                Button { composer.chooseFiles(in: NSApp.keyWindow) } label: { Image(systemName: "paperclip") }
                    .help(String(localized: "Attach files", comment: "mail composer (#1445)")).accessibilityLabel(String(localized: "Attach files", comment: "mail composer (#1445)"))
                Button { asksDelete = true } label: { Image(systemName: "trash") }
                    .help(String(localized: "Delete the draft", comment: "mail composer (#1445)")).accessibilityLabel(String(localized: "Delete the draft", comment: "mail composer (#1445)"))
                // No key for it: it would also work while the person types in the terminal beside it.
                Button(String(localized: "Send", comment: "mail composer (#1445)")) { composer.send() }.buttonStyle(.borderedProminent)
            case .waiting:
                Text(String(localized: "Will be sent in a few seconds.", comment: "mail composer (#1445)"))
                Button(String(localized: "Undo")) { composer.undo() }.buttonStyle(.borderedProminent)
            case .sending:
                ProgressView().controlSize(.small)
                Text(String(localized: "Sending…", comment: "mail composer (#1445)"))
            }
        }
        .controlSize(.small).padding(.horizontal, 10).padding(.vertical, 6)
    }

    private func note(_ text: String) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
                Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .font(.callout).padding(.horizontal, 10).padding(.vertical, 6).background(.quaternary.opacity(0.5))
            Divider()
        }
    }

    private func field(_ name: String, _ text: Binding<String>) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).foregroundStyle(.secondary).frame(width: 64, alignment: .trailing).accessibilityHidden(true)
            TextField("", text: text, axis: .vertical).lineLimit(1...4).textFieldStyle(.roundedBorder).accessibilityLabel(name)
        }
    }

    private func files(_ isLocked: Bool) -> some View {
        VStack(spacing: 0) {
            Divider()
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(composer.draft.files) { file in
                        HStack {
                            Image(systemName: "paperclip").accessibilityHidden(true)
                            Text(file.name).lineLimit(1).truncationMode(.middle)
                            Text(Int64(file.size), format: .byteCount(style: .file)).foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            Button(String(localized: "Remove")) { composer.remove(file) }.controlSize(.small).disabled(isLocked)
                        }
                    }
                }
                .padding(10)
            }
            .frame(maxHeight: min(CGFloat(composer.draft.files.count) * 28 + 20, 130))
        }
    }
}

extension MailDraft.Warning {
    var text: String {
        switch self {
        case .noSubject: String(localized: "It has no subject.", comment: "mail composer (#1445)")
        case .missingAttachment: String(localized: "The text speaks of an attachment, but there is none.", comment: "mail composer (#1445)")
        case .noReply(let address): String(localized: "\(address) looks like an address nobody reads.", comment: "mail composer (#1445)")
        }
    }
}
