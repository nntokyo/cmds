import AppKit
import AVKit
import CmdsAppKit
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
    /// The find bar's field was clicked.
    var onFocus: (() -> Void)?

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
    /// Why the content is not current, with a button (a device's live view that stopped, #919).
    let noticeBar = PreviewNoticeBar()
    private var content: NSView?
    private var quickLook: QLPreviewView?
    private let textPlace = TextPlaceKeeper()
    private(set) var webView: WKWebView?
    /// Page zoom of the rendered page (Settings default; View › Bigger / Smaller for this pane) and the default it
    /// was last set from.
    private var pageZoom = AppSettings.shared.previewZoom
    private var appliedDefaultZoom = AppSettings.shared.previewZoom
    private var imageView: ZoomingImageView?
    private var watcher: FileWatcher?
    private var reloadScheduled = false
    /// The issues shown (`PreviewFormat.issues`, #1119); nil while the pane shows a file.
    private(set) var issues: IssuesBrowser?
    #if DEBUG
    /// Loads since the pane opened (tests: a file that does not change must not reload; `debug.preview_snapshot`).
    private(set) var debugLoadCount = 0
    #endif

    var format: PreviewFormat { forcedFormat ?? PreviewFormat.forFile(path) }
    var fileName: String { (path as NSString).lastPathComponent }
    /// The device a live view shows (#987): its name, its OS and the view's PNG (`file`).
    var liveDevice: (name: String, detail: String?, file: String)? {
        didSet { updateHeader(); onStateChange?() }
    }
    /// The device of a live view, only while this pane still shows that view's PNG (not another file, nor another
    /// device's view opened here).
    private var shownDevice: (name: String, detail: String?)? {
        // The same file however it was named (/tmp is /private/tmp).
        func same(_ a: String, _ b: String) -> Bool {
            a == b || URL(fileURLWithPath: a).resolvingSymlinksInPath().path == URL(fileURLWithPath: b).resolvingSymlinksInPath().path
        }
        guard let liveDevice, same(liveDevice.file, path) else { return nil }
        return (liveDevice.name, liveDevice.detail)
    }
    /// What the header, the sidebar and `cmds ls` call this pane: the device of a live view, the repository of an
    /// issues list, else the file's name.
    var displayName: String {
        if format == .issues {
            return String(localized: "Issues — \(issues?.repository ?? fileName)",
                          comment: "issues pane (#1119): its name; %@ is OWNER/REPO, or the folder's name")
        }
        return shownDevice?.name ?? fileName
    }

    init(path: String, format: PreviewFormat? = nil) {
        self.path = path
        forcedFormat = format
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        LayerColors.set(self, background: .textBackgroundColor)
        buildLayout()
        load()
        DeviceService.shared.previewOpened(self)
        NotificationCenter.default.addObserver(self, selector: #selector(zoomSettingChanged),
                                               name: AppSettings.didChange, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    // MARK: - Public API

    /// Shows another file in this pane.
    func open(path newPath: String, format: PreviewFormat? = nil) {
        // The same file again (a device shown again into its own pane) keeps its live view's taps: the loop that set
        // them is still running.
        if newPath != path { devicePointer = nil }
        path = newPath
        forcedFormat = format
        place = nil
        noticeBar.show(nil)
        load()
        DeviceService.shared.previewOpened(self)
        onStateChange?()
    }

    /// The line the file was opened at, from a program's `path:line` (#1359): marked, and handed to the editor.
    private(set) var place: FileReference?

    /// Shows a line of the file shown; not in a picture, a film or a PDF.
    func go(to place: FileReference) {
        guard place.path == path, place.line != nil, showsText else { return }
        self.place = place
        load()
    }

    func reload() { load(keepScroll: true) }

    /// ⌘F (#1367): in what is drawn as a page (Markdown, a diff, text, a repository's issues), not in Quick Look, a picture or a film.
    private(set) lazy var pageFind = {
        let find = PageFind("preview") { [weak self] in self?.webView }
        find.onFocus = { [weak self] in self?.onFocus?() }
        return find
    }()
    /// The find field keeps the keyboard when the layout is built again (#1374).
    private lazy var editedField = EditedField(in: self)
    var canFind: Bool { webView != nil && content === webView }
    func openFind() {
        if canFind { pageFind.open(in: self, over: contentHost) }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        editedField.ownerWillMove(to: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        editedField.ownerMoved()
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize.width != frame.width, let quickLook { textPlace.widthWillChange(in: quickLook) }
        super.setFrameSize(newSize)
    }

    func focus() {
        if editedField.takeKeyboard() { return }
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
    /// `debug.preview_find`: opens Find with `text` and the selection, then what the field with the keyboard holds (nil: another view has it).
    func debugFind(_ text: String?, selection: NSRange) -> JSONValue {
        if let text {
            openFind()
            pageFind.bar?.field.currentEditor()?.string = text
            pageFind.bar?.field.currentEditor()?.selectedRange = selection
        }
        guard let editor = pageFind.bar?.field.currentEditor() else { return .null }
        return .object(["text": .string(editor.string), "location": .number(Double(editor.selectedRange.location)), "length": .number(Double(editor.selectedRange.length))])
    }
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
        // gh stopped now, not when the pane goes.
        issues?.cancel()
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

    // MARK: - ER diagrams (#878): state kept here; the rest in PreviewPane+ER.swift

    /// The preview script's state (zoom, scroll, the table shown) before a reload, put back after it.
    var pendingERState: String?
    /// The file whose page is on screen (set when its load finishes), and the one loading: the script's messages are
    /// only taken while they are the pane's file, so a click on the old page while another file loads does nothing.
    private(set) var shownPath: String?
    private(set) var loadingPath: String?

    // MARK: - Loading

    private func load(keepScroll: Bool = false) {
        #if DEBUG
        debugLoadCount += 1
        #endif
        if format == .issues { return loadIssues() }
        issues = nil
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
            // The same picture saved again keeps its zoom; another file (or this one after other content) fits.
            let keepZoom = keepScroll && content === view
            if content !== view { setContent(view) }
            // High-DPI files report a small point size; show them at one point per pixel (scaled down to fit).
            if let rep = image.representations.first, rep.pixelsWide > Int(image.size.width) {
                image.size = NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
            }
            view.setImage(image, keepZoom: keepZoom)
            view.imageView.setAccessibilityLabel(fileName)
        case .video:
            showVideo(url)
        case .quickLook:
            showQuickLook(url)
        case .issues:
            break // drawn by `loadIssues`
        }
    }

    /// A repository's issues (#1119): no file to read or watch; `IssuesBrowser` reads them with `gh` and draws its
    /// pages here. The same folder again (Reload, `cmds issues` on it) reads the page shown again.
    private func loadIssues() {
        watcher?.cancel()
        watcher = nil
        // A Markdown render still on its way is not drawn over the issues.
        renderTask?.cancel()
        renderGeneration += 1
        fileExists = false
        // Looked up again on each load: an origin added (or changed) since, then Reload, shows its issues.
        let repository = GitRemote.repository(inFolder: path)
        if issues?.folder != path || issues?.repository != repository {
            let browser = IssuesBrowser(folder: path, repository: repository)
            browser.show = { [weak self] page, scroll in self?.showIssuesPage(page, scroll: scroll) }
            browser.onRefresh = { [weak self] in self?.reload() }
            issues = browser
        }
        updateHeader()
        onStateChange?()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            // A read still on its way is not drawn over this.
            issues?.cancel()
            return show(placeholder: String(localized: "Folder not found", comment: "issues pane (#1119): its folder is gone"),
                        detail: path.abbreviatingHome)
        }
        issues?.reload()
    }

    /// `scroll`: leaving the list, where it was scrolled is kept; back to it as it was, scrolled there again.
    private func showIssuesPage(_ page: String, scroll: IssuesBrowser.Scroll) {
        guard format == .issues else { return }
        let view = webView ?? makeWebView()
        if content !== view { setContent(view) }
        switch scroll {
        case .keep:
            // Read before the next page loads (the requests reach the page in order).
            view.evaluateJavaScript("window.scrollY") { [weak self] value, _ in
                MainActor.assumeIsolated { self?.issuesListScroll = value as? Double }
            }
        case .restore:
            pendingScroll = issuesListScroll
        case .none:
            pendingScroll = nil
        }
        loadingPath = path
        view.loadHTMLString(page, baseURL: nil)
    }

    /// Where the issues list was scrolled when an issue was opened from it.
    private var issuesListScroll: Double?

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

    enum RenderMode { case markdown, diff, text, source, image, video, quickLook, issues }

    var renderMode: RenderMode {
        // A file that is there but cannot be read (no permission, a folder macOS protects): the text view says why,
        // where Quick Look or the image view would show only an icon or nothing (#919).
        let files = FileManager.default
        var isFolder: ObjCBool = false
        // Opened for real, not `isReadableFile`: access(2) can disagree with open (ACLs, network volumes, TCC). A
        // non-blocking open, so a named pipe never stalls the window.
        if files.fileExists(atPath: path, isDirectory: &isFolder), !isFolder.boolValue {
            let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK)
            if fd < 0 { return .text }
            Darwin.close(fd)
        }
        if place != nil { return .source }
        switch format {
        case .markdown: return .markdown
        case .diff: return .diff
        case .source: return .source
        case .issues: return .issues
        case .quickLook:
            // Quick Look shows only an icon for text without a known type (no extension, `.env`, `Makefile`…).
            let ext = (path as NSString).pathExtension
            if let type = UTType(filenameExtension: ext), !ext.isEmpty, type.isDeclared {
                // macOS takes TypeScript's .ts and .mts for MPEG-TS and AVCHD: the content decides (#1354). Other movies are not read here,
                // on the main thread: they may be on a slow disk or not be downloaded yet.
                if type.conforms(to: .movie) {
                    return ["ts", "mts"].contains(ext.lowercased()) && PreviewText.isTextFile(atPath: path) ? .source : .video
                }
                return type.conforms(to: .image) && !type.conforms(to: .pdf) ? .image : .quickLook
            }
            return PreviewText.isTextFile(atPath: path) ? .text : .quickLook
        }
    }

    /// Renders that finished after a newer one started are dropped (#853: Markdown is rendered off the main thread).
    private var renderGeneration = 0
    /// The render in progress; cancelled when a newer one starts, so edits in a row do not pile up work.
    private var renderTask: Task<RenderedPage, Never>?

    /// A rendered page with its map actions (#852 phase 4).
    struct RenderedPage {
        var html: String
        var actions: [MapAction] = []
        var nonce = ""
        var orders: [String] = []
    }

    /// The map actions of a page, the random part of its links and the file it was read from.
    struct PageMap {
        var actions: [MapAction]
        var nonce: String
        var path: String
        /// Team map order ids (`cmds-map-action:NONCE-oN` links index them).
        var orders: [String] = []
    }

    /// The map of the page shown (`cmds-map-action:NONCE-N` links index it, #852 phase 4). Set when that page's own
    /// load finishes (`pendingMaps`, by navigation), so a click never resolves against another render's list.
    private(set) var shownMap = PageMap(actions: [], nonce: "", path: "")
    var mapActions: [MapAction] { shownMap.actions }
    private var pendingMaps: [ObjectIdentifier: PageMap] = [:]
    /// A map label naming a pane was clicked: the owner asks before keeping it for that pane (#852 phase 4).
    var onMapAction: ((MapAction, String) -> Void)?
    /// A team map order node was clicked: its record is shown, read only (#852 phase 4).
    var onMapOrder: ((String) -> Void)?

    func renderHTML(keepScroll: Bool) {
        let mode = renderMode
        let view = webView ?? makeWebView()
        if content !== view { setContent(view) }
        let title = fileName
        let path = path, line = place?.line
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
            return PreviewPane.renderPage(mode: mode, path: path, title: title, notice: notice, line: line,
                                          context: MermaidMap.Context(issueBase: issueBase, arrangements: arrangements))
        }
        renderTask = work
        Task { @MainActor [weak self] in
            let page = await work.value
            guard let self, generation == self.renderGeneration, let view = self.webView else { return }
            self.show(page.html, map: PageMap(actions: page.actions, nonce: page.nonce, path: path, orders: page.orders), generation: generation,
                      in: view, base: base, keepScroll: keepScroll)
        }
    }

    private nonisolated static func renderPage(mode: RenderMode, path: String, title: String, notice: String, line: Int?,
                                               context: MermaidMap.Context) -> RenderedPage {
        let source = readText(path)
        if let problem = source.problem {
            // Not a blank page: say why (no permission, a folder macOS protects, the file is gone), #919.
            let text = String(localized: "cmds cannot read this file: \(problem)", comment: "Preview of an unreadable file (#919)")
            return RenderedPage(html: PreviewHTML.page(title: title, bodyClass: "markdown",
                                                       body: "<p style=\"padding:8px 0;color:var(--muted)\">\(PreviewHTML.escape(text))</p>"))
        }
        var html: String
        var actions: [MapAction] = []
        var nonce = ""
        var orders: [String] = []
        switch mode {
        case .markdown: (html, actions, nonce, orders) = MarkdownHTML.pageWithActions(source.text, title: title, context: context)
        case .diff:
            html = DiffHTML.page(source.text, title: title) { String(localized: "\($0) files changed", comment: "Preview of a diff (#1367): above the list of its files, always more than one") }
        case .source: html = SourceHTML.page(source.text, title: title, line: line, markup: line == nil || PreviewText.isMarkup(path))
        default:
            html = PreviewHTML.page(title: title, bodyClass: "markdown",
                                    body: "<pre><code>" + PreviewHTML.escape(source.text) + "</code></pre>")
        }
        if let encoding = source.encoding {
            let note = String(localized: "Read as \(encoding) (not UTF-8).", comment: "Preview of a text file in another encoding (#919)")
            if let body = html.range(of: "<body[^>]*>", options: .regularExpression) {
                html.insert(contentsOf: "<p class=\"cmds-encoding\" style=\"margin:0 0 8px;font-size:12px;color:var(--muted)\">\(PreviewHTML.escape(note))</p>",
                            at: body.upperBound)
            }
        }
        guard source.truncated else { return RenderedPage(html: html, actions: actions, nonce: nonce, orders: orders) }
        return RenderedPage(html: html.replacingOccurrences(of: "</body>", with: "<p style=\"padding:8px 16px;color:var(--muted)\">\(PreviewHTML.escape(notice))</p></body>"),
                            actions: actions, nonce: nonce, orders: orders)
    }

    private func show(_ page: String, map: PageMap, generation: Int, in view: WKWebView, base: URL?, keepScroll: Bool) {
        loadingPath = path
        func load() {
            // The page's map goes with its own navigation (a later render's list never applies to it).
            if let navigation = view.loadHTMLString(page, baseURL: base) { pendingMaps[ObjectIdentifier(navigation)] = map }
        }
        guard keepScroll else {
            pendingERState = nil
            pendingScroll = nil
            goesToLine = place != nil
            load()
            return
        }
        view.evaluateJavaScript("window.scrollY") { [weak self, weak view] value, _ in
            MainActor.assumeIsolated {
                guard let self, let view, view === self.webView else { return }
                self.pendingScroll = value as? Double
                view.evaluateJavaScript("window.cmdsER ? JSON.stringify(window.cmdsER.state()) : null", in: nil,
                                        in: Self.erWorld) { [weak self, weak view] result in
                    // A newer render started meanwhile: this page is not shown.
                    guard let self, let view, view === self.webView, generation == self.renderGeneration else { return }
                    self.pendingERState = (try? result.get()) as? String
                    load()
                }
            }
        }
    }

    fileprivate var pendingScroll: Double?

    private var goesToLine = false

    fileprivate func restoreScroll() {
        if goesToLine {
            goesToLine = false
            webView?.evaluateJavaScript("document.getElementById('cmds-line')?.scrollIntoView({ block: 'center' })")
            return
        }
        guard let y = pendingScroll, y > 0 else { return }
        pendingScroll = nil
        webView?.evaluateJavaScript("window.scrollTo(0, \(y))")
    }

    /// The file's text (UTF-8, else a Japanese encoding or UTF-16, #919), or why it cannot be read.
    private nonisolated static func readText(_ path: String) -> (text: String, truncated: Bool, encoding: String?, problem: String?) {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        } catch {
            return ("", false, nil, (error as NSError).localizedFailureReason ?? error.localizedDescription)
        }
        defer { try? handle.close() }
        let data: Data
        do {
            data = try handle.read(upToCount: PreviewFormat.maxRenderedBytes + 1) ?? Data()
        } catch {
            return ("", false, nil, (error as NSError).localizedFailureReason ?? error.localizedDescription)
        }
        let truncated = data.count > PreviewFormat.maxRenderedBytes
        let decoded = PreviewText.decode(truncated ? data.prefix(PreviewFormat.maxRenderedBytes) : data, truncated: truncated)
        return (decoded.text, truncated, decoded.encoding, nil)
    }

    // MARK: - Content views

    private func makeQuickLook() -> QLPreviewView {
        let view = QLPreviewView(frame: bounds, style: .normal)!
        view.shouldCloseWithWindow = false
        view.autostarts = true
        quickLook = view
        return view
    }

    #if DEBUG
    /// Tests only (`debug.device_pointer`): whether clicks go to a device, and a press on the picture.
    var debugTakesPointer: Bool { imageView?.imageView.onPointer != nil }
    func debugPress(from start: CGPoint, to end: CGPoint) { imageView?.imageView.debugPress(from: start, to: end) }
    #endif

    /// Clicks and drags on the picture go to an Android emulator (its live view, #861); nil: a plain picture.
    var devicePointer: ((DevicePointer) -> Void)? {
        didSet { imageView?.imageView.onPointer = devicePointer }
    }

    private func makeImageView() -> ZoomingImageView {
        let view = ZoomingImageView()
        view.imageView.onPointer = devicePointer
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
        let findHadKeyboard = pageFind.bar?.fieldHasKeyboard == true
        content?.removeFromSuperview()
        content = view
        if !canFind { pageFind.close() }
        view.translatesAutoresizingMaskIntoConstraints = false
        contentHost.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
            view.topAnchor.constraint(equalTo: contentHost.topAnchor),
            view.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
        ])
        if findHadKeyboard, !canFind { focus() }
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
        addSubview(noticeBar)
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
            noticeBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            noticeBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            noticeBar.topAnchor.constraint(equalTo: separator.bottomAnchor),
            contentHost.topAnchor.constraint(equalTo: noticeBar.bottomAnchor),
            contentHost.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    private func updateHeader() {
        nameLabel.stringValue = displayName
        if format == .issues {
            pathButton.title = path.abbreviatingHome
            pathButton.toolTip = String(localized: "Reveal in Finder — \(path)")
            iconView.image = NSImage(systemSymbolName: "smallcircle.filled.circle", accessibilityDescription: nil)
            openButton.toolTip = String(localized: "Open on GitHub", comment: "issues pane (#1119): link to the issue's page")
            openButton.setAccessibilityLabel(openButton.toolTip)
            openButton.isEnabled = issues?.webURL != nil
            editButton.isHidden = true
            pathButton.isEnabled = true
            return
        }
        openButton.toolTip = editor.map { String(localized: "Open in \($0.app.name)", comment: "Preview: open the file in the editor chosen in Settings; %@ is its name") }
            ?? String(localized: "Open in Default App")
        openButton.setAccessibilityLabel(openButton.toolTip)
        let directory = (path as NSString).deletingLastPathComponent.abbreviatingHome
        // A live view: the device's OS in place of cmds' own folder (the button still reveals the file).
        pathButton.title = shownDevice?.detail.flatMap { $0.isEmpty ? nil : $0 } ?? directory
        pathButton.toolTip = String(localized: "Reveal in Finder — \(path)")
        iconView.image = NSWorkspace.shared.icon(forFile: path)
        openButton.isEnabled = fileExists
        editButton.isHidden = !(fileExists && renderMode == .video)
        pathButton.isEnabled = true
    }

    @objc private func revealInFinder() {
        if issues != nil, FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        } else if issues == nil, fileExists {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        } else {
            // The folder may still exist.
            let directory = (path as NSString).deletingLastPathComponent
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: directory)
        }
    }

    @objc private func openInDefaultApp() {
        // An issues list: the repository's issues on GitHub, or the issue shown.
        if let issues {
            guard let url = issues.webURL else { return NSSound.beep() }
            NSWorkspace.shared.open(url)
            return
        }
        guard fileExists else { return NSSound.beep() }
        if let editor { return TextEditors.open(place ?? FileReference(path: path), in: editor) }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    /// By how it is shown or by its type, not by more of its content: a film or a PDF may be on a slow disk.
    private var showsText: Bool {
        switch renderMode {
        case .markdown, .diff, .text, .source: true
        // Quick Look shows source files whose type macOS knows (.swift, .json); an SVG is a text, too.
        case .quickLook, .image: PreviewText.isTextType(fileExtension: (path as NSString).pathExtension)
        case .video, .issues: false
        }
    }

    /// The editor chosen in Settings, for a text; nil: the file's default app.
    private var editor: TextEditors.Installed? {
        guard AppSettings.shared.textEditor != nil, fileExists, showsText else { return nil }
        return TextEditors.chosen
    }

    @objc private func reloadClicked() { reload() }
}

// MARK: - Links

extension PreviewPane: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if let issues {
            // An issues page (#1119) loads only what the pane draws (`loadHTMLString`: about:blank). Any other
            // navigation, a click or the context menu's Open Link, is one of its own links or a web or mail address
            // opened in the browser; nothing else (a file's address written in an issue never opens here), and no
            // outside page ever loads in the pane, where the page's rules would not hold. A page of the history
            // (its links' random part is an old one) never comes back; reload reads the issues again.
            guard let url = navigationAction.request.url else { return decisionHandler(.cancel) }
            switch navigationAction.navigationType {
            case .reload:
                // As the pane's Reload: the folder's repository looked up again, its issues read again.
                decisionHandler(.cancel)
                reload()
                return
            case .backForward:
                return decisionHandler(.cancel)
            default:
                break
            }
            if url.absoluteString == "about:blank" {
                // The pane's own load; a link to the blank page does nothing.
                return decisionHandler(navigationAction.navigationType == .other ? .allow : .cancel)
            }
            decisionHandler(.cancel)
            guard navigationAction.targetFrame?.isMainFrame != false else { return }
            // `[text](#heading)`: the heading on the page (a heading's id is its text, as GitHub's).
            // Read from the text: WebKit's `about:blank#x` gives no `fragment` (an address with no path to it).
            if url.scheme?.lowercased() == "about", let fragment = URLComponents(string: url.absoluteString)?.fragment,
               !fragment.isEmpty {
                scrollToAnchor(fragment, in: webView)
                return
            }
            if issues.open(url) { return }
            // Opened in the browser: a click, or another navigation (the context menu's Open Link) to a link the page
            // draws; never one the page did not show (a refresh or redirect to an address of its own).
            let external = ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "")
            if external, navigationAction.navigationType == .linkActivated || issues.drawsLink(to: url) {
                NSWorkspace.shared.open(url)
            } else {
                NSSound.beep()
            }
            return
        }
        guard navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
        if url.scheme?.lowercased() == MapAction.scheme {
            // Only an index into the shown page's own list; a page still loading has no links to click yet.
            let map = shownMap
            if let index = MapAction.orderIndex(of: url, nonce: map.nonce) {
                guard map.orders.indices.contains(index) else { return NSSound.beep() }
                onMapOrder?(map.orders[index])
                return
            }
            guard let index = MapAction.index(of: url, nonce: map.nonce), map.actions.indices.contains(index) else {
                return NSSound.beep()
            }
            onMapAction?(map.actions[index], map.path)
            return
        }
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
                scrollToAnchor(fragment, in: webView)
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
        // The finished page's own map; maps of loads that never finished are dropped with it.
        shownMap = navigation.flatMap { pendingMaps[ObjectIdentifier($0)] } ?? PageMap(actions: [], nonce: "", path: "")
        pendingMaps.removeAll()
        restoreERState()
        restoreScroll()
        pageFind.pageChanged()
    }

    /// The element of the page whose id is `fragment` scrolled into view (a `#anchor` link), with the keyboard and VoiceOver: Tab goes on from there. A script the app runs
    /// in the page's world runs while the page's own JavaScript is off.
    private func scrollToAnchor(_ fragment: String, in webView: WKWebView) {
        webView.evaluateJavaScript("""
            (() => {
              const place = document.getElementById(\(Self.jsString(fragment)));
              if (!place) return;
              place.scrollIntoView();
              const target = place.matches(".file") ? place.firstElementChild : place;
              if (!target.hasAttribute("tabindex")) target.tabIndex = -1;
              target.focus({ preventScroll: true });
            })()
            """)
    }

    static func jsString(_ value: String) -> String {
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
    /// The file is there but cannot be opened, and `onChange` was called for that.
    private var toldUnreadable = false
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
                self.start()
                // The file (re)appeared while polling. One that is there but cannot be opened is told once (#1209), not
                // every second, and again when it can be.
                let found = FileManager.default.fileExists(atPath: self.path)
                if delay >= 1, self.source != nil || (found && !self.toldUnreadable) { self.onChange() }
                self.toldUnreadable = found && self.source == nil
            }
        }
        retry = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }
}

// MARK: - Page zoom (cmds › Settings… default; View › Bigger / Smaller / Actual Size for this pane)

extension PreviewPane: TextSizeActions {
    @objc private func zoomSettingChanged() {
        updateHeader() // the editor's name (#1359)
        let zoom = AppSettings.shared.previewZoom
        guard zoom != appliedDefaultZoom else { return }
        appliedDefaultZoom = zoom
        setPageZoom(zoom)
    }

    private func setPageZoom(_ zoom: Double) {
        pageZoom = zoom
        webView?.pageZoom = zoom
    }

    /// The picture shown, when the pane shows one (View › Bigger / Smaller / Actual Size zoom it, #919).
    private var shownImage: ZoomingImageView? {
        guard let imageView, content === imageView else { return nil }
        return imageView
    }

    #if DEBUG
    /// Tests (#919): the menu commands, or a double-click on the picture.
    func debugZoomImage(_ action: String) {
        switch action {
        case "bigger": cmdsTextBigger(nil)
        case "smaller": cmdsTextSmaller(nil)
        case "actual": cmdsTextActualSize(nil)
        case "double": shownImage?.imageView.onDoubleClick?()
        default: break
        }
    }

    var debugImageMagnification: (magnification: CGFloat, fits: Bool)? {
        shownImage.map { ($0.magnification, $0.fits) }
    }
    #endif

    @objc func cmdsTextBigger(_ sender: Any?) {
        if let shownImage { return shownImage.zoomIn() }
        setPageZoom(PageZoomSteps.bigger(pageZoom))
    }

    @objc func cmdsTextSmaller(_ sender: Any?) {
        if let shownImage { return shownImage.zoomOut() }
        setPageZoom(PageZoomSteps.smaller(pageZoom))
    }

    @objc func cmdsTextActualSize(_ sender: Any?) {
        if let shownImage { return shownImage.toggleActualSize() }
        setPageZoom(AppSettings.shared.previewZoom)
    }
}

/// The preview pane's player (#568): pauses when it stops being visible (another workspace or tab, the pane closed),
/// so a video never plays on unseen with its sound. Pressing play again continues.
final class PausingPlayerView: AVPlayerView {
    override func viewDidHide() {
        super.viewDidHide()
        player?.pause()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        // A pane that is moved, and every pane of a workspace whose splits change, leaves the window and is back in the
        // same turn: the video plays on then (#1480).
        if newWindow == nil {
            DispatchQueue.main.async { [weak self, player] in
                if self?.window == nil || self?.isHiddenOrHasHiddenAncestor == true { player?.pause() }
            }
        }
    }
}
