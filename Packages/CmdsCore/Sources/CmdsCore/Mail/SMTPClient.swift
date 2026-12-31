import Foundation

/// Hands a mail to the account's server (#1443; RFC 5321, 6409). One mail for each connection.
public actor SMTPClient {
    private struct Reply {
        var code: Int
        var lines: [String]
        var text: String { lines.joined(separator: " ").mailWithoutControls }
    }

    private let transport: any MailTransport
    private var stream = MailStream(hasLiterals: false)
    private var arrived: [String] = []
    private var read = 0
    private var offers: [String] = []
    var timeout = 60.0

    public init(_ transport: any MailTransport) { self.transport = transport }

    /// `greets`: the server speaks first. Not after STARTTLS: it has greeted before the encryption.
    public func send(_ mail: MailMessage, user: String, password: String, greets: Bool, data: Data? = nil) async throws {
        let bytes = try data ?? mail.data()
        defer { transport.close() }
        if greets { try Self.expect(try await reply(), 220) }
        try await hello()
        try await signIn(user, password)
        try MailMessage.check(mail.from)
        for recipient in mail.recipients { try MailMessage.check(.init(address: recipient)) }
        try Self.expect(try await command("MAIL FROM:<\(mail.from.address)>"), 250)
        var refused: [String] = []
        for recipient in mail.recipients {
            let reply = try await command("RCPT TO:<\(recipient)>")
            if !(250...252).contains(reply.code) { refused.append(recipient) }
        }
        // All or none: a person who presses Send should not have to find out who got it.
        guard refused.isEmpty else { throw MailProblem.recipients(refused) }
        try Self.expect(try await command("DATA"), 354)
        // Until the end mark the server cannot have taken it; from there on it may have.
        try await transport.send(Self.stuffed(bytes))
        let last: Reply
        do {
            try await transport.send(Data(".\r\n".utf8))
            last = try await reply(within: 600)
        } catch { throw MailProblem.perhapsSent }
        try Self.expect(last, 250)
        // Sent. What happens to the farewell does not matter.
        try? await transport.send(Data("QUIT\r\n".utf8))
    }

    /// Signs in and leaves again.
    public func checkSignIn(user: String, password: String, greets: Bool) async throws {
        defer { transport.close() }
        if greets { try Self.expect(try await reply(), 220) }
        try await hello()
        try await signIn(user, password)
        try? await transport.send(Data("QUIT\r\n".utf8))
    }

    /// Lines that begin with a dot get another one, and the last one an end: the end mark comes after it.
    static func stuffed(_ mail: Data) -> Data {
        var out = Data(capacity: mail.count + 100)
        var atStart = true
        var last: UInt8 = 0
        for byte in mail {
            // A bare line feed would let the text end the mail and add commands (SMTP smuggling).
            if byte == 0x0A, last != 0x0D { out.append(0x0D) } else if last == 0x0D, byte != 0x0A { out.append(0x0A); atStart = true }
            if atStart, byte == 0x2E { out.append(0x2E) }
            out.append(byte)
            atStart = byte == 0x0A
            last = byte
        }
        if last == 0x0D { out.append(0x0A); atStart = true }
        if !atStart { out.append(Data("\r\n".utf8)) }
        return out
    }

    // MARK: Conversation

    private func hello() async throws {
        // The Mac's name stays here: mail headers would carry it to every recipient.
        let answer = try await command("EHLO [127.0.0.1]")
        try Self.expect(answer, 250)
        offers = Array(answer.lines.dropFirst())
    }

    private func signIn(_ user: String, _ password: String) async throws {
        let ways = offers.first { $0.uppercased().hasPrefix("AUTH ") }?.uppercased().split(separator: " ").dropFirst().map(String.init) ?? []
        let last: Reply
        if ways.contains("PLAIN") {
            last = try await command("AUTH PLAIN " + Data("\0\(user)\0\(password)".utf8).base64EncodedString())
        } else if ways.contains("LOGIN") {
            try Self.expect(try await command("AUTH LOGIN"), 334)
            try Self.expect(try await command(Data(user.utf8).base64EncodedString()), 334)
            last = try await command(Data(password.utf8).base64EncodedString())
        } else {
            throw MailProblem.notSupported("AUTH")
        }
        guard last.code == 235 else { throw (500..<600).contains(last.code) ? MailProblem.signInRefused(last.text) : MailProblem.refused(last.text) }
    }

    private static func expect(_ reply: Reply, _ code: Int) throws {
        guard reply.code == code else { throw MailProblem.refused("\(reply.code) \(reply.text)") }
    }

    private func command(_ line: String) async throws -> Reply {
        try await transport.send(Data("\(line)\r\n".utf8))
        return try await reply()
    }

    /// `250-first`, `250-second`, `250 last`.
    private func reply(within seconds: Double? = nil) async throws -> Reply {
        var out: Reply?
        while true {
            while read == arrived.count {
                let data = try await transport.receive(within: seconds ?? timeout)
                do { arrived = try stream.add(data).map(\.line) } catch { throw MailProblem.protocolError }
                read = 0
            }
            let line = arrived[read]
            read += 1
            guard let code = Int(line.prefix(3)), (200..<600).contains(code), out == nil || out?.code == code else { throw MailProblem.protocolError }
            out = Reply(code: code, lines: (out?.lines ?? []) + [String(line.dropFirst(4))])
            if line.dropFirst(3).first != "-", let out { return out }
            guard (out?.lines.count ?? 0) < 500 else { throw MailProblem.protocolError }
        }
    }
}
