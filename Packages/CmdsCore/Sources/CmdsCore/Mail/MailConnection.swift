import Foundation
import Network

/// The connection to a mail server (#1443), encrypted before anyone gets to use it: from the first byte, or after the short
/// talk that asks for it (STARTTLS, `SMTPStart`). The Mac's own certificate check decides, and nothing here can pass over it.
public final class MailConnection: MailTransport, @unchecked Sendable {
    public struct Server: Codable, Equatable, Hashable, Sendable {
        public var host: String
        public var port: UInt16
        /// SMTP on port 587: STARTTLS instead of TLS from the first byte.
        public var startsTLS: Bool

        public init(host: String, port: UInt16, startsTLS: Bool = false) {
            self.host = host
            self.port = port
            self.startsTLS = startsTLS
        }
    }

    private let queue = DispatchQueue(label: "tokyo.n-n.cmds.mail")
    private let connection: NWConnection
    private let host: String
    // Only on `queue`.
    private var arrived = Data()
    private var end: MailProblem?
    private var isReading = false
    private var isReady = false
    private var waiting: (number: Int, answer: CheckedContinuation<Data, Error>)?
    private var number = 0
    private var pieces = 0
    private var isSending = false

    /// `connect()` must have come back before it is used.
    public convenience init(_ server: Server) { self.init(server, tls: NWProtocolTLS.Options()) }

    #if DEBUG
    /// Tests: a server on this Mac may show exactly `testCertificate` (DER). Not in a release.
    public convenience init(_ server: Server, testCertificate: Data?) {
        let tls = NWProtocolTLS.Options()
        if let testCertificate, ["localhost", "127.0.0.1"].contains(server.host) {
            sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, done in
                let chain = SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue()) as? [SecCertificate]
                done(chain?.first.map { SecCertificateCopyData($0) as Data == testCertificate } ?? false)
            }, .global())
        }
        self.init(server, tls: tls)
    }
    #endif

    private init(_ server: Server, tls: NWProtocolTLS.Options) {
        host = server.host
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 30
        tcp.enableKeepalive = true
        let parameters = NWParameters(tls: tls, tcp: tcp)
        // Below TLS: it begins when this part has come to its end.
        if server.startsTLS { parameters.defaultProtocolStack.applicationProtocols.append(NWProtocolFramer.Options(definition: SMTPStartFramer.definition)) }
        connection = NWConnection(host: .init(server.host), port: .init(rawValue: server.port) ?? .any, using: parameters)
    }

    /// Connects and encrypts, in `seconds` at most.
    public func connect(within seconds: Double = 30) async throws {
        _ = try await wait(seconds) { [self] in
            connection.stateUpdateHandler = { [weak self] state in self?.changed(state) }
            connection.start(queue: queue)
        }
    }

    private func changed(_ state: NWConnection.State) {
        switch state {
        case .ready:
            isReady = true
            answer(.success(Data()))
        case .waiting(let error), .failed(let error): finish(problem(error))
        case .cancelled: finish(.lost)
        default: break
        }
    }

    /// In pieces, each with a time limit: a server that stops reading would hold it for ever, and a large mail may take long.
    public func send(_ data: Data) async throws {
        try await withTaskCancellationHandler {
            for start in stride(from: data.startIndex, to: data.endIndex, by: 64 * 1024) {
                let piece = data[start..<min(start + 64 * 1024, data.endIndex)]
                try await withCheckedThrowingContinuation { (sent: CheckedContinuation<Void, Error>) in
                    queue.async { [self] in
                        pieces += 1
                        let mine = pieces
                        isSending = true
                        queue.asyncAfter(deadline: .now() + 60) { [weak self] in
                            guard let self, isSending, pieces == mine else { return }
                            finish(.timedOut)
                        }
                        connection.send(content: piece, completion: .contentProcessed { [self] error in
                            isSending = false
                            if let error { sent.resume(throwing: end ?? problem(error)) } else { sent.resume() }
                        })
                    }
                }
            }
        } onCancel: { abandon() }
    }

    /// The task was cancelled: half of a talk is left behind, so the connection ends with it.
    private func abandon() { queue.async { [weak self] in self?.finish(.lost) } }

    public func receive(within seconds: Double) async throws -> Data {
        try await wait(seconds) { [self] in
            if !arrived.isEmpty {
                let data = arrived
                arrived = Data()
                answer(.success(data))
            } else if let end {
                answer(.failure(end))
            } else if !isReading {
                // One at a time, and only when someone wants it: a server cannot fill the memory. It goes on when the wait ends
                // before it: what it brings is for the next one.
                isReading = true
                connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
                    guard let self else { return }
                    isReading = false
                    if let data { arrived.append(data) }
                    if let error { end = end ?? problem(error) } else if isComplete { end = end ?? .lost }
                    guard waiting != nil else { return }
                    if !arrived.isEmpty {
                        let data = arrived
                        arrived = Data()
                        answer(.success(data))
                    } else if let end {
                        answer(.failure(end))
                    }
                }
            }
        }
    }

    public func close() { connection.cancel() }

    deinit { connection.cancel() }

    // MARK: On the queue

    private func wait(_ seconds: Double, _ begin: @escaping @Sendable () -> Void) async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    guard waiting == nil else { return continuation.resume(throwing: MailProblem.protocolError) } // two at once: a mistake in cmds
                    number += 1
                    let mine = number
                    waiting = (mine, continuation)
                    queue.asyncAfter(deadline: .now() + max(seconds, 0)) { [weak self] in
                        guard let self, waiting?.number == mine else { return }
                        answer(.failure(.timedOut))
                    }
                    // Ended before it began (a task cancelled at once).
                    if let end, arrived.isEmpty { answer(.failure(end)) } else { begin() }
                }
            }
        } onCancel: { abandon() }
    }

    private func answer(_ result: Result<Data, MailProblem>) {
        guard let waiting else { return }
        self.waiting = nil
        waiting.answer.resume(with: result.mapError { $0 })
    }

    private func finish(_ problem: MailProblem) {
        end = end ?? problem
        connection.cancel()
        if let end { answer(.failure(end)) }
    }

    private func problem(_ error: NWError) -> MailProblem {
        switch error {
        case .tls(let status):
            if isReady { return .lost }
            // Anything else is a server that speaks no TLS there, or an old one.
            let refused: Set<OSStatus> = [errSSLXCertChainInvalid, errSSLBadCert, errSSLUnknownRootCert, errSSLNoRootCert, errSSLCertExpired,
                                          errSSLCertNotYetValid, errSSLHostNameMismatch]
            return refused.contains(status) ? .certificate(host) : .cannotConnect(host)
        case .dns: return .cannotConnect(host)
        case .posix(.ENOTSUP): return .notSupported("STARTTLS")
        case .posix(.EPROTO): return .protocolError
        case .posix(.ETIMEDOUT): return isReady ? .lost : .timedOut
        default: return isReady ? .lost : .cannotConnect(host)
        }
    }
}

/// The talk with an SMTP server before the encryption: nothing is told but the wish for it, and what the server says counts for
/// nothing afterwards.
struct SMTPStart {
    enum Step: Equatable {
        case wait
        case send(String)
        case encrypt
    }

    enum Problem: Error { case notOffered, protocolError }

    private enum Phase { case greeting, hello, start, done }

    private var phase = Phase.greeting
    private var stream = MailStream(hasLiterals: false)
    private var isOffered = false
    private var bytes = 0

    init() { stream.maxLine = 4096 }

    mutating func add(_ data: Data) throws -> Step {
        bytes += data.count
        guard phase != .done, bytes < 64 * 1024, let lines = try? stream.add(data).map(\.line) else { throw Problem.protocolError }
        for (index, line) in lines.enumerated() {
            guard let code = Int(line.prefix(3)) else { throw Problem.protocolError }
            let isLast = line.dropFirst(3).first != "-"
            switch phase {
            case .greeting:
                guard code == 220 else { throw Problem.protocolError }
                guard isLast else { continue }
                phase = .hello
                guard index == lines.count - 1, stream.isEmpty else { throw Problem.protocolError }
                return .send("EHLO [127.0.0.1]\r\n")
            case .hello:
                guard code == 250 else { throw Problem.protocolError }
                if line.dropFirst(4).trimmingCharacters(in: .whitespaces).uppercased() == "STARTTLS" { isOffered = true }
                guard isLast else { continue }
                guard isOffered else { throw Problem.notOffered }
                phase = .start
                guard index == lines.count - 1, stream.isEmpty else { throw Problem.protocolError }
                return .send("STARTTLS\r\n")
            case .start:
                guard code == 220, isLast else { throw Problem.protocolError }
                phase = .done
                // More than the answer was put in by someone in between, to be read as the encrypted server's.
                guard index == lines.count - 1, stream.isEmpty else { throw Problem.protocolError }
                return .encrypt
            case .done: throw Problem.protocolError
            }
        }
        return .wait
    }
}

/// `SMTPStart` under TLS in the connection's stack.
private final class SMTPStartFramer: NWProtocolFramerImplementation {
    static let definition = NWProtocolFramer.Definition(implementation: SMTPStartFramer.self)
    static let label = "SMTP STARTTLS"

    private var talk = SMTPStart()

    init(framer: NWProtocolFramer.Instance) {}
    func start(framer: NWProtocolFramer.Instance) -> NWProtocolFramer.StartResult { .willMarkReady }

    func handleInput(framer: NWProtocolFramer.Instance) -> Int {
        while true {
            var data = Data()
            _ = framer.parseInput(minimumIncompleteLength: 1, maximumLength: 4096) { buffer, _ in
                data = buffer.map { Data($0) } ?? Data()
                return data.count
            }
            guard !data.isEmpty else { return 1 }
            do {
                switch try talk.add(data) {
                case .wait: continue
                case .send(let text): framer.writeOutput(data: Data(text.utf8))
                case .encrypt:
                    framer.passThroughInput()
                    framer.passThroughOutput()
                    framer.markReady()
                    return 0
                }
            } catch {
                framer.markFailed(error: .posix((error as? SMTPStart.Problem) == .notOffered ? .ENOTSUP : .EPROTO))
                return 0
            }
        }
    }

    func handleOutput(framer: NWProtocolFramer.Instance, message: NWProtocolFramer.Message, messageLength: Int, isComplete: Bool) {}
    func wakeup(framer: NWProtocolFramer.Instance) {}
    func stop(framer: NWProtocolFramer.Instance) -> Bool { true }
    func cleanup(framer: NWProtocolFramer.Instance) {}
}
