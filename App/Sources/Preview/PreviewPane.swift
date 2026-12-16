import AppKit
import AVKit
import CmdsCore
import Quartz
import UniformTypeIdentifiers
import WebKit

/// Preview pane: header bar (name, path → Finder, open in default app, reload) above the file's content.
/// Markdown and unified diffs are rendered by cmds (`MarkdownHTML`, `DiffHTML`) in a WKWebView with JavaScript off;
/// everything else goes to Quick Look (`QLPreviewView`). The file is watched and reloaded when it changes, including
/// atomic saves (write to a temporary file + rename over the original).
@MainActor
final class PreviewPane: NSView {
    /// The shown file changed (another path, or it appeared/disappeared).
    var onStateChange: (() -> Void)?

    private(set) var path: String
    /// Rendering forced by the caller (`cmds open --diff`); nil = from the file name.
    private(set) var forcedFormat: PreviewFormat?
    private(set) var fileExists = false

    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let pathButton = NSButton(title: "", target: nil, action: nil)
    private let openButton = PreviewPane.headerButton("arrow.up.forward.app", label: String(localized: "Open in Default App"))
    private let reloadButton = PreviewPane.headerButton("arrow.clockwise", label: String(localized: "Reload"))
    /// Videos (#562): shows or hides the editing bar under the player.
    private let editButton = PreviewPane.headerButton("scissors", label: String(localized: "Edit Video", comment: "Preview pane header button (#562)"))
    private var videoContainer: NSStackView?
    private var playerView: AVPlayerView?
    private(set) var editorBar: VideoEditorBar?
    private let contentHost = NSView()
    private var content: NSView?
    private var quickLook: QLPreviewView?
    private var webView: WKWebView?
    /// Page zoom of the rendered page (Settings default; View › Bigger / Smaller for this pane) and the default it
    /// was last set from.
    private var pageZoom = AppSettings.shared.previewZoom
    private var appliedDefaultZoom = AppSettings.shared.previewZoom
    private var imageView: NSImageView?
    private var watcher: FileWatcher?
    private var reloadScheduled = false
    #if DEBUG
    /// Loads since the pane opened (tests: a file that does not change must not reload; `debug.preview_snapshot`).
    private(set) var debugLoadCount = 0
    #endif

    var format: PreviewFormat { forcedFormat ?? PreviewFormat.forFile(path) }
    var fileName: String { (path as NSString).lastPathComponent }

    init(path: String, format: PreviewFormat? = nil) {
        self.path = path
        forcedFormat = format
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        LayerColors.set(self, background: .textBackgroundColor)
        buildLayout()
        load()
        NotificationCenter.default.addObserver(self, selector: #selector(zoomSettingChanged),
                                               name: AppSettings.didChange, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    // MARK: - Public API

    /// Shows another file in this pane.
    func open(path newPath: String, format: PreviewFormat? = nil) {
        path = newPath
        forcedFormat = format
        load()
        onStateChange?()
    }

    func reload() { load(keepScroll: true) }

    func focus() {
        if let content, content === quickLook || content === webView {
            window?.makeFirstResponder(content)
        } else {
            window?.makeFirstResponder(self) // image / placeholder: take the keyboard away from the previous pane
        }
    }

    #if DEBUG
    /// PNG of the pane as drawn, also while the window is hidden or on another Space (tests; web content via
    /// WKWebView's snapshot, which renders off screen).
    func debugSnapshot() async throws -> Data {
        layoutSubtreeIfNeeded()
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { throw RPCError(code: 500, message: "no bitmap") }
        cacheDisplay(in: bounds, to: rep)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(rep)
        if let webView, content === webView {
            let web: NSImage = try await withCheckedThrowingContinuation { continuation in
                webView.takeSnapshot(with: nil) { image, error in
                    if let image { continuation.resume(returning: image) } else {
                        continuation.resume(throwing: error ?? RPCError(code: 500, message: "snapshot failed"))
                    }
                }
            }
            let frame = webView.convert(webView.bounds, to: self)
            image.lockFocusFlipped(isFlipped)
            web.draw(in: frame)
            image.unlockFocus()
        }
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            throw RPCError(code: 500, message: "PNG encoding failed")
        }
        return png
    }
    #endif

    #if DEBUG
    /// Tests only (#568): play the pane's video; its playback rate (0 = paused).
    func debugPlayVideo() { playerView?.player?.play() }

    func debugUndo() -> Bool { webView?.tryToPerform(Selector(("undo:")), with: nil) ?? false }

    /// Tests only (#878): runs `js` in the ER script's world; the result as JSON text.
    func debugEREval(_ js: String) async -> String {
        guard let webView else { return "null" }
        let result = try? await webView.evaluateJavaScript("JSON.stringify((() => { \(js) })())", in: nil, contentWorld: Self.erWorld)
        return result as? String ?? "null"
    }

    /// Tests only (#878): a real mouse press at (x, y) in the page's coordinates, dragged through `path`, released at the
    /// last point, with `modifiers`; or a scroll wheel there (`wheel`: lines, up negative).
    func debugMouse(at start: CGPoint, path: [CGPoint], modifiers: NSEvent.ModifierFlags, wheel: Int32?) {
        guard let webView, let window = webView.window else { return }
        func event(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent? {
            let inWindow = webView.convert(NSPoint(x: p.x, y: webView.isFlipped ? p.y : webView.bounds.height - p.y), to: nil)
            return NSEvent.mouseEvent(with: type, location: inWindow, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                      pressure: type == .leftMouseUp ? 0 : 1)
        }
        if let wheel {
            let inWindow = webView.convert(NSPoint(x: start.x, y: webView.isFlipped ? start.y : webView.bounds.height - start.y), to: nil)
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: wheel, wheel2: 0, wheel3: 0) else { return }
            cg.location = CGPoint(x: inWindow.x, y: window.frame.height - inWindow.y)
            cg.flags = CGEventFlags(rawValue: UInt64(modifiers.rawValue))
            if let scroll = NSEvent(cgEvent: cg) { webView.scrollWheel(with: scroll) }
            return
        }
        if let down = event(.leftMouseDown, start) { webView.mouseDown(with: down) }
        for p in path { if let drag = event(.leftMouseDragged, p) { webView.mouseDragged(with: drag) } }
        if let up = event(.leftMouseUp, path.last ?? start) { webView.mouseUp(with: up) }
    }
    var debugVideoRate: Float { playerView?.player?.rate ?? -1 }

    /// Tests only: the editing bar open (and filled in), drawn off screen in Light or Dark; with `exportTo`, an
    /// export (joining `join` trimmed when given, #570) instead of the filled-in bar.
    func debugVideoEditorSnapshot(dark: Bool, exportTo: String? = nil, join: String? = nil) -> Data? {
        if editorBar == nil { toggleVideoEditor() }
        if let exportTo {
            editorBar?.debugExport(to: exportTo, joining: join)
        } else {
            editorBar?.debugFill()
        }
        return OffscreenSnapshot.png(of: self, dark: dark)
    }
    #endif

    func tearDown() {
        watcher?.cancel()
        watcher = nil
        quickLook?.close()
        playerView?.player?.pause()
        playerView?.player = nil
        editorBar?.tearDown()
        webView?.navigationDelegate = nil
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: ERInteraction.handlerName,
                                                                               contentWorld: Self.erWorld)
        webView?.stopLoading()
    }

    // MARK: - ER diagrams (#878)

    /// The world of the preview's own script: pages run no script, and could not reach this one if they did.
    static let erWorld = WKContentWorld.world(name: ERInteraction.worldName)

    private static var erLabels: [String: String] {
        ["zoomOut": String(localized: "Zoom Out"), "zoomIn": String(localized: "Zoom In"),
         "fit": String(localized: "Fit"), "actual": String(localized: "Actual Size"),
         "reset": String(localized: "Reset Layout"),
         "resetHelp": String(localized: "Put every box back where cmds lays it out"),
         "hint": String(localized: "Click a table to see its relationships · drag a table to move it (⌥ arrow keys) · ⌘-scroll to zoom"),
         "close": String(localized: "Close"), "edit": String(localized: "Edit…"), "add": String(localized: "Add Table…")]
    }

    /// The preview script's state (zoom, scroll, the table shown) before a reload, put back after it.
    fileprivate var pendingERState: String?
    /// The file whose page is on screen (set when its load finishes), and the one loading: the script's messages are
    /// only taken while they are the pane's file, so a click on the old page while another file loads does nothing.
    fileprivate var shownPath: String?
    fileprivate var loadingPath: String?
    private var erMessagesApply: Bool { renderMode == .markdown && shownPath == path && (loadingPath == nil || loadingPath == path) }

    func erMoved(ordinal: Int, name: String, to point: ERPoint) {
        guard erMessagesApply, ERArrangementStore.shared.move(fileAt: path, ordinal: ordinal, name: name, to: point) else { return }
        renderHTML(keepScroll: true)
    }

    func erReset(ordinal: Int) {
        guard erMessagesApply else { return }
        ERArrangementStore.shared.reset(fileAt: path, ordinal: ordinal)
        renderHTML(keepScroll: true)
    }

    /// Edits a table (`table` empty: adds one) of the ER diagram on `lines` (1-based file lines of the block's
    /// content) in the app's sheet, then writes only that block back. The block must still be the one drawn (`hash`)
    /// when the sheet opens, and unchanged when it saves.
    func erEdit(ordinal: Int, lines range: Range<Int>, hash: String, table: String) {
        guard erMessagesApply, let window else { return }
        // The real file behind a link: written in place, so links, extended attributes and hard links stay.
        let target = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard let file = Self.readFileText(target), let block = file.mermaidBlock(range) else {
            return erProblem(String(localized: "This diagram cannot be edited here: the file is not UTF-8 text, is larger than 8 MB, or its lines changed."))
        }
        guard ERTextEdit.fingerprint(block) == hash else {
            return erProblem(String(localized: "The diagram changed since it was drawn. Try again once the preview shows it."))
        }
        let original: ERTextEdit.Table?
        if table.isEmpty {
            original = nil
        } else {
            switch ERTextEdit.table(named: table, in: block, firstLine: range.lowerBound) {
            case .failure(let refusal): return erProblem(refusal.message)
            case .success(let found): original = found
            }
        }
        let names = ERTextEdit.tableNames(block, firstLine: range.lowerBound)
        let fileName = target.lastPathComponent
        ERTableEditor.present(on: window, table: original, otherTables: names, fileName: fileName) { [weak self] edited in
            guard let self else { return nil }
            guard let now = Self.readFileText(target), now.mermaidBlock(range) == block else {
                return String(localized: "The diagram's lines in the file changed since this sheet opened. Cancel and try again.")
            }
            let newLines: [String]
            switch ERTextEdit.apply(edited, original: original, to: block, firstLine: range.lowerBound) {
            case .failure(let refusal): return refusal.message
            case .success(let result): newLines = result
            }
            let before = Self.fileData(target) ?? Data()
            let after = now.replacing(range, with: newLines)
            if let problem = Self.writeInPlace(after, to: target) { return problem }
            if let original, original.name != edited.name {
                ERArrangementStore.shared.rename(fileAt: self.path, ordinal: ordinal, from: original.name, to: edited.name)
            }
            let undo = self.webView?.undoManager ?? self.window?.undoManager
            undo?.registerUndo(withTarget: self) { pane in pane.restoreFile(target, to: before, ifStill: after) }
            undo?.setActionName(original == nil ? String(localized: "Add Table") : String(localized: "Edit Table"))
            return nil
        }
    }

    private func erProblem(_ text: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Cannot Edit the Diagram")
        alert.informativeText = text
        alert.beginSheetModal(for: window)
    }

    /// Undo of a table edit: only while the file is still as the edit left it (then redo is offered).
    private func restoreFile(_ target: URL, to old: Data, ifStill written: Data) {
        guard Self.fileData(target) == written else {
            return erProblem(String(localized: "The file changed after the edit, so it was not undone."))
        }
        if let problem = Self.writeInPlace(old, to: target) { return erProblem(problem) }
        let undo = webView?.undoManager ?? window?.undoManager
        undo?.registerUndo(withTarget: self) { pane in pane.restoreFile(target, to: written, ifStill: old) }
    }

    private nonisolated static func fileData(_ url: URL) -> Data? {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= ERFileText.maxBytes else { return nil }
        return try? Data(contentsOf: url)
    }

    private nonisolated static func readFileText(_ url: URL) -> ERFileText? { fileData(url).flatMap(ERFileText.init) }

    /// Writes over the file's own bytes (same file, so its links, attributes and permissions stay); a message if not.
    private nonisolated static func writeInPlace(_ data: Data, to url: URL) -> String? {
        do {
            let handle = try FileHandle(forUpdating: url)
            defer { try? handle.close() }
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: data)
            try handle.truncate(atOffset: UInt64(data.count))
            try handle.synchronize()
            return nil
        } catch {
            return String(localized: "The file could not be written: \(error.localizedDescription)")
        }
    }

    fileprivate func restoreERState() {
        guard let state = pendingERState else { return }
        pendingERState = nil
        webView?.evaluateJavaScript("window.cmdsER && window.cmdsER.restore(JSON.parse(\(Self.jsString(state))))",
                                    in: nil, in: Self.erWorld) { _ in }
    }

    // MARK: - Loading

    private func load(keepScroll: Bool = false) {
        #if DEBUG
        debugLoadCount += 1
        #endif
        let url = URL(fileURLWithPath: path)
        var isDirectory: ObjCBool = false
        let existed = fileExists
        fileExists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
        updateHeader()
        watch()
        guard fileExists else {
            show(placeholder: isDirectory.boolValue ? String(localized: "\(fileName) is a folder") : String(localized: "File not found"),
                 detail: path.abbreviatingHome)
            if existed { onStateChange?() }
            return
        }
        if !existed { onStateChange?() }
        switch renderMode {
        case .markdown, .diff, .text, .source:
            renderHTML(keepScroll: keepScroll)
        case .image:
            // In-process (unlike Quick Look's remote view): animated GIFs play, and snapshots/tests can see it.
            guard let image = NSImage(contentsOfFile: path), image.isValid else { return showQuickLook(url) }
            let view = imageView ?? makeImageView()
            if content !== view { setContent(view) }
            // High-DPI files report a small point size; show them at one point per pixel (scaled down to fit).
            if let rep = image.representations.first, rep.pixelsWide > Int(image.size.width) {
                image.size = NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
            }
            view.image = image
        case .video:
            showVideo(url)
        case .quickLook:
            showQuickLook(url)
        }
    }

    /// Movies play in AVKit's player (#562), with the editing bar under it when the header's scissors are on.
    private func showVideo(_ url: URL) {
        let container = videoContainer ?? makeVideoContainer()
        if content !== container { setContent(container) }
        let player = playerView!
        player.player?.pause()
        player.player = AVPlayer(url: url)
        editorBar?.playerShowsSource()
        if let bar = editorBar, bar.draft.clips.first?.source != path {
            bar.tearDown()
            container.removeArrangedSubview(bar)
            bar.removeFromSuperview()
            editorBar = nil
            editButton.state = .off
        }
    }

    private func makeVideoContainer() -> NSStackView {
        let player = PausingPlayerView()
        player.controlsStyle = .inline
        player.showsFullScreenToggleButton = true
        player.setContentHuggingPriority(.defaultLow, for: .vertical)
        player.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        let stack = NSStackView(views: [player])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .width
        stack.distribution = .fill
        playerView = player
        videoContainer = stack
        return stack
    }

    @objc private func toggleVideoEditor() {
        guard let container = videoContainer, let player = playerView else { return }
        if let bar = editorBar {
            bar.isHidden.toggle()
            // Hidden: the player shows the pane's own video again (#570).
            if bar.isHidden { bar.show(clip: 0) }
            editButton.state = bar.isHidden ? .off : .on
            return
        }
        let bar = VideoEditorBar(source: path, playerView: player)
        bar.onShow = { [weak self] output in self?.open(path: output) }
        bar.setContentHuggingPriority(.required, for: .vertical)
        container.addArrangedSubview(bar)
        editorBar = bar
        editButton.state = .on
    }

    private func showQuickLook(_ url: URL) {
        let view = quickLook ?? makeQuickLook()
        if content !== view { setContent(view) }
        // Assigning the same URL again does not refresh; go through nil.
        view.previewItem = nil
        view.previewItem = url as NSURL
    }

    private enum RenderMode { case markdown, diff, text, source, image, video, quickLook }

    private var renderMode: RenderMode {
        switch format {
        case .markdown: return .markdown
        case .diff: return .diff
        case .source: return .source
        case .quickLook:
            // Quick Look shows only an icon for text without a known type (no extension, `.env`, `Makefile`…).
            let ext = (path as NSString).pathExtension
            if let type = UTType(filenameExtension: ext), !ext.isEmpty, type.isDeclared {
                if type.conforms(to: .movie) { return .video }
                return type.conforms(to: .image) && !type.conforms(to: .pdf) ? .image : .quickLook
            }
            return Self.looksLikeText(path) ? .text : .quickLook
        }
    }

    /// Renders that finished after a newer one started are dropped (#853: Markdown is rendered off the main thread).
    private var renderGeneration = 0
    /// The render in progress; cancelled when a newer one starts, so edits in a row do not pile up work.
    private var renderTask: Task<String, Never>?

    private func renderHTML(keepScroll: Bool) {
        let mode = renderMode
        let view = webView ?? makeWebView()
        if content !== view { setContent(view) }
        let title = fileName
        let path = path
        renderGeneration += 1
        let generation = renderGeneration
        let notice = String(localized: "Showing the first \(PreviewFormat.maxRenderedBytes / 1024 / 1024) MB.")
        let base = PreviewSchemeHandler.baseURL(forDocumentAt: path)
        let arrangements = mode == .markdown ? ERArrangementStore.shared.arrangements(forFileAt: path) : [:]
        // Reading, the repository's issue links (per render, so a pane reused for another file never keeps the old
        // repository's) and rendering run off the main thread: a large file or a slow volume must not stall the window.
        renderTask?.cancel()
        let work = Task.detached(priority: .userInitiated) {
            let issueBase = mode == .markdown ? GitRemote.issueBase(forFileAt: path) : nil
            return PreviewPane.renderPage(mode: mode, path: path, title: title, notice: notice,
                                          context: MermaidMap.Context(issueBase: issueBase, arrangements: arrangements))
        }
        renderTask = work
        Task { @MainActor [weak self] in
            let page = await work.value
            guard let self, generation == self.renderGeneration, let view = self.webView else { return }
            self.show(page, in: view, base: base, keepScroll: keepScroll)
        }
    }

    private nonisolated static func renderPage(mode: RenderMode, path: String, title: String, notice: String,
                                               context: MermaidMap.Context) -> String {
        let source = readText(path)
        let html: String
        switch mode {
        case .markdown: html = MarkdownHTML.page(source.text, title: title, context: context)
        case .diff: html = DiffHTML.page(source.text, title: title)
        case .source: html = SourceHTML.page(source.text, title: title)
        default:
            html = PreviewHTML.page(title: title, bodyClass: "markdown",
                                    body: "<pre><code>" + PreviewHTML.escape(source.text) + "</code></pre>")
        }
        guard source.truncated else { return html }
        return html.replacingOccurrences(of: "</body>", with: "<p style=\"padding:8px 16px;color:var(--muted)\">\(PreviewHTML.escape(notice))</p></body>")
    }

    private func show(_ page: String, in view: WKWebView, base: URL?, keepScroll: Bool) {
        loadingPath = path
        guard keepScroll else {
            pendingERState = nil
            view.loadHTMLString(page, baseURL: base)
            return
        }
        view.evaluateJavaScript("window.scrollY") { [weak self, weak view] value, _ in
            MainActor.assumeIsolated {
                guard let self, let view, view === self.webView else { return }
                self.pendingScroll = value as? Double
                view.evaluateJavaScript("window.cmdsER ? JSON.stringify(window.cmdsER.state()) : null", in: nil,
                                        in: Self.erWorld) { [weak self, weak view] result in
                    guard let self, let view, view === self.webView else { return }
                    self.pendingERState = (try? result.get()) as? String
                    view.loadHTMLString(page, baseURL: base)
                }
            }
        }
    }

    fileprivate var pendingScroll: Double?

    fileprivate func restoreScroll() {
        guard let y = pendingScroll, y > 0 else { return }
        pendingScroll = nil
        webView?.evaluateJavaScript("window.scrollTo(0, \(y))")
    }

    private nonisolated static func readText(_ path: String) -> (text: String, truncated: Bool) {
        guard let handle = FileHandle(forReadingAtPath: path) else { return ("", false) }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: PreviewFormat.maxRenderedBytes + 1)) ?? Data()
        let truncated = data.count > PreviewFormat.maxRenderedBytes
        let bytes = truncated ? data.prefix(PreviewFormat.maxRenderedBytes) : data
        return (String(decoding: bytes, as: UTF8.self), truncated)
    }

    private static func looksLikeText(_ path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 8192) else { return false }
        if data.isEmpty { return true }
        if data.contains(0) { return false }
        // A multi-byte character may be cut at the end of the sample.
        for cut in 0...3 where data.count > cut {
            if String(data: data.dropLast(cut), encoding: .utf8) != nil { return true }
        }
        return false
    }

    // MARK: - Content views

    private func makeQuickLook() -> QLPreviewView {
        let view = QLPreviewView(frame: bounds, style: .normal)!
        view.shouldCloseWithWindow = false
        view.autostarts = true
        quickLook = view
        return view
    }

    private func makeImageView() -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyDown
        view.imageAlignment = .alignCenter
        view.animates = true
        view.isEditable = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        imageView = view
        return view
    }

    private func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.setURLSchemeHandler(PreviewSchemeHandler(), forURLScheme: PreviewSchemeHandler.scheme)
        // ER diagrams: the app's own script in its own world (page scripts stay off).
        let controller = configuration.userContentController
        controller.add(ERMessageHandler(self), contentWorld: Self.erWorld, name: ERInteraction.handlerName)
        controller.addUserScript(WKUserScript(source: ERInteraction.script(labels: Self.erLabels), injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: true, in: Self.erWorld))
        let view = WKWebView(frame: bounds, configuration: configuration)
        view.allowsMagnification = true
        view.setValue(false, forKey: "drawsBackground")
        view.pageZoom = pageZoom
        view.navigationDelegate = self
        webView = view
        return view
    }

    private func show(placeholder title: String, detail: String) {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        let symbol = NSImageView(image: NSImage(systemSymbolName: "doc.questionmark", accessibilityDescription: nil) ?? NSImage())
        symbol.symbolConfiguration = .init(pointSize: 32, weight: .light)
        symbol.contentTintColor = .tertiaryLabelColor
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.textColor = .secondaryLabelColor
        let detailLabel = NSTextField(labelWithString: detail)
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .tertiaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingMiddle
        [symbol, label, detailLabel].forEach(stack.addArrangedSubview)
        let holder = NSView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: holder.widthAnchor, constant: -24),
        ])
        setContent(holder)
    }

    private func setContent(_ view: NSView) {
        content?.removeFromSuperview()
        content = view
        view.translatesAutoresizingMaskIntoConstraints = false
        contentHost.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
            view.topAnchor.constraint(equalTo: contentHost.topAnchor),
            view.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
        ])
    }

    // MARK: - Watching

    private func watch() {
        if watcher?.path == path { watcher?.rearm(); return }
        watcher?.cancel()
        watcher = FileWatcher(path: path) { [weak self] in self?.scheduleReload() }
    }

    /// Coalesces bursts of writes (editors, `>` redirections) into one reload.
    private func scheduleReload() {
        guard !reloadScheduled else { return }
        reloadScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.reloadScheduled = false
                self.load(keepScroll: true)
            }
        }
    }

    // MARK: - Header

    private static func headerButton(_ symbol: String, label: String) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(),
                              target: nil, action: nil)
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        button.toolTip = label
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }

    private func buildLayout() {
        iconView.imageScaling = .scaleProportionallyDown
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        nameLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        nameLabel.setContentHuggingPriority(.required, for: .horizontal)
        pathButton.isBordered = false
        pathButton.font = .systemFont(ofSize: 11)
        pathButton.contentTintColor = .secondaryLabelColor
        pathButton.lineBreakMode = .byTruncatingHead
        pathButton.alignment = .left
        pathButton.toolTip = String(localized: "Reveal in Finder")
        pathButton.target = self
        pathButton.action = #selector(revealInFinder)
        pathButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pathButton.setContentHuggingPriority(.defaultLow, for: .horizontal)
        openButton.target = self
        openButton.action = #selector(openInDefaultApp)
        reloadButton.target = self
        reloadButton.action = #selector(reloadClicked)
        editButton.target = self
        editButton.action = #selector(toggleVideoEditor)
        editButton.setButtonType(.pushOnPushOff)

        let header = NSStackView(views: [iconView, nameLabel, pathButton, editButton, openButton, reloadButton])
        header.orientation = .horizontal
        header.spacing = 6
        header.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        header.setCustomSpacing(10, after: nameLabel)
        header.translatesAutoresizingMaskIntoConstraints = false
        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        contentHost.translatesAutoresizingMaskIntoConstraints = false
        addSubview(header)
        addSubview(separator)
        addSubview(contentHost)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.topAnchor.constraint(equalTo: topAnchor),
            header.heightAnchor.constraint(equalToConstant: 30),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.topAnchor.constraint(equalTo: header.bottomAnchor),
            contentHost.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentHost.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentHost.topAnchor.constraint(equalTo: separator.bottomAnchor),
            contentHost.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    private func updateHeader() {
        nameLabel.stringValue = fileName
        let directory = (path as NSString).deletingLastPathComponent.abbreviatingHome
        pathButton.title = directory
        pathButton.toolTip = String(localized: "Reveal in Finder — \(path)")
        iconView.image = NSWorkspace.shared.icon(forFile: path)
        openButton.isEnabled = fileExists
        editButton.isHidden = !(fileExists && renderMode == .video)
        pathButton.isEnabled = true
    }

    @objc private func revealInFinder() {
        if fileExists {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        } else {
            // The folder may still exist.
            let directory = (path as NSString).deletingLastPathComponent
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: directory)
        }
    }

    @objc private func openInDefaultApp() {
        guard fileExists else { return NSSound.beep() }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    @objc private func reloadClicked() { reload() }
}

// MARK: - Links

extension PreviewPane: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
        switch url.scheme?.lowercased() {
        case "http", "https", "mailto":
            NSWorkspace.shared.open(url)
        case PreviewSchemeHandler.scheme, "file":
            let target = url.scheme == "file" ? url.path : PreviewSchemeHandler.filePath(for: url)
            guard let target else { return }
            // `#anchor` resolves against the base URL, which is the document's folder.
            var withoutFragment = URLComponents(url: url, resolvingAgainstBaseURL: false)
            withoutFragment?.fragment = nil
            let sameDocument = target == path
                || withoutFragment?.url?.absoluteString == PreviewSchemeHandler.baseURL(forDocumentAt: path)?.absoluteString
            if let fragment = url.fragment, sameDocument {
                webView.evaluateJavaScript("document.getElementById(\(Self.jsString(fragment)))?.scrollIntoView()")
                return
            }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: target, isDirectory: &isDirectory) else { return NSSound.beep() }
            if isDirectory.boolValue {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: target)])
            } else {
                open(path: target)
            }
        default:
            NSSound.beep()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        shownPath = loadingPath
        loadingPath = nil
        restoreERState()
        restoreScroll()
    }

    private static func jsString(_ value: String) -> String {
        let data = (try? JSONEncoder().encode(value)) ?? Data("\"\"".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Local images in Markdown

/// Serves files next to a rendered Markdown document (`![](img/a.png)`) under `cmds-preview://doc/<dir>/…`.
/// Only images and media inside the document's folder (after resolving `..` and symlinks) are served.
final class PreviewSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "cmds-preview"

    static func baseURL(forDocumentAt path: String) -> URL? {
        let directory = (path as NSString).deletingLastPathComponent
        var components = URLComponents()
        components.scheme = scheme
        components.host = "doc"
        components.path = directory.hasSuffix("/") ? directory : directory + "/"
        return components.url
    }

    static func filePath(for url: URL) -> String? {
        guard url.scheme == scheme, url.host == "doc" else { return nil }
        let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.path ?? url.path
        return (path as NSString).standardizingPath
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let path = Self.filePath(for: url),
              let documentURL = webView.url, let documentPath = Self.filePath(for: documentURL) else {
            return task.didFailWithError(URLError(.badURL))
        }
        // The page's base URL is the document's folder; serve only what is inside it.
        let root = URL(fileURLWithPath: documentPath).resolvingSymlinksInPath().path
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let rootPrefix = root.hasSuffix("/") ? root : root + "/"
        let type = UTType(filenameExtension: (file as NSString).pathExtension)
        guard file.hasPrefix(rootPrefix), let type, type.conforms(to: .image) || type.conforms(to: .audiovisualContent),
              let data = FileManager.default.contents(atPath: file), data.count <= 50 * 1024 * 1024 else {
            return task.didFailWithError(URLError(.fileDoesNotExist))
        }
        let response = URLResponse(url: url, mimeType: type.preferredMIMEType ?? "application/octet-stream",
                                   expectedContentLength: data.count, textEncodingName: nil)
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

// MARK: - File watching

/// Watches one path with a vnode DispatchSource. Writes call `onChange`; when the file is deleted or renamed
/// (atomic save) the watch moves to whatever is at the path again, polling once a second while nothing is there.
/// Attribute-only events call it only when the file's `FileSignature` changed: reading the file (Quick Look does on
/// every load) updates its access time and fires one, which made previews of HTML files reload in a loop.
@MainActor
final class FileWatcher {
    let path: String
    private let onChange: () -> Void
    private var source: DispatchSourceFileSystemObject?
    private var retry: DispatchWorkItem?
    private var cancelled = false
    /// The file as last reported (or first watched), to drop attribute events that changed nothing.
    private var signature: FileSignature?

    init(path: String, onChange: @escaping () -> Void) {
        self.path = path
        self.onChange = onChange
        start()
    }

    /// Re-attaches if the watched inode went away (e.g. after a manual reload).
    func rearm() {
        if source == nil { start() }
    }

    func cancel() {
        cancelled = true
        retry?.cancel()
        source?.cancel()
        source = nil
    }

    private func start() {
        guard !cancelled else { return }
        retry?.cancel()
        retry = nil
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else {
            scheduleRetry(after: 1)
            return
        }
        signature = FileSignature.of(path: path)
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename, .revoke, .attrib], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.handle() }
        }
        source.setCancelHandler { close(fd) }
        self.source = source
        source.resume()
    }

    private func handle() {
        guard let source else { return }
        let events = source.data
        if !events.isDisjoint(with: [.delete, .rename, .revoke]) {
            // Atomic save: the old inode is gone or moved away; the new file usually exists already.
            source.cancel()
            self.source = nil
            onChange()
            scheduleRetry(after: 0.05)
            return
        }
        let now = FileSignature.of(path: path)
        guard FileSignature.isChange(attributesOnly: events.isSubset(of: .attrib), before: signature, after: now) else {
            return
        }
        signature = now
        onChange()
    }

    private func scheduleRetry(after delay: TimeInterval) {
        guard !cancelled else { return }
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.cancelled, self.source == nil else { return }
                let existed = FileManager.default.fileExists(atPath: self.path)
                self.start()
                if existed, delay >= 1 { self.onChange() } // the file (re)appeared while polling
            }
        }
        retry = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }
}

// MARK: - Page zoom (cmds › Settings… default; View › Bigger / Smaller / Actual Size for this pane)

extension PreviewPane: TextSizeActions {
    @objc private func zoomSettingChanged() {
        let zoom = AppSettings.shared.previewZoom
        guard zoom != appliedDefaultZoom else { return }
        appliedDefaultZoom = zoom
        setPageZoom(zoom)
    }

    private func setPageZoom(_ zoom: Double) {
        pageZoom = zoom
        webView?.pageZoom = zoom
    }

    @objc func cmdsTextBigger(_ sender: Any?) { setPageZoom(PageZoomSteps.bigger(pageZoom)) }
    @objc func cmdsTextSmaller(_ sender: Any?) { setPageZoom(PageZoomSteps.smaller(pageZoom)) }
    @objc func cmdsTextActualSize(_ sender: Any?) { setPageZoom(AppSettings.shared.previewZoom) }
}

/// The preview pane's player (#568): pauses when it stops being visible (another workspace or tab, the pane closed),
/// so a video never plays on unseen with its sound. Pressing play again continues.
final class PausingPlayerView: AVPlayerView {
    override func viewDidHide() {
        super.viewDidHide()
        player?.pause()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { player?.pause() }
        super.viewWillMove(toWindow: newWindow)
    }
}
