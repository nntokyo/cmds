import AppKit
import CryptoKit
import Foundation
import CmdsCore

/// A device's screen in a preview pane (#861, first release: view only). cmds writes the screen to a PNG about once a
/// second while the pane is on screen; the preview pane reloads when the file changes. One loop per pane, paused
/// while the pane is hidden (another workspace, a minimised or covered window), ended when the pane closes or shows
/// another file, the device stops, or screenshots keep failing.
extension DeviceService {
    static let liveInterval: TimeInterval = 1
    static let hiddenInterval: TimeInterval = 2
    static let maxLiveFailures = 5

    func show(_ query: String, beside pane: String?) async throws -> PaneInfo {
        let device = try await resolve(query)
        guard device.state == .booted else { throw Failure.notBooted(device.name) }
        let safe = device.id.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }
        let file = Self.screenshotFolder().appendingPathComponent("live-\(String(safe)).png")
        let first = try await screenshotData(device)
        try Self.write(first, to: file)
        let info = try AppController.shared.openFile(paneID: pane, path: file.path, focus: false, recordOpener: pane != nil)
        let paneID = info.id
        guard live[paneID] == nil else { return info }
        live[paneID] = Task { [weak self] in
            var last = SHA256.hash(data: first)
            var failures = 0
            while !Task.isCancelled {
                guard let self, let visible = self.showing(file.path, in: paneID) else { break }
                try? await Task.sleep(nanoseconds: UInt64((visible ? Self.liveInterval : Self.hiddenInterval) * 1_000_000_000))
                guard visible else { continue }
                guard let data = try? await self.screenshotData(device), data.starts(with: [0x89, 0x50, 0x4E, 0x47]) else {
                    failures += 1
                    if failures >= Self.maxLiveFailures { break }
                    continue
                }
                failures = 0
                // Hash and write off the main thread: frames are several megabytes.
                let previous = last
                let changed = await Task.detached(priority: .utility) { () -> SHA256Digest? in
                    let hash = SHA256.hash(data: data)
                    guard hash != previous else { return nil }
                    try? Self.write(data, to: file)
                    return hash
                }.value
                if let changed { last = changed }
            }
            self?.live[paneID] = nil
        }
        return info
    }

    nonisolated static func write(_ data: Data, to file: URL) throws {
        try data.write(to: file, options: .atomic)
        chmod(file.path, 0o600)
    }

    /// nil when the pane is gone or shows another file; else whether it is on screen now.
    private func showing(_ path: String, in paneID: String) -> Bool? {
        guard let pane = AppController.shared.pane(id: paneID), !pane.isClosing, let preview = pane.preview,
              preview.path == path else { return nil }
        guard let window = preview.window, window.isVisible, !window.isMiniaturized,
              window.occlusionState.contains(.visible), !preview.isHiddenOrHasHiddenAncestor else { return false }
        return true
    }
}
