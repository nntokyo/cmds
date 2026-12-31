import AppKit
import CmdsCore
import Combine
import Network
import os
import SystemConfiguration

/// Sync server log (subsystem tokyo.n-n.cmds, category sync). Never log tokens.
let syncLog = Logger(subsystem: "tokyo.n-n.cmds", category: "sync")

extension Notification.Name {
    /// Posted on main when the pairing code, listener status, paired or connected devices change.
    static let syncServerDidChange = Notification.Name("syncServerDidChange")
}

/// Serves the iOS companion (docs/internals/sync-protocol.md): WebSocket over TLS 1.3 with the Mac's own certificate
/// (`SyncIdentity`, pinned by the phone at pairing), Bonjour, pairing, workspace state, screen streaming
/// and input. Network I/O runs on `queue`; everything else on main.
@MainActor
final class SyncServer {
    static let shared = SyncServer()

    static let enabledDefaultsKey = "SyncEnabled"
    /// Incoming frames larger than this are rejected (the phone only sends small messages).
    static let maxFrameBytes = 1024 * 1024
    static let helloTimeout: TimeInterval = 10
    static let codeLifetime: TimeInterval = 10 * 60
    /// Wrong codes allowed per code before a new one is drawn.
    static let maxFailuresPerCode = 5
    static let maxConnections = 16
    static let maxPendingPerHost = 4
    static let maxSubscribedPanes = 32
    /// Text in one `input` message (the phone sends keystrokes, lines or a paste).
    static let maxInputBytes = 16 * 1024
    /// Input a client may send per second; more is dropped with `rateLimited`.
    nonisolated static let maxInputBytesPerSecond = 64 * 1024
    static let screenInterval: TimeInterval = 0.1
    static let stateInterval: TimeInterval = 0.1
    /// Minimum spacing of `state` pushes caused only by resource-usage samples.
    static let usageStateInterval: TimeInterval = 2
    /// Input budget charged for one `key` message.
    static let keyInputCost = 8
    /// Longest device name and device ID kept from `hello`.
    static let maxDeviceNameLength = 64
    static let maxDeviceIDLength = 128
    /// Shown for a phone whose `hello.deviceName` is empty after sanitizing.
    static let fallbackDeviceName = "iOS device"
    /// Longest Bonjour service name (bytes) worth putting into the pairing payload.
    static let maxServiceNameBytes = 63
    /// TCP keepalive idle time of sync connections (seconds).
    static let keepaliveIdle = 15
    /// After `resetIdentity`, time for the "unpaired" errors to go out before the listener restarts.
    static let identityResetRestartDelay: TimeInterval = 0.5
    /// Retry interval while a `file` transfer waits for the connection's write queue to drain.
    static let filePieceRetryInterval: TimeInterval = 0.05
    /// Least time between two reads of the rows above a pane's screen for one phone: a `requestScrollback` sooner
    /// than that after the previous one waits (an answer can be 1000 rows), and one that output kept from being
    /// answered is tried again this often.
    static let scrollbackInterval: TimeInterval = 0.5
    /// Reads of the screen and the rows above it per try while output keeps moving them.
    static let scrollbackAttempts = 3

    @MainActor final class Client {
        let connection: SyncConnection
        let connectedAt = Date()
        var authenticated = false
        var deviceName = ""
        var tokenHash: String?
        var streamer = ScreenStreamer()
        var subscribed: Set<String> = []
        var helloTimer: DispatchWorkItem?
        /// Set once a closing error was sent; later frames (e.g. pipelined hellos) are ignored.
        var closing = false
        /// `hello.features` has `SyncFeature.previewPanes` (else preview panes are sent as browser panes).
        var supportsPreview = false
        /// `hello.features` has `SyncFeature.filesPanes` (else files panes are sent as browser panes).
        var supportsFiles = false
        /// A `requestFile` is being read/sent (one at a time per phone).
        var sendingFile = false
        /// The latest `requestFile` that came while a file was on its way, answered when that one is done (#1013).
        var waitingFile: ClientMessage.RequestFile?
        /// `hello.features` has `SyncFeature.filesBrowse`: may list folders of files panes (SyncServer+Files).
        var browsesFiles = false
        /// `hello.features` has `SyncFeature.pageSnapshots`: may ask for pictures of browser panes' pages.
        var snapshotsPages = false
        /// `hello.features` has `SyncFeature.signIns`: may list saved passwords and login profiles (SyncServer+SignIns).
        var managesSignIns = false
        /// `hello.features` has `SyncFeature.chat`: may ask for panes' chats and send from them (SyncServer+Chat).
        var wantsChat = false
        /// The pane whose chat this phone follows (`requestChat` without `before`).
        var chatFollow: ChatFollow?
        /// When its latest sign-ins requests came (`SyncServer+SignIns`: a few per second at most).
        var signInsRequests: [Date] = []
        /// A `requestListing` is being read (one at a time per phone); the latest one asked for meanwhile waits.
        var readingListing = false
        var pendingListing: ClientMessage.RequestListing?
        /// Last read of the rows above a pane's screen for a `requestScrollback`, answered or not (subscribed panes).
        var scrollbackSentAt: [String: Date] = [:]
        /// `requestScrollback` not answered yet, per subscribed pane: the rows asked for (the latest request wins).
        /// `screenTick` answers it once `scrollbackInterval` has passed and output lets the rows be read.
        var pendingScrollback: [String: Int] = [:]
        /// `hello.features` has `SyncFeature.scrollbackStream`: screen updates carry the rows that left the screen.
        var streamsHistory = false
        /// `hello.features` has `SyncFeature.styles`: screens carry the rows' colours and attributes; other phones get
        /// `ScreenSnapshot.withoutStyles`.
        var drawsStyles = false
        /// The phone's `assistantAsk` being handled (SyncServer+Assistant; one at a time, a new one replaces it).
        var assistantTask: Task<Void, Never>?
        /// The id of that `assistantAsk` (its card is answered with `assistantCard`).
        var assistantAskID: String?
        /// `hello.features` has `SyncFeature.schedules`: gets the read-only `schedules` summary (SyncServer+Schedules).
        var wantsSchedules = false
        /// Streaming phones: per subscribed pane whose `requestScrollback` was answered, where their rows above the
        /// screen end. Dropped with `historyReset` (the phone asks again).
        var historyMarks: [String: HistoryMark] = [:]
        var inputWindowStart = Date.distantPast
        var inputBytesInWindow = 0
        /// Panes to bring up to date with the next screen update: changed since the last one sent (throttled links
        /// collect several ticks), or sent a screen outside the tick (`requestScrollback`).
        var pendingScreens: Set<String> = []
        var lastScreensSentAt = Date.distantPast
        /// Minimum spacing of screen updates for this connection (Bluetooth: 4 Hz; network: every tick).
        var screenInterval: TimeInterval { connection.viaBluetooth ? SyncBluetooth.screenInterval : 0 }

        /// Charges `bytes` of input to the current one-second window; false when over budget.
        func spendInput(_ bytes: Int, now: Date = Date()) -> Bool {
            if now.timeIntervalSince(inputWindowStart) >= 1 {
                inputWindowStart = now
                inputBytesInWindow = 0
            }
            inputBytesInWindow += bytes
            return inputBytesInWindow <= SyncServer.maxInputBytesPerSecond
        }

        init(connection: SyncConnection) { self.connection = connection }
    }

    struct ConnectedDevice {
        var name: String
        var host: String
        var since: Date
        /// Matches `SyncDeviceStore.Device.tokenHash`.
        var tokenHash: String
    }

    let macName: String
    let store = SyncDeviceStore()
    /// Key and certificate presented to phones; loaded (or created) when sync starts.
    private(set) var identity: SyncIdentity?
    /// Bonjour name actually registered (differs from `macName` after a name conflict).
    private(set) var serviceName: String?
    private(set) var pairingCode: String = PairingToken.generateCode()
    private(set) var codeExpiresAt = Date()
    private(set) var port: UInt16?
    private(set) var status = LocalizedStatus("Stopped")
    /// English, for the API and CLI; the UI shows `status.localized`.
    var statusText: String { status.english }

    private let queue = DispatchQueue(label: "tokyo.n-n.cmds.sync", qos: .userInitiated)
    let codec = SyncCodec()
    private let limiter = SyncRateLimiter()
    private let identityStore = SyncIdentityStore()
    private var listener: NWListener?
    /// `CMDS_SYNC_PORT` is set: never fall back to another port.
    private var portIsFixed = false
    private(set) var clients: [UUID: Client] = [:]
    /// A paired phone is connected now (it shows the usage figures, so the metadata scan keeps its pace, #1158).
    var hasAuthenticatedClients: Bool { clients.values.contains(where: \.authenticated) }
    /// A phone finished pairing or signing in (`AppDelegate`: the metadata scan catches up, #1158).
    static let clientAuthenticated = Notification.Name("cmds.syncClientAuthenticated")
    private var changesCancellable: AnyCancellable?
    private var usageCancellable: AnyCancellable?
    private var usageStateScheduled = false
    private var codeTimer: Timer?
    private var codeFailures = 0

    private var screenTimer: Timer?
    /// Reads followed chats again while a phone follows one (SyncServer+Chat).
    var chatTimer: Timer?
    /// The type of the message being handled: errors sent meanwhile name it (`ErrorInfo.request`, #1004).
    private var handling: String?
    /// Last snapshot read per streamed pane; skips per-client work when nothing changed.
    private var lastSnapshot: [String: ScreenSnapshot] = [:]

    private var stateScheduled = false
    private var lastStateSentAt = Date.distantPast
    private var lastStateData: Data?

    /// `schedules` messages (SyncServer+Schedules.swift): runner changes, paced to one per `SyncSchedules.interval`.
    var schedulesCancellable: AnyCancellable?
    var schedulesScheduled = false
    var lastSchedulesSentAt: Date?
    /// The last `schedules` broadcast; an unchanged summary is not sent again.
    var lastSchedulesData: Data?

    private init() {
        macName = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        UserDefaults.standard.register(defaults: [Self.enabledDefaultsKey: true])
    }

    /// An isolated instance keeps its choice until it quits; the setting is that of the cmds in use (#1298).
    private var isolatedChoice: Bool?

    var isEnabled: Bool {
        get { isolatedChoice ?? UserDefaults.standard.bool(forKey: Self.enabledDefaultsKey) }
        set {
            if CmdsEnv.supportDirectoryOverride() != nil {
                isolatedChoice = newValue
            } else {
                UserDefaults.standard.set(newValue, forKey: Self.enabledDefaultsKey)
            }
            newValue ? start() : stop()
        }
    }

    /// True while the pairing window is shown. Pairing codes are rejected otherwise, which keeps
    /// the 6-digit code out of reach of guessing except while the user is actually pairing.
    /// Closing the window retires the code.
    var isPairingOpen = false {
        didSet {
            if oldValue && !isPairingOpen { rotateCode() }
        }
    }

    var connectedDevices: [ConnectedDevice] {
        clients.values.filter(\.authenticated)
            .sorted { $0.connectedAt < $1.connectedAt }
            .map { ConnectedDevice(name: $0.deviceName, host: $0.connection.remoteHost, since: $0.connectedAt,
                                   tokenHash: $0.tokenHash ?? "") }
    }

    /// Every open connection, authenticated or not, oldest first (`sync.status`). No tokens.
    var clientReports: [SyncStatusReport.Client] {
        let now = Date()
        let iso = ISO8601DateFormatter()
        return clients.values.sorted { $0.connectedAt < $1.connectedAt }.map { client in
            let bytes = client.connection.byteCounts
            let peer = client.connection.remoteHost
            return SyncStatusReport.Client(deviceName: client.deviceName, authenticated: client.authenticated, peer: peer,
                                           path: SyncStatusReport.Client.path(forPeer: peer),
                                           subscribedPanes: client.subscribed.count,
                                           bytesSent: bytes.sent, bytesReceived: bytes.received,
                                           connectedSince: iso.string(from: client.connectedAt),
                                           connectedSeconds: max(0, Int(now.timeIntervalSince(client.connectedAt))))
        }
    }

    // MARK: - Lifecycle

    func startIfEnabled() {
        if isEnabled { start() }
    }

    func start() {
        guard listener == nil else { return }
        // Isolated test instances: no Bonjour advert, no port.
        guard !CmdsEnv.isSyncDisabled() else {
            status = LocalizedStatus("Disabled (\(CmdsEnv.syncDisabled))")
            didChange()
            return
        }
        let requestedPort: UInt16
        switch CmdsEnv.syncPortSetting() {
        case .invalid(let raw):
            return fail("\(CmdsEnv.syncPort)=\(raw) is not a port number")
        case .port(let port):
            requestedPort = port
            portIsFixed = true
        case .unset:
            requestedPort = SyncProtocol.defaultPort
            portIsFixed = false
        }
        guard loadIdentity() else { return }
        #if DEBUG
        if Self.testPairing { isPairingOpen = true }
        #endif
        rotateCode()
        startListener(port: requestedPort)
        changesCancellable = AppController.shared.changes.sink { [weak self] change in
            self?.handle(change)
        }
        usageCancellable = AppController.shared.usageChanges.sink { [weak self] in
            self?.usageDidChange()
        }
        observeSchedules()
    }

    func stop() {
        changesCancellable = nil
        usageCancellable = nil
        schedulesCancellable = nil
        lastSchedulesData = nil
        listener?.cancel()
        listener = nil
        port = nil
        serviceName = nil
        codeTimer?.invalidate()
        codeTimer = nil
        for client in clients.values { client.connection.close() }
        clients.removeAll()
        stopScreenTimer()
        lastStateData = nil
        status = LocalizedStatus("Stopped")
        didChange()
    }

    /// Draws a new code (on demand, every 10 minutes and after each successful pairing).
    func rotateCode() {
        pairingCode = PairingToken.generateCode()
        codeExpiresAt = Date().addingTimeInterval(Self.codeLifetime)
        codeFailures = 0
        codeTimer?.invalidate()
        codeTimer = Timer.scheduledTimer(withTimeInterval: Self.codeLifetime, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.rotateCode() }
        }
        #if DEBUG
        // Debug builds only, for local end-to-end testing. Never log tokens.
        syncLog.debug("pairing code: \(self.pairingCode, privacy: .public)")
        #endif
        didChange()
    }

    /// Drops sessions authenticated with any of `tokenHashes`.
    private func deauthorize(tokenHashes: [String], reason: String) {
        guard !tokenHashes.isEmpty else { return }
        for client in clients.values where client.authenticated {
            guard let hash = client.tokenHash,
                  tokenHashes.contains(where: { SyncDeviceStore.digestsEqual($0, hash) }) else { continue }
            revokeSession(of: client, reason: reason)
        }
        pruneScreenCache()
    }

    /// Every paired device with the peers it is connected from now (`sync.devices`, #114).
    var pairedDeviceReports: [SyncPairedDevice] {
        let iso = ISO8601DateFormatter()
        let connected = connectedDevices
        return store.devices.map { device in
            SyncPairedDevice(id: device.id, name: device.name, pairedAt: iso.string(from: device.pairedAt),
                             lastSeen: device.lastSeen.map { iso.string(from: $0) },
                             connectedFrom: Self.hosts(of: device, in: connected))
        }
    }

    /// Peers of `device`'s authenticated connections among `connected` (`connectedDevices`).
    static func hosts(of device: SyncDeviceStore.Device, in connected: [ConnectedDevice]) -> [String] {
        connected.filter { SyncDeviceStore.digestsEqual($0.tokenHash, device.tokenHash) }.map(\.host)
    }

    /// Forgets one paired device and disconnects it at once; the others stay paired (#114). False when no device has
    /// that id.
    @discardableResult
    func revokeDevice(id: String) -> Bool {
        guard let device = store.devices.first(where: { $0.id == id }) else { return false }
        store.revoke(id: id)
        endUnpairedSessions { SyncDeviceStore.digestsEqual($0, device.tokenHash) }
        syncLog.notice("sync device unpaired")
        didChange()
        return true
    }

    /// Forgets every paired device and disconnects them.
    func revokeAllDevices() {
        store.revokeAll()
        endUnpairedSessions { _ in true }
        rotateCode()
    }

    /// Ends the authenticated sessions whose token hash `matches` (their device was just unpaired).
    private func endUnpairedSessions(matching matches: (String) -> Bool) {
        for client in clients.values where client.authenticated {
            guard matches(client.tokenHash ?? "") else { continue }
            revokeSession(of: client, reason: "this device was unpaired on the Mac")
        }
        pruneScreenCache()
    }

    /// Stops streaming to an authenticated client at once; the `invalidToken` error is the last frame it gets.
    /// Callers prune the screen cache afterwards.
    private func revokeSession(of client: Client, reason: String) {
        client.authenticated = false
        client.subscribed = []
        client.historyMarks = [:]
        client.pendingScrollback = [:]
        sendError(.invalidToken, reason, to: client, close: true)
    }

    /// Replaces the sync identity with a new key and certificate and unpairs every device: phones pinned
    /// the old certificate, so they must pair again. Connected phones are told they were unpaired; a
    /// phone that was away reports "identity changed" on its next connection.
    func resetIdentity() {
        revokeAllDevices()
        identityStore.delete()
        identity = nil
        syncLog.notice("sync identity reset")
        guard listener != nil else { return didChange() }
        // Restart with a new identity once the "unpaired" errors had a moment to go out
        // (stopping at once would cancel connections with those frames still queued).
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.identityResetRestartDelay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.listener != nil, self.identity == nil else { return }
                self.stop()
                self.start()
            }
        }
    }

    /// Loads the identity, creating it on first use. A new identity unpairs every device: phones pinned
    /// the previous certificate (or paired over the plaintext protocol v1) and must pair again.
    private func loadIdentity() -> Bool {
        if identity != nil { return true }
        do {
            if let stored = try identityStore.load() {
                identity = stored
            } else {
                let created = try identityStore.create(commonName: SyncCertificate.commonName(macName: macName))
                identity = created
                store.revokeAll()
                syncLog.notice("created sync identity \(created.fingerprint.short, privacy: .public)")
            }
            return true
        } catch {
            // Never replace an identity that exists but cannot be read (keychain locked, access denied).
            fail("sync identity unavailable (\(error.localizedDescription))")
            return false
        }
    }

    private func fail(_ reason: String) {
        status = LocalizedStatus("Failed: \(reason)")
        syncLog.error("sync not started: \(reason, privacy: .public)")
        didChange()
    }

    private func startListener(port requested: UInt16?) {
        guard let identity, let tls = SyncTLS.serverOptions(identity: identity.secIdentity) else {
            return fail("the sync identity cannot be used for TLS")
        }
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = Self.keepaliveIdle
        let params = NWParameters(tls: tls, tcp: tcp)
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = Self.maxFrameBytes
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        params.includePeerToPeer = true

        let nwPort = requested.flatMap { NWEndpoint.Port(rawValue: $0) } ?? .any
        let listener: NWListener
        do {
            listener = try Self.makeListener(params: params, port: nwPort)
        } catch {
            if requested != nil, !portIsFixed { return startListener(port: nil) }
            listenerFailed(error)
            didChange()
            return
        }
        // CMDS_SYNC_NO_BONJOUR: reachable by address only, so no phone ever discovers a test instance.
        if !CmdsEnv.isBonjourDisabled() {
            // The fingerprint in the TXT record is a hint only; phones trust the one they pinned.
            listener.service = NWListener.Service(name: macName, type: SyncProtocol.bonjourServiceType, domain: nil,
                                                  txtRecord: NWTXTRecord(SyncProtocol.txtRecord(macName: macName,
                                                                                                fingerprint: identity.fingerprint)))
            listener.serviceRegistrationUpdateHandler = { [weak self, weak listener] change in
                guard case .add(let endpoint) = change, case .service(let name, _, _, _) = endpoint else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, let listener, self.listener === listener else { return }
                        self.serviceName = name
                        self.didChange()
                    }
                }
            }
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let listener, self.listener === listener else { return }
                    self.listenerStateChanged(state, listener: listener, requestedPort: requested)
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.listener != nil else { return connection.cancel() }
                    self.accept(connection)
                }
            }
        }
        self.listener = listener
        status = LocalizedStatus("Starting…")
        listener.start(queue: queue)
    }

    private static func makeListener(params: NWParameters, port: NWEndpoint.Port) throws -> NWListener {
        #if DEBUG
        if testPairing, !testPairingLAN {
            // End-to-end test mode: loopback only, so nothing on the network can reach the test
            // instance and the firewall never asks about it.
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
            return try NWListener(using: params)
        }
        #endif
        return try NWListener(using: params, on: port)
    }

    private func listenerFailed(_ error: Error) {
        status = LocalizedStatus("Failed: \(error.localizedDescription)")
        syncLog.error("listener failed: \(error.localizedDescription, privacy: .public)")
    }

    private func listenerStateChanged(_ state: NWListener.State, listener: NWListener, requestedPort: UInt16?) {
        switch state {
        case .ready:
            port = listener.port?.rawValue
            status = LocalizedStatus("Listening on port \(port.map(String.init) ?? "?")")
            syncLog.notice("listening on port \(self.port ?? 0, privacy: .public)")
        case .failed(let error):
            listener.cancel()
            self.listener = nil
            port = nil
            if requestedPort != nil, !portIsFixed {
                syncLog.notice("port \(requestedPort ?? 0, privacy: .public) unavailable (\(error.localizedDescription, privacy: .public)), using any port")
                startListener(port: nil)
                return
            }
            listenerFailed(error)
        case .waiting(let error):
            status = LocalizedStatus("Waiting: \(error.localizedDescription)")
        default:
            break
        }
        didChange()
    }

    // MARK: - Connections

    /// Local ports of our own relay sockets (Bluetooth, SSH remote access) → peer label
    /// (`bluetooth:<peer>`, `ssh:<relay host>`). Relays register a port before connecting.
    nonisolated static let relayedPeers = SyncLoopbackPeers()

    /// Connection from the sync listener's point of view: the relayed peer, if `endpoint` is the loopback
    /// address and port of one of our relay sockets. Any other loopback client stays "127.0.0.1".
    nonisolated static func relayedPeer(of endpoint: NWEndpoint) -> String? {
        guard case .hostPort(let host, let port) = endpoint else { return nil }
        let loopback: Bool
        switch host {
        case .ipv4(let address): loopback = address == .loopback
        case .ipv6(let address): loopback = address == .loopback || address.asIPv4 == .loopback
        default: loopback = false
        }
        guard loopback else { return nil }
        return relayedPeers.peer(forPort: port.rawValue)
    }

    /// Opens a relay socket to the sync listener on 127.0.0.1:`port`, registered in `relayedPeers` as `peer`
    /// before it connects. `release` unregisters it (call it once the relay is finished). Blocking (loopback);
    /// call it off the main thread.
    nonisolated static func connectRelay(port: UInt16, peer: String) throws -> (socket: Int32, release: @Sendable () -> Void) {
        let peers = relayedPeers
        var localPort: UInt16?
        do {
            let socket = try SyncLoopback.connect(port: port) { bound in
                localPort = bound
                peers.register(port: bound, peer: peer)
            }
            let registered = localPort
            return (socket, { if let registered { peers.unregister(port: registered) } })
        } catch {
            if let localPort { peers.unregister(port: localPort) }
            throw error
        }
    }


    private func accept(_ nwConnection: NWConnection) {
        guard clients.count < Self.maxConnections else {
            nwConnection.cancel()
            return
        }
        // Bluetooth and SSH relays connect over loopback; tag them per peer so per-host limits stay per peer.
        let connection = SyncConnection(connection: nwConnection, queue: queue,
                                        relayedPeer: Self.relayedPeer(of: nwConnection.endpoint),
                                        onFrame: { [weak self] conn, data in self?.received(data, from: conn) },
                                        onClose: { [weak self] conn in self?.closed(conn) })
        // One host must not fill every slot with connections that never say hello.
        let pendingFromHost = clients.values.filter { !$0.authenticated && $0.connection.remoteHost == connection.remoteHost }
        guard pendingFromHost.count < Self.maxPendingPerHost else {
            nwConnection.cancel()
            return
        }
        let client = Client(connection: connection)
        clients[connection.id] = client
        let timer = DispatchWorkItem { [weak client] in
            guard let client, !client.authenticated else { return }
            client.connection.close()
        }
        client.helloTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.helloTimeout, execute: timer)
        connection.start()
    }

    private func closed(_ connection: SyncConnection) {
        guard let client = clients.removeValue(forKey: connection.id) else { return }
        client.assistantTask?.cancel()
        client.helloTimer?.cancel()
        client.chatFollow = nil
        pruneScreenCache()
        if client.authenticated { didChange() }
    }

    private func received(_ data: Data, from connection: SyncConnection) {
        guard let client = clients[connection.id], !client.closing else { return }
        guard data.count <= Self.maxFrameBytes else {
            sendError(.badRequest, "frame too large", to: client, close: true)
            return
        }
        let message: ClientMessage
        do {
            message = try codec.decodeClientMessage(data)
        } catch let error as UnknownSyncMessageType {
            sendError(.badRequest, "unknown message type: \(error.type.prefix(40))", to: client, close: !client.authenticated)
            return
        } catch {
            sendError(.badRequest, "malformed message", to: client, close: !client.authenticated)
            return
        }

        guard client.authenticated else {
            if case .hello(let hello) = message {
                authenticate(client, hello: hello)
            } else {
                sendError(.notAuthenticated, "send hello first", to: client, close: true)
            }
            return
        }

        handling = message.typeName
        defer { handling = nil }
        switch message {
        case .hello:
            sendError(.badRequest, "already authenticated", to: client)
        case .ping(let ping):
            send(.pong(.init(nonce: ping.nonce)), to: client)
        case .subscribe(let sub):
            subscribe(client, paneIDs: sub.paneIDs)
        case .requestScreen(let request):
            sendScreen(paneID: request.paneID, to: client)
        case .input(let input):
            type(input, from: client)
        case .key(let key):
            press(key, from: client)
        case .selectWorkspace(let select):
            perform(client) { try AppController.shared.selectWorkspace(id: select.id) }
        case .focusPane(let focus):
            perform(client) { try AppController.shared.focusPane(id: focus.id) }
        case .requestFile(let request):
            if client.sendingFile {
                // The newest request waits; one it replaces was given up by the phone (it asks for one at a time).
                client.waitingFile = request
            } else {
                answerFileRequest(request, from: client)
            }
        case .requestListing(let request):
            sendListing(request, to: client)
        case .requestScrollback(let request):
            sendScrollback(request, to: client)
        case .scheduleAction(let action):
            actOnSchedule(action, from: client)
        case .assistantAsk(let ask):
            askAssistant(ask, from: client)
        case .assistantCard(let answer):
            answerAssistantCard(answer, from: client)
        case .requestSignIns(let request):
            guard allowsSignIns(client) else { return }
            sendSignIns(id: request.id, to: client)
        case .signInAction(let action):
            guard allowsSignIns(client) else { return }
            actOnSignIns(action, from: client)
        case .requestChat(let request):
            guard client.wantsChat else { return sendError(.badRequest, "chat not announced", to: client) }
            requestChat(request, from: client)
        case .chatAction(let action):
            guard client.wantsChat else { return sendError(.badRequest, "chat not announced", to: client) }
            actInChat(action, from: client)
        }
    }

    /// `requestScreen`: the whole screen if this client has seen the pane, else its first update.
    private func sendScreen(paneID: String, to client: Client) {
        if let msg = client.streamer.fullScreen(paneID: paneID) {
            // The screen the phone has, so the rows above it are still the ones it has.
            send(msg, to: client)
        } else if let snapshot = snapshot(paneID: paneID) {
            guard let msg = client.streamer.update(paneID: paneID, snapshot: snapshot.for(client)) else { return }
            // A screen read now, without knowing where its viewport is.
            let reset = client.historyMarks.removeValue(forKey: paneID) != nil
            send(reset ? msg.withHistory(scrolledOff: nil, reset: true) : msg, to: client)
        } else {
            sendPaneNotFound(paneID, to: client)
        }
    }

    /// `input`: text typed into a pane, within the size and rate limits.
    private func type(_ input: ClientMessage.Input, from client: Client) {
        let size = input.text.utf8.count
        guard size <= Self.maxInputBytes else {
            sendError(.badRequest, "input too large (max \(Self.maxInputBytes) bytes per message)", to: client)
            return
        }
        guard spendInput(size, from: client) else { return }
        // A person typing on the phone counts as typing here: nothing queued is pasted over it (#919).
        AppController.shared.noteHumanInput(paneID: input.paneID)
        // Keystrokes from the phone are typed (no bracketed paste). Multi-line text from the line field (or pasted
        // into the terminal view) is one paste, line breaks inside it, as on the Mac: `sendText` would take each line
        // break as Return and send it to an agent line by line (#767). Text with other control characters (keys from
        // the key bar) keeps `sendText`, which turns them into keys.
        if let split = PhoneInputText.multiLinePaste(input.text) {
            perform(client) {
                try AppController.shared.pasteText(paneID: input.paneID, text: split.paste)
                // Return right after the paste would land in it (an agent's input): a moment later, as a schedule's.
                guard !split.keys.isEmpty else { return }
                let paneID = input.paneID
                DispatchQueue.main.asyncAfter(deadline: .now() + ScheduleRunTiming.enterDelay) {
                    try? AppController.shared.sendText(paneID: paneID, text: split.keys)
                }
            }
        } else if input.text.contains(where: \.isNewline) {
            perform(client) { try AppController.shared.sendText(paneID: input.paneID, text: input.text) }
        } else {
            perform(client) { try AppController.shared.typeText(paneID: input.paneID, text: input.text) }
        }
        if let pane = AppController.shared.pane(id: input.paneID) { AppController.shared.personTyped(input.text, in: pane) }
    }

    /// `key`: one special key, sent as its terminal bytes.
    private func press(_ key: ClientMessage.Key, from client: Client) {
        guard spendInput(Self.keyInputCost, from: client) else { return }
        guard let bytes = key.key.terminalBytes(applicationCursor: false) else {
            sendError(.badRequest, "unknown key: \(key.key.rawValue.prefix(20))", to: client)
            return
        }
        let text = String(decoding: bytes, as: UTF8.self)
        AppController.shared.noteHumanInput(paneID: key.paneID) // a key from the phone's key bar (#919)
        perform(client) { try AppController.shared.sendText(paneID: key.paneID, text: text) }
        if let pane = AppController.shared.pane(id: key.paneID) { AppController.shared.personTyped(text, in: pane) }
    }

    /// Charges input to the client's budget; over budget, answers `rateLimited` and returns false.
    func spendInput(_ bytes: Int, from client: Client) -> Bool {
        guard client.spendInput(bytes) else {
            sendError(.rateLimited, "too much input; slow down", to: client)
            return false
        }
        return true
    }

    /// Runs an AppController call; API errors become `error` messages. IDs are always passed
    /// non-nil, so the controller never falls back to the focused pane for remote requests.
    private func perform(_ client: Client, _ body: () throws -> Void) {
        do {
            try body()
        } catch {
            sendError(for: error, to: client)
        }
    }

    /// An AppController error as an `error` message: 404 → `notFound`, other API errors → `badRequest`.
    func sendError(for error: Error, to client: Client, request: String? = nil, paneID: String? = nil) {
        if let error = error as? RPCError {
            sendError(error.code == 404 ? .notFound : .badRequest, error.message, to: client, request: request,
                      paneID: paneID)
        } else {
            sendError(.internalError, "\(error)", to: client, request: request, paneID: paneID)
        }
    }

    // MARK: - Pairing

    private func authenticate(_ client: Client, hello: ClientMessage.Hello) {
        let host = client.connection.remoteHost
        // Tokens are compared by hash: the store only knows hashes.
        var hashed = hello
        if let token = hello.token, !token.isEmpty { hashed.token = SyncDeviceStore.hash(token) }
        let knownHashes = store.tokenHashes
        let tokenValid = hashed.token.map { !$0.isEmpty && PairingToken.matchesAny($0, in: knownHashes) } ?? false

        if !tokenValid, let wait = limiter.lockout(host: host) {
            sendError(.rateLimited, "too many failed attempts; try again in \(Int(wait.rounded(.up))) s",
                      to: client, close: true)
            return
        }

        // Pairing happens on the local network only: remote access via SSH reuses an existing pairing, so a
        // code that arrives through the SSH forward is never evaluated (no guessing through the relay host).
        if client.connection.viaSSH, !tokenValid, hello.pairingCode != nil {
            sendError(.pairingRequired, "pair on the local network first; remote access via SSH only reuses a pairing",
                      to: client, close: true)
            return
        }

        // Codes are only accepted while the pairing window is open (tokens always are).
        let openCode = isPairingOpen ? pairingCode : nil
        switch PairingAuthenticator.evaluate(hashed, currentCode: openCode, knownTokens: knownHashes) {
        case .accepted(let token, let isNewToken):
            let name = Self.sanitize(hello.deviceName)
            let plainToken: String
            if isNewToken {
                plainToken = token
                let deviceID = hello.deviceID.map { String($0.prefix(Self.maxDeviceIDLength)) }
                // Re-pairing replaces the device's old token; sessions still using it must lose access too.
                let replaced = deviceID.map { store.tokenHashes(deviceID: $0) } ?? []
                store.add(token: token, deviceName: name, deviceID: deviceID)
                deauthorize(tokenHashes: replaced, reason: "this device was paired again")
                limiter.recordSuccess(host: host)
                rotateCode()
                syncLog.notice("paired new device \(name, privacy: .public) from \(host, privacy: .public)")
            } else {
                plainToken = hello.token ?? ""
                store.touch(tokenHash: token, name: name)
            }
            client.helloTimer?.cancel()
            client.authenticated = true
            NotificationCenter.default.post(name: Self.clientAuthenticated, object: self)
            client.deviceName = name
            client.tokenHash = SyncDeviceStore.hash(plainToken)
            client.supportsPreview = hello.features?.contains(SyncFeature.previewPanes) == true
            client.supportsFiles = hello.features?.contains(SyncFeature.filesPanes) == true
            client.streamsHistory = hello.features?.contains(SyncFeature.scrollbackStream) == true
            client.drawsStyles = hello.features?.contains(SyncFeature.styles) == true
            client.wantsSchedules = SyncSchedules.isWanted(by: hello)
            client.browsesFiles = hello.features?.contains(SyncFeature.filesBrowse) == true
            client.snapshotsPages = hello.features?.contains(SyncFeature.pageSnapshots) == true
            client.managesSignIns = hello.features?.contains(SyncFeature.signIns) == true
            client.wantsChat = hello.features?.contains(SyncFeature.chat) == true
            send(.welcome(.init(macName: macName, token: plainToken,
                                features: [SyncFeature.scrollback, SyncFeature.scrollbackStream, SyncFeature.styles,
                                           SyncFeature.schedules, SyncFeature.scheduleActions, SyncFeature.filesBrowse,
                                           SyncFeature.pageSnapshots, SyncFeature.signIns, SyncFeature.chat]
                                    + Self.assistantFeatures)),
                 to: client)
            send(.state(currentState(for: client)), to: client)
            if client.wantsSchedules { sendSchedules(to: client) }
            // This client may now be ahead of the last broadcast; never skip the next one as a duplicate.
            lastStateData = nil
            didChange()
        case .rejected(let error):
            if error.code == .invalidPairingCode || error.code == .invalidToken {
                limiter.recordFailure(host: host)
                syncLog.notice("rejected pairing from \(host, privacy: .public): \(error.code.rawValue, privacy: .public)")
            }
            if error.code == .invalidPairingCode {
                codeFailures += 1
                if codeFailures >= Self.maxFailuresPerCode { rotateCode() }
            }
            sendError(error.code, error.message, to: client, close: true)
        }
    }

    private static func sanitize(_ name: String) -> String {
        let cleaned = String(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.map(Character.init))
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? fallbackDeviceName : String(cleaned.prefix(maxDeviceNameLength))
    }

    // MARK: - State

    private func handle(_ change: StateChange) {
        guard clients.values.contains(where: \.authenticated) else {
            lastStateData = nil
            return
        }
        if case .notification(let workspaceID, let paneID, let title, let body) = change {
            broadcast(.notification(.init(paneID: paneID, workspaceID: workspaceID,
                                          title: title ?? "cmds", body: body)))
        }
        scheduleState()
    }

    /// Coalesces state broadcasts to at most one per `stateInterval`.
    private func scheduleState() {
        guard !stateScheduled else { return }
        stateScheduled = true
        let delay = max(0, Self.stateInterval - Date().timeIntervalSince(lastStateSentAt))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated { self?.sendState() }
        }
    }

    private func sendState() {
        stateScheduled = false
        lastStateSentAt = Date()
        let state = currentState().withoutMailPanes
        guard let data = try? codec.encode(.state(state)), data != lastStateData else { return }
        lastStateData = data
        // Phones that predate preview or files panes cannot decode their kind: they get them as browser panes.
        var encoded: [StateVariant: Data] = [StateVariant(preview: true, files: true): data]
        for client in clients.values where client.authenticated {
            let variant = StateVariant(preview: client.supportsPreview || !state.hasPreviewPanes,
                                       files: client.supportsFiles || !state.hasFilesPanes)
            if encoded[variant] == nil {
                encoded[variant] = try? codec.encode(.state(state.forPhone(supportsPreview: variant.preview,
                                                                            supportsFiles: variant.files)))
            }
            if let variantData = encoded[variant] { client.connection.send(variantData) }
        }
    }

    /// The pane kinds a state is sent with as they are (the others as browser panes), one encoding per variant.
    private struct StateVariant: Hashable {
        var preview: Bool
        var files: Bool
    }

    private func currentState(for client: Client) -> ServerMessage.State {
        let state = currentState()
        return state.forPhone(supportsPreview: client.supportsPreview, supportsFiles: client.supportsFiles)
    }

    private func answerFileRequest(_ request: ClientMessage.RequestFile, from client: Client) {
        if let snapshot = request.snapshot {
            sendPageSnapshot(paneID: request.paneID, snapshot: snapshot, to: client)
        } else if let path = request.path {
            sendBrowsedFile(paneID: request.paneID, path: path, to: client)
        } else {
            sendFile(paneID: request.paneID, to: client)
        }
    }

    /// The file on its way to this phone is done (sent, stopped or failed): answers the request that waited for it.
    func fileFinished(_ client: Client) {
        client.sendingFile = false
        guard let request = client.waitingFile else { return }
        client.waitingFile = nil
        guard !client.closing, clients[client.connection.id] === client else { return }
        let previous = handling
        handling = "requestFile"
        defer { handling = previous }
        answerFileRequest(request, from: client)
    }

    /// `requestFile`: the file shown in a preview pane, read off the main thread and sent in `file` pieces.
    /// Only a preview pane's own file is ever sent (the request names a pane, never a path).
    private func sendFile(paneID: String, to client: Client) {
        guard client.supportsPreview else { return sendError(.badRequest, "requestFile needs the preview feature", to: client) }
        guard !client.sendingFile else { return sendError(.badRequest, "a file is already being sent", to: client) }
        let path: String
        do {
            path = try AppController.shared.previewFile(paneID: paneID)
        } catch {
            return sendError(for: error, to: client)
        }
        client.sendingFile = true
        let name = (path as NSString).lastPathComponent
        let mime = SyncFile.mimeType(forFileName: name)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let pieces: [ServerMessage.File]
            let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? nil
            if let size, size <= SyncFile.maxBytes, let data = FileManager.default.contents(atPath: path),
               data.count <= SyncFile.maxBytes {
                pieces = SyncFile.messages(paneID: paneID, name: name, mime: mime, data: data)
            } else {
                pieces = [SyncFile.truncated(paneID: paneID, name: name, mime: mime)]
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.sendFilePieces(pieces[...], to: client) }
            }
        }
    }

    /// Sends `file` pieces one after another, each only once the connection's write queue has drained below a few
    /// MB, so a 10 MB file on a slow link (Bluetooth) never hits `SyncConnection.maxPendingBytes`. Stops with a
    /// `notFound` error once the pane is closed.
    func sendFilePieces(_ pieces: ArraySlice<ServerMessage.File>, to client: Client) {
        guard let piece = pieces.first, !client.closing, clients[client.connection.id] === client else {
            return fileFinished(client)
        }
        // The pane was closed while its file was on its way: stop, and say so, so the phone asks for its next file
        // at once instead of waiting for pieces it would throw away (#1010).
        guard AppController.shared.pane(id: piece.paneID) != nil else {
            sendPaneNotFound(piece.paneID, to: client, request: "requestFile")
            return fileFinished(client)
        }
        guard client.connection.queuedBytes <= SyncConnection.maxPendingBytes / 2 else {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.filePieceRetryInterval) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return client.sendingFile = false }
                    self.sendFilePieces(pieces, to: client)
                }
            }
            return
        }
        send(.file(piece), to: client)
        sendFilePieces(pieces.dropFirst(), to: client)
    }

    private func currentState() -> ServerMessage.State {
        let limits = AppController.shared.activeAgentLimits()
        let now = Date()
        let accounts = AppController.shared.claudeAccounts.accounts.compactMap { account -> ServerMessage.State.AccountLimit? in
            guard let limit = account.limit, limit.isActive(at: now) else { return nil }
            return .init(name: account.name, resetsAt: limit.resetsAt, estimated: limit.estimated)
        }
        return ServerMessage.State(workspaces: Self.issuesAsPages(AppController.shared.listWorkspaces()),
                                   system: AppController.shared.systemStats,
                                   agentLimits: limits.isEmpty ? nil : limits, accountLimits: accounts.isEmpty ? nil : accounts)
    }

    /// Issues panes (#1119) as the phone shows them: browser panes on the repository's issues on GitHub, which the
    /// phone loads itself (it has no issues pane, and their folder is no file to send).
    static func issuesAsPages(_ workspaces: [WorkspaceInfo]) -> [WorkspaceInfo] {
        workspaces.map { workspace in
            var workspace = workspace
            workspace.panes = workspace.panes.map { info in
                guard info.kind == .preview, let preview = AppController.shared.pane(id: info.id)?.preview,
                      preview.format == .issues else { return info }
                var page = info
                page.kind = .browser
                page.file = nil
                page.url = preview.issues?.repository.map { "https://github.com/\($0)/issues" }
                return page
            }
            return workspace
        }
    }

    /// A usage sample changes CPU/memory figures in nearly every `state`; push them at most every
    /// `usageStateInterval` (any other state push carries them too), and only while a phone is connected.
    private func usageDidChange() {
        guard !usageStateScheduled, clients.values.contains(where: \.authenticated) else { return }
        usageStateScheduled = true
        let delay = max(0, Self.usageStateInterval - Date().timeIntervalSince(lastStateSentAt))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.usageStateScheduled = false
                guard self.clients.values.contains(where: \.authenticated) else { return }
                self.scheduleState()
            }
        }
    }

    // MARK: - Screens

    private func subscribe(_ client: Client, paneIDs: [String]) {
        var wanted = Set(paneIDs.prefix(Self.maxSubscribedPanes))
        let added = wanted.subtracting(client.subscribed)
        for paneID in added {
            client.streamer.reset(paneID: paneID)
            if let snapshot = snapshot(paneID: paneID, styled: client.drawsStyles || stylesWanted(paneID)) {
                if let msg = client.streamer.update(paneID: paneID, snapshot: snapshot.for(client)) { send(msg, to: client) }
            } else {
                wanted.remove(paneID)
                sendError(.notFound, "pane not found or not a terminal: \(paneID.prefix(64))", to: client)
            }
        }
        client.subscribed = wanted
        client.scrollbackSentAt = client.scrollbackSentAt.filter { wanted.contains($0.key) }
        client.pendingScrollback = client.pendingScrollback.filter { wanted.contains($0.key) }
        client.historyMarks = client.historyMarks.filter { wanted.contains($0.key) }
        // Keeps per-pane seq for unsubscribed panes (CmdsCore >= 654204a), so a later
        // re-subscribe is not taken as stale by the phone's ScreenMirror.
        client.streamer.retain(paneIDs: wanted)
        pruneScreenCache()
        if subscribedPanes.isEmpty { stopScreenTimer() } else { startScreenTimer() }
    }

    private var subscribedPanes: Set<String> {
        clients.values.reduce(into: Set<String>()) { if $1.authenticated { $0.formUnion($1.subscribed) } }
    }

    /// A phone that draws styles streams the pane, so its screen is read with them (`SyncFeature.styles`).
    func stylesWanted(_ paneID: String) -> Bool {
        clients.values.contains { $0.authenticated && $0.drawsStyles && $0.subscribed.contains(paneID) }
    }

    private func pruneScreenCache() {
        let panes = subscribedPanes
        lastSnapshot = lastSnapshot.filter { panes.contains($0.key) }
        if panes.isEmpty { stopScreenTimer() }
    }

    private func startScreenTimer() {
        guard screenTimer == nil else { return }
        let timer = Timer(timeInterval: Self.screenInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.screenTick() }
        }
        timer.tolerance = Self.screenInterval / 5
        RunLoop.main.add(timer, forMode: .common)
        screenTimer = timer
    }

    private func stopScreenTimer() {
        screenTimer?.invalidate()
        screenTimer = nil
    }

    private func screenTick() {
        let panes = subscribedPanes
        guard !panes.isEmpty else { return stopScreenTimer() }
        // Where the viewport of each pane a streaming phone has rows above was while the pane was read; only when it
        // did not move meanwhile, so that the screen starts at that row.
        let marked = markedPanes
        var bars: [String: TerminalScrollbar] = [:]
        var changed: Set<String> = []
        for paneID in panes {
            let bar = marked.contains(paneID) ? scrollbar(paneID: paneID) : nil
            guard let snapshot = snapshot(paneID: paneID) else {
                lastSnapshot[paneID] = nil
                continue
            }
            if let bar, scrollbar(paneID: paneID) == bar { bars[paneID] = bar }
            // Compare the whole snapshot: a cursor move alone (e.g. ← on a prompt) must reach the phone.
            if lastSnapshot[paneID] == snapshot { continue }
            lastSnapshot[paneID] = snapshot
            changed.insert(paneID)
        }
        // Throttled (Bluetooth) clients get the changes of several ticks coalesced into one diff per pane.
        let now = Date()
        for client in clients.values where client.authenticated {
            client.pendingScreens.formUnion(changed.intersection(client.subscribed))
            // A streaming phone also needs an update when the viewport moved without the screen's text changing, or
            // after an update that could not carry the rows that left the screen.
            let behind = client.historyMarks.compactMap { paneID, mark in
                bars[paneID].map(mark.isBehind) == true ? paneID : nil
            }
            client.pendingScreens.formUnion(Set(behind).intersection(client.subscribed))
            guard !client.pendingScreens.isEmpty,
                  now.timeIntervalSince(client.lastScreensSentAt) >= client.screenInterval - Self.screenInterval / 4 else { continue }
            for paneID in client.pendingScreens where client.subscribed.contains(paneID) {
                guard let snapshot = lastSnapshot[paneID] else { continue }
                sendUpdate(paneID: paneID, snapshot: snapshot, bar: bars[paneID], to: client)
            }
            client.pendingScreens = []
            client.lastScreensSentAt = now
        }
        // Waiting `requestScrollback`s, after this tick's updates: an answer's screen is newer than this tick's
        // snapshots, and the next tick builds on it.
        answerWaitingScrollbacks(now: now)
    }

    /// Current screen of a pane, or nil if it does not exist / is not a terminal. With the rows' styles when a phone
    /// that draws them streams the pane (`styled`, by default `stylesWanted`); phones without `SyncFeature.styles` get
    /// it `for(client)` without them.
    func snapshot(paneID: String, styled: Bool? = nil) -> ScreenSnapshot? {
        guard !paneID.isEmpty,
              let state = try? AppController.shared.screenState(paneID: paneID, styled: styled ?? stylesWanted(paneID))
        else { return nil }
        var lines = state.text.components(separatedBy: "\n").map(Self.trimmed)
        let rows = max(1, state.grid?.rows ?? lines.count)
        let cols = max(1, state.grid?.cols ?? lines.reduce(20) { max($0, $1.count) })
        if lines.count > rows { lines.removeLast(lines.count - rows) }
        if lines.count < rows { lines += Array(repeating: "", count: rows - lines.count) }
        return ScreenSnapshot(rows: rows, cols: cols, lines: lines,
                              cursorRow: state.cursor?.row, cursorCol: state.cursor?.col, styles: state.styles)
    }

    /// A row as sent in `screen` and `scrollback`: without trailing spaces (or CR).
    static func trimmed(_ line: String) -> String {
        var line = line
        if line.hasSuffix("\r") { line.removeLast() }
        while line.hasSuffix(" ") { line.removeLast() }
        return line
    }

    // MARK: - Sending

    func send(_ message: ServerMessage, to client: Client, close: Bool = false) {
        guard let data = try? codec.encode(message) else { return }
        client.connection.send(data, thenClose: close)
    }

    func sendPaneNotFound(_ paneID: String, to client: Client, request: String? = nil) {
        sendError(.notFound, "pane not found: \(paneID.prefix(64))", to: client, request: request,
                  paneID: String(paneID.prefix(64)))
    }

    func sendError(_ code: SyncErrorCode, _ message: String, to client: Client, close: Bool = false,
                   request: String? = nil, paneID: String? = nil) {
        if close { client.closing = true }
        send(.error(.init(code: code, message: message, request: request ?? handling, paneID: paneID)), to: client,
             close: close)
    }

    private func broadcast(_ message: ServerMessage) {
        guard let data = try? codec.encode(message) else { return }
        for client in clients.values where client.authenticated { client.connection.send(data) }
    }

    private func didChange() {
        NotificationCenter.default.post(name: .syncServerDidChange, object: self)
        #if DEBUG
        writeTestPairingPayload()
        #endif
    }

    // MARK: - Pairing QR code

    /// What the pairing window's QR code carries (docs/internals/sync-protocol.md); nil until the listener is up.
    var pairingPayload: SyncPairingPayload? {
        guard let identity, let port, let host = Self.pairingHost() else { return nil }
        // Only an advertised name helps the phone, and a Bonjour name is at most 63 bytes.
        let name = CmdsEnv.isBonjourDisabled() ? nil : (serviceName ?? macName)
        return SyncPairingPayload(name: name.flatMap { $0.utf8.count <= Self.maxServiceNameBytes ? $0 : nil }, host: host, port: port,

                                  fingerprint: identity.fingerprint, code: pairingCode)
    }

    private static func pairingHost() -> String? {
        #if DEBUG
        if testPairing, !testPairingLAN { return "127.0.0.1" }
        #endif
        return lanHost()
    }

    /// IPv4 address of the Mac on the local network (Wi-Fi/Ethernet, en0 first), else "<local host name>.local".
    static func lanHost() -> String? {
        var candidates: [(interface: String, address: String)] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&list) == 0, let first = list {
            defer { freeifaddrs(list) }
            for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
                let flags = Int32(entry.pointee.ifa_flags)
                guard flags & (IFF_UP | IFF_RUNNING) == (IFF_UP | IFF_RUNNING), flags & IFF_LOOPBACK == 0,
                      let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
                let interface = String(cString: entry.pointee.ifa_name)
                guard interface.hasPrefix("en") else { continue }
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                                  nil, 0, NI_NUMERICHOST) == 0 else { continue }
                let text = String(cString: host)
                if text.hasPrefix("169.254.") { continue } // link-local: no DHCP lease
                candidates.append((interface, text))
            }
        }
        func rank(_ interface: String) -> (Int, String) { (interface == "en0" ? 0 : 1, interface) }
        if let best = candidates.min(by: { rank($0.interface) < rank($1.interface) }) {
            return best.address
        }
        if let name = SCDynamicStoreCopyLocalHostName(nil) as String?, !name.isEmpty { return name + ".local" }
        return nil
    }

    #if DEBUG
    /// DEBUG builds and isolated instances (`CMDS_SUPPORT_DIR`) only: `CMDS_SYNC_TEST_PAIRING=1` listens on
    /// 127.0.0.1 only, keeps pairing open without the window and writes the QR payload to
    /// `sync-test-pairing.txt` (0600) in the support directory whenever it changes, for end-to-end tests
    /// (docs/internals/sync-protocol.md).
    static let testPairing = ["1", "lan"].contains(ProcessInfo.processInfo.environment["CMDS_SYNC_TEST_PAIRING"])
        && CmdsEnv.supportDirectoryOverride() != nil
    /// `CMDS_SYNC_TEST_PAIRING=lan`: the same, but on the network with this Mac's LAN address, for a real iPhone
    /// (docs/internals/testing.md "Testing on a device with an isolated instance").
    static let testPairingLAN = testPairing && ProcessInfo.processInfo.environment["CMDS_SYNC_TEST_PAIRING"] == "lan"

    private func writeTestPairingPayload() {
        guard Self.testPairing, let uri = pairingPayload?.uri else { return }
        let directory = SessionStore.directory
        let url = directory.appendingPathComponent("sync-test-pairing.txt")
        guard (try? String(contentsOf: url, encoding: .utf8)) != uri else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let temp = directory.appendingPathComponent(".sync-test-pairing.\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temp.path, contents: Data(uri.utf8),
                                             attributes: [.posixPermissions: 0o600]) else { return }
        _ = rename(temp.path, url.path)
    }
    #endif
}
