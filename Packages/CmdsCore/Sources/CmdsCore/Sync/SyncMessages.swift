import Foundation

// Wire messages for the iOS companion sync. Each message is one flat JSON object whose `type`
// field selects the case, e.g. {"type":"input","paneID":"p1","text":"ls\n"}. See docs/internals/sync-protocol.md.

// MARK: - Phone → Mac

public enum ClientMessage: Equatable, Sendable {
    case hello(Hello)
    case subscribe(Subscribe)
    case requestScreen(RequestScreen)
    case input(Input)
    case key(Key)
    case selectWorkspace(SelectWorkspace)
    case focusPane(FocusPane)
    case ping(Ping)
    case requestFile(RequestFile)
    case requestScrollback(RequestScrollback)
    /// `SyncFeature.filesBrowse`: a folder of a files pane (`RequestListing`, SyncListing.swift).
    case requestListing(RequestListing)
    /// `SyncFeature.scheduleActions`: run a schedule now, turn it on or off (`ScheduleAction`, SyncSchedules.swift).
    case scheduleAction(ScheduleAction)
    /// `SyncFeature.assistant`: a request for the Mac's assistant (`AssistantAsk`, SyncAssistant.swift).
    case assistantAsk(AssistantAsk)
    /// `SyncFeature.assistant`: Confirm or Cancel tapped on a request's card (`AssistantCard`, #243 P3b).
    case assistantCard(AssistantCard)
    /// `SyncFeature.signIns`: the saved passwords (no passwords) and login profiles (`RequestSignIns`, SyncSignIns.swift).
    case requestSignIns(RequestSignIns)
    /// `SyncFeature.signIns`: remove a saved password, make a profile, pick a workspace's profile (`SignInAction`).
    case signInAction(SignInAction)
    /// `SyncFeature.chat`: a page of a pane's chat, and its changes after that (`RequestChat`, SyncChat.swift).
    case requestChat(RequestChat)
    /// `SyncFeature.chat`: send, pick an option or Stop in a pane's chat (`ChatAction`).
    case chatAction(ChatAction)

    /// First message on every connection. Give `token` when one is stored for this Mac,
    /// otherwise `pairingCode` (the 6 digits shown on the Mac).
    public struct Hello: Codable, Equatable, Sendable {
        public var protocolVersion: Int
        public var deviceName: String
        /// Stable per-install identifier (lets the Mac list/revoke paired devices).
        public var deviceID: String?
        public var pairingCode: String?
        public var token: String?
        /// Optional protocol additions this phone understands (`SyncFeature`); absent from older phones.
        public var features: [String]?

        public init(protocolVersion: Int = SyncProtocol.version, deviceName: String, deviceID: String? = nil,
                    features: [String]? = nil, pairingCode: String? = nil, token: String? = nil) {
            self.protocolVersion = protocolVersion
            self.deviceName = deviceName
            self.deviceID = deviceID
            self.pairingCode = pairingCode
            self.token = token
            self.features = features
        }
    }

    /// Replace the set of panes whose screen is streamed. The Mac answers with a full `screen`
    /// for every newly subscribed pane, then diffs/fulls on change. Empty list = stop streaming.
    public struct Subscribe: Codable, Equatable, Sendable {
        public var paneIDs: [String]
        public init(paneIDs: [String]) { self.paneIDs = paneIDs }
    }

    /// Ask for a full `screen` (e.g. after a `screenDiff` whose `baseSeq` did not match).
    public struct RequestScreen: Codable, Equatable, Sendable {
        public var paneID: String
        public init(paneID: String) { self.paneID = paneID }
    }

    /// Text typed into a pane (UTF-8, sent as if pasted/typed; "\n" is not translated).
    public struct Input: Codable, Equatable, Sendable {
        public var paneID: String
        public var text: String
        public init(paneID: String, text: String) {
            self.paneID = paneID
            self.text = text
        }
    }

    public struct Key: Codable, Equatable, Sendable {
        public var paneID: String
        public var key: SyncKey
        public init(paneID: String, key: SyncKey) {
            self.paneID = paneID
            self.key = key
        }
    }

    public struct SelectWorkspace: Codable, Equatable, Sendable {
        public var id: String
        public init(id: String) { self.id = id }
    }

    public struct FocusPane: Codable, Equatable, Sendable {
        public var id: String
        public init(id: String) { self.id = id }
    }

    /// Ask for the file shown in a preview pane, or (`path`, Macs with `SyncFeature.filesBrowse`) a file in a folder of
    /// a files pane. Answered with `file` message(s), or `error` (`notFound`, `badRequest`). Older Macs answer
    /// `error{badRequest}` (unknown type).
    public struct RequestFile: Codable, Equatable, Sendable {
        public var paneID: String
        /// Files panes only: the file, absolute (on the Mac, or on the SSH host of a remote pane).
        public var path: String?
        /// Browser panes only (`SyncFeature.pageSnapshots`, #174 G25): a picture of the page the Mac shows, as the pane
        /// shows it (`SyncPageSnapshot.asShown`) or at a device size (`iphone`, `ipad`, `desktop-1440`), answered with
        /// `file` pieces (a PNG) that repeat it.
        public var snapshot: String?
        public init(paneID: String, path: String? = nil, snapshot: String? = nil) {
            self.paneID = paneID
            self.path = path
            self.snapshot = snapshot
        }
    }

    /// Ask for the rows above the screen of a streamed terminal pane (Macs that list `SyncFeature.scrollback` in
    /// `welcome.features`). Answered with a full `screen` and then `scrollback` aligned to it, or `error`
    /// (`notFound`: no such pane; `badRequest`: not a streamed terminal pane).
    public struct RequestScrollback: Codable, Equatable, Sendable {
        public var paneID: String
        /// Most rows wanted; the Mac sends at most `SyncScrollback.maxLines`.
        public var lines: Int
        public init(paneID: String, lines: Int) {
            self.paneID = paneID
            self.lines = lines
        }
    }

    public struct Ping: Codable, Equatable, Sendable {
        /// Echoed in `pong` (optional, for RTT measurement).
        public var nonce: Int?
        public init(nonce: Int? = nil) { self.nonce = nonce }
    }

    public var typeName: String {
        switch self {
        case .hello: return "hello"
        case .subscribe: return "subscribe"
        case .requestScreen: return "requestScreen"
        case .input: return "input"
        case .key: return "key"
        case .selectWorkspace: return "selectWorkspace"
        case .focusPane: return "focusPane"
        case .ping: return "ping"
        case .requestFile: return "requestFile"
        case .requestScrollback: return "requestScrollback"
        case .requestListing: return "requestListing"
        case .scheduleAction: return "scheduleAction"
        case .assistantAsk: return "assistantAsk"
        case .assistantCard: return "assistantCard"
        case .requestSignIns: return "requestSignIns"
        case .signInAction: return "signInAction"
        case .requestChat: return "requestChat"
        case .chatAction: return "chatAction"
        }
    }
}

// MARK: - Mac → Phone

public enum ServerMessage: Equatable, Sendable {
    case welcome(Welcome)
    case error(ErrorInfo)
    case state(State)
    case screen(Screen)
    case screenDiff(ScreenDiff)
    case notification(Notification)
    case pong(Pong)
    case file(File)
    case scrollback(Scrollback)
    /// `SyncFeature.schedules`: the Mac's schedules, read only (`Schedules`, SyncSchedules.swift).
    case schedules(Schedules)
    /// `SyncFeature.filesBrowse`: a folder of a files pane (`Listing`, SyncListing.swift).
    case listing(Listing)
    /// `SyncFeature.scheduleActions`: how a `scheduleAction` went (`ScheduleActionResult`, SyncSchedules.swift).
    case scheduleActionResult(ScheduleActionResult)
    /// `SyncFeature.assistant`: how an `assistantAsk` goes (`AssistantUpdate`, SyncAssistant.swift).
    case assistantUpdate(AssistantUpdate)
    /// `SyncFeature.signIns`: the saved passwords and login profiles (`SignIns`, SyncSignIns.swift).
    case signIns(SignIns)
    /// `SyncFeature.signIns`: how a `signInAction` went.
    case signInActionResult(SignInActionResult)
    /// `SyncFeature.chat`: items of a pane's chat and its message box (`Chat`, SyncChat.swift).
    case chat(Chat)
    /// `SyncFeature.chat`: how a `chatAction` went.
    case chatActionResult(ChatActionResult)

    /// Authentication succeeded. The phone stores `token` (Keychain, per Mac) for future connects.
    public struct Welcome: Codable, Equatable, Sendable {
        public var protocolVersion: Int
        public var macName: String
        public var token: String
        /// Optional requests this Mac answers (`SyncFeature`); absent from older Macs.
        public var features: [String]?

        public init(protocolVersion: Int = SyncProtocol.version, macName: String, token: String,
                    features: [String]? = nil) {
            self.protocolVersion = protocolVersion
            self.macName = macName
            self.token = token
            self.features = features
        }
    }

    public struct ErrorInfo: Codable, Equatable, Sendable {
        public var code: SyncErrorCode
        public var message: String
        /// The type of the request refused (`requestChat`), when the Mac names it; nil from older Macs and for the
        /// rest, which a phone takes as its file request's (`requestFile`), as before.
        public var request: String?
        /// The pane the refused request named, when the Mac knows it (`notFound` for a closed pane, #1010); a phone
        /// fails only its request for that pane.
        public var paneID: String?
        public init(code: SyncErrorCode, message: String, request: String? = nil, paneID: String? = nil) {
            self.code = code
            self.message = message
            self.request = request
            self.paneID = paneID
        }
    }

    /// Full workspace snapshot, sent after `welcome` and whenever anything in it changes
    /// (resource-usage-only changes at most every ~2 s).
    public struct State: Codable, Equatable, Sendable {
        public var workspaces: [WorkspaceInfo]
        /// Machine-wide CPU/memory. Optional so older Macs and phones interoperate.
        public var system: SystemStats?
        /// Latest account limits of the coding agents (Claude, Codex). Optional, omitted when none is known.
        public var agentLimits: [AgentLimits]?
        /// The Claude accounts of cmds (Settings › Agents › Claude accounts) that are at a limit now, with its end, so
        /// the phone can say when the account a pane runs under resets (#112). Names only; omitted when none is
        /// limited or by older Macs.
        public var accountLimits: [AccountLimit]?

        public init(workspaces: [WorkspaceInfo], system: SystemStats? = nil, agentLimits: [AgentLimits]? = nil,
                    accountLimits: [AccountLimit]? = nil) {
            self.workspaces = workspaces
            self.system = system
            self.agentLimits = agentLimits
            self.accountLimits = accountLimits
        }

        /// A limited Claude account: `name` matches `PaneInfo.account`.
        public struct AccountLimit: Codable, Equatable, Sendable {
            public var name: String
            public var resetsAt: Date
            /// The reset time was estimated (no time in the limit message).
            public var estimated: Bool

            public init(name: String, resetsAt: Date, estimated: Bool = false) {
                self.name = name
                self.resetsAt = resetsAt
                self.estimated = estimated
            }
        }
    }

    /// Full screen of a pane. `seq` increases per pane for every screen/screenDiff sent.
    public struct Screen: Codable, Equatable, Sendable {
        public var paneID: String
        public var seq: UInt64
        public var rows: Int
        public var cols: Int
        public var lines: [String]
        public var cursorRow: Int?
        public var cursorCol: Int?
        /// `SyncFeature.scrollbackStream`: rows that left the top of the screen since the previous `screen` /
        /// `screenDiff` of this pane sent to this phone, oldest first; append them to the rows above the screen.
        public var scrolledOff: [String]?
        /// `SyncFeature.scrollbackStream`: the rows above this screen do not continue the ones sent before (scrollback
        /// cleared, pane resized, alternate screen, too many rows at once): drop them and ask again.
        public var historyReset: Bool?
        /// `SyncFeature.styles`: the style runs of the rows that have any (`row` indexes `lines`); nil when every row
        /// is plain (or for phones without the feature).
        public var styles: [RowStyle]?
        /// `SyncFeature.styles` with `scrolledOff`: the runs of those rows that have any (`row` indexes `scrolledOff`).
        public var scrolledOffStyles: [RowStyle]?

        public init(paneID: String, seq: UInt64, rows: Int, cols: Int, lines: [String],
                    cursorRow: Int? = nil, cursorCol: Int? = nil, scrolledOff: [String]? = nil,
                    historyReset: Bool? = nil, styles: [RowStyle]? = nil, scrolledOffStyles: [RowStyle]? = nil) {
            self.paneID = paneID
            self.seq = seq
            self.rows = rows
            self.cols = cols
            self.lines = lines
            self.cursorRow = cursorRow
            self.cursorCol = cursorCol
            self.scrolledOff = scrolledOff
            self.historyReset = historyReset
            self.styles = styles
            self.scrolledOffStyles = scrolledOffStyles
        }

        public init(paneID: String, seq: UInt64, snapshot: ScreenSnapshot) {
            self.init(paneID: paneID, seq: seq, rows: snapshot.rows, cols: snapshot.cols, lines: snapshot.lines,
                      cursorRow: snapshot.cursorRow, cursorCol: snapshot.cursorCol, styles: snapshot.rowStyles)
        }

        public var snapshot: ScreenSnapshot {
            var snapshot = ScreenSnapshot(rows: rows, cols: cols, lines: lines, cursorRow: cursorRow,
                                          cursorCol: cursorCol)
            for style in styles ?? [] { snapshot.setRuns(style.runs, row: style.row) }
            return snapshot
        }
    }

    /// Changed rows relative to the screen with `seq == baseSeq`. Only sent when rows/cols are
    /// unchanged. Cursor fields are always the new absolute position (nil = hidden).
    public struct ScreenDiff: Codable, Equatable, Sendable {
        public var paneID: String
        public var seq: UInt64
        public var baseSeq: UInt64
        public var changes: [LineChange]
        public var cursorRow: Int?
        public var cursorCol: Int?
        /// As in `Screen`.
        public var scrolledOff: [String]?
        /// As in `Screen`.
        public var historyReset: Bool?
        /// As in `Screen`.
        public var scrolledOffStyles: [RowStyle]?

        public init(paneID: String, seq: UInt64, baseSeq: UInt64, changes: [LineChange],
                    cursorRow: Int? = nil, cursorCol: Int? = nil, scrolledOff: [String]? = nil,
                    historyReset: Bool? = nil, scrolledOffStyles: [RowStyle]? = nil) {
            self.paneID = paneID
            self.seq = seq
            self.baseSeq = baseSeq
            self.changes = changes
            self.cursorRow = cursorRow
            self.cursorCol = cursorCol
            self.scrolledOff = scrolledOff
            self.historyReset = historyReset
            self.scrolledOffStyles = scrolledOffStyles
        }
    }

    /// A pane raised a notification (agent waiting, command finished, OSC 9/777...).
    public struct Notification: Codable, Equatable, Sendable {
        public var paneID: String?
        public var workspaceID: String
        public var title: String
        public var body: String

        public init(paneID: String?, workspaceID: String, title: String, body: String) {
            self.paneID = paneID
            self.workspaceID = workspaceID
            self.title = title
            self.body = body
        }
    }

    public struct Pong: Codable, Equatable, Sendable {
        public var nonce: Int?
        public init(nonce: Int? = nil) { self.nonce = nonce }
    }

    /// One piece of the file of a preview pane (answer to `requestFile`). `data` (base64) holds bytes
    /// `offset ..< offset + data.count` of `size`; the file is complete when the pieces reach `size`.
    /// `truncated`: the file is larger than `SyncFile.maxBytes` (or unreadable), no data is sent.
    public struct File: Codable, Equatable, Sendable {
        public var paneID: String
        public var name: String
        public var mime: String
        /// Total byte count of the file being sent.
        public var size: Int
        public var offset: Int
        public var data: Data
        public var truncated: Bool?
        /// The `requestFile.path` this answers (a file of a files pane); absent for preview panes.
        public var path: String?
        /// The `requestFile.snapshot` this answers (a browser pane's page); absent otherwise.
        public var snapshot: String?

        public init(paneID: String, name: String, mime: String, size: Int, offset: Int = 0, data: Data,
                    truncated: Bool? = nil, path: String? = nil, snapshot: String? = nil) {
            self.paneID = paneID
            self.name = name
            self.mime = mime
            self.size = size
            self.offset = offset
            self.data = data
            self.truncated = truncated
            self.path = path
            self.snapshot = snapshot
        }
    }

    /// Rows above the screen of a pane (answer to `requestScrollback`), oldest first, one entry per row as the
    /// terminal shows it (soft wraps kept, trailing spaces trimmed). Sent right after the full `screen` with the same
    /// `seq`: the last entry is the row above that screen's first row.
    public struct Scrollback: Codable, Equatable, Sendable {
        public var paneID: String
        public var seq: UInt64
        public var lines: [String]
        /// `SyncFeature.styles`: the style runs of the rows that have any (`row` indexes `lines`).
        public var styles: [RowStyle]?

        public init(paneID: String, seq: UInt64, lines: [String], styles: [RowStyle]? = nil) {
            self.paneID = paneID
            self.seq = seq
            self.lines = lines
            self.styles = styles
        }
    }

    /// This `screen` / `screenDiff` with the rows that scrolled off its top attached, or `historyReset`
    /// (`SyncFeature.scrollbackStream`). Other messages are returned unchanged.
    /// `styles`: the runs of `scrolledOff` rows (`SyncFeature.styles`).
    public func withHistory(scrolledOff: [String]?, styles: [RowStyle]? = nil, reset: Bool) -> ServerMessage {
        switch self {
        case .screen(var screen):
            screen.scrolledOff = scrolledOff
            screen.scrolledOffStyles = scrolledOff == nil ? nil : styles
            screen.historyReset = reset ? true : nil
            return .screen(screen)
        case .screenDiff(var diff):
            diff.scrolledOff = scrolledOff
            diff.scrolledOffStyles = scrolledOff == nil ? nil : styles
            diff.historyReset = reset ? true : nil
            return .screenDiff(diff)
        default:
            return self
        }
    }

    public var typeName: String {
        switch self {
        case .welcome: return "welcome"
        case .error: return "error"
        case .state: return "state"
        case .screen: return "screen"
        case .screenDiff: return "screenDiff"
        case .notification: return "notification"
        case .pong: return "pong"
        case .file: return "file"
        case .scrollback: return "scrollback"
        case .schedules: return "schedules"
        case .listing: return "listing"
        case .scheduleActionResult: return "scheduleActionResult"
        case .assistantUpdate: return "assistantUpdate"
        case .signIns: return "signIns"
        case .signInActionResult: return "signInActionResult"
        case .chat: return "chat"
        case .chatActionResult: return "chatActionResult"
        }
    }
}

// MARK: - Codable (flat object with `type` discriminator)

private enum SyncTypeKey: String, CodingKey { case type }

/// Thrown for a well-formed envelope whose `type` this build does not know.
public struct UnknownSyncMessageType: Error, Equatable, Sendable {
    public var type: String
}

extension ClientMessage: Codable {
    public init(from decoder: Decoder) throws {
        let type = try decoder.container(keyedBy: SyncTypeKey.self).decode(String.self, forKey: .type)
        switch type {
        case "hello": self = .hello(try Hello(from: decoder))
        case "subscribe": self = .subscribe(try Subscribe(from: decoder))
        case "requestScreen": self = .requestScreen(try RequestScreen(from: decoder))
        case "input": self = .input(try Input(from: decoder))
        case "key": self = .key(try Key(from: decoder))
        case "selectWorkspace": self = .selectWorkspace(try SelectWorkspace(from: decoder))
        case "focusPane": self = .focusPane(try FocusPane(from: decoder))
        case "ping": self = .ping(try Ping(from: decoder))
        case "requestFile": self = .requestFile(try RequestFile(from: decoder))
        case "requestScrollback": self = .requestScrollback(try RequestScrollback(from: decoder))
        case "requestListing": self = .requestListing(try RequestListing(from: decoder))
        case "scheduleAction": self = .scheduleAction(try ScheduleAction(from: decoder))
        case "assistantAsk": self = .assistantAsk(try AssistantAsk(from: decoder))
        case "assistantCard": self = .assistantCard(try AssistantCard(from: decoder))
        case "requestSignIns": self = .requestSignIns(try RequestSignIns(from: decoder))
        case "signInAction": self = .signInAction(try SignInAction(from: decoder))
        case "requestChat": self = .requestChat(try RequestChat(from: decoder))
        case "chatAction": self = .chatAction(try ChatAction(from: decoder))
        default: throw UnknownSyncMessageType(type: type)
        }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .hello(let p): try p.encode(to: encoder)
        case .subscribe(let p): try p.encode(to: encoder)
        case .requestScreen(let p): try p.encode(to: encoder)
        case .input(let p): try p.encode(to: encoder)
        case .key(let p): try p.encode(to: encoder)
        case .selectWorkspace(let p): try p.encode(to: encoder)
        case .focusPane(let p): try p.encode(to: encoder)
        case .ping(let p): try p.encode(to: encoder)
        case .requestFile(let p): try p.encode(to: encoder)
        case .requestScrollback(let p): try p.encode(to: encoder)
        case .requestListing(let p): try p.encode(to: encoder)
        case .scheduleAction(let p): try p.encode(to: encoder)
        case .assistantAsk(let p): try p.encode(to: encoder)
        case .assistantCard(let p): try p.encode(to: encoder)
        case .requestSignIns(let p): try p.encode(to: encoder)
        case .signInAction(let p): try p.encode(to: encoder)
        case .requestChat(let p): try p.encode(to: encoder)
        case .chatAction(let p): try p.encode(to: encoder)
        }
        var c = encoder.container(keyedBy: SyncTypeKey.self)
        try c.encode(typeName, forKey: .type)
    }
}

extension ServerMessage: Codable {
    public init(from decoder: Decoder) throws {
        let type = try decoder.container(keyedBy: SyncTypeKey.self).decode(String.self, forKey: .type)
        switch type {
        case "welcome": self = .welcome(try Welcome(from: decoder))
        case "error": self = .error(try ErrorInfo(from: decoder))
        case "state": self = .state(try State(from: decoder))
        case "screen": self = .screen(try Screen(from: decoder))
        case "screenDiff": self = .screenDiff(try ScreenDiff(from: decoder))
        case "notification": self = .notification(try Notification(from: decoder))
        case "pong": self = .pong(try Pong(from: decoder))
        case "file": self = .file(try File(from: decoder))
        case "scrollback": self = .scrollback(try Scrollback(from: decoder))
        case "schedules": self = .schedules(try Schedules(from: decoder))
        case "listing": self = .listing(try Listing(from: decoder))
        case "scheduleActionResult": self = .scheduleActionResult(try ScheduleActionResult(from: decoder))
        case "assistantUpdate": self = .assistantUpdate(try AssistantUpdate(from: decoder))
        case "signIns": self = .signIns(try SignIns(from: decoder))
        case "signInActionResult": self = .signInActionResult(try SignInActionResult(from: decoder))
        case "chat": self = .chat(try Chat(from: decoder))
        case "chatActionResult": self = .chatActionResult(try ChatActionResult(from: decoder))
        default: throw UnknownSyncMessageType(type: type)
        }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .welcome(let p): try p.encode(to: encoder)
        case .error(let p): try p.encode(to: encoder)
        case .state(let p): try p.encode(to: encoder)
        case .screen(let p): try p.encode(to: encoder)
        case .screenDiff(let p): try p.encode(to: encoder)
        case .notification(let p): try p.encode(to: encoder)
        case .pong(let p): try p.encode(to: encoder)
        case .file(let p): try p.encode(to: encoder)
        case .scrollback(let p): try p.encode(to: encoder)
        case .schedules(let p): try p.encode(to: encoder)
        case .listing(let p): try p.encode(to: encoder)
        case .scheduleActionResult(let p): try p.encode(to: encoder)
        case .assistantUpdate(let p): try p.encode(to: encoder)
        case .signIns(let p): try p.encode(to: encoder)
        case .signInActionResult(let p): try p.encode(to: encoder)
        case .chat(let p): try p.encode(to: encoder)
        case .chatActionResult(let p): try p.encode(to: encoder)
        }
        var c = encoder.container(keyedBy: SyncTypeKey.self)
        try c.encode(typeName, forKey: .type)
    }
}
