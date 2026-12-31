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

private extension Optional {
    func asyncMap<Value>(_ work: (Wrapped) async throws -> Value) async rethrows -> Value? {
        if let self { try await work(self) } else { nil }
    }
}
#endif
