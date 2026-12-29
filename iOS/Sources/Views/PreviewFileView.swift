import CmdsCore
import CryptoKit
import PDFKit
import SwiftUI
import UIKit

/// A Mac preview pane on the phone: images, PDFs and text files are fetched (`requestFile`) and shown
/// (`FilePreviewContent`; Markdown and diffs rendered like on the Mac); other files show their name and "Open on Mac".
struct PreviewFileView: View {
    @Environment(CompanionClient.self) private var client
    let pane: PaneInfo

    private var name: String {
        pane.file.map { ($0 as NSString).lastPathComponent } ?? (pane.title.isEmpty ? String(localized: "File") : pane.title)
    }
    private var mime: String { SyncFile.mimeType(forFileName: name) }
    private var viewable: Bool { PreviewFileStore.isShown(name: name, asText: true) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // A new file in the pane (or a reconnect) fetches again.
        .task(id: "\(pane.id)|\(pane.file ?? "")|\(client.status.isLive)") { fetchIfNeeded(force: true) }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.subheadline.weight(.semibold)).lineLimit(1)
                if let file = pane.file {
                    Text((file as NSString).deletingLastPathComponent)
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
            }
            Spacer()
            if viewable {
                Button { fetchIfNeeded(force: true) } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("Reload")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var content: some View {
        FilePreviewContent(name: name, entry: client.previewFiles.entry(for: pane.id),
                           unviewableDetail: String(localized: "\(name) is shown on the Mac."),
                           openOnMac: { client.focusPaneOnMac(pane.id) }, showsText: true)
    }

    private var icon: String { FilePreviewContent.icon(mime: mime) }

    private func fetchIfNeeded(force: Bool) {
        guard viewable, client.status.isLive else { return }
        if !force, case .loaded? = client.previewFiles.entry(for: pane.id) { return }
        client.requestFile(paneID: pane.id)
    }
}

/// What a fetched file shows: the image or PDF, progress, or why it cannot be shown. Used by preview panes and by
/// files opened while browsing a files pane.
struct FilePreviewContent: View {
    @Environment(CompanionClient.self) private var client
    let name: String
    let entry: PreviewFileStore.Entry?
    /// Below "No preview on the phone" for types the phone does not show.
    let unviewableDetail: String
    /// "Open on Mac" (preview panes: focuses the pane there); nil hides it.
    var openOnMac: (() -> Void)?
    /// Text files are shown as text (files panes).
    var showsText = false

    private var mime: String { SyncFile.mimeType(forFileName: name) }

    var body: some View {
        if !PreviewFileStore.isShown(name: name, asText: showsText) {
            unavailable(String(localized: "No preview on the phone"), detail: unviewableDetail)
        } else {
            switch entry {
            case .loaded(_, let mime, let data)?:
                if showsText, !PreviewFileStore.isViewable(mime: mime) {
                    if Self.isRendered(name: name) {
                        RenderedPageView(name: name, data: data)
                    } else {
                        FileTextView(data: data)
                    }
                } else if mime == "application/pdf" {
                    PDFDocumentView(data: data)
                } else if let image = UIImage(data: data) {
                    ZoomableImage(image: image)
                } else {
                    unavailable(String(localized: "Cannot show this image"), detail: name)
                }
            case .loading(let received, let size)?:
                VStack(spacing: 8) {
                    if size > 0 {
                        ProgressView(value: Double(received), total: Double(size)).frame(maxWidth: 220)
                        Text("\(ByteCountFormatter.string(fromByteCount: Int64(received), countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                    }
                }
            case .tooLarge?:
                let megabytes = SyncFile.maxBytes / 1024 / 1024
                unavailable(String(localized: "Too large for the phone"),
                            detail: String(localized: "Files over \(megabytes) MB are shown on the Mac only."))
            case .failed(let message)?:
                unavailable(String(localized: "Could not load the file"), detail: message)
            case nil:
                if client.status.isLive { ProgressView() } else { unavailable(name, detail: client.status.label) }
            }
        }
    }

    private func unavailable(_ title: String, detail: String) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: Self.icon(mime: mime))
        } description: {
            Text(detail)
        } actions: {
            if let openOnMac { Button("Open on Mac", action: openOnMac) }
        }
    }

    /// Markdown and diffs are rendered as the Mac's preview pane renders them; other text is shown as text.
    static func isRendered(name: String) -> Bool {
        switch PreviewFormat.forFile(name) {
        case .markdown, .diff: return true
        case .source, .quickLook, .issues: return false
        }
    }

    /// Markdown and diffs as the Mac's preview pane renders them; nil for other text. Pure: runs off the main thread.
    nonisolated static func renderedHTML(name: String, data: Data) -> String? {
        let text = String(decoding: data.prefix(PreviewFormat.maxRenderedBytes), as: UTF8.self)
        let page: String
        switch PreviewFormat.forFile(name) {
        case .markdown: page = MarkdownHTML.page(text, title: name)
        case .diff: page = DiffHTML.page(text, title: name) { String(localized: "\($0) files changed", comment: "Preview of a diff (#1367): above the list of its files, always more than one") }
        case .source: page = SourceHTML.page(text, title: name)  // never from a file name; kept exhaustive
        case .quickLook, .issues: return nil
        }
        return PreviewHTML.forPhoneScreen(page)
    }

    static func icon(mime: String) -> String {
        if mime.hasPrefix("image/") { return "photo" }
        if mime == "application/pdf" { return "doc.richtext" }
        if mime.hasPrefix("video/") { return "film" }
        return "doc.text"
    }
}

/// A text file, monospaced and scrollable; at most `maxBytes` of it (the rest on the Mac).
private struct FileTextView: View {
    static let maxBytes = 256 * 1024
    let data: Data

    var body: some View {
        let shown = data.prefix(Self.maxBytes)
        ScrollView([.vertical, .horizontal]) {
            VStack(alignment: .leading, spacing: 8) {
                Text(String(decoding: shown, as: UTF8.self))
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: false)
                if data.count > shown.count {
                    Text("Showing the first \(Self.maxBytes / 1024) KB. Open the file on the Mac to see all.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(12)
        }
        .accessibilityIdentifier("fileText")
    }
}

/// Image fitted to the view; pinch to zoom, double-tap to reset.
struct ZoomableImage: View {
    let image: UIImage
    /// What VoiceOver says (default "Image").
    var label: String?
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        GeometryReader { geo in
            ScrollView([.horizontal, .vertical]) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: geo.size.width * zoom * pinch, height: geo.size.height * zoom * pinch)
            }
            .scrollBounceBehavior(.basedOnSize, axes: [.horizontal, .vertical])
        }
        .gesture(
            MagnifyGesture()
                .updating($pinch) { value, state, _ in state = value.magnification }
                .onEnded { value in zoom = min(8, max(1, zoom * value.magnification)) }
        )
        .onTapGesture(count: 2) { withAnimation(.snappy) { zoom = 1 } }
        .accessibilityLabel(label ?? String(localized: "Image"))
    }
}

private struct PDFDocumentView: UIViewRepresentable {
    let data: Data

    final class Coordinator { var data: Data? }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        guard context.coordinator.data != data else { return }
        context.coordinator.data = data
        view.document = PDFDocument(data: data)
    }
}

/// A rendered page (Markdown, diff), rendered once per content off the main thread: diagrams in a large file must not
/// stall the phone (#853).
private struct RenderedPageView: View {
    let name: String
    let data: Data
    @State private var html: String?

    var body: some View {
        Group {
            if let html {
                WebPageView(content: .html(html))
            } else {
                ProgressView()
            }
        }
        .task(id: RenderKey(name: name, data: data)) {
            let name = name, data = data
            let key = Self.cacheKey(name: name, data: data)
            if let cached = Self.cache.object(forKey: key) {
                html = cached as String
                return
            }
            html = nil
            let work = Task.detached(priority: .userInitiated) {
                FilePreviewContent.renderedHTML(name: name, data: data)
            }
            // SwiftUI cancels this task when the content changes; the detached render is cancelled with it, and its
            // late result is never shown over the newer file's.
            let page = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled else { return }
            let shown = page ?? PreviewHTML.forPhoneScreen(PreviewHTML.page(title: name, bodyClass: "markdown", body: ""))
            Self.cache.setObject(shown as NSString, forKey: key)
            html = shown
        }
    }

    /// Rendered pages by file name and content hash (a few, for going back and forth between files).
    private static let cache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 8
        return cache
    }()

    private static func cacheKey(name: String, data: Data) -> NSString {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return "\(name)\u{0}\(digest)" as NSString
    }

    private struct RenderKey: Hashable {
        var name: String
        var data: Data
    }
}
