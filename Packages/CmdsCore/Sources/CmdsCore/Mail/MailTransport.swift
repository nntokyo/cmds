import Foundation

/// The bytes to and from a mail server, encrypted; `MailConnection` is the real one.
public protocol MailTransport: Sendable {
    func send(_ data: Data) async throws
    /// What came, at least one byte. Throws `MailProblem.lost` when the server closed the connection, `.timedOut` when nothing
    /// comes for `seconds`.
    func receive(within seconds: Double) async throws -> Data
    func close()
}

/// Why something with a mail server failed. The server's own words are cleaned text of a stranger, for people only.
public enum MailProblem: Error, Equatable, Sendable {
    case cannotConnect(String)
    /// Its certificate is not valid for the name: there is no "go on anyway".
    case certificate(String)
    case lost
    case timedOut
    /// The server ended the connection and said why.
    case hungUp(String)
    /// The name or password was refused: not tried again by itself.
    case signInRefused(String)
    /// The server offers no sign-in cmds may use, or lacks what a command needs.
    case notSupported(String)
    /// The server said no to a command.
    case refused(String)
    /// The folder a message was named in is not the open one (any more).
    case folderNotOpen
    /// It does not keep to the protocol, or never comes to an end.
    case protocolError
    /// The connection ended right when the mail had been handed over: it may have been sent. Never sent again unasked.
    case perhapsSent
    /// `MailMessage.Problem` for some of the recipients: the server takes no mail for them, so none was sent.
    case recipients([String])
    /// The folder can only be read: nothing was asked for.
    case readOnly
    /// No clear answer while mails were being moved: some or all may have.
    case perhapsMoved
    /// Copied to the other folder, but not taken out of this one.
    case inBothFolders
}

/// One user of the connection at a time: the others wait in order.
actor MailGate {
    private var isTaken = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        if !isTaken { isTaken = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if waiting.isEmpty { isTaken = false } else { waiting.removeFirst().resume() }
    }
}
