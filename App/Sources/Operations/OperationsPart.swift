import AppKit
import CmdsCore
import Combine
import SwiftUI

/// Operations mode (#1482, #1488): the switch “Development | Operations” in the title bar and the view it lays over the
/// panes. Nothing of it exists while the setting is off. The rows are read every 3 seconds, and soon after the workspaces
/// change, while the view is shown and its window seen; hidden, nothing is read.
@MainActor
final class OperationsPart: NSObject {
    static let refreshInterval: TimeInterval = 3

    private unowned let controller: AppController
    private unowned let content: WorkspaceContentViewController
    private weak var window: NSWindow?
    private let model = OperationsModel()
    private var cover: OperationsCover?
    private var accessory: NSTitlebarAccessoryViewController?
    private let control = NSSegmentedControl()
    private var timer: Timer?
    private var refreshPending = false
    private var readingSince = Date()
    private var subscription: AnyCancellable?
    /// The switch came or went: the title has more or less room.
    var onSwitchChanged: (() -> Void)?

    init(controller: AppController, content: WorkspaceContentViewController, window: NSWindow) {
        self.controller = controller
        self.content = content
        self.window = window
        super.init()
        controller.onOperationsShown = { [weak self] in self?.shownChanged() }
        controller.onOperationsEnabled = { [weak self] in self?.enabledChanged() }
        enabledChanged()
    }

    /// What the switch takes of the title bar.
    var width: CGFloat { accessory == nil ? 0 : control.fittingSize.width + 8 }

    /// Words, or two icons in a narrow window.
    func fit(windowWidth: CGFloat) {
        guard accessory != nil else { return }
        let words = windowWidth >= OperationsList.switchWordsFrom
        guard words == (control.image(forSegment: 0) != nil) else { return }
        fill(words: words)
    }

    private func fill(words: Bool) {
        let parts = [(Self.development, "terminal"), (Self.operations, "list.bullet.rectangle")]
        control.segmentCount = parts.count
        for (index, part) in parts.enumerated() {
            let image = words ? nil : NSImage(systemSymbolName: part.1, accessibilityDescription: part.0)
            control.setImage(image, forSegment: index)
            control.setLabel(words ? part.0 : "", forSegment: index)
            control.setToolTip(part.0, forSegment: index)
        }
        control.selectedSegment = controller.operationsShown ? 1 : 0
        control.setFrameSize(control.fittingSize)
        accessory?.view.setFrameSize(NSSize(width: width, height: accessory?.view.frame.height ?? 28))
    }

    static var development: String { String(localized: "Development", comment: "Switch and View menu: the panes (#1488)") }
    static var operations: String { String(localized: "Operations", comment: "Switch and View menu: the operations view (#1488)") }

    private func enabledChanged() {
        let on = AppController.operationsEnabled
        guard on != (accessory != nil), let window else { return }
        if on {
            control.trackingMode = .selectOne
            control.controlSize = .small
            control.target = self
            control.action = #selector(switched)
            control.setAccessibilityLabel(String(localized: "View", comment: "VoiceOver: the switch between development and operations"))
            let holder = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 28))
            control.translatesAutoresizingMaskIntoConstraints = false
            holder.addSubview(control)
            NSLayoutConstraint.activate([control.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
                                         control.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -8)])
            let accessory = NSTitlebarAccessoryViewController()
            accessory.view = holder
            accessory.layoutAttribute = .trailing
            self.accessory = accessory
            fill(words: window.frame.width >= OperationsList.switchWordsFrom)
            window.addTitlebarAccessoryViewController(accessory)
        } else {
            accessory?.removeFromParent()
            accessory = nil
        }
        MainMenu.showOperationsItems(on)
        onSwitchChanged?()
    }

    @objc private func switched() { controller.setOperationsShown(control.selectedSegment == 1) }

    private func shownChanged() {
        control.selectedSegment = controller.operationsShown ? 1 : 0
        if controller.operationsShown {
            let cover = OperationsCover(rootView: OperationsView(model: model) { [weak self] in self?.go(to: $0) })
            cover.sizingOptions = []
            self.cover = cover
            readingSince = Date()
            content.cover(with: cover)
            window?.makeFirstResponder(cover)
            subscription = controller.changes.sink { [weak self] change in
                switch change {
                case .workspaces, .workspace: self?.readSoon()
                case .pane, .notification: break
                }
            }
        } else {
            subscription = nil
            content.cover(with: nil)
            cover = nil
            model.shown = nil
            controller.operationsLeft()
        }
        seenChanged()
    }

    /// The window was covered or is seen again, or the view was shown or hidden.
    func seenChanged() {
        #if DEBUG
        let seen = controller.operationsShown && (window?.isSeen == true || debugSeen)
        #else
        let seen = controller.operationsShown && window?.isSeen == true
        #endif
        if seen, timer == nil {
            // Not looked at meanwhile: what is there now may be older than this.
            if let shown = model.shown, Date().timeIntervalSince(shown.at) > Self.refreshInterval * 2 { readingSince = Date() }
            read()
            let timer = Timer(timeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.read(onTimer: true) }
            }
            timer.tolerance = 0.3
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else if !seen {
            timer?.invalidate()
            timer = nil
        }
    }

    private func readSoon() {
        guard timer != nil, !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            refreshPending = false
            if timer != nil { read() }
        }
    }

    private func read(onTimer: Bool = false) {
        guard controller.operationsShown else { return }
        let now = Date()
        model.show(OperationsList.read(controller, readingSince: readingSince, mayShare: onTimer), at: now)
    }

    private func go(to pane: String) {
        do { try controller.goToPanes { try controller.focusPane(id: pane) } } catch {
            NSSound.beep()
            read()
        }
    }

    #if DEBUG
    /// Tests only: as if the window were seen (a test instance stays behind the others).
    var debugSeen = false { didSet { seenChanged() } }
    /// Tests only (`debug.operations`).
    var debugState: [String: JSONValue] {
        func text(_ rows: [OperationsList.Row]) -> JSONValue {
            .array(rows.map { .string("\($0.pane ?? "-") | \($0.title) | \($0.status.text(now: Date())) | \($0.detail ?? "")") })
        }
        return ["shown": .bool(controller.operationsShown), "switch": .string((0..<control.segmentCount).map {
            control.label(forSegment: $0).flatMap { $0.isEmpty ? nil : $0 } ?? "icon" }.joined(separator: "|")),
            "switchShown": .bool(accessory != nil), "reads": .bool(timer != nil),
            "stopped": text(model.shown?.list.stopped ?? []), "underWay": text(model.shown?.list.underWay ?? []),
            "keys": .string(window?.firstResponder.map { String(describing: type(of: $0)) } ?? "")]
    }
    #endif
}

/// Takes the keyboard while it is shown: no key goes to a pane behind it.
final class OperationsCover: NSHostingView<OperationsView> {
    override var acceptsFirstResponder: Bool { true }

    /// Also where it draws nothing: the panes may be unhidden behind it (`PageBehindCover`).
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) ?? (!isHidden && frame.contains(point) ? self : nil)
    }

    /// Takes drops to refuse them: AppKit would offer one to a view behind that is registered for it, as a page is.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        registerForDraggedTypes([.fileURL, .URL, .string, .html, .png, .tiff])
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { [] }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { false }
}

extension OperationsList {
    /// From this window width the switch has words.
    static let switchWordsFrom: CGFloat = 1000

    @MainActor
    static func read(_ controller: AppController, readingSince: Date, mayShare: Bool) -> OperationsList {
        let members = controller.teamBoard.info(all: false, group: nil, caller: nil, forAgent: false, keepsTimer: false, mayShare: mayShare).members
        let agents = members.map { member -> Agent in
            let pane = member.state == .error ? controller.pane(id: member.pane) : nil
            return Agent(member, busy: pane?.agentActivity == .busy, recovers: pane.map(controller.recovery.willAnswer) ?? false)
        }
        let runs = controller.scheduleRunner.active.map {
            ScheduleRunning(id: $0.record.id, name: $0.record.scheduleName, pane: $0.record.pane, startedAt: $0.record.startedAt)
        }
        return OperationsList(agents: agents, instructions: controller.paneQueue.instructions(), schedules: runs, readingSince: readingSince)
    }
}

extension AppController {
    static var operationsEnabled: Bool { AppSettings.shared.defaults.bool(forKey: OperationsList.enabledKey) }

    /// Settings › Agents › Operations mode: the switch comes, or goes and the panes are back.
    func setOperationsEnabled(_ on: Bool) {
        AppSettings.shared.defaults.set(on, forKey: OperationsList.enabledKey)
        if !on { setOperationsShown(false) }
        onOperationsEnabled?()
    }

    /// Shows the operations view over the panes, or the panes again. Only the app and its person call it.
    func setOperationsShown(_ shown: Bool) {
        guard shown != operationsShown, !shown || Self.operationsEnabled else { return }
        operationsShown = shown
        onOperationsShown?()
    }

    /// What a person does to go to a pane or a workspace: `work`, then the panes are shown again (after it, so that the
    /// pane that had the focus before does not count as seen). Programs do not come here: they change the focus behind
    /// the operations view.
    func goToPanes<T>(_ work: () throws -> T) rethrows -> T {
        let result = try work()
        setOperationsShown(false)
        return result
    }

    /// The panes are on show again: the focused one gets the keyboard and counts as seen.
    func operationsLeft() {
        focusSelectedPaneView()
        if isWindowKey, let pane = focusedPane { attentionSeen(pane) }
    }
}
