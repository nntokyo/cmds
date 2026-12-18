import CmdsCore
import Foundation
import Observation
import UniformTypeIdentifiers

/// Files of Mac preview panes, and files opened while browsing a files pane, on the phone (`requestFile` → `file`
/// pieces, docs/internals/sync-protocol.md). One request at a time; results are kept per pane (and path, for a files
/// pane) until the pane's file changes, the pane goes away or the user reloads.
@MainActor
@Observable
final class PreviewFileStore {
    enum Entry: Equatable {
        case loading(received: Int, size: Int)
        case loaded(name: String, mime: String, data: Data)
        /// Larger than the Mac sends (`SyncFile.maxBytes`) or unreadable there.
        case tooLarge(name: String)
        case failed(String)
    }

    /// A preview pane's file (`path` nil), a file of a files pane, or a picture of a browser pane's page (`snapshot`).
    struct Key: Hashable {
        var paneID: String
        var path: String?
        var snapshot: String?
    }

    private(set) var entries: [Key: Entry] = [:]
    @ObservationIgnored private var assembler = SyncFileAssembler()
    @ObservationIgnored private var pending: Key?
    @ObservationIgnored private var pendingRequest: ClientMessage?
    /// When the file on its way last moved (asked for, or a piece came).
    @ObservationIgnored private var pendingMoved = Date.distantPast
    /// A file on its way that has not moved for this long is given up when another is asked for (a Mac that never
    /// answers must not hold every later request).
    static let stalled: TimeInterval = 30
    /// The panes the Mac has, from its last state (nil before the first).
    @ObservationIgnored private var livePanes: Set<String>?
    /// The file asked for again after a reconnect: its view's own request for it right after is not sent twice.
    @ObservationIgnored private var askedAgain: Key?
    /// The newest request made while a file was on its way: the Mac sends one file at a time and refuses another
    /// meanwhile, so it goes when that one is done (#1007).
    @ObservationIgnored private var waiting: (key: Key, request: ClientMessage)?

    /// Types the phone shows itself; others get "Open on Mac".
    static func isViewable(mime: String) -> Bool {
        mime.hasPrefix("image/") || mime == "application/pdf"
    }

    /// The phone fetches and shows the file: images, PDFs, and with `asText` (files panes) text files.
    static func isShown(name: String, asText: Bool) -> Bool {
        isViewable(mime: SyncFile.mimeType(forFileName: name)) || (asText && isText(name: name))
    }

    /// Plain text, source code, JSON, logs…: files of a files pane are shown as text (not preview panes, whose Mac view
    /// renders them).
    static func isText(name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        guard !ext.isEmpty else { return false }
        if ["log", "csv", "tsv", "md", "markdown", "mdown", "mkd", "diff", "patch", "env", "conf", "ini", "toml", "yml", "yaml"].contains(ext) { return true }
        guard let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .text) || type.conforms(to: .sourceCode) || type.conforms(to: .json)
            || type.conforms(to: .xml)
    }

    func entry(for paneID: String, path: String? = nil, snapshot: String? = nil) -> Entry? {
        entries[Key(paneID: paneID, path: path, snapshot: snapshot)]
    }

    /// Starts loading `request`'s file; returns what to send now, or nil while another file is on its way (it is
    /// sent when that one completes or fails) or this one is already coming.
    func begin(_ request: ClientMessage, paneID: String, path: String? = nil, snapshot: String? = nil) -> ClientMessage? {
        let key = Key(paneID: paneID, path: path, snapshot: snapshot)
        if let stuck = pending, Date().timeIntervalSince(pendingMoved) > Self.stalled {
            assembler.reset(paneID: stuck.paneID)
            if case .loading? = entries[stuck] { entries[stuck] = nil }
            pending = nil
            pendingRequest = nil
            // This request is the newest: an older waiting one goes too.
            if let older = waiting?.key, older != key, case .loading? = entries[older] { entries[older] = nil }
            waiting = nil
        }
        if pending == key, askedAgain == key {
            askedAgain = nil
            return nil
        }
        if pending != nil {
            if let older = waiting?.key, older != key, case .loading? = entries[older] { entries[older] = nil }
            // The same file again (reloaded, or the pane shows another file now) is asked for once this one is in.
            waiting = (key, request)
            if pending != key { entries[key] = .loading(received: 0, size: 0) }
            return nil
        }
        if waiting?.key == key { waiting = nil }
        assembler.reset(paneID: paneID)
        pending = key
        pendingRequest = request
        pendingMoved = Date()
        entries[key] = .loading(received: 0, size: 0)
        return request
    }

    /// The request that was open is over: the waiting one, if any, to send now.
    private func next() -> ClientMessage? {
        askedAgain = nil
        pending = nil
        pendingRequest = nil
        guard let waiting else { return nil }
        self.waiting = nil
        return begin(waiting.request, paneID: waiting.key.paneID, path: waiting.key.path, snapshot: waiting.key.snapshot)
    }

    /// A new connection: the file that was on its way is asked for again (the waiting one still waits for it). Its
    /// view may ask for it too when the connection is back: that one request is not sent again (no second copy).
    func reconnected() -> ClientMessage? {
        guard let key = pending, let request = pendingRequest else { return nil }
        assembler.reset(paneID: key.paneID)
        askedAgain = key
        pendingMoved = Date()
        entries[key] = .loading(received: 0, size: 0)
        return request
    }

    /// A piece of the file on its way; returns the waiting request to send once the file is complete.
    func receive(_ piece: ServerMessage.File) -> ClientMessage? {
        let key = Key(paneID: piece.paneID, path: piece.path, snapshot: piece.snapshot)
        if pending == key { pendingMoved = Date() }
        switch assembler.add(piece) {
        case .partial(let received, let size):
            entries[key] = .loading(received: received, size: size)
            return nil
        case .complete(let name, let mime, let data):
            entries[key] = .loaded(name: name, mime: mime, data: data)
        case .truncated(let name, _):
            entries[key] = .tooLarge(name: name)
        }
        guard pending == key else { return nil }
        if waiting?.key != key, let livePanes, !livePanes.contains(key.paneID) { entries[key] = nil }
        return next()
    }

    /// An `error` arrived while a request was open (older Macs answer `requestFile` with `badRequest`).
    /// `paneID`: the pane the error names (a closed pane's file, #1010); an error for another pane than the pending
    /// request's (a file given up after a stall) fails nothing. Returns the waiting request to send now.
    func requestFailed(_ message: String, paneID: String? = nil) -> ClientMessage? {
        guard let key = pending, paneID == nil || paneID == key.paneID else { return nil }
        assembler.reset(paneID: key.paneID)
        // A pane already known to be gone keeps nothing; otherwise the next state drops it (`retain`).
        entries[key] = livePanes.map { $0.contains(key.paneID) } == false
            ? nil : .failed(SyncListing.Failure(rawValue: message).map(FolderBrowserStore.text) ?? message)
        return next()
    }

    /// Drops what is cached for panes that are gone.
    /// The file on its way for a pane that is gone stays pending: a Mac with #1010 stops it with an error, an older
    /// Mac sends it to the end, and the waiting request goes after either.
    func retain(paneIDs: Set<String>) {
        livePanes = paneIDs
        for key in entries.keys where !paneIDs.contains(key.paneID) && key != pending { entries[key] = nil }
        if let key = waiting?.key, !paneIDs.contains(key.paneID) { waiting = nil }
    }
}
