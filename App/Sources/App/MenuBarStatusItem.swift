import AppKit
import Combine
import CmdsCore

/// The menu bar item (#95), drawn rather than written: the cmds glyph with an orange badge (workspaces that need the
/// user, orange in the sidebar) and an accent badge circled by a turning arc while agents work. Its menu shows ring
/// charts for CPU, memory, the agents' account limits and their context windows, then every workspace with an agent and a mark for what it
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
    private var menuIsOpen = false
    private var appliedCounts: Counts?
    /// One timer (#1157) turns the spinners (status bar badge, working workspaces in the open menu) while agents work
    /// and pulses the assistant's dot while it listens.
    private var animator: Timer?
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
    /// A frame's time while cmds is in front or the menu is open; behind other apps every other frame is skipped
    /// (#1157: the same speed, about 3 instead of 7 redraws a second).
    private static let frame: TimeInterval = turn / Double(steps)
    private static let backgroundFrameSkip = 2

    /// The status bar pictures drawn so far (#1157), by spinner and pulse frame, for `frameLook`: frames are drawn once
    /// and reused while the counts, the menu bar's appearance, scale and colour space and the accent colour stay.
    private struct FrameKey: Hashable {
        var spinner: Int
        var pulse: Int
    }
    private struct FrameLook: Equatable {
        var counts: Counts
        var appearance: NSAppearance.Name
        var scale: CGFloat
        var colorSpace: NSColorSpace
    }
    private var frames: [FrameKey: NSImage] = [:]
    private var frameLook: FrameLook?
    private var appearanceObservation: NSKeyValueObservation?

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
            self.update()  // the warning dot follows limits and memory pressure
            if self.menuIsOpen { self.updateDashboard() }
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
        // Fewer frames while cmds is behind other apps (#1157); a new accent colour draws the frames again.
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
            // The menu bar turns dark or light (wallpaper, appearance setting): the frames are drawn again.
            appearanceObservation = item.button?.observe(\.effectiveAppearance) { [weak self] _, _ in
                Task { @MainActor in self?.drawStatusImage() }
            }
        } else if !AppSettings.shared.showInMenuBar, let item {
            appearanceObservation = nil
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
            frames = [:]
            frameLook = nil
        }
        appliedCounts = nil
        update()
        if item == nil { updateAnimation(working: false, assistantPaused: nil) }
    }

    @objc private func activeChanged() { scheduleAnimator() }

    @objc private func systemColorsChanged() {
        frames = [:]
        frameLook = nil
        drawStatusImage()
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

    /// Shows the frame for the counts and the spinner's and pulse's step, drawn once and then reused (#1157); the
    /// button gets a new image only when the frame changes.
    private func drawStatusImage() {
        guard let button = item?.button, let counts = appliedCounts else { return }
        let look = FrameLook(counts: counts, appearance: button.effectiveAppearance.name,
                             scale: button.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2,
                             colorSpace: button.window?.colorSpace ?? .sRGB)
        if look != frameLook {
            frames = [:]
            frameLook = look
        }
        let key = FrameKey(spinner: counts.working > 0 ? spinnerStep : 0,
                           pulse: counts.assistantPaused == false ? pulseStep : 0)
        let image: NSImage
        if let frame = frames[key] {
            image = frame
        } else {
            let assistant = counts.assistantPaused.map { paused in
                (alpha: Self.assistantAlpha(paused: paused, step: key.pulse), paused: paused)
            }
            image = MenuBarIcon.statusFrame(needingUser: counts.needingUser, working: counts.working, phase: phase,
                                            warning: counts.warning != nil, assistant: assistant,
                                            appearance: button.effectiveAppearance, scale: look.scale, colorSpace: look.colorSpace)
            frames[key] = image
        }
        if button.image !== image { button.image = image }
    }

    /// The assistant dot's opacity: steady while paused, else pulsing gently with the pulse's frame.
    private static func assistantAlpha(paused: Bool, step: Int) -> CGFloat {
        paused ? 0.8 : 0.65 + 0.35 * CGFloat(sin(Double(step) / Double(pulseSteps) * 2 * .pi) + 1) / 2
    }

    /// Turns the spinner while agents work and pulses the assistant's dot while it listens, unless the user turned the
    /// animation off (Settings › Menu Bar) or asked for reduced motion, or nobody can see the menu bar: then the
    /// arc stands still.
    private func updateAnimation(working: Bool, assistantPaused: Bool?) {
        let animate = item != nil && AppSettings.shared.menuBar(.animation)
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && !unseen
        spinning = animate && working
        let pulse = animate && assistantPaused == false
        if !pulse, pulsing { pulseStep = 0 }
        pulsing = pulse
        scheduleAnimator()
    }

    /// Every frame while cmds is in front or the menu is open, every other one otherwise (#1157).
    private var animatorInterval: TimeInterval {
        #if DEBUG
        let front = debugFront ?? (NSApp.isActive || menuIsOpen)
        #else
        let front = NSApp.isActive || menuIsOpen
        #endif
        return front ? Self.frame : Self.frame * Double(Self.backgroundFrameSkip)
    }
    #if DEBUG
    /// `debug.menubar_animation` `front` / `back` (#1157): the frame rate as with cmds in front or behind, without
    /// activating the test instance; `auto` follows the app again.
    private var debugFront: Bool?
    #endif

    private func scheduleAnimator() {
        guard spinning || pulsing else {
            animator?.invalidate()
            animator = nil
            return
        }
        let interval = animatorInterval
        if let animator, animator.timeInterval == interval { return }
        animator?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.advanceAnimation() }
        }
        timer.tolerance = interval / 10
        RunLoop.main.add(timer, forMode: .common)  // also while the menu is open
        animator = timer
    }

    private func advanceAnimation() {
        let skip = Int((animatorInterval / Self.frame).rounded())
        if spinning { spinnerStep = (spinnerStep + skip) % Self.steps }
        if pulsing { pulseStep = (pulseStep + skip) % Self.pulseSteps }
        drawStatusImage()
        guard spinning else { return }
        for item in workingMenuItems {
            item.image = MenuBarIcon.stateImage(.working, phase: phase, highlighted: item === highlightedItem)
        }
    }

    /// Tooltip and VoiceOver label.
    private static func description(_ counts: Counts) -> String {
        var text = "cmds"
        if counts.needingUser > 0 || counts.working > 0 {
            text += " — " + String(localized: "\(counts.needingUser) need you, \(counts.working) working",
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
        try? controller.showGroup(name)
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
    /// The rows the menu would show now (`debug.menubar_reply` with action `menu`).
    /// `debug.menubar_animation`: whether the spinner and the pulse run; `sleep` / `wake` post the displays'
    /// notifications as macOS would (#638; nothing on the screen changes); `frames` writes the frames (`debugFrames`).
    func debugAnimation(_ action: String?, dir: String? = nil) -> JSONValue {
        if action == "frames", let dir { return debugFrames(dir: dir) }
        if let action, let front = ["front": true, "back": false, "auto": nil as Bool?][action] {
            debugFront = front
            scheduleAnimator()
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
        return .object(["spinner": .bool(spinning && animator != nil), "pulse": .bool(pulsing && animator != nil),
                        "interval": .number(animator?.timeInterval ?? 0), "frames": .number(Double(frames.count)),
                        "working": .number(Double(appliedCounts?.working ?? 0)), "unseen": .bool(unseen),
                        "item": .bool(item != nil)])
    }

    /// `debug.menubar_animation` with `action` `frames` and `dir` (#1157): writes the status picture's frames (2 need
    /// you, 3 working, the warning dot, the assistant listening) for the Light and the Dark appearance into `dir`, as
    /// drawn before the frame cache (`old-…`, a drawing handler) and from it (`new-…`), each drawn at 2× on the menu
    /// bar's colour of that appearance, plus the live button as the menu bar shows it now (`button.png`). Returns how
    /// many pixels differ between old and new and the largest channel difference.
    func debugFrames(dir: String) -> JSONValue {
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var result: [String: JSONValue] = [:]
        for (label, name) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
            guard let appearance = NSAppearance(named: name) else { continue }
            var differing = 0
            var largest = 0
            for step in 0..<Self.steps {
                let assistant = (alpha: Self.assistantAlpha(paused: false, step: step * 2), paused: false)
                let phase = Double(step) / Double(Self.steps)
                let old = MenuBarIcon.statusImage(needingUser: 2, working: 3, phase: phase, warning: true, assistant: assistant)
                let new = MenuBarIcon.statusFrame(needingUser: 2, working: 3, phase: phase, warning: true, assistant: assistant,
                                                  appearance: appearance, scale: 2, colorSpace: .sRGB)
                let background: NSColor = label == "dark" ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.93, alpha: 1)
                guard let oldRep = Self.debugDraw(old, appearance: appearance, background: background),
                      let newRep = Self.debugDraw(new, appearance: appearance, background: background),
                      let oldData = oldRep.bitmapData, let newData = newRep.bitmapData else { continue }
                let count = oldRep.bytesPerRow * oldRep.pixelsHigh
                var pixel = 0
                while pixel < count {
                    var differs = false
                    for channel in 0..<4 {
                        let delta = abs(Int(oldData[pixel + channel]) - Int(newData[pixel + channel]))
                        largest = max(largest, delta)
                        if delta > 0 { differs = true }
                    }
                    if differs { differing += 1 }
                    pixel += 4
                }
                try? oldRep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("old-\(label)-\(step).png"))
                try? newRep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("new-\(label)-\(step).png"))
            }
            result[label] = .object(["differingPixels": .number(Double(differing)), "largestDelta": .number(Double(largest))])
        }
        if let button = item?.button, let rep = button.bitmapImageRepForCachingDisplay(in: button.bounds) {
            button.cacheDisplay(in: button.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("button.png"))
            result["button"] = .string(button.effectiveAppearance.name.rawValue)
        }
        return .object(result)
    }

    /// `image` drawn at 2× on `background` in `appearance`, as the menu bar button draws it.
    private static func debugDraw(_ image: NSImage, appearance: NSAppearance, background: NSColor) -> NSBitmapImageRep? {
        let size = image.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?.retagging(with: .sRGB) else { return nil }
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

    func debugMenuItems() -> [NSMenuItem] {
        let menu = NSMenu()
        menuNeedsUpdate(menu)
        return menu.items
    }
}
#endif
