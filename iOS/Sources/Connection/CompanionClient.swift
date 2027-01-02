import CmdsCore
import Foundation
import Observation

/// One connection to one Mac: authentication, reconnects, mirrored workspace state and pane screens.
/// Views observe it; all methods must be called on the main thread.
///
/// Trust (docs/internals/sync-protocol.md): every connection is TLS pinned to the Mac certificate fingerprint saved at
/// pairing (`PairingStore`). Pairing pins the fingerprint first, from the Mac's QR code or after the user
/// compared it with the Mac's pairing window, and only then sends the code. The token is only ever sent
/// on a connection verified against the pin saved with it.
@MainActor
@Observable
final class CompanionClient {
    // MARK: Observable state
    private(set) var target: MacTarget?
    private(set) var status: ConnectionStatus = .idle
    private(set) var macName: String = ""
    private(set) var workspaces: [WorkspaceInfo] = []
    /// Mac-wide CPU/memory from the latest `state` (nil for Macs that do not send it).
    private(set) var systemStats: SystemStats?
    /// Account limits of the coding agents (Claude, Codex) from the latest `state` (empty for older Macs).
    private(set) var agentLimits: [AgentLimits] = []
    /// The Mac's Claude accounts at a limit now, with its end (empty for older Macs, #112).
    private(set) var accountLimits: [ServerMessage.State.AccountLimit] = []
    /// The Mac's schedules and recent runs, read only (`SyncFeature.schedules`, #45); nil until the Mac sent them, and
    /// for Macs without the feature.
    private(set) var schedules: ServerMessage.Schedules?
    /// Schedules with a `scheduleAction` sent and not answered yet (#497): their buttons wait.
    private(set) var pendingScheduleActions: Set<String> = []
    /// The last `scheduleAction` the Mac refused, shown once by the Schedules sheet (nil once shown).
    var scheduleActionFailure: ScheduleActionFailure?
    /// The Mac's saved passwords (sites and user names, never a password) and login profiles
    /// (`SyncFeature.signIns`); nil until asked for with `requestSignIns()` and answered.
    private(set) var signIns: ServerMessage.SignIns?
    /// The `signInAction` sent and not answered yet: the Sign-ins screen waits.
    private(set) var pendingSignInAction: String?
    /// Why the Mac refused the last `signInAction`, shown once by the Sign-ins screen (nil once shown).
    var signInFailure: String?
    /// Bumped whenever any screen changes (cheap observation hook).
    private(set) var screens: [String: ScreenSnapshot] = [:]
    /// Rows above each streamed pane's screen (`scrollback`); none for Macs without `SyncFeature.scrollback`. Asked
    /// for with `refreshHistory(paneID:)`. A Mac with `SyncFeature.scrollbackStream` adds the rows that scroll off the
    /// screen to every screen update, appended here in the same update; while the pane is read
    /// (`setReadingHistory(paneID:reading:)`) nothing else changes them. Kept by `historyMirror` (CmdsCore), copied here
    /// when they change.
    private(set) var histories: [String: PaneHistory] = [:]
    /// Files of preview panes, and of files panes browsed here, fetched with `requestFile` (images/PDFs shown on the
    /// phone).
    let previewFiles = PreviewFileStore()
    /// The folders of files panes browsed on the phone (`SyncFeature.filesBrowse`, #26).
    let folders = FolderBrowserStore()
    /// Agents' conversations shown as chats (`SyncFeature.chat`, #593).
    let chats = ChatStore()
    /// Optional protocol additions this build understands (`hello.features`).
    static let features = [SyncFeature.previewPanes, SyncFeature.scrollbackStream, SyncFeature.filesPanes,
                           SyncFeature.styles, SyncFeature.schedules, SyncFeature.scheduleActions,
                           SyncFeature.filesBrowse, SyncFeature.pageSnapshots, SyncFeature.assistant,
                           SyncFeature.signIns, SyncFeature.chat]
    /// Panes that raised a `notification` and have not been viewed since.
    private(set) var unreadPaneIDs: Set<String> = []
    private(set) var unreadWorkspaceIDs: Set<String> = []
    /// How the live connection reaches the Mac (Wi‑Fi or the Bluetooth fallback); nil when not connected.
    private(set) var linkPath: SyncLinkPath?
    /// Fingerprint pinned for the pairing in progress (from the QR code, or confirmed by the user).
    /// Saved with the token once the Mac accepts the code.
    private(set) var pairingPin: SyncFingerprint?

    /// Whether the app is in the foreground (set by the scene).
    var isAppActive = true
    /// Pane the user is looking at (not posted as a local notification, cleared from unread).
    private(set) var viewedPaneID: String?

    // MARK: Private
    /// Path and progress of the connection attempts (status badge accessibility value, debug row).
    let diagnostics = ConnectionDiagnostics.shared
    private let makeTransport: (MacTarget, SyncTLS.PeerPolicy?) -> SyncTransport
    private var transport: SyncTransport?
    /// Policy of `transport` (nil for the demo Mac).
    private var transportPolicy: SyncTLS.PeerPolicy?
    private var mirror = ScreenMirror()
    private var backoff = SyncBackoff()
    /// When the Mac's `welcome` came on this connection (`SyncBackoff.ended`).
    private var welcomedAt: Date?
    private var reconnectTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var connectTimeoutTask: Task<Void, Never>?
    /// A connection that is neither up nor failed after this long is abandoned and retried
    /// (NWConnection can sit in "preparing" indefinitely, e.g. while the Mac's firewall drops packets).
    /// Leaves room for the Bluetooth fallback (scan, connect, L2CAP, TLS) after the network attempt.
    private static let connectTimeout: Duration = .seconds(20)
    /// Interval of the keep-alive `ping` while connected.
    private static let pingInterval: Duration = .seconds(10)
    /// A connection with nothing received for this long is dropped and reconnected.
    private static let inboundTimeout: TimeInterval = 30
    /// Back in the foreground, a connection with nothing received for this long is reopened at once.
    private static let resumeStaleAfter: TimeInterval = 20
    /// The Mac takes at most this much UTF-8 text per `input` message.
    private static let maxInputBytes = 16 * 1024
    private var pendingPairingCode: String?
    private var subscribedPaneIDs: [String] = []
    private var pingNonce = 0
    private var lastInbound = Date()
    /// Shown once when protocol v1 pairings were dropped at launch.
    private var upgradeNotice: String?
    /// Requests the connected Mac answers (`welcome.features`).
    private var macFeatures: Set<String> = []
    /// The connected Mac sends its schedules (`SyncFeature.schedules`); ⋯ › Schedules is offered only then.
    var macSendsSchedules: Bool { macFeatures.contains(SyncFeature.schedules) }
    /// The connected Mac runs a schedule now or turns it on or off when the phone asks (`SyncFeature.scheduleActions`,
    /// #497); else the schedules are read only here.
    var macActsOnSchedules: Bool { macFeatures.contains(SyncFeature.scheduleActions) }
    /// The Mac has the assistant (`SyncFeature.assistant`, #243 P3): the Ask button shows.
    var macHasAssistant: Bool { macFeatures.contains(SyncFeature.assistant) }
    /// The Mac lists its saved passwords and login profiles (`SyncFeature.signIns`): ⋯ › Sign-ins is offered only then.
    var macSharesSignIns: Bool { macFeatures.contains(SyncFeature.signIns) }
    /// The Mac sends panes' chats (`SyncFeature.chat`, #593): a pane running Claude Code, Codex or Antigravity offers Chat.
    var macSendsChats: Bool { macFeatures.contains(SyncFeature.chat) }
    /// The latest request to the Mac's assistant and how it went (`askAssistant`); nil until one is made.
    var assistantExchange: AssistantExchange?
    /// The connected Mac lists the folders of files panes (`SyncFeature.filesBrowse`); else a files pane shows its
    /// folder's path only.
    var macBrowsesFiles: Bool { macFeatures.contains(SyncFeature.filesBrowse) }
    /// The connected Mac sends pictures of browser panes' pages (`SyncFeature.pageSnapshots`); else a page only the
    /// Mac can load says so.
    var macSnapshotsPages: Bool { macFeatures.contains(SyncFeature.pageSnapshots) }
    private var historyRequestedAt: [String: Date] = [:]
    /// A request that waits for the end of `historyInterval` (one per pane); with a streaming Mac also the next try of
    /// an unanswered request.
    private var historyTasks: [String: Task<Void, Never>] = [:]
    /// The waits between the tries of an unanswered request, growing to a minute (a Mac that refuses it, #1229).
    private var historyWaits: [String: SyncBackoff] = [:]
    private static let historyLongestWait: TimeInterval = 60
    /// Rows asked for per `requestScrollback`, and at most one request per pane this often. Bluetooth carries less
    /// (1000 rows of a wide pane can be about a megabyte).
    private static let historyLines = 500
    private static let historyLinesBluetooth = 200
    private static let historyInterval: TimeInterval = 3
    private static let historyIntervalBluetooth: TimeInterval = 10
    /// The rows above each pane's screen with what they are waiting for: which panes the Mac streams, which are read,
    /// the rows held back while reading (`histories` is its copy for the views).
    @ObservationIgnored private var historyMirror = HistoryMirror()

    init(makeTransport: @escaping (MacTarget, SyncTLS.PeerPolicy?) -> SyncTransport) {
        self.makeTransport = makeTransport
        if PairingStore.removeLegacyTokens() {
            upgradeNotice = String(localized: "cmds now encrypts the connection to your Mac and checks its identity. Pair again once: open Pair iPhone/iPad… in cmds on the Mac and scan the code.")
        }
    }

    static func live() -> CompanionClient {
        _ = NetworkPathMonitor.shared // learn about Wi‑Fi before the first connection needs it
        return CompanionClient { target, policy in
            guard target.kind != .mock, let policy else { return MockTransport() }
            // Network first, Bluetooth when the Mac cannot be reached over IP (same pinned TLS either way).
            // Debug builds may force one path (`-cmdsTransport`, docs/internals/testing.md "Testing sync on a device").
            return FallbackTransport(target: target, policy: policy, mode: TransportMode.current)
        }
    }

    /// A pairing attempt (code pending) is in flight.
    var isPairing: Bool { pendingPairingCode != nil }

    // MARK: Connection lifecycle

    /// Connects with the saved pairing (pinned certificate + token); without one, asks for pairing.
    func connect(to target: MacTarget) {
        select(target)
        backoff.reset()
        // A Mac this phone paired with, found under a new name: its pairing follows it (`MacContinuity`).
        MacContinuity.adopt(target)
        guard target.kind == .mock || PairingStore.isPaired(target.id) else {
            teardown()
            status = .pairingRequired(message: upgradeNotice)
            upgradeNotice = nil
            return
        }
        openTransport()
    }

    /// Pairs with a scanned QR code: pins its fingerprint, then sends its code over a connection whose
    /// certificate matched.
    func pair(with payload: SyncPairingPayload, target: MacTarget) {
        select(target)
        pairingPin = payload.fingerprint
        pendingPairingCode = payload.code
        backoff.reset()
        openTransport()
    }

    /// Manual pairing, step 1: read the certificate the Mac presents. The handshake is refused, so nothing
    /// (not even `hello`) is sent; the result is `.confirmIdentity`.
    func checkIdentity() {
        guard let target, target.kind != .mock else { return }
        forgetPairingInProgress()
        openTransport(policy: .probe)
    }

    /// Manual pairing, step 2: the user saw the same identity in the Mac's pairing window.
    func confirmIdentity(_ fingerprint: SyncFingerprint) {
        guard case .confirmIdentity(let shown) = status, shown == fingerprint else { return }
        pairingPin = fingerprint
        status = .enterCode(message: nil)
    }

    /// Manual pairing: the identities differ. Pair with nothing that answered.
    func rejectIdentity() {
        pairingPin = nil
        status = .pairingRequired(message: String(localized: "The identities did not match, so nothing was sent. Something else may be answering for this Mac. Scan the QR code in the Mac's pairing window instead."))
    }

    /// Manual pairing, step 3 (also after a wrong code): sends the code over a connection pinned to the
    /// identity confirmed for this pairing.
    func submitPairingCode(_ code: String) {
        guard target != nil, pairingPin != nil else { return }
        pendingPairingCode = code
        backoff.reset()
        openTransport()
    }

    /// Stop and forget the current Mac (back to the Mac picker).
    func disconnect() {
        teardown()
        target = nil
        status = .idle
        forgetPairingInProgress()
        clearMirroredState()
    }

    /// Forget the saved pairing (pin and token) for the current Mac and start pairing again.
    func unpair() {
        guard let target else { return }
        PairingStore.delete(for: target.id)
        teardown()
        forgetPairingInProgress()
        status = .pairingRequired(message: nil)
    }

    /// Call when the app returns to the foreground: reconnect right away instead of waiting for backoff.
    func resumeIfNeeded() {
        guard target != nil else { return }
        switch status {
        case .reconnecting, .idle:
            backoff.reset()
            openTransport()
        case .connected:
            guard Date().timeIntervalSince(lastInbound) > Self.resumeStaleAfter else { return }
            backoff.reset()
            openTransport()
        default:
            break
        }
    }

    private func select(_ target: MacTarget) {
        if self.target != target {
            clearMirroredState()
            unreadPaneIDs = []
            unreadWorkspaceIDs = []
            macName = target.displayName
        }
        self.target = target
        forgetPairingInProgress()
    }

    /// Drops the pin and code of a pairing in progress (the saved pairing is untouched).
    private func forgetPairingInProgress() {
        pairingPin = nil
        pendingPairingCode = nil
    }

    /// Drops everything mirrored from the Mac (workspaces, stats, screens).
    private func clearMirroredState() {
        workspaces = []
        systemStats = nil
        agentLimits = []
        accountLimits = []
        schedules = nil
        pendingScheduleActions = []
        signIns = nil
        pendingSignInAction = nil
        screens = [:]
        mirror.removeAll()
    }

    /// Opens a connection. Pinned to the pairing in progress, else to the saved pairing; `.probe` only for
    /// manual pairing. Without any pin there is nothing to connect to safely.
    private func openTransport(policy requested: SyncTLS.PeerPolicy? = nil) {
        guard let target else { return }
        teardown()
        welcomedAt = nil
        var policy = requested
        if target.kind != .mock, policy == nil {
            guard let pin = pairingPin ?? PairingStore.pairing(for: target.id)?.fingerprint else {
                status = .pairingRequired(message: nil)
                return
            }
            policy = .pinned(pin)
        }
        status = policy == .probe ? .checkingIdentity : .connecting
        diagnostics.begin(mode: target.kind == .mock ? .auto : TransportMode.current)
        transportPolicy = policy
        let transport = makeTransport(target, policy)
        self.transport = transport
        transport.onEvent = { [weak self, weak transport] event in
            guard let self, let transport, transport === self.transport else { return }
            self.handle(event)
        }
        transport.start()
        connectTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: Self.connectTimeout)
            guard !Task.isCancelled, let self, transport === self.transport else { return }
            let hint = String(localized: "The Mac did not answer. Check that cmds is running and allowed in the Mac's firewall.")
            if !self.status.isLive { self.diagnostics.failed(nil, "timed out after \(Self.connectTimeout)") }
            switch self.status {
            case .connecting, .authenticating:
                self.dropTransport()
                self.scheduleReconnect(reason: hint)
            case .checkingIdentity:
                self.dropTransport()
                self.status = .pairingRequired(message: hint)
            default:
                break
            }
        }
    }

    private func dropTransport() {
        linkPath = nil
        diagnostics.ended()
        transport?.onEvent = nil
        transport?.close()
        transport = nil
    }

    private func teardown() {
        // A request still being answered gets no answer on this connection.
        if assistantExchange?.isDone == false { assistantExchange?.fail(.notConnected) }
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        pingTask?.cancel()
        pingTask = nil
        dropTransport()
    }

    private func handle(_ event: TransportEvent) {
        lastInbound = Date()
        switch event {
        case .connected:
            linkPath = transport?.linkPath
            if let linkPath { diagnostics.stage(linkPath, "TLS ok, hello sent") }
            status = .authenticating
            sendHello()
        case .message(let message):
            handle(message)
        case .identityPresented(let fingerprint):
            teardown()
            status = .confirmIdentity(fingerprint)
        case .identityMismatch:
            teardown()
            let duringPairing = pairingPin != nil
            forgetPairingInProgress()
            status = .identityMismatch(message: duringPairing
                ? String(localized: "The Mac that answered does not have the identity from the pairing code, so the code was not sent. Make sure you scanned this Mac's code and are on the same network.")
                : String(localized: "“\(macName)” presented a different identity than when you paired, so nothing was sent. If you reset its sync identity, pair again. Otherwise something else may be answering for it."))
        case .disconnected(let reason):
            transport = nil
            linkPath = nil
            diagnostics.ended()
            pingTask?.cancel()
            switch status {
            case .checkingIdentity:
                status = .pairingRequired(message: reason.map { String(localized: "Could not read the Mac's identity: \($0)") })
            case .pairingRequired, .confirmIdentity, .enterCode, .identityMismatch, .failed, .idle:
                return // already reported; don't loop
            default:
                scheduleReconnect(reason: reason)
            }
        }
    }

    /// First message on a connection verified against `transportPolicy`'s pin: the pairing code, or the
    /// token saved with exactly that pin.
    private func sendHello() {
        guard let target else { return }
        if target.kind == .mock {
            send(Self.hello())
            return
        }
        guard case .pinned(let pin) = transportPolicy else { return dropTransport() }
        if let code = pendingPairingCode, let pairingPin, pairingPin.matches(pin) {
            send(Self.hello(pairingCode: code))
        } else if pendingPairingCode == nil, let saved = PairingStore.pairing(for: target.id), saved.fingerprint.matches(pin) {
            send(Self.hello(token: saved.token))
        } else {
            // The pin changed under this connection; send nothing and start over.
            teardown()
            status = .pairingRequired(message: nil)
        }
    }

    /// `hello` for this device with at most one credential: the pairing code or the saved token.
    private static func hello(pairingCode: String? = nil, token: String? = nil) -> ClientMessage {
        .hello(.init(deviceName: DeviceIdentity.name, deviceID: DeviceIdentity.id, features: features,
                     pairingCode: pairingCode, token: token))
    }

    private func scheduleReconnect(reason: String?) {
        backoff.ended(after: welcomedAt.map { Date().timeIntervalSince($0) })
        welcomedAt = nil
        let delay = backoff.nextDelay()
        status = .reconnecting(in: delay, reason: reason)
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.openTransport()
        }
    }

    private func handle(_ message: ServerMessage) {
        switch message {
        case .welcome(let welcome):
            macName = welcome.macName
            if let target, target.kind != .mock, case .pinned(let pin) = transportPolicy {
                let pairing = MacPairing(fingerprint: pin, token: welcome.token)
                PairingStore.save(pairing, for: target.id)
                // Paired anew: the same Mac under another name or address keeps working, and its remote access stays.
                if pendingPairingCode != nil { MacContinuity.paired(target.id, pairing: pairing) }
                var named = target
                named.displayName = welcome.macName
                RecentMacs.remember(named)
            }
            forgetPairingInProgress()
            status = .connected
            diagnostics.connected(linkPath)
            welcomedAt = Date()
            mirror.removeAll()
            macFeatures = Set(welcome.features ?? [])
            // The Mac sends its schedules right after `state`; a Mac without the feature never does.
            if !macSendsSchedules { schedules = nil }
            // Possibly another Mac: its sign-ins are asked for again by the screen showing them.
            signIns = nil
            pendingSignInAction = nil
            cancelHistoryRequests()
            // Possibly another Mac (pane ids are per Mac) or one without `scrollback`: the views ask again. With a
            // streaming Mac, rows being read stay until reading ends.
            historyMirror.connected(streams: streamsHistory)
            publishHistories()
            if !subscribedPaneIDs.isEmpty { send(.subscribe(.init(paneIDs: subscribedPaneIDs))) }
            if macSendsChats, let request = chats.reconnected() { send(request) }
            send(previewFiles.reconnected())
            startPinging()
            if !ProcessInfo.processInfo.arguments.contains("-noNotify") {
                AttentionNotifier.shared.requestAuthorizationIfNeeded()
            }

        case .error(let info):
            switch info.code {
            case .pairingRequired, .invalidToken:
                // The token is gone on the Mac (revoked, replaced): drop it together with its pin.
                if let target, !isPairing { PairingStore.delete(for: target.id) }
                forgetPairingInProgress()
                status = .pairingRequired(message: info.code == .invalidToken ? info.localizedMessage : nil)
            case .invalidPairingCode:
                // The identity stays pinned for this pairing; only the code has to be entered again.
                pendingPairingCode = nil
                status = pairingPin != nil ? .enterCode(message: info.localizedMessage) : .pairingRequired(message: info.localizedMessage)
            case .unsupportedVersion, .rateLimited:
                pendingPairingCode = nil
                status = .failed(message: info.localizedMessage)
            default:
                // Per-request error; the connection stays up. Macs that name the request: only that one fails
                // (#1004). Unnamed: an older Mac, or an error sent after its request (a file being read).
                if info.request == nil || info.request == "requestFile" { send(previewFiles.requestFailed(info.message, paneID: info.paneID)) }
                if info.request == nil || info.request == "requestChat" { chats.requestFailed() }
            }
            if info.code.isAuthFailure {
                diagnostics.failed(linkPath, "Mac refused: \(info.code.rawValue)")
                teardown()
            }

        case .state(let state):
            // Usage samples arrive every ~2 s; skip no-op assignments so unchanged parts do not re-render.
            if workspaces != state.workspaces { workspaces = state.workspaces }
            if systemStats != state.system { systemStats = state.system }
            if agentLimits != state.agentLimits ?? [] { agentLimits = state.agentLimits ?? [] }
            if accountLimits != state.accountLimits ?? [] { accountLimits = state.accountLimits ?? [] }
            let live = Set(state.workspaces.flatMap { $0.panes.map(\.id) })
            unreadPaneIDs.formIntersection(live)
            unreadWorkspaceIDs.formIntersection(Set(state.workspaces.map(\.id)))
            previewFiles.retain(paneIDs: live)
            folders.retain(paneIDs: live)
            chats.retain(paneIDs: live)
            for gone in screens.keys where !live.contains(gone) {
                screens[gone] = nil
                mirror.remove(paneID: gone)
            }
            forgetHistories { !live.contains($0) }

        case .screen(let screen):
            // The rows that left the screen's top go in with it, so both are drawn in the same frame.
            let result = mirror.apply(screen)
            apply(result)
            if result != .stale {
                extendHistory(screen.paneID, scrolledOff: screen.scrolledOff, styles: screen.scrolledOffStyles,
                              reset: screen.historyReset == true)
            }

        case .screenDiff(let diff):
            let result = mirror.apply(diff)
            apply(result)
            // Also when the diff did not apply (a full screen is requested): the rows are relative to the previous
            // update the Mac sent, not to the copy here.
            if result != .stale {
                extendHistory(diff.paneID, scrolledOff: diff.scrolledOff, styles: diff.scrolledOffStyles,
                              reset: diff.historyReset == true)
            }

        case .notification(let note):
            if let paneID = note.paneID, paneID == viewedPaneID, isAppActive {
                return // user is looking at it
            }
            if let paneID = note.paneID { unreadPaneIDs.insert(paneID) }
            unreadWorkspaceIDs.insert(note.workspaceID)
            AttentionNotifier.shared.post(title: note.title, body: note.body, macName: macName,
                                          workspaceID: note.workspaceID, paneID: note.paneID)
            if isAppActive { AttentionNotifier.shared.speak(title: note.title, body: note.body, macName: macName) }

        case .file(let piece):
            chats.lastFilePiece = .now
            send(previewFiles.receive(piece))

        case .scrollback(let rows):
            // Follows the full `screen` it was read with; panes no longer streamed are dropped.
            guard subscribedPaneIDs.contains(rows.paneID) else { break }
            if streamsHistory {
                // From here on the Mac sends the rows that scroll off with the screen: no further requests.
                historyTasks.removeValue(forKey: rows.paneID)?.cancel()
                historyWaits[rows.paneID] = nil
            }
            historyMirror.receive(rows.lines, styles: rows.styles, paneID: rows.paneID)
            publishHistories()

        case .schedules(let list):
            if schedules != list { schedules = list }

        case .assistantUpdate(let update):
            guard assistantExchange?.id == update.id else { break }
            assistantExchange?.receive(update)

        case .scheduleActionResult(let result):
            pendingScheduleActions.remove(result.id)
            if !result.ok, let command = result.command {
                let name = schedules?.schedules.first { $0.id == result.id }?.name
                scheduleActionFailure = .init(scheduleName: name, command: command, detail: result.message)
            }

        case .signIns(let list):
            if signIns != list { signIns = list }

        case .signInActionResult(let result):
            guard pendingSignInAction == result.id else { break }
            pendingSignInAction = nil
            if !result.ok { signInFailure = result.message ?? String(localized: "The Mac could not do that.") }

        case .listing(let listing):
            folders.receive(listing)

        case .chat(let chat):
            chats.receive(chat)

        case .chatActionResult(let result):
            chats.receive(result)

        case .pong:
            break // `lastInbound` was updated on arrival; that is all a pong is for
        }
    }

    private func apply(_ result: ScreenMirror.ApplyResult) {
        switch result {
        case .updated(let paneID):
            screens[paneID] = mirror[paneID]
        case .needsFullScreen(let paneID):
            send(.requestScreen(.init(paneID: paneID)))
        case .stale:
            break
        }
    }

    private func startPinging() {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pingInterval)
                guard let self, !Task.isCancelled else { return }
                if Date().timeIntervalSince(self.lastInbound) > Self.inboundTimeout {
                    self.scheduleReconnect(reason: String(localized: "The Mac stopped responding."))
                    self.transport?.onEvent = nil
                    self.transport?.close()
                    self.transport = nil
                    return
                }
                self.pingNonce += 1
                self.send(.ping(.init(nonce: self.pingNonce)))
            }
        }
    }

    // MARK: Commands

    /// Run Now, or turn a schedule on or off, on the Mac (#497). The answer clears `pendingScheduleActions`; a refusal
    /// sets `scheduleActionFailure`.
    func act(onSchedule id: String, _ command: SyncScheduleCommand) {
        guard status.isLive, macActsOnSchedules, !pendingScheduleActions.contains(id) else { return }
        pendingScheduleActions.insert(id)
        send(.scheduleAction(.init(id: id, action: command)))
    }

    private func send(_ message: ClientMessage) {
        transport?.send(message)
    }

    /// A request a store held back or let go (nil: nothing to send now).
    private func send(_ message: ClientMessage?) {
        if let message { transport?.send(message) }
    }

    // MARK: Chats (`SyncFeature.chat`, #593)

    /// Shows `paneID`'s chat: its latest page, then its changes while it stays open.
    func openChat(_ paneID: String) {
        guard status.isLive, macSendsChats else { return }
        if let request = chats.open(paneID) { send(request) }
    }

    func closeChat(_ paneID: String) {
        guard let request = chats.close(paneID) else { return }
        if status.isLive { send(request) }
    }

    func loadEarlierChat(_ paneID: String) {
        guard status.isLive, let request = chats.earlier(paneID) else { return }
        send(request)
    }

    /// The message, sent as the Mac's chat view sends it (pasted, Return once the agent shows it).
    func sendChat(_ text: String, to paneID: String) {
        guard status.isLive, macSendsChats else { return }
        send(chats.action(.send, paneID: paneID, text: text))
    }

    /// An option of the agent's question.
    func pickChat(_ option: SyncChatComposer.Option, question: String?, in paneID: String) {
        guard status.isLive, macSendsChats else { return }
        send(chats.action(.pick, paneID: paneID, option: option, question: question))
    }

    /// The person's own answer to the agent's question (`SyncChatComposer.ownAnswer`, #1282).
    func answerChat(_ text: String, question: String?, in paneID: String) {
        guard status.isLive, macSendsChats else { return }
        send(chats.action(.answer, paneID: paneID, text: text, question: question))
    }

    func stopChat(_ paneID: String) {
        guard status.isLive, macSendsChats else { return }
        send(chats.action(.stop, paneID: paneID))
    }

    // MARK: Sign-ins (`SyncFeature.signIns`)

    /// Asks the Mac for its saved passwords (sites and user names) and login profiles; the answer sets `signIns`.
    func requestSignIns() {
        guard status.isLive, macSharesSignIns else { return }
        send(.requestSignIns(.init(id: UUID().uuidString)))
    }

    /// Removes the saved password of `username` on `site` from the Mac's Keychain.
    func deleteSavedPassword(site: String, username: String) {
        signInAction(.init(id: UUID().uuidString, action: SyncSignIns.Action.deletePassword.rawValue, site: site,
                           username: username))
    }

    /// Makes a login profile on the Mac.
    func createLoginProfile(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        signInAction(.init(id: UUID().uuidString, action: SyncSignIns.Action.createProfile.rawValue, profile: trimmed))
    }

    /// The profile of `workspace`'s new browser panes: a name, "" for the shared data, nil for automatic.
    func chooseLoginProfile(_ choice: String?, forWorkspace workspace: String) {
        signInAction(.init(id: UUID().uuidString, action: SyncSignIns.Action.chooseProfile.rawValue, profile: choice,
                           workspace: workspace))
    }

    private func signInAction(_ action: ClientMessage.SignInAction) {
        guard status.isLive, macSharesSignIns, pendingSignInAction == nil else { return }
        pendingSignInAction = action.id
        send(.signInAction(action))
    }

    /// Hands `text` to the Mac's assistant (`SyncFeature.assistant`); `spoken`: said rather than typed (the answer is
    /// read out). A new request replaces the one before.
    func askAssistant(_ text: String, spoken: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= SyncAssistant.maxLength else { return }
        let exchange = AssistantExchange(question: trimmed, spoken: spoken)
        assistantExchange = exchange
        guard status.isLive, macHasAssistant else {
            assistantExchange?.fail(.notConnected)
            return
        }
        send(.assistantAsk(.init(id: exchange.id, text: trimmed, spoken: spoken)))
    }

    /// Confirm or Cancel on the card of the current request (#243 P3b). A tap is the phone's click: it also confirms
    /// a card that needs Return or a click on the Mac.
    /// Confirm or Cancel on the card, tapped or said (`spoken`, #243 P3c). A spoken yes is not sent for a card that
    /// needs a tap (`SyncAssistantCard.allowsSpokenYes`; the Mac would ignore it too).
    func answerAssistantCard(confirm: Bool, spoken: Bool = false) {
        guard let exchange = assistantExchange, let card = exchange.card, !exchange.cardAnswered,
              !(spoken && confirm && !card.allowsSpokenYes) else { return }
        assistantExchange?.cardAnswered = true
        send(.assistantCard(.init(id: exchange.id, confirm: confirm, spoken: spoken ? true : nil)))
    }

    /// Panes whose screens should stream (visible panes).
    func setVisiblePanes(_ paneIDs: [String]) {
        guard paneIDs != subscribedPaneIDs else { return }
        subscribedPaneIDs = paneIDs
        forgetHistories { !paneIDs.contains($0) }
        for paneID in Array(historyTasks.keys) + Array(historyRequestedAt.keys) where !paneIDs.contains(paneID) {
            historyTasks.removeValue(forKey: paneID)?.cancel()
            historyRequestedAt[paneID] = nil
            historyWaits[paneID] = nil
        }
        if status.isLive { send(.subscribe(.init(paneIDs: paneIDs))) }
    }

    // MARK: Earlier output

    /// The connected (or last) Mac sends the rows that scroll off a pane's screen with its screen updates
    /// (`SyncFeature.scrollbackStream`), so `histories` stay continuous without asking again.
    var streamsHistory: Bool { macFeatures.contains(SyncFeature.scrollbackStream) }

    /// Asks the Mac for the rows above a streamed pane's screen (Macs with `SyncFeature.scrollback`). Calls within
    /// `historyInterval` of the last request are folded into one request at its end. A streaming Mac is asked once
    /// per pane and connection (again after `historyReset`), until it answers.
    func refreshHistory(paneID: String) {
        guard canRequestHistory(paneID: paneID), historyTasks[paneID] == nil else { return }
        if streamsHistory, historyMirror.isStreamed(paneID) { return }
        let interval = linkPath == .bluetooth ? Self.historyIntervalBluetooth : Self.historyInterval
        let wait = historyRequestedAt[paneID].map { interval - Date().timeIntervalSince($0) } ?? 0
        guard wait <= 0 else {
            historyTasks[paneID] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard let self, !Task.isCancelled else { return }
                self.historyTasks[paneID] = nil
                self.refreshHistory(paneID: paneID)
            }
            return
        }
        historyRequestedAt[paneID] = Date()
        let lines = linkPath == .bluetooth ? Self.historyLinesBluetooth : Self.historyLines
        send(.requestScrollback(.init(paneID: paneID, lines: lines)))
        guard streamsHistory else { return }
        // The Mac may leave a request unanswered while output keeps moving the rows (sync-protocol.md "Scrollback"),
        // and with the rows streamed nothing else asks again: try again until it answers, less and less often.
        let pause = historyWaits[paneID, default: SyncBackoff(base: interval, cap: Self.historyLongestWait, jitter: 0)].nextDelay()
        historyTasks[paneID] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(pause))
            guard let self, !Task.isCancelled else { return }
            self.historyTasks[paneID] = nil
            self.refreshHistory(paneID: paneID)
        }
    }

    /// The pane is streamed from a connected Mac that answers `requestScrollback`.
    func canRequestHistory(paneID: String) -> Bool {
        status.isLive && macFeatures.contains(SyncFeature.scrollback) && subscribedPaneIDs.contains(paneID)
    }

    /// The view of a pane stopped following its screen to read earlier output (`reading`), or follows it again.
    /// While a pane is read with a streaming Mac, the rows that scroll off its screen are still added below the shown
    /// ones, and nothing else changes them: no rows are dropped below `HistoryMirror.maxRowsWhileReading`, and rows
    /// that do not continue them wait. When reading ends, those are shown and the rows are trimmed to
    /// `HistoryMirror.maxRows`; the view calls this once it keeps the bottom in place again.
    func setReadingHistory(paneID: String, reading: Bool) {
        historyMirror.setReading(paneID: paneID, reading)
        publishHistories()
    }

    /// Latest: shows the rows held back while reading before the view scrolls to the screen. The pane still counts as
    /// read until its view follows the screen again (`setReadingHistory`).
    func showLatestHistory(paneID: String) {
        historyMirror.showPending(paneID)
        publishHistories()
    }

    /// `scrolledOff` / `historyReset` of a screen update from a streaming Mac (for panes whose request it answered).
    /// After a reset the rows stay until the Mac answers again.
    private func extendHistory(_ paneID: String, scrolledOff rows: [String]?, styles: [RowStyle]?, reset: Bool) {
        let askAgain = historyMirror.extend(paneID: paneID, scrolledOff: rows, styles: styles, reset: reset)
        publishHistories()
        if askAgain { refreshHistory(paneID: paneID) }
    }

    /// Drops the rows (and the reading state) of panes that are no longer streamed or gone.
    private func forgetHistories(where gone: (String) -> Bool) {
        historyMirror.forget(where: gone)
        publishHistories()
    }

    /// Copies `historyMirror`'s rows to `histories` when they changed, so views only update for a change.
    private func publishHistories() {
        if histories != historyMirror.histories { histories = historyMirror.histories }
    }

    private func cancelHistoryRequests() {
        historyTasks.values.forEach { $0.cancel() }
        historyTasks = [:]
        historyRequestedAt = [:]
        historyWaits = [:]
    }

    func setViewedPane(_ paneID: String?, workspaceID: String?) {
        viewedPaneID = paneID
        if let paneID { unreadPaneIDs.remove(paneID) }
        if let workspaceID, let ws = workspaces.first(where: { $0.id == workspaceID }),
           !ws.panes.contains(where: { unreadPaneIDs.contains($0.id) }) {
            unreadWorkspaceIDs.remove(workspaceID)
        }
    }

    func sendText(_ text: String, to paneID: String) {
        guard !text.isEmpty else { return }
        var chunk = ""
        var chunkBytes = 0
        for character in text {
            let size = character.utf8.count
            if chunkBytes + size > Self.maxInputBytes {
                send(.input(.init(paneID: paneID, text: chunk)))
                chunk = ""
                chunkBytes = 0
            }
            chunk.append(character)
            chunkBytes += size
        }
        if !chunk.isEmpty { send(.input(.init(paneID: paneID, text: chunk))) }
    }

    /// Asks the Mac for the file shown in a preview pane (the Mac sends only that pane's own file).
    func requestFile(paneID: String) {
        guard status.isLive else { return }
        send(previewFiles.begin(.requestFile(.init(paneID: paneID)), paneID: paneID))
    }

    // MARK: Files panes

    /// Starts browsing a files pane at its folder (again).
    func browseFolder(of pane: PaneInfo) {
        requestListing(paneID: pane.id, folders.start(paneID: pane.id, paneFolder: pane.workingDirectory))
    }

    /// Goes into a subfolder on the phone (the Mac pane stays where it is).
    func openFolder(named name: String, in paneID: String) {
        guard let path = folders.push(paneID: paneID, name: name) else { return }
        requestListing(paneID: paneID, path: path)
    }

    /// Opens a file of the folder shown with the preview viewer.
    func openFile(named name: String, in paneID: String) {
        guard let path = folders.open(paneID: paneID, name: name) else { return }
        requestFile(paneID: paneID, path: path)
    }

    /// A file of a files pane (`requestFile` with its path). Only what the phone can show is fetched; other files show
    /// their name only.
    /// A picture of browser pane `paneID`'s page as the Mac shows it, or at a device size (`SyncPageSnapshot.choices`).
    func requestPageSnapshot(paneID: String, size: String) {
        guard status.isLive, macSnapshotsPages else { return }
        send(previewFiles.begin(.requestFile(.init(paneID: paneID, snapshot: size)), paneID: paneID, snapshot: size))
    }

    func requestFile(paneID: String, path: String) {
        guard status.isLive, PreviewFileStore.isShown(name: RemotePath.name(path), asText: true) else { return }
        send(previewFiles.begin(.requestFile(.init(paneID: paneID, path: path)), paneID: paneID, path: path))
    }

    func browseBack(in paneID: String) {
        if let folder = folders.back(paneID: paneID) { requestListing(paneID: paneID, folder) }
    }

    /// Lists the folder shown again; returns once the answer came (or after a while).
    func reloadFolder(of pane: PaneInfo) async {
        guard let browse = folders.browse(for: pane.id) else { return browseFolder(of: pane) }
        if browse.folders.count == 1 {
            // At the top: the pane's folder now (the Mac pane may have moved on).
            browseFolder(of: pane)
        } else if let folder = folders.reload(paneID: pane.id) {
            requestListing(paneID: pane.id, folder)
        }
        var waited = 0
        while waited < 100, folders.isLoading(paneID: pane.id), status.isLive {
            try? await Task.sleep(for: .milliseconds(100))
            waited += 1
        }
    }

    private func requestListing(paneID: String, _ folder: FolderBrowserStore.Folder) {
        requestListing(paneID: paneID, path: folder.requested)
    }

    private func requestListing(paneID: String, path: String?) {
        guard status.isLive else { return }
        send(.requestListing(.init(paneID: paneID, path: path)))
    }

    func sendKey(_ key: SyncKey, to paneID: String) {
        send(.key(.init(paneID: paneID, key: key)))
    }

    func selectWorkspaceOnMac(_ id: String) {
        send(.selectWorkspace(.init(id: id)))
    }

    func focusPaneOnMac(_ id: String) {
        send(.focusPane(.init(id: id)))
    }

    // MARK: Derived

    func workspace(_ id: String?) -> WorkspaceInfo? {
        guard let id else { return nil }
        return workspaces.first { $0.id == id }
    }

    func needsAttention(_ workspace: WorkspaceInfo) -> Bool {
        workspace.attention || unreadWorkspaceIDs.contains(workspace.id) || workspace.panes.contains { needsAttention($0) }
    }

    func needsAttention(_ pane: PaneInfo) -> Bool {
        pane.attention || unreadPaneIDs.contains(pane.id)
    }

    /// What it calls for (#1364). A Mac from before says only that it does: a question, as it showed then.
    func mark(_ pane: PaneInfo) -> StateMark? {
        guard needsAttention(pane) else { return nil }
        return .of(calls: [pane.attention ? pane.attentionKind ?? .question : .notice], activity: nil)
    }

    func mark(_ workspace: WorkspaceInfo) -> StateMark? {
        workspace.panes.compactMap { mark($0) }.min() ?? (workspace.attention ? .question : unreadWorkspaceIDs.contains(workspace.id) ? .notice : nil)
    }
}

/// A `scheduleAction` the Mac refused (#497).
struct ScheduleActionFailure: Identifiable, Equatable {
    let id = UUID()
    let scheduleName: String?
    let command: SyncScheduleCommand
    /// The Mac's reason, as it sent it.
    let detail: String?
}
