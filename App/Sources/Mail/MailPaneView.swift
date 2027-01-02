import AppKit
import CmdsCore
import SwiftUI

/// The mail pane's content (#1444): the list beside the open mail, or one of them where there is no room for both.
struct MailPaneView: View {
    @ObservedObject var model: MailModel
    static let wide: CGFloat = 680

    var body: some View {
        VStack(spacing: 0) {
            switch model.stage {
            case .loading: Color.clear
            case .noAccount: MailAccountForm(model: model, cancels: false)
            case .failed:
                note(String(localized: "The mail accounts could not be read.", comment: "mail pane (#1444)")) {
                    Button(String(localized: "Try Again")) { model.reload() }
                }
            case .mailbox: mailbox
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $model.addsAccount) { MailAccountForm(model: model, cancels: true).frame(width: 460, height: 520) }
        .sheet(item: $model.handover) { MailHandoverView(model: model, sheet: $0) }
    }

    private var mailbox: some View {
        GeometryReader { space in
            let isWide = space.size.width >= Self.wide
            VStack(spacing: 0) {
                MailBar(model: model, showsBack: !isWide && model.selection != nil)
                Divider()
                if let state = stateText {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
                        Text(state).lineLimit(3).textSelection(.enabled)
                        Spacer(minLength: 0)
                        Button(String(localized: "Try Again")) { model.refresh() }.controlSize(.small)
                    }
                    .font(.callout).padding(.horizontal, 10).padding(.vertical, 6).background(.quaternary.opacity(0.5))
                    Divider()
                }
                // One structure for both widths, and the list stays behind an open mail where there is room for one: each
                // view keeps its keyboard and its scrolling when the pane gets wider or narrower (#1480).
                let showsOne = model.composer != nil || model.selection != nil
                HStack(spacing: 0) {
                    let hidesList = !isWide && showsOne
                    MailList(model: model)
                        .frame(minWidth: hidesList ? 260 : nil, maxWidth: isWide ? min(max(space.size.width * 0.38, 260), 420) : .infinity)
                        .frame(width: hidesList ? 0 : nil, alignment: .leading)
                        .clipped().opacity(hidesList ? 0 : 1).disabled(hidesList).accessibilityHidden(hidesList)
                        .onChange(of: hidesList) { _, hidden in if !hidden { model.onListShown?() } }
                    if isWide { Divider() }
                    if isWide || showsOne {
                        if let composer = model.composer {
                            MailComposerView(composer: composer, hasServerDrafts: model.folder(.drafts) != nil).id(composer.draft.id)
                        } else {
                            MailReader(model: model)
                        }
                    }
                }
                if let move = model.moves.waiting { waiting(move) }
            }
        }
    }

    private func waiting(_ move: MailMoves.Move) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                Image(systemName: move.target.symbol).accessibilityHidden(true)
                Text(move.uids.count == 1 ? String(localized: "Moving to “\(move.target.label)”", comment: "mail pane (#1472): beside Undo, for some seconds")
                    : String(localized: "Moving \(move.uids.count) mails to “\(move.target.label)”", comment: "mail pane (#1472): beside Undo, for some seconds"))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                Button(String(localized: "Undo")) { model.undoMove(move.id) }.controlSize(.small)
            }
            .font(.callout).padding(.horizontal, 10).padding(.vertical, 6)
        }
    }

    private var stateText: String? {
        if let problem = model.problem { return problem }
        switch model.snapshot.state {
        case .offline(let problem):
            return String(localized: "Offline: what is kept on this Mac is shown.", comment: "mail pane (#1444)") + " " + problem.localized
        case .needsPerson(let problem): return problem.localized
        case .passwordUnreadable: return String(localized: "The password could not be read from the Keychain. Refresh to try again.", comment: "mail pane (#1444)")
        case .needsPassword: return String(localized: "No password is saved for this account. Add the account again.", comment: "mail pane (#1444)")
        case .stopped, .connecting, .ready: return nil
        }
    }

    private func note(_ text: String, @ViewBuilder _ action: () -> some View) -> some View {
        VStack(spacing: 10) {
            Text(text).multilineTextAlignment(.center)
            action()
        }
        .padding().frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Folder, search, look now, account.
private struct MailBar: View {
    @ObservedObject var model: MailModel
    var showsBack: Bool
    @State private var asksRemoval = false
    @State private var signs = false
    @State private var signature = ""
    @AppStorage(MailSettings.notifiesKey) private var notifies = false

    var body: some View {
        HStack(spacing: 8) {
            if showsBack {
                Button { model.selection = nil } label: { Image(systemName: "chevron.left") }
                    .help(String(localized: "Back to the list", comment: "mail pane (#1444)"))
                    .accessibilityLabel(String(localized: "Back to the list", comment: "mail pane (#1444)"))
            }
            Menu {
                ForEach(model.snapshot.folders, id: \.savedName) { folder in
                    Button { model.show(folder) } label: { Label(folder.label, systemImage: folder.symbol) }
                }
            } label: {
                Text(model.snapshot.folder?.label ?? String(localized: "Folders", comment: "mail pane (#1444)")).lineLimit(1)
            }
            .fixedSize()
            TextField(String(localized: "Search at the server", comment: "mail pane (#1444)"), text: $model.search)
                .textFieldStyle(.roundedBorder).frame(minWidth: 60, maxWidth: 260)
                .onSubmit { model.runSearch() }
                .onExitCommand { model.endSearch() }
            if model.found != nil {
                Button { model.endSearch() } label: { Image(systemName: "xmark.circle") }
                    .help(String(localized: "End the search", comment: "mail pane (#1444)"))
                    .accessibilityLabel(String(localized: "End the search", comment: "mail pane (#1444)"))
            }
            Spacer(minLength: 0)
            if model.isSearching || model.snapshot.state == .connecting { ProgressView().controlSize(.small) }
            if !model.drafts.isEmpty {
                Menu {
                    ForEach(model.drafts) { draft in
                        Button { model.resume(draft) } label: {
                            Text([draft.state == .perhapsSent ? String(localized: "Perhaps sent", comment: "mail composer (#1445)")
                                    : draft.state == .sent ? String(localized: "Sent, without a copy", comment: "mail composer (#1445)") : nil,
                                  draft.subject.isEmpty ? String(localized: "(no subject)", comment: "mail pane (#1444)") : draft.subject, draft.to.isEmpty ? nil : draft.to]
                                .compactMap { $0 }.joined(separator: " · "))
                        }
                    }
                } label: { Text(String(localized: "Not sent: \(model.drafts.count)", comment: "mail composer (#1445): a menu of drafts on this Mac")) }
                .fixedSize()
            }
            Button { model.write() } label: { Image(systemName: "square.and.pencil") }
                .help(String(localized: "New mail", comment: "mail composer (#1445)"))
                .accessibilityLabel(String(localized: "New mail", comment: "mail composer (#1445)")).disabled(model.composer != nil)
            Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }
                .help(String(localized: "Look for new mail", comment: "mail pane (#1444)"))
                .accessibilityLabel(String(localized: "Look for new mail", comment: "mail pane (#1444)"))
            Menu {
                ForEach(model.accounts) { account in
                    Button { model.choose(account) } label: {
                        if account.id == model.account?.id { Label(account.address, systemImage: "checkmark") } else { Text(account.address) }
                    }
                }
                Divider()
                Button(String(localized: "Add Account…", comment: "mail pane (#1444)")) { model.addsAccount = true }
                Button(String(localized: "Signature…", comment: "mail composer (#1445)")) {
                    signature = model.account?.signature ?? ""
                    signs = true
                }
                Button(String(localized: "Remove This Account…", comment: "mail pane (#1444)")) { asksRemoval = true }
                Divider()
                Toggle(String(localized: "macOS Notifications for New Mail", comment: "mail pane (#1444)"), isOn: $notifies)
            } label: {
                Image(systemName: "person.crop.circle")
            }
            .fixedSize()
            .accessibilityLabel(String(localized: "Mail account", comment: "mail pane (#1444)"))
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .sheet(isPresented: $signs) {
            VStack(alignment: .leading, spacing: 12) {
                Text(String(localized: "Signature of new mails and answers", comment: "mail composer (#1445)")).font(.headline)
                TextEditor(text: $signature).font(.body).frame(minHeight: 120).border(.separator)
                    .accessibilityLabel(String(localized: "Signature of new mails and answers", comment: "mail composer (#1445)"))
                HStack {
                    Spacer()
                    Button(String(localized: "Cancel"), role: .cancel) { signs = false }.keyboardShortcut(.cancelAction)
                    Button(String(localized: "Save")) {
                        model.keepSignature(signature)
                        signs = false
                    }.buttonStyle(.borderedProminent)
                }
            }
            .padding(20).frame(width: 420, height: 260)
        }
        .confirmationDialog(String(localized: "Remove the account from cmds?", comment: "mail pane (#1444)"), isPresented: $asksRemoval) {
            Button(String(localized: "Remove"), role: .destructive) { model.removeAccount() }
        } message: {
            Text(String(localized: "Its password, its drafts and the mails kept on this Mac are deleted. The mails stay at the server.", comment: "mail pane (#1444)"))
        }
    }
}

private struct MailList: View {
    @ObservedObject var model: MailModel

    var body: some View {
        let shown = model.shown
        List(selection: $model.selection) {
            ForEach(shown) { conversation in
                MailRow(conversation: conversation, isSent: [.sent, .drafts].contains(model.snapshot.folder?.use))
                    .tag(conversation.id)
                    .contextMenu { MailActions(model: model, conversation: conversation) }
            }
            if model.found != nil, model.isSearchCut {
                Text(String(localized: "Only the newest \(shown.count) are shown.", comment: "mail pane (#1444): the answer of a search")).foregroundStyle(.secondary).frame(maxWidth: .infinity).selectionDisabled()
            }
            if model.found == nil, model.snapshot.hasOlder {
                Button(String(localized: "Show Older Mail", comment: "mail pane (#1444)")) { model.showOlder() }
                    .buttonStyle(.link).frame(maxWidth: .infinity).selectionDisabled()
            }
        }
        .listStyle(.inset)
        .onDeleteCommand {
            if model.snapshot.canMove, let conversation = model.selected, let trash = model.folder(.trash) { model.move(conversation, to: trash) }
        }
        .overlay {
            if shown.isEmpty, model.found != nil {
                Text(String(localized: "Nothing found.", comment: "mail pane (#1444)")).foregroundStyle(.secondary)
            } else if shown.isEmpty, model.snapshot.state == .ready {
                Text(String(localized: "No mail in this folder.", comment: "mail pane (#1444)")).foregroundStyle(.secondary)
            }
        }
    }
}

/// What a person does with the mails of `conversation`, and with no other: as it was drawn here (#1472).
private struct MailActions: View {
    @ObservedObject var model: MailModel
    var conversation: MailConversation

    var body: some View {
        let snapshot = model.snapshot
        if conversation.entries.count > 1 { Text(String(localized: "\(conversation.entries.count) mails in this conversation", comment: "mail pane (#1444)")) }
        Group {
            Button(conversation.isUnread ? String(localized: "Mark as Read", comment: "mail pane (#1472)") : String(localized: "Mark as Unread", comment: "mail pane (#1472)")) {
                model.mark("\\Seen", conversation.isUnread, conversation)
            }
            Button(conversation.isFlagged ? String(localized: "Remove Flag", comment: "mail pane (#1472)") : String(localized: "Flag", comment: "mail pane (#1472): a verb, marks a mail")) {
                model.mark("\\Flagged", !conversation.isFlagged, conversation)
            }
        }
        .disabled(snapshot.isReadOnly)
        if snapshot.canMove {
            Divider()
            if let archive = model.archive, archive.isAnother(than: snapshot.folder) {
                Button(String(localized: "Archive", comment: "mail pane (#1472): a verb")) { model.move(conversation, to: archive) }
            }
            if let trash = model.folder(.trash), trash.isAnother(than: snapshot.folder) {
                Button(String(localized: "Move to Trash")) { model.move(conversation, to: trash) }
            }
            Menu(String(localized: "Move to", comment: "mail pane (#1472): a menu of folders")) {
                ForEach(snapshot.folders.filter { $0.isAnother(than: snapshot.folder) }, id: \.savedName) { folder in
                    Button { model.move(conversation, to: folder) } label: { Label(folder.label, systemImage: folder.symbol) }
                }
            }
        }
    }
}

private struct MailRow: View {
    var conversation: MailConversation
    /// Folders of own mail name who it went to.
    var isSent: Bool

    var body: some View {
        let mail = conversation.last
        HStack(alignment: .top, spacing: 8) {
            Circle().fill(conversation.isUnread ? Color.horizon : .clear).frame(width: 8, height: 8).padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(who(mail)).fontWeight(conversation.isUnread ? .semibold : .regular).lineLimit(1)
                    if conversation.entries.count > 1 { Text("\(conversation.entries.count)").font(.caption).foregroundStyle(.secondary) }
                    Spacer(minLength: 4)
                    if conversation.isFlagged { Image(systemName: "flag.fill").foregroundStyle(Color.caution).font(.caption) }
                    if conversation.entries.contains(where: \.hasAttachment) { Image(systemName: "paperclip").foregroundStyle(.secondary).font(.caption) }
                    Text(mail.date, format: Calendar.current.isDateInToday(mail.date) ? .dateTime.hour().minute()
                        : Calendar.current.isDate(mail.date, equalTo: Date(), toGranularity: .year) ? .dateTime.month().day() : .dateTime.year().month().day())
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(mail.subject.isEmpty ? String(localized: "(no subject)", comment: "mail pane (#1444)") : mail.subject)
                    .foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken(mail))
    }

    private func who(_ mail: MailEntry) -> String {
        guard let who = isSent ? mail.to.first : mail.from else { return String(localized: "(unknown)", comment: "mail pane (#1444): no sender") }
        return who.label
    }

    private func spoken(_ mail: MailEntry) -> String {
        var parts = [who(mail), mail.subject.isEmpty ? String(localized: "(no subject)", comment: "mail pane (#1444)") : mail.subject, mail.date.formatted(date: .abbreviated, time: .shortened)]
        if conversation.isUnread { parts.insert(String(localized: "Unread", comment: "mail pane (#1444)"), at: 0) }
        if conversation.entries.count > 1 { parts.append(String(localized: "\(conversation.entries.count) mails in this conversation", comment: "mail pane (#1444)")) }
        if conversation.isFlagged { parts.append(String(localized: "Flagged", comment: "mail pane (#1444)")) }
        if conversation.entries.contains(where: \.hasAttachment) { parts.append(String(localized: "Has attachments", comment: "mail pane (#1444)")) }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// The open mail, with the others of its conversation above it.
private struct MailReader: View {
    @ObservedObject var model: MailModel
    @State private var link: URL?

    /// Whoever is left out is counted.
    private func people(_ list: [MailAddress], _ more: Int) -> String {
        let names = list.map(\.label).joined(separator: ", ")
        return more == 0 ? names : String(localized: "\(names) and \(more) more", comment: "mail pane (#1444): recipients")
    }

    var body: some View {
        if let opened = model.opened {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .top) {
                        Text(opened.entry.subject.isEmpty ? String(localized: "(no subject)", comment: "mail pane (#1444)") : opened.entry.subject)
                            .font(.headline).textSelection(.enabled).lineLimit(4)
                        Spacer(minLength: 8)
                        Button { model.answer(.sender, to: opened) } label: { Image(systemName: "arrowshape.turn.up.left") }
                            .buttonStyle(.borderless).help(String(localized: "Reply", comment: "mail composer (#1445)"))
                            .accessibilityLabel(String(localized: "Reply", comment: "mail composer (#1445)")).disabled(opened.part == nil)
                        Menu {
                            Button(String(localized: "Reply to All", comment: "mail composer (#1445)")) { model.answer(.all, to: opened) }
                            Button(String(localized: "Forward Mail", comment: "mail composer (#1445)")) { model.answer(.forward, to: opened) }
                        } label: { Image(systemName: "arrowshape.turn.up.left.2") }
                            .menuStyle(.borderlessButton).fixedSize().disabled(opened.part == nil)
                            .help(String(localized: "Reply to All or Forward", comment: "mail composer (#1445)"))
                            .accessibilityLabel(String(localized: "Reply to All or Forward", comment: "mail composer (#1445)"))
                        Button { model.askAgent(about: opened) } label: { Image(systemName: "bubble.left.and.text.bubble.right") }
                            .buttonStyle(.borderless).help(String(localized: "Ask an Agent About This Mail", comment: "a mail for an agent (#1446)"))
                            .accessibilityLabel(String(localized: "Ask an Agent About This Mail", comment: "a mail for an agent (#1446)")).disabled(opened.part == nil)
                        // This mail alone, not the others of its conversation.
                        Menu { MailActions(model: model, conversation: MailConversation(opened.entry, in: opened.conversation.place)) } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).fixedSize()
                            .help(String(localized: "Mark or move this mail", comment: "mail pane (#1472)"))
                            .accessibilityLabel(String(localized: "Mark or move this mail", comment: "mail pane (#1472)"))
                    }
                    // The address in a line of its own, whatever the sender wrote as the name. Its end is what counts: cut in the middle.
                    if let name = opened.entry.from?.shownName { Text(name).textSelection(.enabled).lineLimit(1) }
                    Text(opened.entry.from?.address ?? String(localized: "(unknown)", comment: "mail pane (#1444): no sender"))
                        .textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                    Text(String(localized: "To: \(people(opened.entry.to, opened.entry.moreTo))", comment: "mail pane (#1444)"))
                        .foregroundStyle(.secondary).lineLimit(2)
                    if !opened.entry.cc.isEmpty {
                        Text(String(localized: "Cc: \(people(opened.entry.cc, opened.entry.moreCc))", comment: "mail pane (#1444)")).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Text(opened.entry.date, format: .dateTime).foregroundStyle(.secondary)
                    if let conversation = model.selected, conversation.entries.count > 1 { others(conversation, opened.entry) }
                }
                .font(.callout).padding(10)
                Divider()
                if opened.page?.hidesRemotePictures == true, !opened.showsRemotePictures {
                    HStack {
                        Text(String(localized: "Pictures from the internet are not loaded: they would tell the sender that you read this.", comment: "mail pane (#1444)"))
                        Spacer(minLength: 8)
                        Button(String(localized: "Load Pictures", comment: "mail pane (#1444)")) { model.showRemotePictures() }.controlSize(.small)
                    }
                    .font(.callout).padding(.horizontal, 10).padding(.vertical, 6)
                    Divider()
                }
                if opened.isIncomplete {
                    Text(String(localized: "Parts of this mail are not shown: it is damaged, too large or nested too deeply.", comment: "mail pane (#1444)"))
                        .font(.callout).padding(.horizontal, 10).padding(.vertical, 6)
                    Divider()
                }
                if let page = opened.page {
                    MailWebView(page: page, version: opened.version, remotePictures: opened.showsRemotePictures, onLink: { link = $0 }) {
                        model.problem = String(localized: "The mail could not be shown.", comment: "mail pane (#1444)")
                    }
                } else if opened.opening.shows(model.snapshot) == .waiting {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 10) {
                        Text(opened.missing ?? "").multilineTextAlignment(.center).textSelection(.enabled)
                        if opened.opening.canAskAgain { Button(String(localized: "Try Again")) { model.refresh() } }
                    }
                    .foregroundStyle(.secondary).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if !opened.attachments.isEmpty { attachments(opened.attachments) }
            }
            .alert(String(localized: "Open this link?", comment: "mail pane (#1444)"), isPresented: .init(get: { link != nil }, set: { if !$0 { link = nil } }), presenting: link) { url in
                if url.scheme?.lowercased() == "mailto" {
                    Button(String(localized: "New mail", comment: "mail composer (#1445)")) { model.write(to: url) }
                } else if MailPage.opens(url) {
                    Button(String(localized: "Open", comment: "mail pane (#1444)")) { model.onOpenPage?(url) }
                }
                Button(String(localized: "Copy")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                }
                Button(String(localized: "Cancel"), role: .cancel) {}
            } message: { url in
                // The real address; the text of the link can say anything.
                Text([url.host, url.absoluteString.count > 600 ? url.absoluteString.prefix(600) + "…" : url.absoluteString].compactMap { $0 }.joined(separator: "\n\n"))
            }
        } else {
            Text(String(localized: "No mail selected.", comment: "mail pane (#1444)")).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func others(_ conversation: MailConversation, _ opened: MailEntry) -> some View {
        let entries = conversation.entries
        return Menu(String(localized: "\(entries.count) mails in this conversation", comment: "mail pane (#1444)")) {
            ForEach(entries.reversed()) { entry in
                Button { model.open(entry, of: conversation) } label: {
                    let text = "\(entry.from?.label ?? "") — \(entry.date.formatted(date: .abbreviated, time: .shortened))"
                    if entry.uid == opened.uid { Label(text, systemImage: "checkmark") } else { Text(text) }
                }
            }
        }
        .menuStyle(.borderlessButton).fixedSize()
    }

    private func attachments(_ list: [MailModel.Attachment]) -> some View {
        VStack(spacing: 0) {
            Divider()
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(list) { attachment in
                        HStack {
                            Image(systemName: "paperclip").accessibilityHidden(true)
                            Text(MailAttachments.safeName(attachment)).lineLimit(1).truncationMode(.middle)
                            Text(Int64(attachment.size), format: .byteCount(style: .file)).foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            if attachment.canPreview {
                                Button(String(localized: "Quick Look")) {
                                    MailAttachments.shared.preview(attachment, for: model.previewOwner) { model.problem = $0 }
                                }
                                .accessibilityLabel(String(localized: "Quick Look: \(MailAttachments.safeName(attachment))", comment: "mail pane (#1444): spoken name of a button"))
                            }
                            Button(String(localized: "Save…", comment: "mail pane (#1444)")) {
                                MailAttachments.shared.save(attachment, in: NSApp.keyWindow) { model.problem = $0 }
                            }
                            .accessibilityLabel(String(localized: "Save: \(MailAttachments.safeName(attachment))", comment: "mail pane (#1444): spoken name of a button"))
                        }
                        .controlSize(.small)
                    }
                }
                .padding(10)
            }
            .frame(maxHeight: min(CGFloat(list.count) * 28 + 20, 130))
        }
        .font(.callout)
    }
}

/// A new account: tried at both servers before it is saved.
private struct MailAccountForm: View {
    @ObservedObject var model: MailModel
    var cancels: Bool
    @State private var name = NSFullUserName()
    @State private var address = ""
    @State private var user = ""
    @State private var password = ""
    @State private var incoming = ""
    @State private var incomingPort = "993"
    @State private var outgoing = ""
    @State private var outgoingPort = "465"
    @State private var startsTLS = false
    @State private var problem: String?
    @State private var trying: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    TextField(String(localized: "Your name", comment: "mail account (#1444)"), text: $name)
                    TextField(String(localized: "E-mail address", comment: "mail account (#1444)"), text: $address)
                    TextField(String(localized: "User name", comment: "mail account (#1444)"), text: $user, prompt: Text(address))
                    SecureField(String(localized: "Password", comment: "mail account (#1444)"), text: $password)
                } header: {
                    Text(String(localized: "Add a mail account", comment: "mail account (#1444)"))
                } footer: {
                    Text(String(localized: "The password is kept in this Mac’s Keychain. Some providers want an app password.", comment: "mail account (#1444)"))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Section(String(localized: "Servers", comment: "mail account (#1444)")) {
                    TextField(String(localized: "Incoming server (IMAP)", comment: "mail pane (#1444)"), text: $incoming)
                    TextField(String(localized: "Port", comment: "mail account (#1444): incoming"), text: $incomingPort)
                    TextField(String(localized: "Outgoing server (SMTP)", comment: "mail pane (#1444)"), text: $outgoing)
                    TextField(String(localized: "Port", comment: "mail account (#1444): incoming"), text: $outgoingPort)
                    Toggle(String(localized: "The outgoing server starts with STARTTLS (port 587)", comment: "mail account (#1444)"), isOn: $startsTLS)
                        .onChange(of: startsTLS) { _, on in
                            if outgoingPort == (on ? "465" : "587") { outgoingPort = on ? "587" : "465" }
                        }
                }
            }
            .formStyle(.grouped).disabled(trying != nil)
            // Not a key of the window: a Return typed in the terminal beside it is the terminal's.
            .onSubmit { if canSignIn { signIn() } }
            HStack {
                if let problem { Text(problem).foregroundStyle(Color.failed).font(.callout).textSelection(.enabled).lineLimit(5) }
                Spacer()
                if trying != nil { ProgressView().controlSize(.small) }
                if cancels || trying != nil {
                    Button(String(localized: "Cancel"), role: .cancel) {
                        if let trying { trying.cancel(); self.trying = nil } else { model.addsAccount = false }
                    }
                }
                Button(String(localized: "Sign In", comment: "mail account (#1444)")) { signIn() }
                    .disabled(!canSignIn)
            }
            .padding(12)
        }
        .frame(maxWidth: 560)
        .onDisappear { trying?.cancel() }
    }

    private var canSignIn: Bool { trying == nil && !address.isEmpty && !password.isEmpty && !incoming.isEmpty && !outgoing.isEmpty }

    private func signIn() {
        func plain(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        let account = MailAccount(name: plain(name), address: plain(address), user: plain(user).isEmpty ? plain(address) : plain(user),
                                  incoming: .init(host: plain(incoming), port: UInt16(plain(incomingPort)) ?? 0),
                                  outgoing: .init(host: plain(outgoing), port: UInt16(plain(outgoingPort)) ?? 0, startsTLS: startsTLS))
        problem = account.mistakes.first.map {
            switch $0 {
            case .address: String(localized: "The e-mail address is not valid.", comment: "mail account (#1444)")
            case .user: String(localized: "The user name is not valid.", comment: "mail account (#1444)")
            case .incomingServer: String(localized: "The incoming server or its port is not valid.", comment: "mail account (#1444)")
            case .outgoingServer: String(localized: "The outgoing server or its port is not valid.", comment: "mail account (#1444)")
            }
        }
        guard problem == nil else { return }
        let password = password
        trying = Task {
            do {
                try await model.add(account, password: password)
                self.password = ""
            } catch {
                if !Task.isCancelled { problem = MailProblem.text(of: error) }
            }
            if !Task.isCancelled { trying = nil }
        }
    }
}

enum MailSettings {
    static let notifiesKey = "mailNotifies"
    /// A macOS notification for new mail, besides the pane's mark. Off until the person wants it.
    static var notifies: Bool { UserDefaults.standard.bool(forKey: notifiesKey) }
}
