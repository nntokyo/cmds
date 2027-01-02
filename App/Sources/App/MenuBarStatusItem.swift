import AppKit
import Combine
import CmdsCore

/// The menu bar item (#95), drawn rather than written: the cmds glyph with an orange badge (workspaces that need the
/// user, orange in the sidebar) and a blue badge circled by an arc while agents work, which turns while the menu is
/// open (#1236). Its menu shows ring charts for CPU, memory, the agents' account limits and their context windows, then
/// every workspace with an agent and a mark for what it
/// is doing (and, when it needs the user, since when); choosing one (or ⌘1…⌘9) opens the reply panel on it
/// (`MenuBarReplyPanel`, #213), or with ⌥ (or that setting off) brings cmds forward on it. A red dot on the icon warns
/// of a limit at 95 % or critical memory pressure (#105). Settings › Menu Bar chooses what shows.
@MainActor
final class MenuBarStatusItem: NSObject, NSMenuDelegate {
    /// The app's item (`debug.menubar_reply`).
    private(set) static weak var shared: MenuBarStatusItem?
    private let controller: AppController
    private let showWorkspace: (String?, String?) -> Void
    private var item: NSStatusItem?
    private var subscription: AnyCancellable?
    private var usageSubscription: AnyCancellable?
    private let dashboard = MenuBarDashboardView()
    private lazy var dashboardItem: NSMenuItem = {
        let item = NSMenuItem()
        item.view = dashboard
        return item
    }()
    private(set) var menuIsOpen = false
    /// The menu is about to open (`AppDelegate`: the metadata scan catches up, #1158).
    static let menuWillOpen = Notification.Name("cmds.menuBarMenuWillOpen")
    private var appliedCounts: Counts?
    /// One timer (#1157) turns the spinners (status bar badge, working workspaces in the menu) while agents work and the
    /// menu is open, and pulses the assistant's dot while it listens. Nothing moves otherwise, so there is no timer.
    private var animator: Timer?
    /// Agents work and may be shown moving; the arc turns only while the menu is open too (`turning`).
    private var spinning = false
    private var pulsing = false
    /// The spinner's frame, 0..<`steps`.
    private var spinnerStep = 0
    private var phase: Double { Double(spinnerStep) / Double(Self.steps) }
    private var workingMenuItems: [NSMenuItem] = []
    /// State of each workspace item in the open menu, to redraw its mark when it is highlighted.
    private var itemStates: [ObjectIdentifier: MenuBarSummary.State] = [:]
    private weak var highlightedItem: NSMenuItem?

    /// What the status bar image shows; it is redrawn only when this changes (or the spinner turns).
    private struct Counts: Equatable {
        var needingUser: Int
        var working: Int
        /// Why the red warning dot shows, nil when it does not.
        var warning: String?
        /// The voice assistant (#243): nil off, else whether it is paused.
        var assistantPaused: Bool?
    }
    /// The pulse's frame, 0..<`pulseSteps`.
    private var pulseStep = 0

    /// One spinner turn takes this long, in `steps` frames; one pulse of the assistant's dot `pulseSteps` frames.
    private static let turn: TimeInterval = 1.2
    private static let steps = 8
    private static let pulseSteps = 16
    /// A frame's time while the menu is open, or the assistant's dot pulses with cmds in front; pulsing behind other
    /// apps, every other frame is skipped (#1157: the same speed, about 3 instead of 7 redraws a second).
    private static let frame: TimeInterval = turn / Double(steps)
    private static let backgroundFrameSkip = 2

    /// What the status bar picture shows (#1157): the frames are drawn again only when this changes.
    private struct Picture: Hashable {
        var needingUser: Int
        var working: Int
        var warning: Bool
        var assistantPaused: Bool?
    }
    /// A frame: the spinner's and the pulse's step.
    private struct FrameKey: Hashable {
        var spinner: Int
        var pulse: Int
    }
    /// A frame drawn for one destination: the menu bar of each display may be light or dark and 1× or 2× on its own.
    private struct BitmapKey: Hashable {
        var picture: Picture
        var frame: FrameKey
        var appearance: NSAppearance.Name
        var scale: CGFloat
        var colorSpace: String
    }
    private var framePicture: Picture?
    /// The button's image per frame (#1157): a drawing handler that draws the cached bitmap for where it is drawn, so the
    /// same image object is shown again for the same frame.
    private var frames: [FrameKey: NSImage] = [:]
    private var bitmaps: [BitmapKey: NSBitmapImageRep] = [:]
    /// The pace of the running timer.
    private var animatorPace = Pace(interval: 0, stride: 1)

    /// How often the animation moves on, and by how many steps.
    private struct Pace: Equatable {
        var interval: TimeInterval
        var stride: Int
    }

    /// `showWorkspace` brings the main window forward, on a workspace if one is given, at a pane if one is given (else
    /// at the workspace's pane that waits).
    init(controller: AppController, showWorkspace: @escaping (String?, String?) -> Void) {
        self.controller = controller
        self.showWorkspace = showWorkspace
        super.init()
    }

    func start() {
        Self.shared = self
        subscription = controller.changes.sink { [weak self] _ in self?.update() }
        usageSubscription = controller.usageChanges.sink { [weak self] in
            guard let self else { return }
            PerfProbe.measure("usage.menuBar") {
                self.update()  // the warning dot follows limits and memory pressure
                if self.menuIsOpen { self.updateDashboard() }
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: AppSettings.didChange, object: nil)
        if #available(macOS 26.0, *) {
            NotificationCenter.default.addObserver(self, selector: #selector(assistantChanged), name: AssistantController.didChange,
                                                   object: nil)
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(motionPreferenceChanged),
                                                          name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                                          object: nil)
        // Nobody sees the menu bar while the displays sleep or another user is active (#638).
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(visibilityChanged(_:)), name: name,
                                                              object: nil)
        }
        // A lock without the displays sleeping, and the screen saver, are only told this way.
        for name in [Self.screenLocked, Self.screenUnlocked, Self.saverStarted, Self.saverStopped] {
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(visibilityChanged(_:)), name: name,
                                                                object: nil)
        }
        screensAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0  // launched with the displays off
        // Fewer frames of the assistant's pulse while cmds is behind other apps (#1157); new system colours draw the
        // frames again.
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(activeChanged), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(systemColorsChanged),
                                               name: NSColor.systemColorsDidChangeNotification, object: nil)
        settingsChanged()
    }

    /// Shows or removes the item; also when the animation setting changed.
    @objc private func settingsChanged() {
        if AppSettings.shared.showInMenuBar, item == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            let menu = NSMenu()
            menu.delegate = self
            item.menu = menu
            self.item = item
        } else if !AppSettings.shared.showInMenuBar, let item {
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
            invalidateFrames()
        }
        appliedCounts = nil
        update()
        if item == nil { updateAnimation(working: false, assistantPaused: nil) }
    }

    @objc private func activeChanged() { scheduleAnimator() }

    /// New system colours: the frames are drawn again.
    @objc private func systemColorsChanged() {
        invalidateFrames()
        drawStatusImage()
    }

    private func invalidateFrames() {
        frames = [:]
        bitmaps = [:]
        framePicture = nil
    }

    @objc private func assistantChanged() { update() }

    /// The assistant's state for the icon: nil off (or below macOS 26), else whether it is paused.
    private var assistantPaused: Bool? {
        guard #available(macOS 26.0, *), let assistant = AssistantController.shared, assistant.isOn else { return nil }
        return assistant.isPaused
    }

    /// The displays sleep (the screen locks after it, or not) / another user's session is in front (#638).
    private var screensAsleep = false
    private var sessionInactive = false
    private var screenLocked = false
    private var saverRunning = false
    private static let screenLocked = Notification.Name("com.apple.screenIsLocked")
    private static let screenUnlocked = Notification.Name("com.apple.screenIsUnlocked")
    private static let saverStarted = Notification.Name("com.apple.screensaver.didstart")
    private static let saverStopped = Notification.Name("com.apple.screensaver.didstop")
    /// The menu bar cannot be seen: the spinner and the assistant's pulse stop (they redrew about ten times a second
    /// for nobody, often for hours while agents work unattended) and the icon is redrawn once when it can again.
    private var unseen: Bool { screensAsleep || sessionInactive || screenLocked || saverRunning }

    @objc private func visibilityChanged(_ notification: Notification) {
        switch notification.name {
        case NSWorkspace.screensDidSleepNotification: screensAsleep = true
        case NSWorkspace.screensDidWakeNotification: screensAsleep = false
        case NSWorkspace.sessionDidResignActiveNotification: sessionInactive = true
        case NSWorkspace.sessionDidBecomeActiveNotification:
            sessionInactive = false
            // The displays may have woken for another user meanwhile (that wake is not told to this session).
            screensAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        case Self.screenLocked: screenLocked = true
        case Self.screenUnlocked: screenLocked = false
        case Self.saverStarted: saverRunning = true
        case Self.saverStopped: saverRunning = false
        default: return
        }
        appliedCounts = nil
        update()
    }

    @objc private func motionPreferenceChanged() {
        appliedCounts = nil
        update()
    }

    private var summary: MenuBarSummary { AgentOverview.summary(controller) }

    private func update() {
        guard let button = item?.button else { return }
        let summary = summary
        let settings = AppSettings.shared
        let counts = Counts(needingUser: summary.needingUserCount,
                            working: settings.menuBar(.workingBadge) ? summary.workingCount : 0,
                            warning: settings.menuBar(.warningDot) ? AgentOverview.warning(controller) : nil,
                            assistantPaused: assistantPaused)
        updateAnimation(working: counts.working > 0, assistantPaused: counts.assistantPaused)
        guard counts != appliedCounts else { return }
        appliedCounts = counts
        drawStatusImage()
        let description = Self.description(counts)
        button.setAccessibilityLabel(description)
        button.toolTip = description
    }

    /// Shows the frame for the counts and the spinner's and pulse's step (#1157); the button gets a new image only when
    /// the frame changes.
    private func drawStatusImage() {
        guard let button = item?.button, let counts = appliedCounts else { return }
        let picture = Picture(needingUser: counts.needingUser, working: counts.working, warning: counts.warning != nil,
                              assistantPaused: counts.assistantPaused)
        if picture != framePicture {
            invalidateFrames()
            framePicture = picture
        }
        let key = FrameKey(spinner: counts.working > 0 ? spinnerStep : 0,
                           pulse: counts.assistantPaused == false ? pulseStep : 0)
        let image = frames[key] ?? frameImage(picture, key)
        frames[key] = image
        if button.image !== image { button.image = image }
    }

    /// The frame's image: wherever it is drawn (the status item, its copies in the other displays' menu bars) it draws
    /// the bitmap made for that appearance, scale and colour space, drawn once and reused.
    private func frameImage(_ picture: Picture, _ key: FrameKey) -> NSImage {
        let size = MenuBarIcon.statusSize(needingUser: picture.needingUser, working: picture.working)
        return NSImage(size: size, flipped: false) { [weak self] rect in
            // The bitmap cache is the main thread's: drawn elsewhere (AppKit does not promise the main thread for
            // image drawing), the frame is drawn directly.
            if Thread.isMainThread, let bitmap = self?.bitmap(picture, key) {
                bitmap.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            } else {
                MenuBarIcon.drawStatus(needingUser: picture.needingUser, working: picture.working,
                                       phase: Double(key.spinner) / Double(Self.steps), warning: picture.warning,
                                       assistant: Self.assistant(picture, key))
            }
            return true
        }
    }

    private func bitmap(_ picture: Picture, _ key: FrameKey) -> NSBitmapImageRep? {
        let appearance = NSAppearance.currentDrawing()
        let context = NSGraphicsContext.current?.cgContext
        let transform = context?.userSpaceToDeviceSpaceTransform ?? .identity
        let scale = max(1, (hypot(transform.a, transform.b) * 4).rounded() / 4)
        let space = context?.colorSpace.flatMap { NSColorSpace(cgColorSpace: $0) } ?? .sRGB
        let bitmapKey = BitmapKey(picture: picture, frame: key, appearance: appearance.name, scale: scale,
                                  colorSpace: (space.cgColorSpace?.name as String?) ?? space.localizedName ?? "")
        if let bitmap = bitmaps[bitmapKey] { return bitmap }
        guard let bitmap = MenuBarIcon.statusBitmap(needingUser: picture.needingUser, working: picture.working,
                                                    phase: Double(key.spinner) / Double(Self.steps), warning: picture.warning,
                                                    assistant: Self.assistant(picture, key), appearance: appearance,
                                                    scale: scale, colorSpace: space) else { return nil }
        if bitmaps.count >= 256 { bitmaps = [:] }  // a bound; a picture has at most 8 × 16 frames per destination
        bitmaps[bitmapKey] = bitmap
        return bitmap
    }

    private static func assistant(_ picture: Picture, _ key: FrameKey) -> (alpha: CGFloat, paused: Bool)? {
        picture.assistantPaused.map { paused in (alpha: assistantAlpha(paused: paused, step: key.pulse), paused: paused) }
    }

    /// The assistant dot's opacity: steady while paused, else pulsing gently with the pulse's frame.
    private static func assistantAlpha(paused: Bool, step: Int) -> CGFloat {
        paused ? 0.8 : 0.65 + 0.35 * CGFloat(sin(Double(step) / Double(pulseSteps) * 2 * .pi) + 1) / 2
    }

    /// Lets the spinner turn (while the menu is open) while agents work, and pulses the assistant's dot while it listens,
    /// unless the user turned the animation off (Settings › Menu Bar) or asked for reduced motion, or nobody can see the
    /// menu bar.
    private func updateAnimation(working: Bool, assistantPaused: Bool?) {
        let animate = item != nil && AppSettings.shared.menuBar(.animation)
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && !unseen
        spinning = animate && working
        let pulse = animate && assistantPaused == false
        if !pulse, pulsing { pulseStep = 0 }
        pulsing = pulse
        scheduleAnimator()
    }

    /// The menu is open, or a test says so.
    private var showsMenu: Bool {
        #if DEBUG
        if let debugPace { return debugPace == .menu }
        #endif
        return menuIsOpen
    }

    /// The arc and the menu's marks turn. With the menu closed the arc stands still (#1236): each new image makes AppKit
    /// draw the whole button again for its copies (`_updateReplicant:`), which no cache of ours saves; one step a second
    /// (#1221) was still most of what the app did while agents worked.
    private var turning: Bool { spinning && showsMenu }

    /// The spinner's own speed with the menu open (its marks turn with it); the assistant's pulse keeps its speed, in
    /// fewer frames behind other apps (#1157).
    private var wantedPace: Pace {
        var front = NSApp.isActive
        #if DEBUG
        if let debugPace { front = debugPace != .back }
        #endif
        let open = showsMenu
        let stride = open || front ? 1 : Self.backgroundFrameSkip
        return Pace(interval: Self.frame * Double(stride), stride: stride)
    }
    #if DEBUG
    /// `debug.menubar_animation` `front` / `back` / `menu` (#1157, #1236): the pace as with cmds in front, behind, or
    /// the menu open, without activating the test instance; `auto` follows the app again.
    private enum DebugPace: String { case front, back, menu }
    private var debugPace: DebugPace?
    #endif

    private func scheduleAnimator() {
        guard turning || pulsing else {
            animator?.invalidate()
            animator = nil
            return
        }
        let pace = wantedPace
        if animator != nil, pace == animatorPace { return }
        animator?.invalidate()
        animatorPace = pace
        let timer = Timer(timeInterval: pace.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.advanceAnimation() }
        }
        timer.tolerance = pace.interval / 10
        RunLoop.main.add(timer, forMode: .common)  // also while the menu is open
        animator = timer
    }

    private func advanceAnimation() {
        if turning { spinnerStep = (spinnerStep + animatorPace.stride) % Self.steps }
        if pulsing { pulseStep = (pulseStep + animatorPace.stride) % Self.pulseSteps }
        drawStatusImage()
        guard turning else { return }
        for item in workingMenuItems {
            item.image = MenuBarIcon.stateImage(.working, phase: phase, highlighted: item === highlightedItem)
        }
    }

    /// Tooltip and VoiceOver label.
    private static func description(_ counts: Counts) -> String {
        var text = "cmds"
        if counts.needingUser > 0 || counts.working > 0 {
            text += " — " + String(localized: "\(counts.needingUser) need input, \(counts.working) working",
                                   comment: "menu bar item: workspaces waiting for the user, and with an agent working")
        }
        if let warning = counts.warning { text += "\n⚠︎ " + warning }
        if let paused = counts.assistantPaused {
            text += "\n" + (paused ? String(localized: "Assistant paused", comment: "menu bar item tooltip")
                                    : String(localized: "Assistant listening", comment: "menu bar item tooltip"))
        }
        return text
    }

    // MARK: Menu

    /// The rings the user chose to see (Settings › Menu Bar); false when none.
    @discardableResult
    private func updateDashboard() -> Bool {
        let settings = AppSettings.shared
        let system = settings.menuBar(.systemRings)
        let limits = settings.menuBar(.limitRings) ? controller.activeAgentLimits() : []
        let contexts = settings.menuBar(.contextRings) ? AgentOverview.contexts(controller) : []
        dashboard.update(sample: controller.systemSample, agentLimits: limits, contexts: contexts, showsMachine: system)
        return system || !limits.isEmpty || !contexts.isEmpty
    }

    /// The reply panel closes: the menu may open it on another workspace.
    func menuWillOpen(_ menu: NSMenu) {
        menuIsOpen = true
        // Its figures: current now (the metadata scan may be at its quiet pace, #1158).
        NotificationCenter.default.post(name: Self.menuWillOpen, object: self)
        scheduleAnimator()
        MenuBarReplyPanel.current?.close()
    }

    func menuDidClose(_ menu: NSMenu) {
        menuIsOpen = false
        scheduleAnimator()
        workingMenuItems = []
        itemStates = [:]
        highlightedItem = nil
    }

    /// The highlighted workspace's mark turns white, the one left behind gets its colours back.
    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        let previous = highlightedItem
        highlightedItem = item
        for changed in [previous, item].compactMap({ $0 }) {
            guard let state = itemStates[ObjectIdentifier(changed)] else { continue }
            changed.image = MenuBarIcon.stateImage(state, phase: phase, highlighted: changed === item)
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if updateDashboard() {
            menu.addItem(dashboardItem)
            menu.addItem(.separator())
        }
        workingMenuItems = []
        itemStates = [:]
        highlightedItem = nil
        let sections = AppSettings.shared.menuBar(.workspaces) ? AgentOverview.sections(controller) : []
        let entries = sections.flatMap(\.entries)
        let reply = AppSettings.shared.menuBar(.replyPanel)
        var index = 0
        for section in sections {
            // Grouped (#543): the group's name; choosing it shows the group's workspaces side by side.
            if let group = section.group {
                menu.addItem(groupItem(group))
            } else if sections.count > 1 {
                let other = NSMenuItem(title: String(localized: "No Group", comment: "menu bar: header of the workspaces without a group"),
                                       action: nil, keyEquivalent: "")
                other.isEnabled = false
                menu.addItem(other)
            }
            for entry in section.entries {
                guard let workspace = controller.workspace(id: entry.id), let state = entry.state else { continue }
                let item = workspaceItem(workspace, state: state)
                if sections.count > 1 { item.indentationLevel = 1 }
                if index < 9 {  // ⌘1…⌘9 while the menu is open, in menu order
                    item.keyEquivalent = "\(index + 1)"
                    item.keyEquivalentModifierMask = .command
                }
                index += 1
                if state == .working { workingMenuItems.append(item) }
                itemStates[ObjectIdentifier(item)] = state
                menu.addItem(item)
                if reply {
                    // With ⌥ held: bring cmds forward on it, as before the reply panel.
                    let open = workspaceItem(workspace, state: state)
                    open.indentationLevel = item.indentationLevel
                    open.action = #selector(openWorkspaceInCmds(_:))
                    if #available(macOS 14.4, *) {
                        open.subtitle = String(localized: "Open in cmds", comment: "menu bar reply panel: shows the pane in the main window")
                    }
                    open.keyEquivalent = item.keyEquivalent
                    open.keyEquivalentModifierMask = item.keyEquivalentModifierMask.union(.option)
                    open.isAlternate = true
                    if state == .working { workingMenuItems.append(open) }
                    itemStates[ObjectIdentifier(open)] = state
                    menu.addItem(open)
                }
            }
        }
        if entries.isEmpty, AppSettings.shared.menuBar(.workspaces) {
            let none = NSMenuItem(title: String(localized: "No agents working", comment: "menu bar item: nothing waits or works"),
                                  action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        menu.addItem(.separator())
        addAssistantItems(to: menu)
        let open = NSMenuItem(title: String(localized: "Open cmds", comment: "menu bar item"), action: #selector(openApp), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        let settings = NSMenuItem(title: String(localized: "Menu Bar Settings…", comment: "menu bar item: opens Settings"),
                                  action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
    }

    /// A workspace group's row (#543): its name in bold; choosing it brings cmds
    /// forward with the group's workspaces side by side.
    private func groupItem(_ name: String) -> NSMenuItem {
        let item = NSMenuItem(title: name, action: #selector(showGroup(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = name
        item.attributedTitle = NSAttributedString(string: name, attributes: [.font: NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)])
        item.image = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: nil)
        item.toolTip = String(localized: "Show the group’s workspaces side by side", comment: "menu bar group row tooltip (#543)")
        return item
    }

    @objc private func showGroup(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        showWorkspace(nil, nil)
        try? controller.goToPanes { try controller.showGroup(name) }
    }

    /// The workspace name, and under it in small grey type the agent and what it does (or what it asks).
    private func workspaceItem(_ workspace: Workspace, state: MenuBarSummary.State) -> NSMenuItem {
        let item = NSMenuItem(title: workspace.displayTitle, action: #selector(openWorkspace(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = workspace.id
        item.image = MenuBarIcon.stateImage(state, phase: phase)
        let detail = AgentOverview.detail(workspace, state: state, age: true)
        // The agent and its task under the name, in the menu's own secondary line (a "\n" in the title would be cut
        // off: menus size such rows for one line, #101). Before macOS 14.4 only the name shows.
        if !detail.isEmpty, #available(macOS 14.4, *) {
            item.subtitle = Self.truncated(detail, to: 56)
        }
        return item
    }

    private static func truncated(_ text: String, to length: Int) -> String {
        text.count > length ? String(text.prefix(length - 1)) + "…" : text
    }

    /// The reply panel on the workspace (Settings › Menu Bar › Reply from the menu bar), else cmds on it.
    @objc private func openWorkspace(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        guard AppSettings.shared.menuBar(.replyPanel) else { return showWorkspace(id, nil) }
        // After the menu has closed, so the panel takes the keyboard.
        DispatchQueue.main.async { [weak self] in self?.presentReply(workspaceID: id) }
    }

    @objc private func openWorkspaceInCmds(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        showWorkspace(id, nil)
    }

    /// The reply panel on `workspaceID`, under the item. `takeKeyboard` false: tests (it must not take the keyboard).
    @discardableResult
    func presentReply(workspaceID: String, takeKeyboard: Bool = true) -> MenuBarReplyPanel? {
        MenuBarReplyPanel.present(workspaceID: workspaceID, controller: controller, anchor: item?.button,
                                  takeKeyboard: takeKeyboard) { [weak self] workspace, pane in
            self?.showWorkspace(workspace, pane)
        }
    }

    /// The voice assistant (#243, macOS 26): on / off, pause / resume listening.
    private func addAssistantItems(to menu: NSMenu) {
        guard #available(macOS 26.0, *), let assistant = AssistantController.shared, assistant.isUnlocked else { return }
        let toggle = NSMenuItem(title: String(localized: "Assistant", comment: "menu bar item: turns the voice assistant on or off"),
                                action: #selector(toggleAssistant), keyEquivalent: "")
        toggle.target = self
        toggle.state = assistant.isOn ? .on : .off
        menu.addItem(toggle)
        if assistant.isOn {
            let pause = NSMenuItem(title: assistant.isPaused
                                   ? String(localized: "Resume Listening", comment: "menu bar item: assistant")
                                   : String(localized: "Pause Listening", comment: "menu bar item: assistant"),
                                   action: #selector(pauseAssistant), keyEquivalent: "")
            pause.target = self
            pause.indentationLevel = 1
            menu.addItem(pause)
            if let quiet = assistant.quietTitle {
                // A camera on or the quiet hours (#243 P2): answers and reports show as text only.
                let line = NSMenuItem(title: quiet, action: nil, keyEquivalent: "")
                line.isEnabled = false
                line.indentationLevel = 1
                menu.addItem(line)
            }
            if let app = assistant.pausedForApp {
                // Paused by itself while another app records (#278), or, a Debug build, while the released app's
                // assistant listens (#295).
                let title = assistant.pausedForCmds
                    ? String(localized: "Paused while the assistant in \(app) is listening", comment: "menu bar item: assistant, disabled; a Debug build pauses while the released cmds' assistant listens")
                    : String(localized: "Paused while \(app) uses the microphone", comment: "menu bar item: assistant, disabled")
                let reason = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                reason.isEnabled = false
                reason.indentationLevel = 1
                menu.addItem(reason)
                if let name = assistant.ignorableRecorderName {
                    // An app that keeps the microphone open never pauses it again (#295).
                    let ignore = NSMenuItem(title: String(localized: "Don’t Pause for \(name)", comment: "menu bar item: assistant; the app recording never pauses it again (Settings › Assistant clears the list)"),
                                            action: #selector(ignoreRecorder), keyEquivalent: "")
                    ignore.target = self
                    ignore.indentationLevel = 1
                    menu.addItem(ignore)
                }
            }
        }
        menu.addItem(.separator())
    }

    @objc private func toggleAssistant() {
        guard #available(macOS 26.0, *), let assistant = AssistantController.shared else { return }
        assistant.isOn ? assistant.turnOff() : assistant.turnOn()
    }

    @objc private func pauseAssistant() {
        guard #available(macOS 26.0, *), let assistant = AssistantController.shared else { return }
        assistant.isPaused ? assistant.resume() : assistant.pause()
    }

    /// "Don't Pause for …" (#295).
    @objc private func ignoreRecorder() {
        guard #available(macOS 26.0, *), let assistant = AssistantController.shared else { return }
        assistant.ignoreRecorder()
    }

    @objc private func openApp() { showWorkspace(nil, nil) }

    @objc private func openSettings() {
        NSApp.activate()
        SettingsWindowController.shared.show(tab: .menuBar)
    }
}

#if DEBUG
extension MenuBarStatusItem {
    /// `debug.menubar_animation`: whether the spinner and the pulse run; `sleep` / `wake` post the displays'
    /// notifications as macOS would (#638; nothing on the screen changes); `front` / `back` / `menu` / `auto` set the
    /// pace (#1157, #1236), `open` / `close` are the menu's own calls without showing it; `compare`
    /// with `dir` checks the cached frames (`debugCompare`).
    func debugAnimation(_ action: String?, dir: String? = nil) -> JSONValue {
        switch action {
        case "compare":
            guard let dir else { return .object(["error": .string("compare needs dir")]) }
            return debugCompare(dir: dir)
        case "front", "back", "menu": debugPace = action.flatMap(DebugPace.init); scheduleAnimator()
        case "auto": debugPace = nil; scheduleAnimator()
        case "open", "close":
            // The menu's own delegate calls, without showing it.
            guard let menu = item?.menu else { return .object(["error": .string("no item")]) }
            if action == "open" { menuNeedsUpdate(menu); menuWillOpen(menu) } else { menuDidClose(menu) }
        default: break
        }
        let names: [String: Notification.Name] = ["sleep": NSWorkspace.screensDidSleepNotification,
                                                  "wake": NSWorkspace.screensDidWakeNotification,
                                                  "resign": NSWorkspace.sessionDidResignActiveNotification,
                                                  "activate": NSWorkspace.sessionDidBecomeActiveNotification,
                                                  "lock": Self.screenLocked, "unlock": Self.screenUnlocked,
                                                  "saver": Self.saverStarted, "saverStop": Self.saverStopped]
        if let action, let name = names[action] {
            // Delivered to this app only (a distributed post would reach every app on the Mac).
            visibilityChanged(Notification(name: name))
        }
        return .object(["spinner": .bool(turning && animator != nil), "step": .number(Double(spinnerStep)), "pulse": .bool(pulsing && animator != nil),
                        "interval": .number(animator?.timeInterval ?? 0), "frames": .number(Double(frames.count)),
                        "bitmaps": .number(Double(bitmaps.count)),
                        "working": .number(Double(appliedCounts?.working ?? 0)),
                        "needingUser": .number(Double(appliedCounts?.needingUser ?? 0)),
                        "warning": .bool(appliedCounts?.warning != nil), "unseen": .bool(unseen),
                        "item": .bool(item != nil)])
    }

    /// `debug.menubar_animation` `compare` with `dir` (#1157): for each spinner step of a test picture (2 need you,
    /// 3 working, the warning dot, the assistant listening), one frame image as the item shows it is drawn in Light
    /// and Dark at 1× and 2× on the menu bar's colour of that appearance (`new-<look>-<scale>x-<step>.png`), and the
    /// old drawing-handler picture the same way (`old-…`); plus the live button as the menu bar shows it now
    /// (`button.png`). Returns per look and scale how many pixels differ and the largest channel difference.
    func debugCompare(dir: String) -> JSONValue {
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let picture = Picture(needingUser: 2, working: 3, warning: true, assistantPaused: false)
        let looks: [(String, NSAppearance.Name)] = [("light", .aqua), ("dark", .darkAqua)]
        var result: [String: JSONValue] = [:]
        var tallies: [String: (differing: Int, largest: Int)] = [:]
        for step in 0..<Self.steps {
            let key = FrameKey(spinner: step, pulse: step * 2)
            let new = frameImage(picture, key)  // one image for every look and scale, as the menu bar copies share it
            let old = MenuBarIcon.statusImage(needingUser: 2, working: 3, phase: Double(step) / Double(Self.steps),
                                              warning: true, assistant: Self.assistant(picture, key))
            for (label, name) in looks {
                guard let appearance = NSAppearance(named: name) else { continue }
                let background: NSColor = label == "dark" ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.93, alpha: 1)
                for scale in [1, 2] {
                    let tag = "\(label)-\(scale)x"
                    guard let oldRep = Self.debugDraw(old, appearance: appearance, scale: CGFloat(scale), background: background),
                          let newRep = Self.debugDraw(new, appearance: appearance, scale: CGFloat(scale), background: background),
                          let oldData = oldRep.bitmapData, let newData = newRep.bitmapData else { continue }
                    var tally = tallies[tag] ?? (0, 0)
                    var pixel = 0
                    while pixel < oldRep.bytesPerRow * oldRep.pixelsHigh {
                        var differs = false
                        for channel in 0..<4 {
                            let delta = abs(Int(oldData[pixel + channel]) - Int(newData[pixel + channel]))
                            tally.largest = max(tally.largest, delta)
                            if delta > 0 { differs = true }
                        }
                        if differs { tally.differing += 1 }
                        pixel += 4
                    }
                    tallies[tag] = tally
                    try? oldRep.representation(using: .png, properties: [:])?
                        .write(to: folder.appendingPathComponent("old-\(tag)-\(step).png"))
                    try? newRep.representation(using: .png, properties: [:])?
                        .write(to: folder.appendingPathComponent("new-\(tag)-\(step).png"))
                }
            }
        }
        bitmaps = bitmaps.filter { $0.key.picture != picture }  // the test picture's frames go
        for (tag, tally) in tallies {
            result[tag] = .object(["differingPixels": .number(Double(tally.differing)),
                                   "largestDelta": .number(Double(tally.largest))])
        }
        if let button = item?.button, let rep = button.bitmapImageRepForCachingDisplay(in: button.bounds) {
            button.cacheDisplay(in: button.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("button.png"))
            result["button"] = .string(button.effectiveAppearance.name.rawValue)
        }
        return .object(result)
    }

    /// `image` drawn at `scale` on `background` in `appearance`, as the menu bar button draws it.
    private static func debugDraw(_ image: NSImage, appearance: NSAppearance, scale: CGFloat,
                                  background: NSColor) -> NSBitmapImageRep? {
        let size = image.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                         pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                         bitsPerPixel: 0)?.retagging(with: .sRGB) else { return nil }
        rep.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        appearance.performAsCurrentDrawingAppearance {
            background.setFill()
            NSRect(origin: .zero, size: size).fill()
            image.draw(in: NSRect(origin: .zero, size: size))
        }
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    /// The rows the menu would show now (`debug.menubar_reply` with action `menu`).
    func debugMenuItems() -> [NSMenuItem] {
        let menu = NSMenu()
        menuNeedsUpdate(menu)
        return menu.items
    }
}
#endif
