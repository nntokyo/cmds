import AppKit
import CmdsCore
import SwiftUI
import UniformTypeIdentifiers

/// A mail being written (#1445). It is saved on the Mac a second after each change. Nothing leaves before the person pressed Send and
/// `undoTime` went by; a pane that closes or a cmds that quits before that leaves a draft.
@MainActor
final class MailComposer: ObservableObject {
    enum Phase: Equatable { case writing, waiting, sending, looking, moving }

    static let undoTime: Double = 6
    nonisolated static let drafts = MailDrafts(support: CmdsEnv.supportDirectoryURL())
    /// One for all panes: it knows what is on its way.
    static let sender = MailSender(drafts, connect: MailModel.connect)
    /// One for each draft that a pane shows, that is on its way, or that could not be saved: two would write over each other.
    private(set) static var open: [UUID: MailComposer] = [:]
    /// No pane shows it any more. It is here until its matter is settled and on the disk, and "Not sent" lists it meanwhile.
    private(set) var isLeft = false

    let account: MailAccount
    @Published var draft: MailDraft { didSet { if draft != oldValue, phase == .writing { changed() } } }
    @Published private(set) var phase = Phase.writing
    @Published var problem: String?
    /// To be answered before it goes.
    @Published var asks: [MailDraft.Warning]?
    @Published var asksAgain = false

    private let first: MailDraft
    /// The text is only here.
    private var saveFailed = false
    /// What was last given to the disk.
    private var onDisk: MailDraft?
    /// Put aside, and not yet on the disk.
    @Published private(set) var isClosing = false
    /// So many files were missing when the person said that it may go.
    private var knownMissing = 0
    /// Files that were chosen and are not in the draft yet, by name.
    private var attaching: [String] = []
    private var isDeleting = false
    /// Its account was removed.
    private var isForgotten = false
    /// From here on the disk says how it goes ("sending"): what this knows of it is older.
    private var isWithSender = false
    /// cmds ends: nothing is sent any more.
    private static var isQuitting = false
    private var saving: Task<Void, Never>?
    private var soon: Task<Void, Never>?
    private var sending: Task<Void, Never>?
    /// The pane lets it go: sent, deleted, or put aside.
    var onEnd: (() -> Void)?
    /// It was to be sent, and was put aside before that.
    var onTakenBack: (() -> Void)?

    init(_ draft: MailDraft, from account: MailAccount) {
        self.draft = draft
        self.account = account
        first = draft
        Self.open[draft.id] = self
    }

    // MARK: The draft

    private func changed() {
        // At the server, and gone from here: nothing brings it back.
        guard told == nil else { return }
        problem = nil
        // From the first change on, not from the last: who types without a pause has it saved too.
        guard soon == nil else { return }
        soon = Task { [weak self] in
            guard (try? await Task.sleep(nanoseconds: 1_000_000_000)) != nil else { return }
            self?.save()
        }
    }

    /// One after the other: an older text must not come last.
    private func save() {
        soon?.cancel()
        soon = nil
        let before = saving
        // Read once it is its turn: a file that was being attached is in it. It holds the composer until the text is on the disk.
        saving = Task {
            await before?.value
            let draft = draft
            onDisk = draft
            do {
                try await Task.detached { try Self.drafts.save(draft) }.value
                saveFailed = false
            } catch {
                saveFailed = true
                problem = String(localized: "The draft could not be saved on this Mac.", comment: "mail composer (#1445)")
            }
        }
    }

    /// cmds quits: what the disk may not have yet. Called once the quit is decided, and at its very end: cmds may wait for other things between.
    static func saveAll() {
        isQuitting = true
        for composer in open.values { composer.undo() }
        // All of them: a save that waits for its turn behind a file is not seen from outside.
        for composer in open.values where composer.isToBeSaved { try? drafts.save(composer.draft.atQuit(attaching: composer.attaching)) }
        // Deleted, and it still waited for a file.
        for (id, composer) in open where composer.isDeleting { try? drafts.remove(id) }
    }

    /// Only these can lose something: of the others the disk has all there is.
    private var isToBeSaved: Bool { draft.state == .writing && told == nil && !isWithSender && !isDeleting && !isUntouched }

    /// The server has it: what comes of it is not known yet.
    var isAtServer: Bool { phase == .sending || phase == .moving }

    /// How many mails the disk does not take now.
    static func unsavedCount() -> Int { open.values.filter { $0.isToBeSaved && (try? drafts.save($0.draft)) == nil }.count }

    /// Nothing of it may be changed now, by a key or a drop.
    var isLocked: Bool { !draft.isEditable(isBusy: phase != .writing || isClosing || told != nil) }

    func add(_ urls: [URL]) {
        guard !isLocked else { return }
        for url in urls {
            attach(name: url.lastPathComponent, type: UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream") { try MailDrafts.read(url) }
        }
    }

    func attach(name: String, type: String, _ data: @escaping @Sendable () throws -> Data) {
        let before = saving
        attaching.append(name)
        saving = Task { [weak self] in
            await before?.value
            defer { if let self, let index = attaching.firstIndex(of: name) { attaching.remove(at: index) } }
            do {
                // It can take long (a server, iCloud). What was typed meanwhile is saved with it.
                let content = try await Task.detached { try data() }.value
                guard let draft = self?.draft else { return }
                let files = try await Task.detached { () -> [MailDraft.File] in
                    var draft = draft
                    try Self.drafts.add(content, name: name, type: type, to: &draft)
                    return draft.files
                }.value
                self?.draft.files = files
            } catch {
                // Part of the draft: neither the next file nor a typed letter takes it away, and it is asked about before the mail goes.
                self?.draft.missing = (self?.draft.missing ?? []) + [name]
            }
        }
    }

    func remove(_ file: MailDraft.File) {
        guard phase == .writing else { return }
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
        guard phase == .writing, !isClosing, !Self.isQuitting else { return }
        problem = nil
        if let mistake = draft.mistakes.first {
            problem = Self.text(of: mistake)
            return
        }
        if !asked {
            // What the question names: a file that fails while it stands is asked about before the mail goes.
            knownMissing = draft.missing?.count ?? 0
            if draft.state == .perhapsSent { asksAgain = true; return }
            let warnings = draft.warnings
            if !warnings.isEmpty { asks = warnings; return }
        }
        wasPressed = true
        phase = .waiting
        save()
        sending = Task { [weak self] in
            // Cancelled by Undo, or the pane's end.
            guard (try? await Task.sleep(nanoseconds: UInt64(Self.undoTime * 1_000_000_000))) != nil else { return }
            await self?.sendNow()
        }
    }

    private static func text(of mistake: MailDraft.Mistake) -> String {
        switch mistake {
        case .noRecipient: String(localized: "Enter a recipient.", comment: "mail composer (#1445)")
        case .address(let text): String(localized: "“\(text)” is not an address cmds can send to.", comment: "mail composer (#1445)")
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
        guard problem == nil else { return backToWriting() }
        // A file that was still being attached when Send was pressed, and is not in it.
        guard (draft.missing?.count ?? 0) == knownMissing else {
            knownMissing = draft.missing?.count ?? 0
            backToWriting()
            save()
            return asks = draft.warnings
        }
        let id = draft.id
        do {
            guard let password = try await MailAccountStore.password(of: account) else {
                problem = String(localized: "No password is saved for this account. Add the account again.", comment: "mail pane (#1444)")
                return backToWriting()
            }
            guard !Self.isQuitting else { return backToWriting() }
            isWithSender = true
            switch try await Self.sender.send(id, from: account, password: password, again: draft.state == .perhapsSent) {
            case .sent(isCopied: true): return end()
            case .sent(isCopied: false), .perhapsSent: break
            }
        } catch {
            problem = if case MailProblem.recipients(let refused) = error {
                String(localized: "Not sent: the server refused \(refused.joined(separator: ", ")).", comment: "mail composer (#1445)")
            } else {
                String(localized: "Not sent.", comment: "mail composer (#1445)") + " " + (error is MailProblem || error is MailAccountCheck.Failure || error is MailAccountStore.Problem
                    ? MailProblem.text(of: error)
                    : String(localized: "The draft or one of its files could not be read on this Mac.", comment: "mail composer (#1445)"))
            }
        }
        // Gone: its account was removed meanwhile.
        guard let saved = await Task.detached(operation: { Self.drafts.draft(id) }).value else { return end() }
        draft = saved
        isWithSender = false
        backToWriting()
    }

    /// Not over yet. Nobody may see it: then it is listed under "Not sent", with what happened.
    private func backToWriting() {
        phase = .writing
        if isLeft { settle() }
    }

    /// The pane let it go: it stays only while the disk does not have it, or while it has something to say.
    private func settle() {
        if !saveFailed, problem == nil { Self.open[draft.id] = nil }
        MailModel.draftsChanged()
    }

    /// Chosen under "Not sent" while it was still here.
    func takeBack() { isLeft = false }

    /// To the account's Drafts folder, to be finished on the phone or in another program. Only when the person presses it: a draft is not kept in
    /// step with the server, and nothing is deleted there.
    func moveToServer() {
        guard phase == .writing, !isClosing, !Self.isQuitting, told == nil, draft.state == .writing else { return }
        problem = nil
        wasPressed = true
        phase = .moving
        save()
        Task {
            await saving?.value
            // Else what goes there is not what is on the screen.
            guard !saveFailed else { return backToWriting() }
            let id = draft.id
            do {
                guard let password = try await MailAccountStore.password(of: account) else {
                    problem = String(localized: "No password is saved for this account. Add the account again.", comment: "mail pane (#1444)")
                    return backToWriting()
                }
                guard !Self.isQuitting else { return backToWriting() }
                isWithSender = true
                let moved = onDisk
                if try await Self.sender.moveToServer(id, from: account, password: password, hasMore: { await MainActor.run { self.draft != moved } }) {
                    let isGone = await Task.detached { Self.drafts.draft(id) == nil }.value
                    isWithSender = false
                    // The end of a word that was still being converted: it came after the press.
                    guard draft == moved || isForgotten else {
                        problem = String(localized: "It is in the Drafts folder of your account now, but without what you typed last. This draft is still on this Mac.", comment: "mail composer (#1445)")
                        save()
                        return backToWriting()
                    }
                    guard isGone else {
                        problem = String(localized: "It is in the Drafts folder of your account now, but the draft on this Mac could not be deleted.", comment: "mail composer (#1445)")
                        return backToWriting()
                    }
                    told = String(localized: "It is in the Drafts folder of your account now, and no longer on this Mac.", comment: "mail composer (#1445)")
                    phase = .writing
                    if isLeft { end() } else { MailModel.draftsChanged() }
                    return
                }
                problem = String(localized: "Perhaps moved: the server gave no clear answer. Look in the Drafts folder of your account. The draft is still on this Mac too.", comment: "mail composer (#1445)")
            } catch MailSender.Refusal.mistakes(let mistakes) {
                problem = mistakes.first.map(Self.text)
            } catch MailSender.Refusal.missingFiles {
                problem = String(localized: "Some files are not attached. Attach them again, or press Done beside their names, before you move the draft.", comment: "mail composer (#1445)")
            } catch {
                problem = String(localized: "Not moved.", comment: "mail composer (#1445)") + " " + (error as? MailSender.Refusal == .noDraftsFolder
                    ? String(localized: "The account has no Drafts folder.", comment: "mail composer (#1445)")
                    : error is MailProblem || error is MailAccountCheck.Failure || error is MailAccountStore.Problem ? MailProblem.text(of: error)
                    : String(localized: "The draft or one of its files could not be read on this Mac.", comment: "mail composer (#1445)"))
            }
            // Gone: its account was removed meanwhile.
            guard await Task.detached(operation: { Self.drafts.draft(id) }).value != nil else { return end() }
            isWithSender = false
            // What came after the press.
            if draft != onDisk { save() }
            backToWriting()
        }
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
            backToWriting()
        }
    }

    // MARK: The end

    private func end() {
        soon?.cancel()
        soon = nil
        Self.open[draft.id] = nil
        onEnd?()
        MailModel.draftsChanged()
    }

    private var isUntouched: Bool { attaching.isEmpty && draft.goesWithItsEditor(first: first, wasKept: isKept, sendWasPressed: wasPressed) }

    /// The person's own: kept for later, and on the screen until the disk has it. One that nobody wrote in goes.
    func close() {
        guard !isAtServer, !isClosing else { return }
        if told != nil { return end() }
        let waited = phase == .waiting
        undo()
        if isUntouched { return delete() }
        isClosing = true
        save()
        Task {
            await saving?.value
            isClosing = false
            // Else it stays, and says so.
            guard !saveFailed, !isLeft else { return }
            end()
            // Send was pressed: who goes back right after it thinks that it went.
            if waited { onTakenBack?() }
        }
    }

    /// The pane goes, or shows another. True: it was to be sent and is not.
    @discardableResult
    func leave() async -> Bool {
        if told != nil {
            end()
            return false
        }
        let stops = phase == .waiting
        undo()
        isLeft = true
        if isAtServer {
            onEnd?()
            return false
        }
        if isUntouched {
            delete()
            return false
        }
        save()
        await saving?.value
        onEnd?()
        settle()
        return stops
    }

    /// Its account was removed: nothing of it may come back.
    static func forget(_ account: UUID) {
        for (id, composer) in open where composer.draft.account == account {
            composer.isForgotten = true
            if composer.isAtServer { continue }
            composer.soon?.cancel()
            open[id] = nil
        }
    }

    /// It was a draft before it was opened here.
    var isKept = false
    /// Send, or Move to Drafts at the Server: as much the person's own as a word. What did not go stays.
    private var wasPressed = false

    func delete() {
        guard !isAtServer else { return }
        undo()
        soon?.cancel()
        isDeleting = true
        let (id, before) = (draft.id, saving)
        Task {
            await before?.value
            await Task.detached { try? Self.drafts.remove(id) }.value
            Self.open[id] = nil
            MailModel.draftsChanged()
        }
        onEnd?()
    }
}

struct MailComposerView: View {
    @ObservedObject var composer: MailComposer
    /// The account has a folder for drafts.
    var hasServerDrafts: Bool
    @State private var asksDelete = false
    @State private var showsCopies = false

    var body: some View {
        // One that was perhaps sent goes again as it was, or not at all: the same mail twice, not two different ones.
        let isLocked = composer.isLocked
        VStack(spacing: 0) {
            bar(isLocked)
            Divider()
            if let told = composer.told { note(told) } else if let notice { note(notice) }
            if let problem = composer.problem { note(problem) }
            if let missing = composer.draft.missing, !missing.isEmpty { note(MailDraft.Warning.notAttached(missing).text) { composer.draft.missing = nil }.disabled(isLocked) }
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
                .accessibilityLabel(String(localized: "Keep as a draft and close", comment: "mail composer (#1445)")).disabled(composer.isAtServer)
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
                if hasServerDrafts {
                    Button { composer.moveToServer() } label: { Image(systemName: "tray.and.arrow.up") }
                        .help(String(localized: "Move to Drafts at the Server", comment: "mail composer (#1445)")).accessibilityLabel(String(localized: "Move to Drafts at the Server", comment: "mail composer (#1445)"))
                }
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
            case .moving:
                ProgressView().controlSize(.small)
                Text(String(localized: "Moving to Drafts…", comment: "mail composer (#1445)"))
            }
        }
        .controlSize(.small).padding(.horizontal, 10).padding(.vertical, 6)
    }

    private func note(_ text: String, dismiss: (() -> Void)? = nil) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
                Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let dismiss { Button(String(localized: "Done"), action: dismiss).controlSize(.small) }
            }
            .font(.callout).padding(.horizontal, 10).padding(.vertical, 6).background(.quaternary.opacity(0.5))
            Divider()
        }
    }

    private func field(_ name: String, _ text: Binding<String>) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).foregroundStyle(.secondary).frame(width: 64, alignment: .trailing).accessibilityHidden(true)
            TextField("", text: text, axis: .vertical).lineLimit(1...10).textFieldStyle(.roundedBorder).accessibilityLabel(name)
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
        case .notAttached(let names):
            String(localized: "Not attached: \(names.joined(separator: ", ")). All files together may be 18 MB, and cmds must be able to read them.", comment: "mail composer (#1445): file names")
        case .noReply(let address): String(localized: "\(address) looks like an address nobody reads.", comment: "mail composer (#1445)")
        }
    }
}
