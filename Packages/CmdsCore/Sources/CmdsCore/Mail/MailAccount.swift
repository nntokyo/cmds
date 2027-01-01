import Foundation

/// A mail account as it is saved (#1443). The password is in the Keychain, under `id`, never here.
public struct MailAccount: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// The sender's name and address in what is written.
    public var name: String
    public var address: String
    /// The name to sign in with: often the address.
    public var user: String
    public var incoming: MailConnection.Server
    public var outgoing: MailConnection.Server
    /// Below what is written (#1445).
    public var signature: String?

    public init(id: UUID = UUID(), name: String, address: String, user: String, incoming: MailConnection.Server, outgoing: MailConnection.Server) {
        self.id = id
        self.name = name
        self.address = address
        self.user = user
        self.incoming = incoming
        self.outgoing = outgoing
    }

    public enum Mistake: Equatable, Sendable { case address, user, incomingServer, outgoingServer }

    /// What a person has to put right before it can be tried.
    public var mistakes: [Mistake] {
        var out: [Mistake] = []
        if (try? MailMessage.check(.init(address: address))) == nil { out.append(.address) }
        // A NUL would end the name in the sign-in and make the rest a password.
        if user.isEmpty || user.utf8.count > 500 || user.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) { out.append(.user) }
        if !Self.isHost(incoming.host) || incoming.port == 0 || incoming.startsTLS { out.append(.incomingServer) }
        if !Self.isHost(outgoing.host) || outgoing.port == 0 { out.append(.outgoingServer) }
        return out
    }

    private static func isHost(_ host: String) -> Bool {
        !host.isEmpty && host.utf8.count <= 253 && host.utf8.allSatisfy {
            (0x30...0x39).contains($0) || (0x61...0x7A).contains($0) || (0x41...0x5A).contains($0) || $0 == 0x2D || $0 == 0x2E
        } && !host.hasPrefix("-") && !host.hasPrefix(".")
    }
}

/// What the Keychain keeps for an account: the password, and where it may go. Another program can change the file of the accounts;
/// a password must not follow it to another server.
public struct MailSecret: Codable, Equatable, Sendable {
    private var password: String
    private var user: String
    private var servers: [MailConnection.Server]

    public init(password: String, for account: MailAccount) {
        self.password = password
        user = account.user
        servers = [account.incoming, account.outgoing]
    }

    /// nil: it was given for another name or other servers, and has to be asked for again.
    public func password(for account: MailAccount) -> String? {
        user == account.user && servers == [account.incoming, account.outgoing] ? password : nil
    }
}

/// Tries an account: which step failed, and why. Sends no mail and changes nothing.
public enum MailAccountCheck {
    public enum Step: String, CaseIterable, Sendable {
        case incomingConnection, incomingSignIn, folders, outgoingConnection, outgoingSignIn
    }

    public struct Failure: Error, Equatable, Sendable {
        public var step: Step
        public var problem: MailProblem
    }

    /// Makes an encrypted connection.
    public typealias Connect = @Sendable (MailConnection.Server) async throws -> any MailTransport

    /// Gives the account's folders when all of it works. One try for each password: a server may lock an account after a few.
    public static func run(_ account: MailAccount, password: String, connect: Connect = MailAccountCheck.connect) async throws -> [MailFolder] {
        let client = IMAPClient(try await step(.incomingConnection) { try await connect(account.incoming) })
        let folders: [MailFolder]
        do {
            try await step(.incomingSignIn) { try await client.signIn(user: account.user, password: password) }
            folders = try await step(.folders) { try await client.folders() }
        } catch {
            await client.signOut()
            throw error
        }
        await client.signOut()
        let outgoing = SMTPClient(try await step(.outgoingConnection) { try await connect(account.outgoing) })
        try await step(.outgoingSignIn) { try await outgoing.checkSignIn(user: account.user, password: password, greets: !account.outgoing.startsTLS) }
        return folders
    }

    public static let connect: Connect = { server in
        let connection = MailConnection(server)
        try await connection.connect()
        return connection
    }

    private static func step<Value: Sendable>(_ step: Step, _ work: () async throws -> Value) async throws -> Value {
        do { return try await work() } catch { throw Failure(step: step, problem: error as? MailProblem ?? .protocolError) }
    }
}
