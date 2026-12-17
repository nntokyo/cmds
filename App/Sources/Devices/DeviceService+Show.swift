import AppKit
import CryptoKit
import Foundation
import CmdsCore

/// A device's screen in a preview pane (#861, first release: view only). cmds writes the screen to a PNG about once a
/// second while the pane is on screen; the preview pane reloads when the file changes. One loop per pane, paused
/// while the pane is hidden (another workspace, a minimised or covered window), ended when the pane closes or shows
/// another file, the device stops, or screenshots keep failing. A stopped view says so under the pane's header with a
/// Resume button, and a restored pane (cmds restarted) resumes by itself when the device runs (#919).
extension DeviceService {
    static let liveInterval: TimeInterval = 1
    static let hiddenInterval: TimeInterval = 2
    static let maxLiveFailures = 5
    /// A frame normally takes well under a second; a device that stopped makes simctl wait about a minute.
    static let liveTimeout: TimeInterval = 10

    func show(_ query: String, beside pane: String?) async throws -> PaneInfo {
        let device = try await resolve(query)
        guard device.state == .booted else { throw Failure.notBooted(device.name) }
        let file = Self.liveFile(for: device.id)
        let first = try await screenshotData(device)
        try Self.write(first, to: file)
        let info = try AppController.shared.openFile(paneID: pane, path: file.path, focus: false, recordOpener: pane != nil)
        startLive(device, file: file, paneID: info.id, first: first)
        return info
    }

    /// The PNG a device's live view writes: `live-<id>.png` in the screenshots folder.
    nonisolated static func liveFile(for deviceID: String) -> URL {
        screenshotFolder().appendingPathComponent("live-\(liveStem(deviceID)).png")
    }

    nonisolated static func liveStem(_ deviceID: String) -> String {
        String(deviceID.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" })
    }

    /// The device part of a live view's file name, nil for any other file.
    nonisolated static func liveStem(ofFile path: String) -> String? {
        let url = URL(fileURLWithPath: path)
        let name = url.lastPathComponent
        guard name.hasPrefix("live-"), url.pathExtension == "png",
              url.deletingLastPathComponent().resolvingSymlinksInPath().path == screenshotFolder().resolvingSymlinksInPath().path else { return nil }
        let stem = String(name.dropFirst(5).dropLast(4))
        return stem.isEmpty ? nil : stem
    }

    private func startLive(_ device: DeviceInfo, file: URL, paneID: String, first: Data) {
        guard live[paneID] == nil else { return }
        let preview = AppController.shared.pane(id: paneID)?.preview
        preview?.noticeBar.show(nil)
        preview?.liveDevice = (device.name, device.runtime, file.path)
        installPointer(device, file: file.path, in: preview, paneID: paneID)
        liveDevices[paneID] = device
        live[paneID] = Task { [weak self] in
            var last = SHA256.hash(data: first)
            var failures = 0
            while !Task.isCancelled {
                guard let self, let visible = self.showing(file.path, in: paneID) else { break }
                try? await Task.sleep(nanoseconds: UInt64((visible ? Self.liveInterval : Self.hiddenInterval) * 1_000_000_000))
                guard visible else { continue }
                guard let data = try? await self.screenshotData(device, timeout: Self.liveTimeout),
                      data.starts(with: [0x89, 0x50, 0x4E, 0x47]) else {
                    failures += 1
                    // A shut-down simulator makes each screenshot wait for its timeout: stop at the first failure
                    // when the device is no longer running.
                    if failures >= Self.maxLiveFailures { break }
                    if await self.definitelyStopped(device.id) { break }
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
            guard let self else { return }
            self.live[paneID] = nil
            self.liveDevices[paneID] = nil
            self.pointerTail[paneID] = nil
            if self.showing(file.path, in: paneID) != nil { AppController.shared.pane(id: paneID)?.preview?.devicePointer = nil }
            // The pane now shows another device's live file (`device show` into this pane, a click): that file's
            // own loop could not start while this one held the pane.
            if let preview = AppController.shared.pane(id: paneID)?.preview, preview.path != file.path,
               Self.liveStem(ofFile: preview.path) != nil {
                await self.resume(paneID: paneID, file: preview.path)
                return
            }
            // Screenshots kept failing (the device shut down, the tool hung): say so in the pane and offer a resume,
            // rather than leaving the last frame up as if it were live.
            if !Task.isCancelled, self.showing(file.path, in: paneID) != nil {
                await self.explainStop(paneID: paneID, file: file.path, deviceID: device.id, name: device.name)
            }
        }
    }

    /// Android: a click on the picture taps the emulator, a drag swipes (#861), in the order made. The iOS Simulator
    /// takes no input from tools, so its view stays a picture.
    private func installPointer(_ device: DeviceInfo, file: String, in preview: PreviewPane?, paneID: String) {
        guard device.platform == .android else { return }
        preview?.devicePointer = { [weak self] gesture in
            guard let self else { return }
            let previous = self.pointerTail[paneID]
            self.pointerTail[paneID] = Task { [weak self] in
                await previous?.value
                await self?.pointer(gesture, on: device, file: file, paneID: paneID)
            }
        }
    }

    /// A tap or swipe from the live view, sent only while that view still runs in the pane: a beep when it fails.
    private func pointer(_ gesture: DevicePointer, on device: DeviceInfo, file: String, paneID: String) async {
        guard live[paneID] != nil, showing(file, in: paneID) != nil else { return NSSound.beep() }
        let action: InputAction
        switch gesture {
        case .tap(let x, let y): action = .tap(x: x, y: y)
        case .swipe(let x1, let y1, let x2, let y2, let ms): action = .swipe(x1: x1, y1: y1, x2: x2, y2: y2, milliseconds: ms)
        }
        do {
            try await input(device.id, action)
        } catch {
            deviceLog.info("live view \(paneID, privacy: .public) input failed: \(String(describing: error), privacy: .public)")
            NSSound.beep()
        }
    }

    /// A preview pane opened or now shows `preview.path`: a live view's file with no loop behind it (cmds restarted,
    /// the pane was restored) resumes when its device runs, else the pane says the view is stopped.
    func previewOpened(_ preview: PreviewPane) {
        guard Self.liveStem(ofFile: preview.path) != nil else { return }
        // Back to a file whose loop still runs (another file and back within a frame): its taps come back with it.
        if let paneID = paneID(of: preview), live[paneID] != nil, let device = liveDevices[paneID],
           Self.liveFile(for: device.id).path == preview.path {
            installPointer(device, file: preview.path, in: preview, paneID: paneID)
        }
        // After the caller's synchronous work: `show` registers its loop right after opening the pane.
        Task { [weak self, weak preview] in
            guard let self, let preview, let paneID = self.paneID(of: preview), self.live[paneID] == nil else { return }
            await self.resume(paneID: paneID, file: preview.path)
        }
    }

    private func resume(paneID: String, file: String) async {
        let key = paneID + "\n" + file
        guard let stem = Self.liveStem(ofFile: file), live[paneID] == nil, !resuming.contains(key) else { return }
        resuming.insert(key)
        defer { resuming.remove(key) }
        let devices = await list()
        guard showing(file, in: paneID) != nil, live[paneID] == nil else { return }
        let matches = devices.filter { Self.liveStem($0.id) == stem }
        let found = matches.first(where: { $0.id == stem }) ?? matches.first(where: { $0.state == .booted }) ?? matches.first
        // A restored view is named by its device even while stopped (#987).
        if let found, let preview = AppController.shared.pane(id: paneID)?.preview, preview.path == file {
            preview.liveDevice = (found.name, found.runtime, file)
        }
        guard let device = found else {
            showStopped(paneID: paneID, file: file, text: String(localized: "Live view stopped: the device is no longer available.", comment: "Device live view notice (#919)"))
            return
        }
        guard device.state == .booted else {
            showStopped(paneID: paneID, file: file, text: String(localized: "Live view stopped: \(device.name) is not running.", comment: "Device live view notice (#919); the device name"))
            return
        }
        guard let first = try? await screenshotData(device, timeout: Self.liveTimeout), first.starts(with: [0x89, 0x50, 0x4E, 0x47]) else {
            showStopped(paneID: paneID, file: file, text: String(localized: "Live view stopped: \(device.name) did not send its screen.", comment: "Device live view notice (#919); the device name"))
            return
        }
        guard showing(file, in: paneID) != nil, live[paneID] == nil else { return }
        let url = URL(fileURLWithPath: file)
        try? await Task.detached(priority: .utility) { try Self.write(first, to: url) }.value
        startLive(device, file: url, paneID: paneID, first: first)
    }

    private func explainStop(paneID: String, file: String, deviceID: String, name: String) async {
        let stopped = await definitelyStopped(deviceID)
        let text = !stopped
            ? String(localized: "Live view stopped: \(name) did not send its screen.", comment: "Device live view notice (#919); the device name")
            : String(localized: "Live view stopped: \(name) is not running.", comment: "Device live view notice (#919); the device name")
        showStopped(paneID: paneID, file: file, text: text)
    }

    private func showStopped(paneID: String, file: String, text: String) {
        guard showing(file, in: paneID) != nil, live[paneID] == nil, let preview = AppController.shared.pane(id: paneID)?.preview else { return }
        deviceLog.info("live view \(paneID, privacy: .public) stopped")
        preview.noticeBar.show(text, actionTitle: String(localized: "Resume", comment: "Device live view notice button (#919)")) { [weak self] in
            Task { await self?.resume(paneID: paneID, file: file) }
        }
    }

    /// True only when the device list answered and shows the device not running: a slow or failing listing (simctl
    /// timing out after login, an offline adb serial) must not end a live view on a device that still runs.
    private func definitelyStopped(_ deviceID: String) async -> Bool {
        let devices = await list()
        guard let device = devices.first(where: { $0.id == deviceID }) else { return false }
        return device.state != .booted && device.state != .booting
    }

    private func paneID(of preview: PreviewPane) -> String? {
        for workspace in AppController.shared.workspaces {
            if let entry = workspace.panes.first(where: { $0.value.preview === preview }) { return entry.key }
        }
        return nil
    }

    nonisolated static func write(_ data: Data, to file: URL) throws {
        try data.write(to: file, options: .atomic)
        chmod(file.path, 0o600)
    }

    /// nil when the pane is gone or shows another file; else whether it is on screen now.
    private func showing(_ path: String, in paneID: String) -> Bool? {
        guard let pane = AppController.shared.pane(id: paneID), !pane.isClosing, let preview = pane.preview,
              preview.path == path else { return nil }
        #if DEBUG
        // Tests: a test instance's window stays behind the person's apps (no screen changes), yet the loop must run.
        if ProcessInfo.processInfo.environment["CMDS_DEBUG_LIVE_VISIBLE"] != nil { return true }
        #endif
        guard let window = preview.window, window.isVisible, !window.isMiniaturized,
              window.occlusionState.contains(.visible), !preview.isHiddenOrHasHiddenAncestor else { return false }
        return true
    }
}
