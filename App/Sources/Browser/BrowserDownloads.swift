import AppKit
import WebKit
import CmdsCore

/// Downloads of browser panes (#235): into ~/Downloads under a name not taken yet (`BrowserDownloadName`), reported in
/// the pane's banner. WebKit quarantines the file itself (`com.apple.quarantine`, so Gatekeeper checks what is opened
/// from it). Kept here, not in the pane, so a download goes on when its pane closes.
@MainActor
final class BrowserDownloads: NSObject, WKDownloadDelegate {
    static let shared = BrowserDownloads()

    private final class Item {
        let download: WKDownload
        weak var pane: BrowserPane?
        var destination: URL?
        var name = ""

        init(download: WKDownload, pane: BrowserPane?) {
            self.download = download
            self.pane = pane
        }
    }

    private var items: [ObjectIdentifier: Item] = [:]

    /// Downloads still running: the quit question counts them (#919).
    var unfinishedCount: Int { items.count }

    func start(_ download: WKDownload, for pane: BrowserPane?) {
        download.delegate = self
        items[ObjectIdentifier(download)] = Item(download: download, pane: pane)
    }

    static var folder: URL {
        #if DEBUG
        // Tests: downloads of a test instance stay out of the person's Downloads folder.
        if let path = ProcessInfo.processInfo.environment["CMDS_DEBUG_DOWNLOADS_DIR"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping @MainActor (URL?) -> Void) {
        guard let item = items[ObjectIdentifier(download)] else { return completionHandler(nil) }
        let folder = Self.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = BrowserDownloadName.unique(BrowserDownloadName.sanitized(suggestedFilename), in: folder) {
            FileManager.default.fileExists(atPath: $0.path)
        }
        item.destination = destination
        item.name = destination.lastPathComponent
        item.pane?.noteConsole(.download, level: .info, "started: \(destination.path)", url: response.url)
        // The notice's Cancel (labelled: an unlabeled trailing closure would go to its last closure, onDismiss, #625).
        item.pane?.showNotice(.downloading(name: item.name), onCancel: { [weak self, weak download, weak item] in
            guard let download else { return }
            item?.pane?.noteConsole(.download, level: .info, "cancelled: \(destination.path)", url: download.originalRequest?.url)
            // The part already written is no use: removed once WebKit has stopped writing it.
            download.cancel { _ in try? FileManager.default.removeItem(at: destination) }
            self?.items[ObjectIdentifier(download)] = nil
        })
        completionHandler(destination)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let item = items.removeValue(forKey: ObjectIdentifier(download)), let destination = item.destination else {
            return
        }
        // Bounces the Downloads stack in the Dock, as Safari's downloads do.
        DistributedNotificationCenter.default().post(name: Notification.Name("com.apple.DownloadFileFinished"),
                                                     object: destination.path)
        item.pane?.showNotice(.finished(name: item.name, file: destination))
        item.pane?.noteConsole(.download, level: .info, "finished: \(destination.path)", url: download.originalRequest?.url)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let item = items.removeValue(forKey: ObjectIdentifier(download)) else { return }
        if (error as NSError).code == NSURLErrorCancelled {
            item.pane?.noteConsole(.download, level: .info, "cancelled: \(item.destination?.path ?? item.name)", url: download.originalRequest?.url)
            item.pane?.showNotice(nil)
            return
        }
        let name = item.name.isEmpty ? (download.originalRequest?.url?.lastPathComponent ?? "") : item.name
        item.pane?.showNotice(.failed(name: name, reason: error.localizedDescription))
        item.pane?.noteConsole(.download, level: .error, "failed: \(name): \(error.localizedDescription)", url: download.originalRequest?.url)
    }
}
