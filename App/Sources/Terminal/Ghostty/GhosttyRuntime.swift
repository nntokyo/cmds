// Portions adapted from Ghostty's macOS app (macos/Sources/Ghostty/Ghostty.App.swift),
// Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors. MIT License.

import AppKit
import CmdsCore
import GhosttyKit
import os

let ghosttyLog = Logger(subsystem: "tokyo.n-n.cmds", category: "ghostty")

/// Owns the single process-wide `ghostty_app_t` and routes libghostty runtime callbacks
/// (wakeup, actions, clipboard, close) to the owning `GhosttySurfaceView`.
@MainActor
final class GhosttyRuntime {
    static let shared = GhosttyRuntime()

    private(set) var app: ghostty_app_t?
    private var config: ghostty_config_t?
    /// The theme's background, for surfaces that were not told their own. Static: libghostty tells it while `shared` is
    /// still being made.
    private(set) static var themeGround: UInt32?
    private var observers: [NSObjectProtocol] = []
    /// Addresses of views that currently own a live `ghostty_surface_t`. Used to validate
    /// userdata pointers before dereferencing them (callbacks may be delivered asynchronously).
    private var liveViews = Set<UInt>()

    func register(_ view: GhosttySurfaceView) {
        liveViews.insert(UInt(bitPattern: Unmanaged.passUnretained(view).toOpaque()))
    }

    func unregister(_ view: GhosttySurfaceView) {
        liveViews.remove(UInt(bitPattern: Unmanaged.passUnretained(view).toOpaque()))
    }

    private init() {
        if ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) != GHOSTTY_SUCCESS {
            ghosttyLog.critical("ghostty_init failed")
            return
        }

        let overrides = AppSettings.shared.ghosttyOverrides
        guard let cfg = Self.makeConfig(overrides: overrides) else {
            ghosttyLog.critical("ghostty_config_new failed")
            return
        }
        config = cfg
        waitingConfig = Self.makeConfig(overrides: overrides, waits: true)
        appliedOverrides = overrides

        var runtime = ghostty_runtime_config_s(
            userdata: nil,
            supports_selection_clipboard: false,
            wakeup_cb: { _ in GhosttyRuntime.wakeup() },
            action_cb: { app, target, action in GhosttyRuntime.action(app, target: target, action: action) },
            read_clipboard_cb: { userdata, location, state, mimes, mimesLen, list in
                GhosttyRuntime.readClipboard(userdata, location: location, state: state,
                                             mimes: mimes, mimesLen: mimesLen, list: list)
            },
            confirm_read_clipboard_cb: { userdata, confirm, state, request in
                GhosttyRuntime.confirmReadClipboard(userdata, confirm: confirm, state: state, request: request)
            },
            write_clipboard_cb: { userdata, location, content, len, confirm in
                GhosttyRuntime.writeClipboard(userdata, location: location, content: content, len: len, confirm: confirm)
            },
            close_surface_cb: { userdata, processAlive in
                GhosttyRuntime.closeSurface(userdata, processAlive: processAlive)
            }
        )

        guard let app = ghostty_app_new(&runtime, cfg) else {
            ghosttyLog.critical("ghostty_app_new failed")
            return
        }
        self.app = app
        ghostty_app_set_focus(app, NSApp?.isActive ?? false)
        // Surfaces start with the main window's side of `theme = light:…,dark:…`, also those made for a workspace that is
        // not shown yet (#1198).
        applyColorScheme()

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AppSettings.didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                GhosttyRuntime.shared.applyColorScheme()
                GhosttyRuntime.shared.applySettings()
            }
        })
        // Main window "System": the Mac was switched between Light and Dark.
        appearanceObservation = NSApp?.observe(\.effectiveAppearance) { _, _ in
            MainActor.assumeIsolated { GhosttyRuntime.shared.applyColorScheme() }
        }
        observers.append(center.addObserver(
            forName: NSTextInputContext.keyboardSelectionDidChangeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                if let app = GhosttyRuntime.shared.app { ghostty_app_keyboard_changed(app) }
            }
        })
        observers.append(center.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                if let app = GhosttyRuntime.shared.app { ghostty_app_set_focus(app, true) }
            }
        })
        observers.append(center.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                if let app = GhosttyRuntime.shared.app { ghostty_app_set_focus(app, false) }
            }
        })
    }

    // MARK: - Config

    /// The `AppSettings.ghosttyOverrides` the current config was built with.
    private var appliedOverrides = ""
    /// Counts the configs handed to libghostty: a surface hidden under an older one has a stale glyph atlas (#1171).
    private(set) var configGeneration = 0

    /// Default config + the user's ghostty config files (and their config-file includes), then the overrides from
    /// cmds › Settings… (font family/size) on top. libghostty loads config only from files, so the overrides go
    /// through a temporary file that is removed right after loading.
    private static func makeConfig(overrides: String, waits: Bool = false) -> ghostty_config_t? {
        guard let cfg = ghostty_config_new() else { return nil }
        ghostty_config_load_default_files(cfg)
        ghostty_config_load_recursive_files(cfg)
        let overrides = waits ? overrides + "\nwait-after-command = true\n" : overrides
        if !overrides.isEmpty {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("cmds-ghostty-overrides-\(getpid())-\(UUID().uuidString).conf")
            do {
                try Data(overrides.utf8).write(to: url, options: [.atomic])
                url.path.withCString { ghostty_config_load_file(cfg, $0) }
                try? FileManager.default.removeItem(at: url)
            } catch {
                ghosttyLog.error("ghostty overrides: \(error.localizedDescription, privacy: .public)")
            }
        }
        ghostty_config_finalize(cfg)
        let diagCount = ghostty_config_diagnostics_count(cfg)
        for i in 0..<diagCount {
            let diag = ghostty_config_get_diagnostic(cfg, i)
            if let msg = diag.message {
                ghosttyLog.warning("ghostty config: \(String(cString: msg), privacy: .public)")
            }
        }
        return cfg
    }

    private var appearanceObservation: NSKeyValueObservation?

    /// The side of `theme = light:…,dark:…` the app is on.
    private var appIsDark: Bool?

    /// The app's colour scheme as the main window's (Settings › General, #1106).
    private func applyColorScheme() {
        let dark = WindowAppearance.mainWindowIsDark
        guard let app, let config, appIsDark != dark else { return }
        appIsDark = dark
        ghostty_app_set_color_scheme(app, dark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT)
        // The app's own config takes that side too. Left on the other one, libghostty builds each new surface's config
        // from the files again, and the command and the variables the surface was given are lost (#1288).
        handOut(config, to: app)
    }

    /// Gives `config` to the app and every surface; libghostty clones what it keeps.
    private func handOut(_ config: ghostty_config_t, to app: ghostty_app_t) {
        ghostty_app_update_config(app, config)
        for address in liveViews {
            guard let pointer = UnsafeRawPointer(bitPattern: address) else { continue }
            let view = Unmanaged<GhosttySurfaceView>.fromOpaque(pointer).takeUnretainedValue()
            if view.staysAfterCommand { updateConfig(of: view) }
        }
    }

    /// Rebuilds the config when the terminal settings changed and hands it to libghostty, which updates every
    /// surface. Panes zoomed with ⌘+/⌘− keep their size; ⌘0 then returns to the new size.
    func applySettings() {
        let overrides = AppSettings.shared.ghosttyOverrides
        guard let app, overrides != appliedOverrides, let cfg = Self.makeConfig(overrides: overrides) else { return }
        appliedOverrides = overrides
        configGeneration += 1
        let old = [config, waitingConfig]
        (config, waitingConfig) = (cfg, Self.makeConfig(overrides: overrides, waits: true))
        handOut(cfg, to: app)
        old.forEach { if let old = $0 { ghostty_config_free(old) } }
    }

    /// `config` for surfaces that stay when their command ends: libghostty sets that at the start of a surface and
    /// forgets it with the next config, and the pane would close with the command's last output. Made together with
    /// `config`, from the same state of the user's files.
    private var waitingConfig: ghostty_config_t?

    /// Hands `view`'s surface the current config again.
    private func updateConfig(of view: GhosttySurfaceView) {
        guard let surface = view.surface else { return }
        guard let config = view.staysAfterCommand ? waitingConfig : config else { return }
        ghostty_surface_update_config(surface, config)
    }

    private var cachedDefaultFontSize: Double?

    /// Font size of the user's Ghostty config without cmds' override (Settings shows it as the default).
    var defaultFontSize: Double {
        if let cachedDefaultFontSize { return cachedDefaultFontSize }
        var size: Float = 0
        if let cfg = Self.makeConfig(overrides: "") {
            let key = "font-size"
            _ = ghostty_config_get(cfg, &size, key, UInt(key.utf8.count))
            ghostty_config_free(cfg)
        }
        let value = size > 0 ? Double(size) : 13
        cachedDefaultFontSize = value
        return value
    }

    func tick() {
        guard let app else { return }
        ghostty_app_tick(app)
    }

    // MARK: - Helpers

    /// Runs `body` on the main actor. Callbacks normally arrive on the main thread (during
    /// `ghostty_app_tick` or a surface call); if not, the work is hopped to main and `fallback` is returned.
    nonisolated private static func onMain<T>(_ fallback: T, _ body: @escaping @MainActor () -> T) -> T {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { body() }
        }
        DispatchQueue.main.async { _ = body() }
        return fallback
    }

    @MainActor
    static func view(fromUserdata userdata: UnsafeMutableRawPointer?) -> GhosttySurfaceView? {
        guard let userdata, shared.liveViews.contains(UInt(bitPattern: userdata)) else { return nil }
        let view = Unmanaged<GhosttySurfaceView>.fromOpaque(userdata).takeUnretainedValue()
        return view.surface == nil ? nil : view
    }

    @MainActor
    static func view(fromSurface surface: ghostty_surface_t?) -> GhosttySurfaceView? {
        guard let surface, let ud = ghostty_surface_userdata(surface) else { return nil }
        return view(fromUserdata: ud)
    }

    // MARK: - Runtime callbacks

    nonisolated static func wakeup() {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { GhosttyRuntime.shared.tick() }
        }
    }

    nonisolated static func closeSurface(_ userdata: UnsafeMutableRawPointer?, processAlive: Bool) {
        // Always deliver asynchronously: the shell will typically call `close()` (which frees the
        // surface) from the delegate, and that must not happen inside a libghostty callback.
        let ptr = userdata.map { UInt(bitPattern: $0) }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let ud = ptr.flatMap { UnsafeMutableRawPointer(bitPattern: $0) }
                GhosttyRuntime.view(fromUserdata: ud)?.surfaceRequestedClose()
            }
        }
    }

    nonisolated static func action(
        _ app: ghostty_app_t?,
        target: ghostty_target_s,
        action: ghostty_action_s
    ) -> Bool {
        onMain(false) {
            GhosttyRuntime.handleAction(target: target, action: action)
        }
    }

    /// The background of `config` as 0xRRGGBB.
    private static func ground(of config: ghostty_config_t?) -> UInt32? {
        guard let config else { return nil }
        var color = ghostty_config_color_s()
        let key = "background"
        guard ghostty_config_get(config, &color, key, UInt(key.utf8.count)) else { return nil }
        return rgb(color.r, color.g, color.b)
    }

    private static func rgb(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> UInt32 {
        UInt32(red) << 16 | UInt32(green) << 8 | UInt32(blue)
    }

    @MainActor
    private static func handleAction(target: ghostty_target_s, action: ghostty_action_s) -> Bool {
        if target.tag == GHOSTTY_TARGET_APP, action.tag == GHOSTTY_ACTION_CONFIG_CHANGE {
            themeGround = ground(of: action.action.config_change.config)
            return true
        }
        // App-targeted actions (quit, new window, ...) belong to the app shell: report unhandled.
        guard target.tag == GHOSTTY_TARGET_SURFACE,
              let view = view(fromSurface: target.target.surface) else {
            return false
        }

        switch action.tag {
        case GHOSTTY_ACTION_SET_TITLE:
            guard let ptr = action.action.set_title.title else { return false }
            view.owner?.handleTitle(String(cString: ptr))
            return true

        case GHOSTTY_ACTION_PWD:
            guard let ptr = action.action.pwd.pwd else { return false }
            view.owner?.handlePwd(String(cString: ptr))
            return true

        case GHOSTTY_ACTION_RING_BELL:
            view.owner?.handleBell()
            return true

        case GHOSTTY_ACTION_DESKTOP_NOTIFICATION:
            let n = action.action.desktop_notification
            let title = n.title.map { String(cString: $0) } ?? ""
            let body = n.body.map { String(cString: $0) } ?? ""
            view.owner?.handleNotification(title: title, body: body)
            return true

        case GHOSTTY_ACTION_RELOAD_CONFIG:
            // Soft: the surface learned the window's appearance and takes its side of `theme = light:…,dark:…` from the
            // config again (#1198, #1106).
            guard action.action.reload_config.soft else { return false }
            shared.updateConfig(of: view)
            return true

        case GHOSTTY_ACTION_MOUSE_SHAPE:
            view.setCursorShape(action.action.mouse_shape)
            return true

        case GHOSTTY_ACTION_MOUSE_VISIBILITY:
            view.setCursorVisible(action.action.mouse_visibility == GHOSTTY_MOUSE_VISIBLE)
            return true

        case GHOSTTY_ACTION_CELL_SIZE:
            let s = action.action.cell_size
            view.cellSizePx = CGSize(width: CGFloat(s.width), height: CGFloat(s.height))
            return true

        case GHOSTTY_ACTION_RENDER:
            view.needsDisplay = true
            return true

        case GHOSTTY_ACTION_OPEN_URL:
            let v = action.action.open_url
            guard let ptr = v.url, v.len > 0 else { return false }
            let str = String(decoding: UnsafeRawBufferPointer(start: ptr, count: Int(v.len)), as: UTF8.self)
            // After this call returns: libghostty reports the click while it holds the surface's lock, and opening
            // a preview split moves this view in the window, which calls back into the surface (occlusion, focus)
            // and would wait for that lock forever.
            DispatchQueue.main.async { [weak view] in
                MainActor.assumeIsolated {
                    if view?.owner?.handleOpenLink(str) == true { return } // file paths → preview pane
                    // Only allowed schemes and existing files (an OSC 8 link's text can show anything; #1110), and a
                    // file that would run when opened (an app, a .command script, an executable) is only selected in
                    // Finder (#1089). libghostty has made a detected relative path absolute (`resolvePathForOpening`).
                    let url: URL?
                    switch VTLinkPolicy.target(str, osc8: v.kind == GHOSTTY_ACTION_OPEN_URL_KIND_OSC8) {
                    case .url(let found): url = found
                    case .path(let path): url = VTLinkPolicy.fileURL(for: path, in: nil)
                    case nil: url = nil
                    }
                    switch url.flatMap(VTLinkPolicy.opening) {
                    case .reveal(let file): NSWorkspace.shared.activateFileViewerSelecting([file])
                    case .open(let target): NSWorkspace.shared.open(target)
                    case nil: break
                    }
                }
            }
            return true

        case GHOSTTY_ACTION_CLOSE_WINDOW, GHOSTTY_ACTION_CLOSE_TAB:
            // Treat "close the container" requests as closing this pane; the shell decides.
            view.surfaceRequestedClose()
            return true

        case GHOSTTY_ACTION_SHOW_CHILD_EXITED:
            // Surfaces that wait after their command (SSH panes) show the app's own overlay; others let libghostty
            // print its "process exited" message in the terminal.
            guard view.waitsAfterCommand else {
                // The shell ended, for a `cmds wait` on the pane that is about to close (#835).
                view.owner?.handleShellExited(exitCode: Int(action.action.child_exited.exit_code))
                return false
            }
            view.owner?.handleChildExited()
            return true

        case GHOSTTY_ACTION_COMMAND_FINISHED:
            // The shell integration's end of a command: a long one in a pane you do not look at notifies.
            let finished = action.action.command_finished
            let result = LongCommand.finish(exitCode: Int(finished.exit_code), nanoseconds: finished.duration)
            view.owner?.handleCommandFinished(exitCode: result.exitCode, duration: result.duration)
            return true

        case GHOSTTY_ACTION_PROGRESS_REPORT:
            // OSC 9;4 from the program (#174 G21): the sidebar shows it.
            let report = action.action.progress_report
            view.owner?.handleProgress(TerminalProgress.fromGhostty(state: Int(report.state.rawValue),
                                                                    progress: Int(report.progress)))
            return true

        case GHOSTTY_ACTION_START_SEARCH:
            let needle = action.action.start_search.needle.map { String(cString: $0) }
            view.owner?.handleStartSearch(needle?.isEmpty == false ? needle : nil)
            return true

        case GHOSTTY_ACTION_END_SEARCH:
            // Our find bar ends the search itself; it stays open (Esc closes it).
            return true

        case GHOSTTY_ACTION_SEARCH_TOTAL:
            let total = action.action.search_total.total
            view.owner?.handleSearchUpdate(total: .some(total < 0 ? nil : Int(total)))
            return true

        case GHOSTTY_ACTION_SEARCH_SELECTED:
            let selected = action.action.search_selected.selected
            view.owner?.handleSearchUpdate(selected: .some(selected < 0 ? nil : Int(selected)))
            return true

        case GHOSTTY_ACTION_CONFIG_CHANGE:
            view.themeGround = ground(of: action.action.config_change.config)
            return true

        case GHOSTTY_ACTION_COLOR_CHANGE:
            let change = action.action.color_change
            if change.kind == GHOSTTY_ACTION_COLOR_KIND_BACKGROUND {
                let color = rgb(change.r, change.g, change.b)
                view.programGround = color == view.themeGround ?? themeGround ? nil : color // a reset names the theme's
            }
            return true

        case GHOSTTY_ACTION_RENDERER_HEALTH, GHOSTTY_ACTION_SCROLLBAR,
             GHOSTTY_ACTION_MOUSE_OVER_LINK, GHOSTTY_ACTION_SELECTION_CHANGED,
             GHOSTTY_ACTION_SIZE_LIMIT, GHOSTTY_ACTION_INITIAL_SIZE, GHOSTTY_ACTION_KEY_SEQUENCE,
             GHOSTTY_ACTION_KEY_TABLE:
            // Informational; nothing for the shell to do yet.
            return true

        default:
            // New window/tab/split, goto_*, fullscreen, quit, inspector, etc. are owned by the app
            // shell (its menu sees those key equivalents first, see GhosttySurfaceView). Unhandled.
            return false
        }
    }

    // MARK: - Clipboard

    @MainActor
    private static func pasteboard(_ location: ghostty_clipboard_e) -> NSPasteboard? {
        switch location {
        case GHOSTTY_CLIPBOARD_STANDARD: return .forPaste
        default: return nil
        }
    }

    struct ClipboardItem {
        let mime: String
        let data: Data
    }

    nonisolated static func readClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        location: ghostty_clipboard_e,
        state: UnsafeMutableRawPointer?,
        mimes: UnsafePointer<UnsafePointer<CChar>?>?,
        mimesLen: Int,
        list: Bool
    ) -> ghostty_clipboard_read_result_e {
        guard Thread.isMainThread else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }
        return MainActor.assumeIsolated {
            guard let view = view(fromUserdata: userdata), let surface = view.surface,
                  let pb = pasteboard(location) else {
                return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED
            }
            var items: [ClipboardItem] = []
            var seen = Set<String>()
            if let mimes {
                for i in 0..<mimesLen {
                    guard let ptr = mimes[i] else { continue }
                    let mime = String(cString: ptr)
                    guard seen.insert(mime).inserted, let data = TerminalPasteboard.data(pb, type: mime) else { continue }
                    items.append(ClipboardItem(mime: mime, data: data))
                }
            }
            let available = list ? TerminalPasteboard.types(pb) : []
            if items.isEmpty && !list { return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE }
            completeClipboardRequest(surface, items: items, available: available, state: state)
            return GHOSTTY_CLIPBOARD_READ_STARTED
        }
    }

    nonisolated static func confirmReadClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        confirm: UnsafePointer<ghostty_clipboard_confirm_s>?,
        state: UnsafeMutableRawPointer?,
        request: ghostty_clipboard_request_e
    ) {
        guard Thread.isMainThread else { return }
        MainActor.assumeIsolated {
            guard let view = view(fromUserdata: userdata), let surface = view.surface else { return }
            guard let confirm else {
                ghostty_surface_deny_clipboard_request(surface, state)
                return
            }
            let c = confirm.pointee
            // Copy borrowed C data: the confirmation completes asynchronously.
            var items: [ClipboardItem] = []
            if let contents = c.contents {
                for i in 0..<c.contents_len {
                    let entry = contents[i]
                    guard let mime = entry.mime else { continue }
                    let data = (entry.len > 0 && entry.data != nil) ? Data(bytes: entry.data, count: entry.len) : Data()
                    items.append(ClipboardItem(mime: String(cString: mime), data: data))
                }
            }
            var available: [String] = []
            if let avail = c.available {
                for i in 0..<c.available_len {
                    if let p = avail[i] { available.append(String(cString: p)) }
                }
            }
            let preview = items.first(where: { $0.mime.hasPrefix("text/plain") })
                .flatMap { String(data: $0.data, encoding: .utf8) }
                ?? items.map { String(localized: "\($0.mime) (\($0.data.count) bytes)") }.joined(separator: "\n")

            let message: String
            switch request {
            case GHOSTTY_CLIPBOARD_REQUEST_PASTE:
                message = String(localized: "The text you are pasting may run commands (it contains newlines or control characters). Paste anyway?")
            default:
                message = String(localized: "A program in this terminal wants to read the clipboard. Allow it?")
            }
            view.presentConfirmation(message: message, detail: preview) { [weak view] ok in
                guard let surface = view?.surface else { return }
                if ok {
                    completeClipboardRequest(surface, items: items, available: available, state: state, confirmed: true)
                } else {
                    ghostty_surface_deny_clipboard_request(surface, state)
                }
            }
        }
    }

    @MainActor
    private static func completeClipboardRequest(
        _ surface: ghostty_surface_t,
        items: [ClipboardItem],
        available: [String],
        state: UnsafeMutableRawPointer?,
        confirmed: Bool = false
    ) {
        var cStrings: [UnsafeMutablePointer<CChar>] = []
        var buffers: [UnsafeMutableRawPointer] = []
        defer {
            cStrings.forEach { free($0) }
            buffers.forEach { $0.deallocate() }
        }
        var cContents: [ghostty_clipboard_content_s] = []
        for item in items {
            guard let mime = strdup(item.mime) else { continue }
            cStrings.append(mime)
            let buf = UnsafeMutableRawPointer.allocate(byteCount: max(item.data.count, 1), alignment: 1)
            buffers.append(buf)
            item.data.withUnsafeBytes { src in
                if let base = src.baseAddress { buf.copyMemory(from: base, byteCount: src.count) }
            }
            cContents.append(ghostty_clipboard_content_s(
                mime: mime, data: buf.assumingMemoryBound(to: CChar.self), len: item.data.count))
        }
        var cAvailable: [UnsafePointer<CChar>?] = []
        for mime in available {
            guard let s = strdup(mime) else { continue }
            cStrings.append(s)
            cAvailable.append(UnsafePointer(s))
        }
        cContents.withUnsafeBufferPointer { contentsBuf in
            cAvailable.withUnsafeBufferPointer { availBuf in
                var complete = ghostty_clipboard_complete_s(
                    contents: contentsBuf.baseAddress,
                    contents_len: contentsBuf.count,
                    available: availBuf.baseAddress,
                    available_len: availBuf.count,
                    confirmed: confirmed,
                    remember: false)
                ghostty_surface_complete_clipboard_request(surface, &complete, state)
            }
        }
    }

    nonisolated static func writeClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        location: ghostty_clipboard_e,
        content: UnsafePointer<ghostty_clipboard_content_s>?,
        len: Int,
        confirm: Bool
    ) {
        guard let content, len > 0 else { return }
        var items: [ClipboardItem] = []
        for i in 0..<len {
            let entry = content[i]
            guard let mime = entry.mime else { continue }
            let data = (entry.len > 0 && entry.data != nil) ? Data(bytes: entry.data, count: entry.len) : Data()
            items.append(ClipboardItem(mime: String(cString: mime), data: data))
        }
        guard !items.isEmpty else { return }
        let ptr = userdata.map { UInt(bitPattern: $0) }
        let work: @MainActor () -> Void = {
            guard let pb = pasteboard(location) else { return }
            let apply = {
                TerminalPasteboard.write(pb, items.map { VTClipboardContent(type: $0.mime, data: $0.data) })
            }
            if !confirm {
                apply()
                return
            }
            // OSC 52 write that requires confirmation per the user's config.
            let ud = ptr.flatMap { UnsafeMutableRawPointer(bitPattern: $0) }
            guard let view = view(fromUserdata: ud) else { return }
            let preview = items.first(where: { $0.mime.hasPrefix("text/plain") })
                .map { String(decoding: $0.data, as: UTF8.self) } ?? ""
            view.presentConfirmation(
                message: String(localized: "A program in this terminal wants to write to the clipboard. Allow it?"),
                detail: preview
            ) { ok in if ok { apply() } }
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated { work() }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
        }
    }
}
