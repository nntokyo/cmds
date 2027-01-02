#if DEBUG
import CmdsCore
import Foundation

/// `debug.mail` (#1443): the mail parts without a window, in an isolated instance alone, against a test server. `certificate`: the
/// file (DER) of the one certificate taken without the Mac's check, only on this Mac's own addresses.
/// `action`: `add` (`address`, `user`, `password`, `imap`, `smtp` as host:port, `starttls`), `list`, `remove`, `check`, `read` (`uid`),
/// `send` (`to`, `subject`, `text`).
enum MailDebug {
    static func run(_ values: [String: String]) async throws -> JSONValue {
        let connect: MailAccountCheck.Connect = { server in
            let connection = MailConnection(server, testCertificate: values["certificate"].flatMap { FileManager.default.contents(atPath: $0) })
            try await connection.connect()
            return connection
        }
        func server(_ text: String?, startsTLS: Bool = false) throws -> MailConnection.Server {
            let parts = (text ?? "").split(separator: ":")
            guard parts.count == 2, let port = UInt16(parts[1]) else { throw RPCError.invalidParams("host:port") }
            return .init(host: String(parts[0]), port: port, startsTLS: startsTLS)
        }
        let accounts = try await MailAccountStore.all()
        switch values["action"] {
        case "add":
            let account = MailAccount(name: values["name"] ?? "", address: values["address"] ?? "", user: values["user"] ?? "",
                                      incoming: try server(values["imap"]), outgoing: try server(values["smtp"], startsTLS: values["starttls"] == "true"))
            guard account.mistakes.isEmpty else { return .object(["mistakes": .array(account.mistakes.map { .string("\($0)") })]) }
            try await MailAccountStore.save(account, password: values["password"])
            return .object(["id": .string(account.id.uuidString)])
        case "remove":
            for account in accounts { try await MailAccountStore.remove(account.id) }
            return .object(["removed": .number(Double(accounts.count))])
        default: break
        }
        guard let account = accounts.first else { return .object(["accounts": .array([])]) }
        let password = try await MailAccountStore.password(of: account)
        guard values["action"] != "list" else { return .object(["accounts": .array([.string(account.address)]), "password": .bool(password != nil)]) }
        do {
            switch values["action"] {
            case "check":
                let folders = try await MailAccountCheck.run(account, password: password ?? "", connect: connect)
                return .object(["folders": .array(folders.map { .string("\($0.name) \($0.use?.rawValue ?? "-")") })])
            case "read":
                let client = IMAPClient(try await connect(account.incoming))
                try await client.signIn(user: account.user, password: password ?? "")
                guard let inbox = try await client.folders().first(where: { $0.use == .inbox }) else { return .null }
                let folder = try await client.open(inbox)
                let uids = try await client.search(in: folder)
                let list = try await client.overview(uids, in: folder).map { JSONValue.string("\($0.uid ?? 0) \(($0.flags ?? []).sorted()) \($0.sections["HEADER"].map { MailHeaders($0).text("Subject") ?? "" } ?? "")") }
                let mail = try await values["uid"].flatMap(UInt32.init).asyncMap { try await client.mail($0, in: folder) } ?? nil
                await client.signOut()
                let content = mail.map { MailPart($0).content }
                return .object(["mails": .array(list), "text": content?.text.map(JSONValue.string) ?? .null, "files": .array((content?.attachments ?? []).map { .string("\($0.fileName ?? "?") \($0.data.count)") })])
            case "send":
                var mail = MailMessage(from: .init(name: account.name, address: account.address), to: [.init(address: values["to"] ?? "")], subject: values["subject"] ?? "", text: values["text"] ?? "")
                if let file = values["file"], let data = FileManager.default.contents(atPath: file) {
                    mail.attachments = [.init(name: (file as NSString).lastPathComponent, type: "application/octet-stream", data: data)]
                }
                try await SMTPClient(try await connect(account.outgoing)).send(mail, user: account.user, password: password ?? "", greets: !account.outgoing.startsTLS)
                return .object(["sent": .bool(true)])
            default: throw RPCError.invalidParams("action")
            }
        } catch let failure as MailAccountCheck.Failure {
            return .object(["step": .string(failure.step.rawValue), "problem": .string("\(failure.problem)")])
        } catch let problem as MailProblem {
            return .object(["problem": .string("\(problem)")])
        }
    }
}

extension MailDebug {
    /// `debug.mail_pane`.
    @MainActor
    static func pane(_ model: MailModel, _ actions: [String: String]) -> JSONValue {
        func row(_ name: String) -> MailConversation? { actions[name].flatMap(Int.init).flatMap { model.shown[safe: $0] } }
        if let row = row("open") { model.selection = row.id }
        if actions["back"] != nil { model.selection = nil }
        if actions["pictures"] != nil { model.showRemotePictures() }
        if let name = actions["folder"], let folder = model.snapshot.folders.first(where: { $0.name == name }) { model.show(folder) }
        if let account = actions["account"].flatMap(Int.init).flatMap({ model.accounts[safe: $0] }) { model.choose(account) }
        // As the menus do: `on` a row of the list, or `open`, the open mail alone.
        if let on = actions["on"], let chosen = on == "open" ? model.opened.map({ MailConversation($0.entry, in: $0.conversation.place) }) : row("on") {
            if let name = actions["move"], let folder = model.snapshot.folders.first(where: { $0.name == name }) { model.move(chosen, to: folder) }
            if let flag = actions["mark"] { model.mark("\\" + flag, true, chosen) }
            if let flag = actions["unmark"] { model.mark("\\" + flag, false, chosen) }
        }
        if actions["undomove"] != nil, let move = model.moves.waiting { model.undoMove(move.id) }
        if let text = actions["search"] {
            model.search = text
            model.runSearch()
        }
        if let link = actions["mailto"].flatMap(URL.init(string:)) { model.write(to: link) }
        if let text = actions["write"] {
            if let kind = actions["answer"], let opened = model.opened { model.answer(kind == "all" ? .all : kind == "forward" ? .forward : .sender, to: opened) } else { model.write() }
            Task {
                for _ in 0..<50 where model.composer == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
                guard let composer = model.composer else { return }
                composer.draft.text = text + composer.draft.text
                if let to = actions["to"] { composer.draft.to = to }
                if let subject = actions["subject"] { composer.draft.subject = subject }
            }
        }
        if let text = actions["type"] { model.composer?.draft.text += text }
        // A file that takes its time, as from a server.
        if let seconds = actions["slowfile"].flatMap(Double.init) {
            model.composer?.attach(name: "slow.bin", type: "application/octet-stream") { Thread.sleep(forTimeInterval: seconds); return Data("slow".utf8) }
        }
        if actions["send"] != nil { model.composer?.send(asked: actions["send"] == "asked") }
        if actions["toserver"] != nil { model.composer?.moveToServer() }
        if actions["undosend"] != nil { model.composer?.undo() }
        if actions["close"] != nil { model.composer?.close() }
        if actions["resume"] != nil, let draft = model.drafts.first { model.resume(draft) }
        if actions["ask"] != nil, let opened = model.opened { model.askAgent(about: opened) }
        if let target = actions["hand"].flatMap(Int.init).flatMap({ model.handover?.targets[safe: $0] }) { model.handOverMail(to: target) }
        if actions["noask"] != nil { model.handover = nil }
        if actions["older"] != nil { model.showOlder() }
        if actions["refresh"] != nil { model.refresh() }
        let rows = model.shown.prefix(50).map { JSONValue.string("\($0.isUnread ? "*" : " ") \($0.entries.count) \($0.last.from?.label ?? "-"): \($0.last.subject)") }
        return .object([
            "stage": .string("\(model.stage)"), "state": .string("\(model.snapshot.state)"), "folder": .string(model.snapshot.folder?.name ?? "-"),
            "count": .number(Double(model.shown.count)), "rows": .array(Array(rows)), "hasOlder": .bool(model.snapshot.hasOlder),
            "opened": model.opened.map { .string($0.entry.subject) } ?? .null, "loaded": .bool(model.opened?.page != nil), "shown": .string(MailWebView.Coordinator.shown),
            "hidesPictures": .bool(model.opened?.page?.hidesRemotePictures == true),
            "attachments": .array((model.opened?.attachments ?? []).map { .string("\(MailAttachments.safeName($0)) \($0.canPreview)") }),
            "composer": model.composer.map { .string("\($0.phase) \($0.draft.state.rawValue) to:\($0.draft.to) subject:\($0.draft.subject) files:\($0.draft.files.count) ask:\($0.asks?.count ?? 0)") } ?? .null,
            "text": model.composer.map { .string($0.draft.text) } ?? .null, "composerProblem": model.composer?.problem.map(JSONValue.string) ?? .null,
            "drafts": .number(Double(model.drafts.count)),
            "problem": model.problem.map(JSONValue.string) ?? .null,
            "waits": model.moves.waiting.map { .string("\($0.uids.count) \($0.target.name)") } ?? .null, "moving": .bool(model.moves.isGoing),
            "canMove": .bool(model.snapshot.canMove),
            "asks": model.handover.map { .array($0.targets.map { .string("\($0.id) \($0.name): \($0.service.note)") }) } ?? .null,
            "given": model.handover.map { .string($0.mail.shown) } ?? .null, "askProblem": model.handoverProblem.map(JSONValue.string) ?? .null,
            "missing": model.opened?.missing.map(JSONValue.string) ?? .null,
        ])
    }
}

private extension Optional {
    func asyncMap<Value>(_ work: (Wrapped) async throws -> Value) async rethrows -> Value? {
        if let self { try await work(self) } else { nil }
    }
}
#endif
