import AppKit
import CmdsCore
import IOKit.ps
import IOKit.pwr_mgt
import UserNotifications

/// Keeps the Mac awake for long-running agent sessions (docs/internals/architecture.md "Keeping the Mac awake").
///
/// - Always (no admin): while cmds runs it holds a `PreventUserIdleSystemSleep` assertion (cmds › Prevent Idle Sleep,
///   default on) and, optionally, `PreventUserIdleDisplaySleep` (cmds › Keep Display Awake, default off).
///   Assertions die with the process, so nothing outlives cmds.
/// - Scheduled runs (#498, Settings › Agents › Keep the Mac awake for scheduled runs, default on): with Prevent Idle Sleep
///   off, a `PreventUserIdleSystemSleep` assertion named after the run from `ScheduleKeepAwake.lead` before a firing
///   until the run ends (`ScheduleRunner.updateKeepAwake`). It cannot wake a sleeping Mac; nothing here needs an admin.
/// - Opt-in: cmds › Keep Awake With Lid Closed… turns the system-wide `SleepDisabled` setting on with
///   `pmset -a disablesleep 1` through macOS's administrator dialog, and off again when unchecked or at quit.
///   No unprivileged API prevents clamshell sleep. A marker file notices runs that ended without restoring.
///   Isolated instances (`CMDS_SUPPORT_DIR`) never prompt or change power settings.
@MainActor
final class KeepAwakeManager: NSObject, NSMenuItemValidation {
    static let shared = KeepAwakeManager()
    static let didChange = Notification.Name("KeepAwakeManagerDidChange")

    static let idleAssertionName = "cmds: keeping AI agent sessions running"
    static let displayAssertionName = "cmds: keeping the display on"
    private static let idleDefaultsKey = "KeepAwakePreventIdleSleep"
    private static let displayDefaultsKey = "KeepAwakeKeepDisplayOn"

    private let isolated = CmdsEnv.supportDirectoryOverride() != nil
    /// In-memory settings of an isolated instance (it never writes the live app's defaults).
    private var isolatedIdle = true
    private var isolatedDisplay = false

    private var idleAssertionID: IOPMAssertionID?
    private var displayAssertionID: IOPMAssertionID?
    private var scheduleAssertionID: IOPMAssertionID?
    private var scheduleAssertionName: String?
    let lid: LidSleepController
    private(set) var onBattery: Bool?
    private var powerSource: CFRunLoopSource?
    private var refreshTimer: Timer?
    private var batteryAlertShown = false
    /// The question about it is open, or waits for another one: no second one meanwhile, also when the Mac was plugged in in between.
    private var isAskingOnBattery = false
    /// The change whose administrator dialog is open: cmds goes on meanwhile (#1360).
    private var change: (sleepDisabled: Bool, script: AdministratorScript)?

    override init() {
        let marker = CmdsEnv.supportDirectoryURL().appendingPathComponent("lid-sleep-disabled.json")
        lid = LidSleepController(isAvailable: CmdsEnv.supportDirectoryOverride() == nil,
                                 system: PmsetSleepSystem(), markers: FileLidSleepMarkerStore(url: marker))
        super.init()
    }

    // MARK: Settings

    var preventIdleSleep: Bool {
        get {
            if isolated { return isolatedIdle }
            return UserDefaults.standard.object(forKey: Self.idleDefaultsKey) as? Bool ?? true
        }
        set {
            if isolated { isolatedIdle = newValue } else { UserDefaults.standard.set(newValue, forKey: Self.idleDefaultsKey) }
            applyAssertions()
        }
    }

    var keepDisplayOn: Bool {
        get {
            if isolated { return isolatedDisplay }
            return UserDefaults.standard.bool(forKey: Self.displayDefaultsKey)
        }
        set {
            if isolated { isolatedDisplay = newValue } else { UserDefaults.standard.set(newValue, forKey: Self.displayDefaultsKey) }
            applyAssertions()
        }
    }

    var status: KeepAwakeStatus {
        KeepAwakeStatus(idleAssertion: idleAssertionID != nil || scheduleAssertionID != nil,
                        displayAssertion: displayAssertionID != nil,
                        lidCloseDisabled: lid.systemSleepDisabled, lidCloseByCmds: lid.ownedByCmds,
                        lidCloseAvailable: lid.isAvailable, onBattery: onBattery,
                        forSchedule: idleAssertionID == nil && scheduleAssertionID != nil)
    }

    // MARK: Lifecycle

    func start() {
        applyAssertions()
        startPowerSourceMonitor()
        let check = lid.launchCheck()
        if check != .offerRestore { lid.refresh() }
        changed()
        if check == .offerRestore { offerRestoreFromEarlierRun() }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            MainActor.assumeIsolated { KeepAwakeManager.shared.refreshInBackground() }
        }
    }

    private var isStopped = false
    /// Whether `stop` may wait for a person.
    var asksAtQuit: Bool { change != nil || (lid.ownedByCmds && !isStopped) }

    /// At quit: release the assertions and restore lid-close sleep if cmds turned it off (one admin dialog).
    func stop() {
        // Asked once: who cancels the dialog is not asked again a moment later. A change begun since is ended.
        guard !isStopped || change != nil else { return }
        isStopped = true
        refreshTimer?.invalidate()
        release(&idleAssertionID)
        release(&displayAssertionID)
        release(&scheduleAssertionID)
        let restored = HangWatchdog.shared.whileWaitingForPerson {
            lid.quit(open: change?.sleepDisabled, cancel: { change?.script.cancel() }, wait: { change?.script.wait() ?? .cancelled },
                     ask: { AdministratorScript(source: SleepDisabledCommand.appleScript(sleepDisabled: false)).wait() })
        }
        change = nil
        if !restored {
            NSLog("cmds: sleep is still disabled (pmset disablesleep 1); cmds offers to restore it at the next launch, "
                  + "or run: \(SleepDisabledCommand.manualRestore)")
        }
    }

    private func changed() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    private func refreshInBackground() {
        DispatchQueue.global(qos: .utility).async {
            let value = PmsetSleepSystem.read()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let manager = KeepAwakeManager.shared
                    guard manager.change == nil, value != manager.lid.systemSleepDisabled else { return }
                    manager.lid.update(sleepDisabled: value)
                    manager.changed()
                }
            }
        }
    }

    // MARK: Assertions

    private func applyAssertions() {
        sync(&idleAssertionID, wanted: preventIdleSleep, type: kIOPMAssertPreventUserIdleSystemSleep, name: Self.idleAssertionName)
        sync(&displayAssertionID, wanted: keepDisplayOn, type: kIOPMAssertPreventUserIdleDisplaySleep, name: Self.displayAssertionName)
        applyScheduleAssertion()
        changed()
    }

    /// What the schedules want (`ScheduleRunner.updateKeepAwake`): nil, or the name of the assertion to hold.
    private var scheduleWanted: String?

    /// Keep the Mac from idle sleep for a scheduled run (`name` says which, in `pmset -g assertions`); nil lets it go.
    /// Held only while Prevent Idle Sleep is off (otherwise that assertion already does it).
    func holdForSchedules(_ name: String?) {
        guard name != scheduleWanted else { return }
        scheduleWanted = name
        applyScheduleAssertion()
        changed()
    }

    private func applyScheduleAssertion() {
        let name = preventIdleSleep ? nil : scheduleWanted
        if name != scheduleAssertionName { release(&scheduleAssertionID) }
        scheduleAssertionName = name
        sync(&scheduleAssertionID, wanted: name != nil, type: kIOPMAssertPreventUserIdleSystemSleep, name: name ?? "")
    }

    /// The schedule assertion held now (tests, `debug.keep_awake`).
    var scheduleAssertion: String? { scheduleAssertionID == nil ? nil : scheduleAssertionName }

    private func sync(_ id: inout IOPMAssertionID?, wanted: Bool, type: String, name: String) {
        if wanted, id == nil {
            var newID = IOPMAssertionID(0)
            let result = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                     name as CFString, &newID)
            if result == kIOReturnSuccess { id = newID } else { NSLog("cmds: IOPMAssertionCreateWithName failed: \(result)") }
        } else if !wanted {
            release(&id)
        }
    }

    private func release(_ id: inout IOPMAssertionID?) {
        if let current = id { IOPMAssertionRelease(current) }
        id = nil
    }

    // MARK: Power source

    private func startPowerSourceMonitor() {
        onBattery = Self.readOnBattery()
        let callback: IOPowerSourceCallbackType = { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { KeepAwakeManager.shared.powerSourceChanged() } }
        }
        guard let source = IOPSNotificationCreateRunLoopSource(callback, nil)?.takeRetainedValue() else { return }
        powerSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
    }

    private static func readOnBattery() -> Bool? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return nil }
        return type == kIOPMBatteryPowerKey
    }

    private func powerSourceChanged() {
        let now = Self.readOnBattery()
        guard now != onBattery else { return }
        onBattery = now
        changed()
        if now != true { batteryAlertShown = false; return }
        offerTurnOffOnBattery()
    }

    private func offerTurnOffOnBattery() {
        guard !isStopped, lid.shouldOfferTurnOff(onBattery: true), !batteryAlertShown else { return }
        batteryAlertShown = true
        postNotification(title: String(localized: "Mac is on battery"),
                         body: String(localized: "cmds keeps it awake with the lid closed. A closed Mac that never sleeps drains the battery and can overheat in a bag."))
        guard !isAskingOnBattery else { return } // the question of an earlier time is still open: the notification is enough
        isAskingOnBattery = true
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Turn off Keep Awake With Lid Closed?")
        alert.informativeText = String(localized: "This Mac switched to battery power. While the setting is on, closing the lid does not put it to sleep — in a bag it keeps running, drains the battery and can get hot. macOS will ask for your administrator password to turn it off.")
        alert.addButton(withTitle: String(localized: "Turn Off"))
        alert.addButton(withTitle: String(localized: "Keep Awake"))
        // It may come up later, after another question: not when the Mac is plugged in again by then.
        present(alert, unless: { KeepAwakeManager.readOnBattery() != true }) { response in
            KeepAwakeManager.shared.isAskingOnBattery = false
            if response == .alertFirstButtonReturn { KeepAwakeManager.shared.disableLid() }
        }
    }

    // MARK: Lid close

    private func offerRestoreFromEarlierRun() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Sleep is still disabled from an earlier cmds session")
        alert.informativeText = String(localized: "cmds turned on “Keep Awake With Lid Closed” before and did not turn it off (it quit unexpectedly, or the password dialog was cancelled). Your Mac currently does not sleep when you close the lid. Restore normal sleep now? macOS will ask for your administrator password.")
            + "\n\n" + String(localized: "You can also run: \(SleepDisabledCommand.manualRestore)")
        alert.addButton(withTitle: String(localized: "Restore Sleep"))
        alert.addButton(withTitle: String(localized: "Keep It Disabled"))
        present(alert) { response in
            if response == .alertFirstButtonReturn { KeepAwakeManager.shared.disableLid() }
        }
    }

    @objc func toggleLidClose(_ sender: Any?) {
        guard lid.isAvailable, change == nil else { return }
        switch lid.refresh() {
        case .onByCmds:
            disableLid()
        case .onOutsideCmds:
            let alert = NSAlert()
            alert.messageText = String(localized: "Sleep is already disabled on this Mac")
            alert.informativeText = String(localized: "Closing the lid already does not sleep this Mac, but the setting was not made by cmds, so cmds leaves it alone. To restore normal sleep, run:\n\(SleepDisabledCommand.manualRestore)")
            present(alert) { _ in }
            changed()
        case .off, .unknown:
            confirmEnable()
        }
    }

    private func confirmEnable() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Keep this Mac awake with the lid closed?")
        var text = String(localized: "Agents keep running when you close the lid. cmds changes a system-wide power setting (pmset -a disablesleep 1) and changes it back when you turn this off or quit cmds. macOS asks for your administrator password each time; cmds never sees it.")
            + "\n\n"
            + String(localized: "Caution: a closed Mac that never sleeps keeps running in a bag — it can overheat and drain the battery. cmds asks you to turn this off when the Mac switches to battery. If cmds crashes or is force-quit, sleep stays disabled until cmds starts again (it then offers to restore it) or you run \(SleepDisabledCommand.manualRestore).")
        if onBattery == true { text += "\n\n" + String(localized: "This Mac is on battery power right now.") }
        alert.informativeText = text
        alert.addButton(withTitle: String(localized: "Keep Awake…"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        present(alert) { response in
            guard response == .alertFirstButtonReturn else { return }
            KeepAwakeManager.shared.setSleepDisabled(true)
        }
    }

    func disableLid() {
        setSleepDisabled(false)
    }

    /// One lid change with its admin dialog, one at a time.
    private func setSleepDisabled(_ disabled: Bool) {
        guard change == nil else { return }
        do {
            guard try lid.begin(sleepDisabled: disabled) else { return changed() }
        } catch {
            return failed(error)
        }
        let script = AdministratorScript(source: SleepDisabledCommand.appleScript(sleepDisabled: disabled))
        change = (disabled, script)
        let onBatteryBefore = onBattery
        script.whenEnded { outcome in
            let manager = KeepAwakeManager.shared
            guard manager.change?.script === script else { return } // cmds is quitting and has dealt with it
            manager.change = nil
            do {
                try manager.lid.ended(sleepDisabled: disabled, outcome)
                manager.changed()
                // Unplugged while the dialog was open: there was nothing to turn off yet.
                if disabled, onBatteryBefore != true, manager.onBattery == true { manager.offerTurnOffOnBattery() }
            } catch {
                manager.failed(error)
            }
        }
        changed()
    }

    /// Reports failures other than cancelling.
    private func failed(_ error: Error) {
        changed()
        if error as? LidSleepError != .cancelled {
            let alert = NSAlert()
            alert.messageText = String(localized: "Could not change the sleep setting")
            alert.informativeText = ((error as? LidSleepError)?.localizedText ?? "\(error)") + "\n\n" + String(localized: "To restore normal sleep by hand, run: \(SleepDisabledCommand.manualRestore)")
            present(alert) { _ in }
        }
    }

    /// `unless`: only without a window, asked right before the question comes up; true: it does not, as if it was cancelled.
    private func present(_ alert: NSAlert, unless isOver: @escaping @MainActor () -> Bool = { false }, completion: @escaping @MainActor (NSApplication.ModalResponse) -> Void) {
        if let window = AppController.shared.window, window.isVisible {
            alert.beginSheetModal(for: window) { response in MainActor.assumeIsolated { completion(response) } }
        } else {
            alert.ask(unless: isOver, then: completion)
        }
    }

    private func postNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "cmds.keepawake.\(UUID().uuidString)",
                                                                     content: content, trigger: nil))
    }

    // MARK: Menu

    static func items() -> [NSMenuItem] {
        let idle = NSMenuItem(title: String(localized: "Prevent Idle Sleep"), action: #selector(toggleIdle(_:)), keyEquivalent: "")
        idle.toolTip = String(localized: "While cmds runs, the Mac does not go to sleep when idle (the display may still turn off). Closing the lid still sleeps it.")
        let display = NSMenuItem(title: String(localized: "Keep Display Awake"), action: #selector(toggleDisplay(_:)), keyEquivalent: "")
        display.toolTip = String(localized: "While cmds runs, the display does not turn off when idle.")
        let lid = NSMenuItem(title: String(localized: "Keep Awake With Lid Closed…"), action: #selector(toggleLidClose(_:)), keyEquivalent: "")
        lid.toolTip = String(localized: "Turns system sleep off (pmset disablesleep 1, asks for your administrator password) until you turn this off or quit cmds.")
        for item in [idle, display, lid] { item.target = shared }
        return [idle, display, lid]
    }

    @objc func toggleIdle(_ sender: Any?) { preventIdleSleep.toggle() }
    @objc func toggleDisplay(_ sender: Any?) { keepDisplayOn.toggle() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(toggleIdle(_:)):
            menuItem.state = preventIdleSleep ? .on : .off
            return true
        case #selector(toggleDisplay(_:)):
            menuItem.state = keepDisplayOn ? .on : .off
            return true
        case #selector(toggleLidClose(_:)):
            switch lid.state {
            case .onByCmds:
                menuItem.state = .on
                menuItem.title = String(localized: "Keep Awake With Lid Closed")
            case .onOutsideCmds:
                menuItem.state = .mixed
                menuItem.title = String(localized: "Keep Awake With Lid Closed (set outside cmds)")
            case .off, .unknown:
                menuItem.state = .off
                menuItem.title = String(localized: "Keep Awake With Lid Closed…")
            }
            if !lid.isAvailable { menuItem.title = String(localized: "Keep Awake With Lid Closed (not in test instances)") }
            return lid.isAvailable && change == nil
        default:
            return true
        }
    }
}

/// `SleepDisabled` read with `/usr/bin/pmset -g` (unprivileged). It is changed through `AdministratorScript`.
final class PmsetSleepSystem: SleepDisabledSystem {
    static func read() -> Bool? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: SleepDisabledCommand.pmsetPath)
        process.arguments = ["-g"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return SleepDisabledCommand.parseSleepDisabled(pmsetOutput: String(decoding: data, as: UTF8.self))
    }

    func readSleepDisabled() -> Bool? { Self.read() }
}
