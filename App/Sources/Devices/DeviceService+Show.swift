import CryptoKit
import Foundation
import CmdsCore

/// A device's screen in a preview pane (#861, first release: view only). cmds writes the screen to a PNG about once a
/// second while the pane shows it; the preview pane reloads when the file changes. The writing stops when the pane is
/// closed or shows another file, or the device stops.
extension DeviceService {
    static let liveInterval: TimeInterval = 1

    func show(_ query: String, beside pane: String?) async throws -> PaneInfo {
        let device = try await resolve(query)
        guard device.state == .booted else { throw Failure.notBooted(device.name) }
        let safe = device.id.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }
        let file = Self.screenshotFolder().appendingPathComponent("live-\(String(safe)).png")
        let first = try await screenshotData(device)
        try first.write(to: file, options: .atomic)
        chmod(file.path, 0o600)
        let info = try AppController.shared.openFile(paneID: pane, path: file.path, focus: false, recordOpener: pane != nil)
        let paneID = info.id
        guard live[file.path] == nil else { return info }
        live[file.path] = Task { [weak self] in
            var last = SHA256.hash(data: first)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.liveInterval * 1_000_000_000))
                guard let self, self.isShowing(file.path, in: paneID) else { break }
                guard let data = try? await self.screenshotData(device), data.starts(with: [0x89, 0x50, 0x4E, 0x47]) else {
                    // The device stopped (or is busy): try again a little later, then give up.
                    if (await self.list()).first(where: { $0.id == device.id })?.state != .booted { break }
                    continue
                }
                let hash = SHA256.hash(data: data)
                guard hash != last else { continue }
                last = hash
                try? data.write(to: file, options: .atomic)
            }
            self?.live[file.path] = nil
        }
        return info
    }

    private func isShowing(_ path: String, in paneID: String) -> Bool {
        guard let pane = AppController.shared.pane(id: paneID), !pane.isClosing else { return false }
        return pane.preview?.path == path
    }
}
