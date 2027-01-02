import AppKit
import CmdsCore
import SwiftUI

/// What a mail pane shows (#1444): one account's folder through its `MailBox`, the mail that is open, and what the person does with them.
///
/// Nothing of a mail leaves this pane by itself: the pane's title, its notifications and the socket's answers hold no names or subjects.
@MainActor
final class MailModel: ObservableObject {
    enum Stage: Equatable { case loading, noAccount, mailbox, failed }

    struct Opened: Equatable {
        var entry: MailEntry
        /// The mail itself, for an answer.
        var part: MailPart?
        /// The one it was chosen from, with its place.
        var conversation: MailConversation
        var opening: MailOpening
        /// Why there is no text.
        var missing: String?
        var page: MailPage?
        var attachments: [Attachment] = []
        var isIncomplete = false
        /// Changes with each page to load.
        var version = 0
        var showsRemotePictures = false

        static func == (left: Opened, right: Opened) -> Bool {
            left.entry == right.entry && left.version == right.version && left.attachments.count == right.attachments.count
        }
    }

    struct Attachment: Identifiable, Sendable {
        var id: Int
        var name: String
        var type: String
        var part: MailPart
        var size: Int
        /// Looked at once: it decodes the whole of it.
        var canPreview = false
    }

    @Published private(set) var stage = Stage.loading
    @Published private(set) var accounts: [MailAccount] = []
    @Published private(set) var account: MailAccount?
    @Published private(set) var snapshot = MailBox.Snapshot()
    @Published private(set) var conversations: [MailConversation] = []
    /// The answer of the server's search; nil: the folder is shown.
    @Published private(set) var found: [MailConversation]?
    @Published private(set) var isSearching = false
    /// The search found more than it shows.
    private(set) var isSearchCut = false
    @Published private(set) var opened: Opened?
    @Published var problem: String?
    @Published var selection: MailConversation.ID? { didSet { if selection != oldValue { openSelection() } } }
    @Published var search = ""
    @Published var addsAccount = false
    /// A mail being written, in the place of the open one.
    @Published private(set) var composer: MailComposer?
    /// What was not sent yet.
    @Published private(set) var drafts: [MailDraft] = []

    /// The title or the saved place changed.
    var onStateChange: (() -> Void)?
    /// The list is on screen again after an open mail had its place (a narrow pane, #1480).
    var onListShown: (() -> Void)?
    /// So many mails came.
    var onArrival: ((Int) -> Void)?
    var onOpenPage: ((URL) -> Void)?

    // MARK: For an agent (#1446)

    @Published var handover: MailHandoverSheet? { didSet { handoverProblem = nil } }
    @Published private(set) var handoverProblem: String?
    var agents: (() -> [MailHandoverSheet.Target])?
    var onHandOver: ((MailHandover, MailHandoverSheet.Target) -> String?)?

    func askAgent(about opened: Opened) {
        guard let part = opened.part, let account else { return }
        Task {
            let mail = await Task.detached { MailHandover(part, isIncomplete: opened.isIncomplete) }.value
            guard self.opened?.entry.uid == opened.entry.uid, self.opened?.conversation.id == opened.conversation.id, self.account?.id == account.id else { return }
            handover = MailHandoverSheet(mail: mail, targets: agents?() ?? [])
        }
    }

    func handOverMail(to target: MailHandoverSheet.Target) {
        guard let mail = handover?.mail, let onHandOver else { return }
        if let problem = onHandOver(mail, target) { handoverProblem = problem } else { handover = nil }
    }

    /// Quick Look closes with it.
    weak var previewOwner: NSView?

    private static let all = NSHashTable<MailModel>.weakObjects()
    private var box: MailBox?
    /// As the session file named them, until the account is read.
    private var savedAccount: String?
    private var savedFolder: String?
    /// Starts and stops, one after the other; none after the pane's end.
    private var turn: Task<Void, Never>?
    private var isClosed = false
    private var updates: Task<Void, Never>?
    private var opening: Task<Void, Never>?
    private var searching: Task<Void, Never>?
    private var told: Set<UInt32> = []
    /// Mails on their way to another folder (#1472).
    @Published private(set) var moves = MailMoves()
    /// Counts the folders a person chose: one chosen later wins.
    private var choices = 0

    init(account: String?, folder: String?) {
        (savedAccount, savedFolder) = (account, folder)
        Self.all.add(self)
        Task { await load(choosing: account.flatMap(UUID.init(uuidString:))) }
    }

    var shown: [MailConversation] { moves.rest(of: found ?? conversations) }

    var selected: MailConversation? { selection.flatMap { id in shown.first { $0.id == id } } }

    var title: String {
        guard stage == .mailbox, let folder = snapshot.folder else { return TabBarView.defaultTitle(.mail) }
        return "\(TabBarView.defaultTitle(.mail)): \(folder.label)"
    }

    /// For the session file: names no server and no address.
    var saved: (account: String, folder: String?)? {
        (account?.id.uuidString ?? savedAccount).map { ($0, snapshot.folder?.savedName ?? savedFolder) }
    }


    // MARK: Accounts

    private func load(choosing id: MailAccount.ID?) async {
        do {
            accounts = try await MailAccountStore.all()
        } catch {
            stage = .failed
            return
        }
        guard let account = accounts.first(where: { $0.id == id }) ?? accounts.first else {
            stage = .noAccount
            (self.account, savedAccount) = (nil, nil)
            return
        }
        await start(account, folder: account.id == id ? savedFolder : nil)
    }

    func reload() { Task { await load(choosing: account?.id) } }

    func choose(_ account: MailAccount) {
        choices += 1
        guard account.id != self.account?.id else { return }
        savedFolder = nil
        let choice = choices
        Task {
            await finishMoves()
            if choice == choices { await start(account, folder: nil, waits: false) }
        }
    }

    /// Saved once the servers took it.
    func add(_ account: MailAccount, password: String) async throws {
        _ = try await MailAccountCheck.run(account, password: password, connect: Self.connect)
        try await MailAccountStore.save(account, password: password)
        let accounts = try await MailAccountStore.all()
        for model in Self.all.allObjects { model.accounts = accounts }
        addsAccount = false
        await start(account, folder: nil)
    }

    /// Accounts that are being removed: a mail begun now would stay behind, where nobody finds it.
    private static var leaving: Set<UUID> = []

    /// With its password and what is kept of its mails on this Mac; the server keeps them.
    func removeAccount() {
        guard let account else { return }
        Task {
            Self.leaving.insert(account.id)
            defer { Self.leaving.remove(account.id) }
            // Another workspace may show it too: it would write its mails down again.
            let users = Self.all.allObjects.filter { $0.account?.id == account.id }
            for user in users { await user.stop() }
            // A preview has a file of its own.
            MailAttachments.shared.close()
            do {
                // The mails first: without the account nobody could reach what is left of them.
                try await Task.detached {
                    try Self.cache(account).removeAll()
                    try MailComposer.drafts.removeAll(of: account.id)
                }.value
                MailComposer.forget(account.id)
                try await MailAccountStore.remove(account.id)
            } catch {
                problem = String(localized: "The account could not be removed.", comment: "mail pane (#1444)")
            }
            for user in users {
                (user.savedAccount, user.savedFolder) = (nil, nil)
                await user.load(choosing: nil)
            }
            // Those that show another one have it in their menu.
            if let left = try? await MailAccountStore.all() { for other in Self.all.allObjects { other.accounts = left } }
        }
    }

    private nonisolated static func cache(_ account: MailAccount) -> MailCache { MailCache(support: CmdsEnv.supportDirectoryURL(), account: account.id) }

    /// Tests in an isolated instance (DEBUG): the certificate of `scripts/mail-test-server.py`, taken on this Mac's own addresses alone.
    static let connect: MailAccountCheck.Connect = { server in
        #if DEBUG
        if CmdsEnv.supportDirectoryOverride() != nil, let file = ProcessInfo.processInfo.environment["CMDS_TEST_MAIL_CERTIFICATE"] {
            let connection = MailConnection(server, testCertificate: FileManager.default.contents(atPath: file))
            try await connection.connect()
            return connection
        }
        #endif
        return try await MailAccountCheck.connect(server)
    }

    private func inTurn(_ work: @escaping @MainActor () async -> Void) async {
        let before = turn
        let task = Task {
            await before?.value
            await work()
        }
        turn = task
        await task.value
    }

    /// `waits`: for the end of the last connection, which a silent server holds up for a minute.
    private func start(_ account: MailAccount, folder: String?, waits: Bool = true) async {
        await inTurn { [self] in
            guard !isClosed else { return }
            await halt(waits: waits)
            await begin(account, folder: folder)
        }
    }

    /// Ends the connection.
    func stop() async { await inTurn { [self] in await halt() } }

    /// The pane is gone.
    func close() async {
        isClosed = true
        await stop()
    }

    private func begin(_ account: MailAccount, folder: String?) async {
        self.account = account
        stage = .mailbox
        // The box tells more often than the screen needs: only the newest state is drawn, and grouped off the main thread.
        let (states, state) = AsyncStream.makeStream(of: MailBox.Snapshot.self, bufferingPolicy: .bufferingNewest(1))
        let box = MailBox(account, cache: Self.cache(account), password: { try await MailAccountStore.password(of: account) },
                          connect: Self.connect, changed: { state.yield($0) })
        self.box = box
        marks.startsAnew()
        updates = Task { [weak self] in
            for await snapshot in states {
                let conversations = await Task.detached { MailConversation.group(snapshot.entries, in: snapshot.place) }.value
                guard let self, !Task.isCancelled else { return }
                self.take(snapshot, conversations)
            }
        }
        lookForDrafts()
        await box.start(folder.map(MailFolder.init(savedName:)))
    }

    private func take(_ snapshot: MailBox.Snapshot, _ conversations: [MailConversation]) {
        let place = self.snapshot.place
        // The numbers of another folder, or of this one before it was numbered anew: they name other mails here.
        if let place, place != snapshot.place {
            endSearch()
            selection = nil
        }
        // "There is no connection" is not true any more.
        if self.snapshot.round != snapshot.round, [MailProblem.lost, .timedOut].contains(where: { problem == $0.localized }) { problem = nil }
        self.snapshot = snapshot
        self.conversations = conversations
        if found != nil, place == snapshot.place {
            // The answer of a search is not read again: what the list knows of its mails is newer.
            let known = Dictionary(snapshot.entries.map { ($0.uid, $0) }) { $1 }
            found = found?.map { conversation in
                var conversation = conversation
                conversation.entries = conversation.entries.map { known[$0.uid] ?? $0 }
                return conversation
            }
        }
        let new = Set(snapshot.arrived.map(\.uid))
        if place == snapshot.place, !new.subtracting(told).isEmpty { onArrival?(new.count) }
        told = new
        // Without numbers for good the entry may be of the next connection already, before its place is.
        if snapshot.uidValidity != nil || snapshot.state == .ready, var opened, let entry = snapshot.entries.first(where: { $0.uid == opened.entry.uid }), entry != opened.entry {
            opened.entry = entry
            self.opened = opened
        }
        askAgain()
        markOpened()
        onStateChange?()
    }

    private func halt(waits: Bool = true) async {
        moves.drop()
        // To its last save, before its account may be removed: a late one would bring the draft back.
        if let composer { await leave(composer) }
        opening?.cancel()
        searching?.cancel()
        updates?.cancel()
        let old = box
        box = nil
        // Its account may be gone with it.
        handover = nil
        (opened, selection, found, search, isSearching) = (nil, nil, nil, "", false)
        (snapshot, conversations, told) = (.init(), [], [])
        if waits { await old?.stop() } else { Task { await old?.stop() } }
    }

    // MARK: The folder

    func show(_ folder: MailFolder) {
        // Not one of another account, from a menu that was open while the account changed.
        choices += 1
        guard let box, snapshot.folders.contains(folder), folder.isAnother(than: snapshot.folder) else { return }
        let choice = choices
        // Before the moves go: what the server says of them stays.
        problem = nil
        Task {
            await finishMoves()
            guard choice == choices, self.box === box else { return }
            endSearch()
            selection = nil
            await box.show(folder)
        }
    }

    func refresh() {
        guard let box else { return reload() }
        problem = nil
        opened?.opening.again()
        askAgain()
        switch snapshot.state {
        case .needsPerson, .needsPassword, .passwordUnreadable, .stopped:
            let folder = snapshot.folder
            Task {
                await inTurn { [self] in if self.box === box { await box.start(folder) } }
            }
        default: Task { await box.refresh() }
        }
    }

    func showOlder() {
        guard let box else { return }
        Task { await box.showOlder() }
    }

    func runSearch() {
        searching?.cancel()
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let box, let place = snapshot.place else { return endSearch() }
        isSearching = true
        problem = nil
        searching = Task {
            var query = MailSearch()
            query.text = text
            do {
                let (entries, isCut) = try await box.search(query, in: place)
                guard !Task.isCancelled else { return }
                isSearchCut = isCut
                // One by one: the answer is a list of mails, not of conversations with parts missing.
                found = entries.map { MailConversation($0, in: place) }
                selection = nil
            } catch {
                guard !Task.isCancelled else { return }
                problem = MailProblem.text(of: error)
            }
            isSearching = false
        }
    }

    func endSearch() {
        searching?.cancel()
        isSearching = false
        search = ""
        guard found != nil else { return }
        found = nil
        selection = nil
    }

    // MARK: The open mail

    private func openSelection() {
        guard let selected else {
            opening?.cancel()
            opened = nil
            return
        }
        // The first that was not read, else the newest.
        open(selected.entries.first(where: \.isUnread) ?? selected.last, of: selected)
    }

    /// The place of what a person chose, if the pane still shows it (`MailConversation.place`).
    private func place(of conversation: MailConversation) -> MailBox.Place? {
        guard conversation.isIn(snapshot.place) else {
            problem = MailProblem.folderNotOpen.localized
            return nil
        }
        return conversation.place
    }

    private func askAgain() {
        guard var opened, opened.opening.next(snapshot) else { return }
        self.opened = opened
        open(opened.entry, of: opened.conversation, opened.opening)
    }

    /// `opening`: of a mail that is asked for again.
    func open(_ entry: MailEntry, of conversation: MailConversation, _ opening: MailOpening? = nil) {
        guard let box, let place = place(of: conversation) else { return }
        self.opening?.cancel()
        opened = Opened(entry: entry, conversation: conversation, opening: opening ?? MailOpening(snapshot))
        problem = nil
        let round = snapshot.round
        self.opening = Task {
            do {
                guard let data = try await box.mail(entry.uid, in: place) else {
                    // Another was chosen: the line would stand above that one.
                    guard !Task.isCancelled else { return }
                    opened?.opening.ended()
                    opened?.missing = String(localized: "The mail is no longer at the server.", comment: "mail pane (#1444)")
                    return
                }
                let (part, page, attachments, isIncomplete) = await Task.detached { () -> (MailPart, MailPage, [Attachment], Bool) in
                    let mail = MailPart(data), content = mail.content
                    let attachments = content.attachments.enumerated().map { index, part -> Attachment in
                        let data = part.data
                        var out = Attachment(id: index, name: part.fileName ?? "", type: part.type, part: part, size: data.count)
                        out.canPreview = MailAttachments.canPreview(out, data)
                        return out
                    }
                    let page = MailPage(content)
                    return (mail, page, attachments, content.isIncomplete || page.isIncomplete || data.count >= IMAPClient.longestMail)
                }.value
                guard !Task.isCancelled, var opened, opened.entry.uid == entry.uid else { return }
                version += 1
                opened.opening.ended()
                // With the entry as it is by now: it may have been marked elsewhere meanwhile.
                opened = Opened(entry: opened.entry, part: part, conversation: conversation, opening: opened.opening, page: page, attachments: attachments, isIncomplete: isIncomplete, version: version)
                self.opened = opened
                if opened.entry.isUnread { marks.opened(entry.uid, in: place, isSameConnection: snapshot.state == .ready && snapshot.round == round) }
                markOpened()
            } catch {
                guard !Task.isCancelled else { return }
                opened?.opening.failed(error)
                opened?.missing = MailProblem.text(of: error)
                // The connection may be back already.
                askAgain()
            }
        }
    }

    /// A mail that was opened is read; what else is marked, a person marked (`mark`). Also one that a search found and the list does not hold.
    private func markOpened() {
        guard let box, let place = snapshot.place else { return }
        let uids = marks.next(snapshot)
        guard !uids.isEmpty else { return }
        // On its own: they were shown, so also when another is opened next.
        Task {
            do {
                try await box.setFlag("\\Seen", true, of: uids, in: place)
                marks.ended(uids, in: place)
                noteFound("\\Seen", true, of: uids, in: place)
            } catch {
                if marks.failed(uids, in: place, error), self.box === box { problem = MailProblem.text(of: error) }
                markOpened()
            }
        }
    }

    private var marks = MailMarks()

    /// No list renews the answer of a search.
    private func noteFound(_ flag: String, _ on: Bool, of uids: [UInt32], in place: MailBox.Place) {
        found = found?.map { conversation in
            var conversation = conversation
            if conversation.isIn(place) { conversation.mark(flag, on, of: Set(uids)) }
            return conversation
        }
    }

    // MARK: What a person does with mails (#1472)

    /// Where "Archive" puts a mail. A server without such a folder but with one of all mails archives by moving there.
    var archive: MailFolder? { folder(.archive) ?? folder(.all) }

    func folder(_ use: MailFolder.Use) -> MailFolder? { snapshot.folders.first { $0.use == use } }

    /// The mails of `conversation`, as it was drawn where the person pressed: beside an open mail that one alone.
    func mark(_ flag: String, _ on: Bool, _ conversation: MailConversation) {
        guard let box, let place = place(of: conversation) else { return }
        let uids = conversation.entries.map(\.uid)
        // One that was opened without a connection still waits to be marked as read.
        if flag == "\\Seen" { marks.ended(uids, in: place) }
        problem = nil
        Task {
            do {
                try await box.setFlag(flag, on, of: uids, in: place)
                noteFound(flag, on, of: uids, in: place)
                if var opened, opened.conversation.isIn(place), uids.contains(opened.entry.uid) {
                    var own = MailConversation(opened.entry, in: place)
                    own.mark(flag, on, of: Set(uids))
                    opened.entry = own.last
                    self.opened = opened
                }
            } catch { problem = MailProblem.text(of: error) }
        }
    }

    func move(_ conversation: MailConversation, to target: MailFolder) {
        guard let box, let place = place(of: conversation),
              let (goes, waits) = moves.choose(conversation.entries.map(\.uid), in: place, to: target) else { return }
        if let opened, opened.conversation.isIn(place), waits.uids.contains(opened.entry.uid) { selection = nil }
        problem = nil
        // Nothing else says it: the focus stays in the list.
        AccessibilityNotification.Announcement(String(localized: "Moving to “\(target.label)”", comment: "mail pane (#1472): beside Undo, for some seconds")).post()
        if let goes { carryOut(goes, box) }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(MailMoves.wait * 1_000_000_000))
            guard let self, self.box === box, let move = self.moves.due(waits.id) else { return }
            self.carryOut(move, box)
        }
    }

    func undoMove(_ id: MailMoves.Move.ID) { moves.undo(id) }

    private func carryOut(_ move: MailMoves.Move, _ box: MailBox) {
        Task {
            do {
                try await box.move(move.uids, in: move.place, to: move.target)
                moves.ended(move, moved: true)
            } catch {
                moves.ended(move, moved: false)
                let target = move.target.label
                problem = switch error as? MailProblem {
                case .perhapsMoved: String(localized: "Perhaps moved to “\(target)”: the server gave no clear answer. Look in both folders.", comment: "mail pane (#1472)")
                case .inBothFolders: String(localized: "Copied to “\(target)”, but the server did not take it out of this folder.", comment: "mail pane (#1472)")
                default: String(localized: "Not moved to “\(target)”.", comment: "mail pane (#1472)") + " " + MailProblem.text(of: error)
                }
            }
        }
    }

    /// Before the folder is left: what waits goes to the server. A server that does not answer does not hold the person up.
    private func finishMoves() async {
        func next() { if let box, let move = moves.leave() { carryOut(move, box) } }
        next()
        // By the clock: the waits of an app in the background are longer than asked for.
        let end = Date().addingTimeInterval(5)
        while moves.isGoing, end.timeIntervalSinceNow > 0 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            // The old list is still there to be used.
            next()
        }
    }
    private var version = 0

    /// For this mail, until another is opened.
    func showRemotePictures() {
        guard let box, let opened, let place = place(of: opened.conversation) else { return }
        let entry = opened.entry
        opening?.cancel()
        opening = Task {
            let data: Data
            do {
                guard let mail = try await box.mail(entry.uid, in: place) else { throw MailProblem.folderNotOpen }
                data = mail
            } catch {
                if !Task.isCancelled { problem = MailProblem.text(of: error) }
                return
            }
            let page = await Task.detached { MailPage(MailPart(data).content, remotePictures: true) }.value
            guard !Task.isCancelled, var opened = self.opened, opened.entry.uid == entry.uid else { return }
            version += 1
            (opened.page, opened.version, opened.showsRemotePictures) = (page, version, true)
            self.opened = opened
        }
    }

    // MARK: Writing

    func write() {
        guard let account else { return }
        var draft = MailDraft(account: account.id)
        draft.text = signature(account)
        compose(draft, account)
    }

    /// The mail a `mailto:` link in a mail asks for, after the person saw its address. Nothing is sent.
    func write(to link: URL) {
        guard let account else { return }
        guard var draft = MailDraft(mailto: link, account: account.id) else {
            problem = String(localized: "No mail was begun: the link is too long, or its recipients are too many, too long or cannot be read.", comment: "mail composer (#1445): a mailto link")
            return
        }
        draft.text += signature(account)
        compose(draft, account)
    }

    /// `seen`: the mail the button stood at. A menu that is open while another mail is opened must not write to its people.
    func answer(_ kind: MailDraft.Answer, to seen: Opened) {
        guard let account, let opened, opened == seen, opened.conversation.isIn(snapshot.place), let mail = opened.part else { return }
        let entry = opened.entry
        let date = entry.date.formatted(date: .abbreviated, time: .shortened), from = entry.from?.label ?? ""
        let words = MailDraft.Words(
            wrote: String(localized: "On \(date), \(from) wrote:", comment: "mail composer (#1445): above the quoted mail; date, sender"),
            forwarded: [String(localized: "---------- Forwarded mail ----------", comment: "mail composer (#1445)"),
                        String(localized: "From: \(entry.from.map { "\($0.name.map { $0 + " " } ?? "")<\($0.address)>" } ?? "")", comment: "mail composer (#1445)"),
                        String(localized: "Date: \(date)", comment: "mail composer (#1445)"), String(localized: "Subject: \(entry.subject)", comment: "mail composer (#1445)"),
                        String(localized: "To: \(entry.to.map(\.label).joined(separator: ", "))", comment: "mail pane (#1444)")].joined(separator: "\n"),
            shortened: String(localized: "[Not all of this mail is here.]", comment: "mail composer (#1445): below a quoted or forwarded mail that was cut"))
        Task {
            // A large mail is read off the main thread.
            var draft = await Task.detached { MailDraft(kind, to: mail, account: account, words: words) }.value
            guard self.opened?.entry.uid == entry.uid, self.opened?.conversation.id == opened.conversation.id, self.account?.id == account.id else { return }
            draft.text = signature(account) + draft.text
            let next = compose(draft, account)
            guard kind == .forward else { return }
            for attachment in opened.attachments { next?.attach(name: MailAttachments.safeName(attachment), type: attachment.type) { attachment.part.data } }
        }
    }

    private func signature(_ account: MailAccount) -> String {
        account.signature.flatMap { $0.isEmpty ? nil : "\n\n-- \n\($0)" } ?? ""
    }

    func resume(_ draft: MailDraft) {
        guard let account, draft.account == account.id, !Self.leaving.contains(account.id) else { return }
        if let left = MailComposer.open[draft.id] {
            // No pane shows it, and it has something to say, or the disk does not have it.
            guard left.isLeft, left.phase == .writing, composer?.isAtServer != true else { return lookForDrafts() }
            left.takeBack()
            show(left)
            return
        }
        // As it is on the disk now: the list may be older.
        Task {
            guard let saved = await Task.detached(operation: { MailComposer.drafts.draft(draft.id) }).value, MailComposer.open[draft.id] == nil else { return lookForDrafts() }
            compose(saved, account, isKept: true)
        }
    }

    @discardableResult
    private func compose(_ draft: MailDraft, _ account: MailAccount, isKept: Bool = false) -> MailComposer? {
        guard composer?.isAtServer != true, !Self.leaving.contains(account.id) else { return nil }
        let next = MailComposer(draft, from: account)
        next.isKept = isKept
        return show(next)
    }

    @discardableResult
    private func show(_ next: MailComposer) -> MailComposer {
        if let composer { Task { await leave(composer) } }
        next.onEnd = { [weak self, weak next] in
            guard let self else { return }
            if composer === next { composer = nil }
        }
        next.onTakenBack = { [weak self] in self?.tellNotSent() }
        composer = next
        return next
    }

    /// One mail makes room for another, or the pane goes.
    private func leave(_ composer: MailComposer) async {
        guard await composer.leave() else { return }
        tellNotSent()
    }

    private func tellNotSent() {
        problem = String(localized: "The mail was not sent: the pane showed something else before it went. It is under Not sent.", comment: "mail composer (#1445)")
    }

    /// In every pane: another one may have written it.
    static func draftsChanged() { for model in all.allObjects { model.lookForDrafts() } }

    private func lookForDrafts() {
        guard let id = account?.id else { return drafts = [] }
        Task {
            let list = await Task.detached { MailComposer.drafts.all(of: id) }.value
            guard account?.id == id else { return }
            let left = MailComposer.open.values.filter { $0.isLeft && $0.phase == .writing && $0.draft.account == id }.map(\.draft)
            drafts = left + list.filter { MailComposer.open[$0.id] == nil }
        }
    }

    /// Of all mails written from now on.
    func keepSignature(_ text: String) {
        guard var account else { return }
        account.signature = text.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                try await MailAccountStore.save(account, password: nil)
                accounts = try await MailAccountStore.all()
                if self.account?.id == account.id { self.account = account }
            } catch { problem = MailProblem.text(of: error) }
        }
    }
}

extension MailFolder {
    /// The usual folders in the person's language; the others as the server names them.
    var label: String {
        switch use {
        case .inbox: String(localized: "Inbox", comment: "mail folder (#1444)")
        case .sent: String(localized: "Sent", comment: "mail folder (#1444)")
        case .drafts: String(localized: "Drafts", comment: "mail folder (#1444)")
        case .archive: String(localized: "Archive", comment: "mail folder (#1444)")
        case .trash: String(localized: "Trash", comment: "mail folder (#1444)")
        case .junk: String(localized: "Junk", comment: "mail folder (#1444)")
        case .all: String(localized: "All Mail", comment: "mail folder (#1444)")
        case nil: name
        }
    }

    var symbol: String {
        switch use {
        case .inbox: "tray"
        case .sent: "paperplane"
        case .drafts: "doc"
        case .archive, .all: "archivebox"
        case .trash: "trash"
        case .junk: "xmark.bin"
        case nil: "folder"
        }
    }
}

extension MailProblem {
    static func text(of error: Error) -> String {
        if let failure = error as? MailAccountCheck.Failure {
            let server = [.outgoingConnection, .outgoingSignIn].contains(failure.step)
                ? String(localized: "Outgoing server (SMTP)", comment: "mail pane (#1444)") : String(localized: "Incoming server (IMAP)", comment: "mail pane (#1444)")
            return "\(server): \(failure.problem.localized)"
        }
        if error is MailAccountStore.Problem {
            return String(localized: "The password could not be kept in the Keychain, or the accounts could not be saved.", comment: "mail pane (#1444)")
        }
        return (error as? MailProblem ?? .protocolError).localized
    }

    /// The server's own words are quoted: they are a stranger's.
    var localized: String {
        func quoted(_ text: String, _ words: String) -> String { words.isEmpty ? text : "\(text) “\(words.prefix(300))”" }
        switch self {
        case .cannotConnect: return String(localized: "The server cannot be reached.", comment: "mail pane (#1444)")
        case .certificate: return String(localized: "The server’s certificate is not valid for its name, so cmds did not sign in.", comment: "mail pane (#1444)")
        case .folderNotOpen: return String(localized: "The folder changed meanwhile. Choose the mail again.", comment: "mail pane (#1444)")
        case .readOnly: return String(localized: "This folder can only be read.", comment: "mail pane (#1472)")
        case .lost: return String(localized: "There is no connection to the server.", comment: "mail pane (#1444)")
        case .timedOut: return String(localized: "The server did not answer in time.", comment: "mail pane (#1444)")
        case .hungUp(let words): return quoted(String(localized: "The server ended the connection.", comment: "mail pane (#1444)"), words)
        case .signInRefused(let words): return quoted(String(localized: "The server refused the name or the password.", comment: "mail pane (#1444)"), words)
        case .notSupported: return String(localized: "The server does not offer what cmds needs.", comment: "mail pane (#1444)")
        case .refused(let words): return quoted(String(localized: "The server refused.", comment: "mail pane (#1444)"), words)
        case .protocolError, .perhapsSent, .recipients, .perhapsMoved, .inBothFolders: return String(localized: "The server gave an answer cmds does not understand.", comment: "mail pane (#1444)")
        }
    }
}
