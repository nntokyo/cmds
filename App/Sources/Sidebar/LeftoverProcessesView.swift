import AppKit
import Combine
import CmdsCore

/// Sidebar footer row "3 leftover processes · 1.2 GB" (#193): processes started from cmds terminals whose pane or
/// workspace was closed. Hidden when there are none; a click opens `LeftoverProcessesController` in a popover.
@MainActor
enum LeftoverIndicator {
    static func makeButton() -> NSButton {
        let button = NSButton(title: "", target: Opener.shared, action: #selector(Opener.open(_:)))
        button.isBordered = false
        button.bezelStyle = .inline
        button.contentTintColor = .systemOrange
        applyTextSize(to: button)
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.lineBreakMode = .byTruncatingTail
        // Cut when the sidebar is narrow, never a reason for its width (`NextScheduleIndicator`).
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.isHidden = true
        button.toolTip = String(localized: "Processes started from cmds terminals that still run after their pane or workspace was closed. Click to see and stop them.")
        return button
    }

    static func applyTextSize(to button: NSButton) {
        button.font = .systemFont(ofSize: SidebarTextSize.size(10), weight: .medium)
        button.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: SidebarTextSize.size(10), weight: .medium))
    }

    /// `3 leftover processes · 1.2 GB`.
    static func title(_ list: ProcessList) -> String {
        String(localized: "\(list.total) leftover processes · \(ResourceFormat.bytes(list.totalMemoryBytes))",
               comment: "sidebar footer: processes whose pane was closed, and their memory")
    }

    static func apply(_ list: ProcessList, to button: NSButton) {
        if button.isHidden != (list.total == 0) { button.isHidden = list.total == 0 }
        guard list.total > 0 else { return }
        let title = title(list)
        if button.title != title { button.title = title }
    }

    @MainActor final class Opener: NSObject {
        static let shared = Opener()
        private var popover: NSPopover?

        @objc func open(_ sender: Any?) {
            if let popover, popover.isShown {
                popover.performClose(sender)
                return
            }
            guard let button = sender as? NSView else { return }
            let popover = NSPopover()
            popover.behavior = .transient
            popover.contentViewController = LeftoverProcessesController(controller: AppController.shared)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
            self.popover = popover
        }

        #if DEBUG
        /// `debug.leftover`: `press` clicks the row in the footer. `built`: how often the list was built since the popover was made.
        func debugState(press: Bool, stop: Int?, in window: NSWindow?) -> JSONValue {
            var pressed = false
            if press {
                var views = window?.contentView.map { [$0] } ?? []
                while let view = views.popLast() {
                    if let button = view as? NSButton, button.target === self {
                        // The footer of a covered window is not kept up to date.
                        LeftoverIndicator.apply(AppController.shared.leftoverProcesses(), to: button)
                        guard !button.isHidden else { break }
                        button.performClick(nil)
                        popover?.animates = false // a covered window does not end the animation
                        pressed = true
                        break
                    }
                    views += view.subviews
                }
            }
            let list = popover?.contentViewController as? LeftoverProcessesController
            if let stop { list?.debugStop(pid: stop) }
            return .object(["pressed": .bool(pressed), "window": .bool(window?.isVisible == true), "shown": .bool(popover?.isShown == true), "follows": .bool(list?.debugFollows == true), "built": .number(Double(list?.debugBuilt ?? 0)), "rows": .array(list?.debugRows ?? []), "png_base64": list?.debugPNG.map { .string($0) } ?? .null])
        }
        #endif
    }
}

/// The leftover processes with a Stop button each (SIGTERM; Force Stop, once the process is seen to go on, sends SIGKILL). Follows the scans only while it is on screen:
/// the closed popover stays in memory until the next one opens (#1155).
@MainActor
final class LeftoverProcessesController: NSViewController {
    private let controller: AppController
    private let stack = NSStackView()
    private let summary = NSTextField(labelWithString: "")
    private var subscription: AnyCancellable?
    /// Nil until the popover is opened.
    private var rows: LeftoverRows?
    /// What each row was built from, and its memory column: most scans change only these numbers.
    private var shown: [(key: String, memory: NSTextField)] = []
    var debugFollows: Bool { subscription != nil }
    private(set) var debugBuilt = 0
    #if DEBUG
    /// Each row's Stop button as it is on the screen.
    var debugRows: [JSONValue] {
        stack.layoutSubtreeIfNeeded()
        return stack.arrangedSubviews.compactMap { line in
            guard let stop = (line as? NSStackView)?.arrangedSubviews.last as? NSButton, let window = stop.window else { return nil }
            let frame = window.convertToScreen(stop.convert(stop.bounds, to: nil))
            return .object(["pid": .number(Double(stop.tag)), "title": .string(stop.title), "enabled": .bool(stop.isEnabled), "y": .number(frame.midY), "height": .number(line.frame.height), "x": .number(frame.minX), "width": .number(frame.width)])
        }
    }
    /// A double click on the Stop button of `pid`.
    func debugStop(pid: Int) {
        let button = stack.arrangedSubviews.compactMap { ($0 as? NSStackView)?.arrangedSubviews.last as? NSButton }.first { $0.tag == pid }
        button?.performClick(nil)
        button?.performClick(nil)
    }
    var debugPNG: String? {
        guard isViewLoaded, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: image)
        return image.representation(using: .png, properties: [:])?.base64EncodedString()
    }
    #endif

    init(controller: AppController) {
        self.controller = controller
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let title = NSTextField(labelWithString: String(localized: "Leftover Processes"))
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let note = NSTextField(wrappingLabelWithString: String(localized: "Started from cmds terminals whose pane or workspace was closed (dev servers, test runners, browser drivers…). They still use memory. Stop sends SIGTERM; if one keeps running, Force Stop sends SIGKILL."))
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 380
        summary.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        summary.textColor = .secondaryLabelColor
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        let content = NSStackView(views: [title, note, stack, summary])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 10
        content.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        content.widthAnchor.constraint(equalToConstant: 420).isActive = true
        view = content
        reload()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        reload()
        subscription = controller.usageChanges.sink { [weak self] in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        subscription = nil
    }

    private func reload() {
        let list = controller.leftoverProcesses()
        var rows = self.rows ?? LeftoverRows(list.processes)
        let scanned = controller.scannedProcesses
        rows.update(list.processes, scan: controller.processScans, now: ProcessInfo.processInfo.systemUptime) { pid, started in
            scanned.contains { $0.pid == pid && Double($0.startMicroseconds) / 1_000_000 == started }
        }
        self.rows = rows
        summary.stringValue = list.total == 0
            ? String(localized: "No leftover processes.")
            : LeftoverIndicator.title(list) + (rows.leavesOut(of: list.total) ? " · " + String(localized: "see cmds top --leftover") : "")
        var built = false
        for (index, row) in rows.rows.enumerated() {
            let process = row.process
            let key = "\(process.pid)|\(process.started)|\(process.name)|\(process.command ?? "")|\(process.pane ?? process.workspace)|\(row.force)|\(row.canStop)|\(row.ended)|\(row.inUse)"
            if index < shown.count, shown[index].key == key {
                let text = ResourceFormat.bytes(process.memoryBytes)
                if !row.ended, !row.inUse, shown[index].memory.stringValue != text { shown[index].memory.stringValue = text }
                continue
            }
            built = true
            let (view, memory) = self.row(row)
            if index < shown.count {
                stack.removeView(stack.arrangedSubviews[index])
                stack.insertArrangedSubview(view, at: index)
                shown[index] = (key, memory)
            } else {
                stack.addArrangedSubview(view)
                shown.append((key, memory))
            }
        }
        if built { debugBuilt += 1 }
    }

    private func row(_ row: LeftoverRows.Row) -> (view: NSView, memory: NSTextField) {
        let process = row.process
        let name = NSTextField(labelWithString: process.name)
        name.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        let detail = NSTextField(labelWithString: [process.command ?? process.name, "pid \(process.pid) · \(process.pane ?? process.workspace)"]
            .joined(separator: "\n"))
        detail.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingMiddle
        detail.maximumNumberOfLines = 2
        detail.toolTip = process.command
        let text = NSStackView(views: [name, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let state = row.ended ? String(localized: "Ended", comment: "a leftover process that no longer runs")
            : row.inUse ? String(localized: "In Use", comment: "a process that was left over; its pane or workspace is open again") : nil
        let memory = NSTextField(labelWithString: state ?? ResourceFormat.bytes(process.memoryBytes))
        memory.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let stop = NSButton(title: row.force ? String(localized: "Force Stop") : String(localized: "Stop"),
                            target: self, action: #selector(stop(_:)))
        stop.bezelStyle = .rounded
        stop.controlSize = .small
        stop.tag = Int(process.pid)
        stop.identifier = NSUserInterfaceItemIdentifier(String(process.started))
        stop.isEnabled = row.canStop
        if state != nil { for label in [name, memory] { label.textColor = .secondaryLabelColor } }
        let line = NSStackView(views: [text, memory, stop])
        line.orientation = .horizontal
        line.distribution = .fill // Stop at the right edge, whatever the memory column says
        text.setHuggingPriority(.init(1), for: .horizontal)
        line.alignment = .centerY
        line.spacing = 10
        line.widthAnchor.constraint(equalToConstant: 388).isActive = true
        return (line, memory)
    }

    @objc private func stop(_ sender: NSButton) {
        let pid = Int32(sender.tag)
        guard let started = sender.identifier.flatMap({ Double($0.rawValue) }) else { return }
        let force = rows?.rows.first { $0.process.pid == pid && $0.process.started == started }?.force == true
        do {
            try controller.killProcess(ProcessKillRequest(pid: pid, force: force, started: started))
            rows?.signalled(pid: pid, started: started, scan: controller.processScans, now: ProcessInfo.processInfo.systemUptime)
            sender.isEnabled = false
        } catch {
            let alert = NSAlert()
            alert.messageText = String(localized: "Could not stop the process")
            alert.informativeText = (error as? RPCError)?.message ?? "\(error)"
            alert.runModal()
        }
    }
}
