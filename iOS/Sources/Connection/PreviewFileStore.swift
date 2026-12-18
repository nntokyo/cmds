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
        guard pending != key else { return nil }
        if pending != nil {
            if let older = waiting?.key, older != key, case .loading? = entries[older] { entries[older] = nil }
            waiting = (key, request)
            entries[key] = .loading(received: 0, size: 0)
            return nil
        }
        if waiting?.key == key { waiting = nil }
        assembler.reset(paneID: paneID)
        pending = key
        pendingRequest = request
        entries[key] = .loading(received: 0, size: 0)
        return request
    }

    /// The request that was open is over: the waiting one, if any, to send now.
    private func next() -> ClientMessage? {
        pending = nil
        pendingRequest = nil
        guard let waiting else { return nil }
        self.waiting = nil
        return begin(waiting.request, paneID: waiting.key.paneID, path: waiting.key.path, snapshot: waiting.key.snapshot)
    }

    /// A new connection: the file that was on its way is asked for again (the waiting one still waits for it).
    func reconnected() -> ClientMessage? {
        guard let key = pending, let request = pendingRequest else { return nil }
        assembler.reset(paneID: key.paneID)
        entries[key] = .loading(received: 0, size: 0)
        return request
    }

    /// A piece of the file on its way; returns the waiting request to send once the file is complete.
    func receive(_ piece: ServerMessage.File) -> ClientMessage? {
        let key = Key(paneID: piece.paneID, path: piece.path, snapshot: piece.snapshot)
        switch assembler.add(piece) {
        case .partial(let received, let size):
            entries[key] = .loading(received: received, size: size)
            return nil
        case .complete(let name, let mime, let data):
            entries[key] = .loaded(name: name, mime: mime, data: data)
        case .truncated(let name, _):
            entries[key] = .tooLarge(name: name)
        }
        return pending == key ? next() : nil
    }

    /// An `error` arrived while a request was open (older Macs answer `requestFile` with `badRequest`).
    /// Returns the waiting request to send now.
    func requestFailed(_ message: String) -> ClientMessage? {
        guard let key = pending else { return nil }
        assembler.reset(paneID: key.paneID)
        entries[key] = .failed(SyncListing.Failure(rawValue: message).map(FolderBrowserStore.text) ?? message)
        return next()
    }

    /// Drops what is cached for panes that are gone.
    /// Returns the waiting request to send now, when the file on its way was of a pane that is gone.
    func retain(paneIDs: Set<String>) -> ClientMessage? {
        for key in entries.keys where !paneIDs.contains(key.paneID) { entries[key] = nil }
        if let key = waiting?.key, !paneIDs.contains(key.paneID) { waiting = nil }
        guard let key = pending, !paneIDs.contains(key.paneID) else { return nil }
        assembler.reset(paneID: key.paneID)
        return next()
    }
}
