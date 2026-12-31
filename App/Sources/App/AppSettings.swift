import AppKit
import CmdsCore
import CryptoKit

/// Sidebar text size (cmds › Settings… › Sidebar): scales the sidebar row fonts and heights, the footer and the rail.
enum SidebarTextSize: String, CaseIterable {
    case small, medium, large

    var scale: CGFloat {
        switch self {
        case .small: return 0.88
        case .medium: return 1
        case .large: return 1.18
        }
    }

    var title: String {
        switch self {
        case .small: return String(localized: "Small", comment: "sidebar text size")
        case .medium: return String(localized: "Medium", comment: "sidebar text size")
        case .large: return String(localized: "Large", comment: "sidebar text size")
        }
    }
}

/// A switch in Settings that stays on until the user turns it off; its raw value is the defaults key (#108).
protocol OnByDefaultOption: RawRepresentable, CaseIterable, Hashable where RawValue == String {
    /// The checkbox title in Settings.
    var title: String { get }
}

/// Parts of the menu bar item (#95) the user can turn off in Settings › Menu Bar (#105). The orange badge for the
/// workspaces that need the user is the item's purpose and always shows. Raw values are the defaults keys.
enum MenuBarOption: String, OnByDefaultOption {
    /// Icon: the blue badge with how many agents work.
    case workingBadge = "MenuBarWorkingBadge"
    /// Icon: the red dot for a limit at 95 % or critical memory pressure.
    case warningDot = "MenuBarWarningDot"
    /// Icon: the arc around the working badge turns while the menu is open.
    case animation = "AnimateMenuBar"
    /// Menu: CPU and memory rings.
    case systemRings = "MenuBarSystemRings"
    /// Menu: Claude Code / Codex limit rings.
    case limitRings = "MenuBarLimitRings"
    /// Menu: the context window of each agent (ctx).
    case contextRings = "MenuBarContextRings"
    /// Menu: the workspaces with an agent.
    case workspaces = "MenuBarWorkspaces"
    /// Menu: choosing a workspace opens the reply panel instead of bringing cmds forward (#213).
    case replyPanel = "MenuBarReplyPanel"

    var title: String {
        switch self {
        case .workingBadge: return String(localized: "Number of agents working", comment: "Settings › Menu Bar › Icon")
        case .warningDot: return String(localized: "Red dot when a limit or memory runs short", comment: "Settings › Menu Bar › Icon")
        case .animation: return String(localized: "Animate while agents work")
        case .systemRings: return String(localized: "CPU and memory", comment: "Settings › Menu Bar › Menu")
        case .limitRings: return String(localized: "AI limits (Claude Code, Codex)", comment: "Settings › Menu Bar › Menu")
        case .contextRings: return String(localized: "Context of each agent (ctx)", comment: "Settings › Menu Bar › Menu")
        case .workspaces: return String(localized: "Workspaces with agents", comment: "Settings › Menu Bar › Menu")
        case .replyPanel: return String(localized: "Reply from the menu bar", comment: "Settings › Menu Bar › Menu")
        }
    }
}

/// What the sidebar shows, chosen in Settings › Sidebar (#107); all on by default. Raw values are the defaults keys.
/// The workspace title, its state badge and the agent's task always show.
enum SidebarItem: String, OnByDefaultOption {
    case branch = "SidebarShowsBranch"
    /// After the branch: its pull request and checks, from the GitHub CLI (#174 G16).
    case pullRequest = "SidebarShowsPullRequest"
    case directory = "SidebarShowsDirectory"
    case ports = "SidebarShowsPorts"
    /// The agent's model, context and cost lines.
    case agentUsage = "SidebarShowsAgentUsage"
    case notification = "SidebarShowsNotification"
    /// Footer: the Claude Code / Codex limit meters.
    case footerLimits = "SidebarFooterLimits"
    /// Footer: CPU and memory.
    case footerSystem = "SidebarFooterSystem"

    static let rowItems: [SidebarItem] = [.branch, .pullRequest, .directory, .ports, .agentUsage, .notification]
    static let footerItems: [SidebarItem] = [.footerLimits, .footerSystem]

    var title: String {
        switch self {
        case .branch: return String(localized: "Git branch", comment: "Settings › Sidebar › Show in each workspace")
        case .pullRequest: return String(localized: "Pull request and checks (GitHub CLI)", comment: "Settings › Sidebar › Show in each workspace")
        case .directory: return String(localized: "Directory", comment: "Settings › Sidebar › Show in each workspace")
        case .ports: return String(localized: "Listening ports", comment: "Settings › Sidebar › Show in each workspace")
        case .agentUsage: return String(localized: "Agent model, context and cost", comment: "Settings › Sidebar › Show in each workspace")
        case .notification: return String(localized: "Latest notification", comment: "Settings › Sidebar › Show in each workspace")
        case .footerLimits: return String(localized: "AI limits (Claude Code, Codex)", comment: "Settings › Menu Bar › Menu")
        case .footerSystem: return String(localized: "CPU and memory", comment: "Settings › Menu Bar › Menu")
        }
    }
}

/// User settings (cmds › Settings…). Stored in `UserDefaults.standard`; an isolated instance (`CMDS_SUPPORT_DIR`)
/// uses its own suite (`isolatedSuiteName`), so tests never change the user's settings. Changes made by another
/// process (`defaults write <suite> TerminalFontSize -float 18`) are picked up live as well.
/// Every change posts `didChange` (coalesced, main thread); consumers compare with what they applied.
@MainActor
final class AppSettings: NSObject {
    static let shared = AppSettings()
    static let didChange = Notification.Name("AppSettingsDidChange")

    static let terminalFontFamilyKey = "TerminalFontFamily"
    static let terminalFontSizeKey = "TerminalFontSize"
    static let sidebarTextSizeKey = "SidebarTextSize"
    static let browserZoomKey = "BrowserPageZoom"
    static let previewZoomKey = "PreviewPageZoom"
    static let textEditorKey = "TextEditor"
    static let showSubagentsKey = "ShowSubagents"
    static let showInMenuBarKey = "ShowInMenuBar"
    static let browserInspectableKey = "BrowserInspectable"
    static let memoryWarningKey = "MemoryWarning"
    static let limitWarningKey = "LimitWarning"
    static let agentCheckpointsKey = "AgentCheckpoints"
    static let browserOpensTabsKey = "BrowserOpensTabs"
    static let workspaceProfilesKey = "BrowserWorkspaceProfiles"
    static let chromeBookmarksKey = "BrowserChromeBookmarks"
    static let chromeProfileKey = "BrowserChromeProfile"
    static let suspendTabsKey = "BrowserSuspendTabsMinutes"
    static let bookmarkSourceKey = "BrowserBookmarksSource"
    static let longCommandKey = "LongCommandNotificationSeconds"
    static let confirmedProjectFilesKey = "ConfirmedProjectFiles"
    static let customShortcutsKey = "CustomShortcuts"
    static let treeExcludedKey = "FolderTreeExcludedNames"
    static let passwordOfferKey = "BrowserOfferSavePasswords"
    static let passwordAuthKey = "BrowserPasswordFillNeedsAuth"
    static let passwordNeverKey = "BrowserPasswordNeverSites"
    static let scheduleKeepAwakeKey = "ScheduleKeepAwake"
    static let chatZoomKey = "ChatTextZoom"
    static let windowAppearanceKey = "MainWindowAppearance"
    static let deviceEnergySaverKey = "DeviceEnergySaver"
    static let localModelServerKey = "LocalModelServer"
    static let shortSidebarRowsKey = "SidebarShortRows"
    private static let keys = [terminalFontFamilyKey, terminalFontSizeKey, sidebarTextSizeKey, browserZoomKey, previewZoomKey, textEditorKey,
                               showSubagentsKey, showInMenuBarKey, browserInspectableKey, memoryWarningKey, limitWarningKey, agentCheckpointsKey,
                               browserOpensTabsKey, chromeBookmarksKey, chromeProfileKey, suspendTabsKey,
                               bookmarkSourceKey, longCommandKey, confirmedProjectFilesKey,
                               customShortcutsKey, workspaceProfilesKey, treeExcludedKey,
                               passwordOfferKey, passwordAuthKey, passwordNeverKey, scheduleKeepAwakeKey, chatZoomKey, windowAppearanceKey, deviceEnergySaverKey,
                               localModelServerKey, shortSidebarRowsKey] + MenuBarOption.allCases.map(\.rawValue)
        + SidebarItem.allCases.map(\.rawValue) + assistantKeys + [SkillCatalog.choicesKey]

    static let fontSizeRange: ClosedRange<Double> = 6...72
    static let zoomRange: ClosedRange<Double> = 0.5...3

    let defaults: UserDefaults
    /// Suite name of an isolated instance, nil for the user's own settings.
    let suiteName: String?
    private var changePending = false

    override init() {
        if let dir = CmdsEnv.supportDirectoryOverride() {
            let name = Self.isolatedSuiteName(supportDirectory: dir)
            suiteName = name
            defaults = UserDefaults(suiteName: name) ?? .standard
        } else {
            suiteName = nil
            defaults = .standard
        }
        super.init()
        for key in Self.keys { defaults.addObserver(self, forKeyPath: key, options: [], context: nil) }
    }

    /// At quit, an isolated test instance whose settings were never changed leaves no empty
    /// `tokyo.n-n.cmds.isolated.<hash>.plist` behind (one per test folder piled up in ~/Library/Preferences).
    /// Settings a test wrote stay (it deletes them itself, docs/internals/testing.md).
    func removeEmptyIsolatedSuite() {
        guard let suiteName, defaults.persistentDomain(forName: suiteName)?.isEmpty ?? true else { return }
        defaults.removePersistentDomain(forName: suiteName)
        defaults.synchronize()
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/\(suiteName).plist")
        try? FileManager.default.removeItem(at: file)
    }

    /// `tokyo.n-n.cmds.isolated.<first 16 hex digits of SHA-256 of the support directory path>`.
    nonisolated static func isolatedSuiteName(supportDirectory: String) -> String {
        let digest = SHA256.hash(data: Data(supportDirectory.utf8))
        return "tokyo.n-n.cmds.isolated." + digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    // KVO fires on the thread that wrote the value (any thread for other processes): coalesce onto main.
    nonisolated override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                                           change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { AppSettings.shared.scheduleChange() }
        }
    }

    private func scheduleChange() {
        guard !changePending else { return }
        changePending = true
        DispatchQueue.main.async { [self] in
            changePending = false
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }

    // MARK: - Values

    /// Font family for terminals; nil = the Ghostty config's (or Ghostty's default) font.
    var terminalFontFamily: String? {
        get { defaults.string(forKey: Self.terminalFontFamilyKey).flatMap { $0.isEmpty ? nil : $0 } }
        set { set(newValue, forKey: Self.terminalFontFamilyKey) }
    }

    /// Font size in points for terminals; nil = the Ghostty config's size.
    var terminalFontSize: Double? {
        get {
            guard let value = (defaults.object(forKey: Self.terminalFontSizeKey) as? NSNumber)?.doubleValue,
                  value > 0, value.isFinite else { return nil }
            return min(max(value, Self.fontSizeRange.lowerBound), Self.fontSizeRange.upperBound)
        }
        set { set(newValue, forKey: Self.terminalFontSizeKey) }
    }

    /// The main window's look; dark unless chosen otherwise.
    var windowAppearance: WindowAppearance {
        get { defaults.string(forKey: Self.windowAppearanceKey).flatMap(WindowAppearance.init(rawValue:)) ?? .dark }
        set { set(newValue == .dark ? nil : newValue.rawValue, forKey: Self.windowAppearanceKey) }
    }

    var sidebarTextSize: SidebarTextSize {
        get { defaults.string(forKey: Self.sidebarTextSizeKey).flatMap(SidebarTextSize.init(rawValue:)) ?? .medium }
        set { set(newValue == .medium ? nil : newValue.rawValue, forKey: Self.sidebarTextSizeKey) }
    }

    /// Default page zoom of browser panes (1 = 100 %).
    var browserZoom: Double {
        get { zoom(forKey: Self.browserZoomKey) }
        set { set(newValue == 1 ? nil : newValue, forKey: Self.browserZoomKey) }
    }

    /// Text size of chat views (View › Bigger / Smaller / Actual Size while a chat view has the keyboard, #687;
    /// 1 = 100 %), for all of them.
    var chatZoom: Double {
        get { zoom(forKey: Self.chatZoomKey) }
        set {
            set(newValue == 1 ? nil : newValue, forKey: Self.chatZoomKey)
            NotificationCenter.default.post(name: .chatZoomChanged, object: nil)
        }
    }

    /// Default zoom of rendered previews (Markdown, diffs, text).
    var previewZoom: Double {
        get { zoom(forKey: Self.previewZoomKey) }
        set { set(newValue == 1 ? nil : newValue, forKey: Self.previewZoomKey) }
    }

    /// The editor a preview's Open button uses for texts (`TextEditorApp.id`); nil: the file's default app (#1359).
    var textEditor: String? {
        get { defaults.string(forKey: Self.textEditorKey) }
        set { set(newValue, forKey: Self.textEditorKey) }
    }

    /// Where Claude Code subagents are shown as cards (Settings › Agents, View › Show Subagents).
    var showSubagents: SubagentDisplay {
        get { defaults.string(forKey: Self.showSubagentsKey).flatMap(SubagentDisplay.init(rawValue:)) ?? .tiled }
        set { set(newValue == .tiled ? nil : newValue.rawValue, forKey: Self.showSubagentsKey) }
    }

    /// The menu bar item with the workspaces waiting for the user (Settings › Agents, #95). On by default, except in
    /// an isolated instance, whose item would sit next to the user's own.
    var showInMenuBar: Bool {
        get { defaults.object(forKey: Self.showInMenuBarKey) as? Bool ?? (suiteName == nil) }
        set { set(newValue == (suiteName == nil) ? nil : newValue, forKey: Self.showInMenuBarKey) }
    }

    /// Browser panes can be inspected with Safari's Web Inspector (Safari › Develop › this Mac; `isInspectable`, #167).
    /// Off by default.
    var browserInspectable: Bool {
        get { defaults.bool(forKey: Self.browserInspectableKey) }
        set { set(newValue ? true : nil, forKey: Self.browserInspectableKey) }
    }

    /// Names folder trees of files panes hide like hidden files (Settings › General › Files, #490): the text as typed,
    /// see `FolderTree.excludedPatterns`. Default `node_modules`; an empty text is stored (hides nothing).
    static let defaultTreeExcluded = "node_modules"
    var treeExcludedText: String {
        get { defaults.string(forKey: Self.treeExcludedKey) ?? Self.defaultTreeExcluded }
        set { set(newValue == Self.defaultTreeExcluded ? nil : newValue, forKey: Self.treeExcludedKey) }
    }
    var treeExcluded: [String] { FolderTree.excludedPatterns(treeExcludedText) }

    /// The Ollama server the dashboard and the console read (#1121, Settings › Agents): a host, host:port or URL as
    /// typed. Empty (the default): `OLLAMA_HOST`, else this Mac (`OllamaEndpoint.resolve`).
    var localModelServer: String {
        get { defaults.string(forKey: Self.localModelServerKey) ?? "" }
        set {
            let text = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            set(text.isEmpty ? nil : text, forKey: Self.localModelServerKey)
        }
    }

    /// Browser panes offer to save a password the user submits (#503, Settings › Browser › Passwords). On by default.
    var offerToSavePasswords: Bool {
        get { defaults.object(forKey: Self.passwordOfferKey) as? Bool ?? true }
        set { set(newValue ? nil : false, forKey: Self.passwordOfferKey) }
    }

    /// Keep the Mac from idle sleep before and during scheduled runs when Prevent Idle Sleep is off (#498). On by default.
    var scheduleKeepAwake: Bool {
        get { defaults.object(forKey: Self.scheduleKeepAwakeKey) as? Bool ?? true }
        set { set(newValue ? nil : false, forKey: Self.scheduleKeepAwakeKey) }
    }

    /// Touch ID or the Mac's password before a saved password is filled (#503). On by default.
    var passwordFillNeedsAuthentication: Bool {
        get { defaults.object(forKey: Self.passwordAuthKey) as? Bool ?? true }
        set { set(newValue ? nil : false, forKey: Self.passwordAuthKey) }
    }

    /// Sites (origins) the user answered Never for This Site; they are never offered again.
    var passwordNeverSites: [String] {
        get { defaults.stringArray(forKey: Self.passwordNeverKey) ?? [] }
        set { set(newValue.isEmpty ? nil : Array(Set(newValue)).sorted(), forKey: Self.passwordNeverKey) }
    }

    /// Settings › Agents › Checkpoints (#1096): a checkpoint of a git project at each Claude Code prompt. On unless
    /// turned off.
    var agentCheckpoints: Bool {
        get { defaults.object(forKey: Self.agentCheckpointsKey) as? Bool ?? true }
        set { set(newValue ? nil : false, forKey: Self.agentCheckpointsKey) }
    }

    /// Devices › Energy saver (#1097): emulators start with less memory and fewer cores, and devices cmds started shut
    /// down when unused for a while. On unless turned off.
    var deviceEnergySaver: Bool {
        get { defaults.object(forKey: Self.deviceEnergySaverKey) as? Bool ?? true }
        set { set(newValue ? nil : false, forKey: Self.deviceEnergySaverKey) }
    }

    /// A notification when memory pressure stays at warning or worse for a minute (Settings › General, #193).
    /// On by default; only "off" is stored.
    var memoryWarning: Bool {
        get { defaults.object(forKey: Self.memoryWarningKey) as? Bool ?? true }
        set { set(newValue ? nil : false, forKey: Self.memoryWarningKey) }
    }

    /// A notification before an account reaches its limit (`LimitWarnings`, #1434).
    var limitWarning: Bool {
        get { defaults.object(forKey: Self.limitWarningKey) as? Bool ?? true }
        set { set(newValue ? nil : false, forKey: Self.limitWarningKey) }
    }

    /// Pages opened by a link that wants a new window (`target="_blank"`), by `cmds browser open` or an agent's
    /// `browser_open` become a tab of a browser of the workspace instead of a split (Settings › Browser).
    /// On by default; only "off" is stored.
    var browserOpensTabs: Bool {
        get { defaults.object(forKey: Self.browserOpensTabsKey) as? Bool ?? true }
        set { set(newValue ? nil : false, forKey: Self.browserOpensTabsKey) }
    }

    /// Browser panes opened in a workspace get that workspace's own login profile unless a profile was chosen
    /// (`WorkspaceProfile`, Settings › Browser). On by default.
    var workspaceProfiles: Bool {
        get { defaults.object(forKey: Self.workspaceProfilesKey) as? Bool ?? true }
        set { set(newValue ? nil : false, forKey: Self.workspaceProfilesKey) }
    }

    /// Browser panes show Google Chrome's bookmarks bar when Chrome's bookmarks are found (Settings › Browser).
    /// On by default; only "off" is stored.
    var chromeBookmarks: Bool {
        get { defaults.object(forKey: Self.chromeBookmarksKey) as? Bool ?? true }
        set { set(newValue ? nil : false, forKey: Self.chromeBookmarksKey) }
    }

    /// The browser whose bookmarks the bar shows (Settings › Browser, #377); Google Chrome by default.
    var bookmarkSource: BookmarkSource {
        get { defaults.string(forKey: Self.bookmarkSourceKey).flatMap(BookmarkSource.init(rawValue:)) ?? .chrome }
        set { set(newValue == .chrome ? nil : newValue.rawValue, forKey: Self.bookmarkSourceKey) }
    }

    /// The Chrome profile folder whose bookmarks are shown (`Default`, `Profile 1`); nil = the one Chrome used last.
    var chromeProfile: String? {
        get { defaults.string(forKey: Self.chromeProfileKey).flatMap { $0.isEmpty ? nil : $0 } }
        set { set(newValue, forKey: Self.chromeProfileKey) }
    }

    /// Browser tabs not shown and not used for this many minutes are unloaded until shown again (Settings › Browser,
    /// #375); 0 = never. Default `TabSuspension.defaultMinutes`.
    var suspendTabsMinutes: Int {
        get {
            guard let value = (defaults.object(forKey: Self.suspendTabsKey) as? NSNumber)?.intValue else {
                return TabSuspension.defaultMinutes
            }
            return max(0, min(value, 24 * 60))
        }
        set { set(newValue == TabSuspension.defaultMinutes ? nil : newValue, forKey: Self.suspendTabsKey) }
    }

    /// `.cmds.json` files the user confirmed in Workspace › Run Project Commands: path → SHA-256 of the contents
    /// confirmed (#174 G20). A changed file is asked about again.
    var confirmedProjectFiles: [String: String] {
        get { defaults.dictionary(forKey: Self.confirmedProjectFilesKey) as? [String: String] ?? [:] }
        set { set(newValue.isEmpty ? nil : newValue, forKey: Self.confirmedProjectFilesKey) }
    }

    /// Menu shortcuts the user changed (`cmds shortcuts set`, #174 G14): item id → `KeyShortcut.spec`, "" for none.
    var customShortcuts: [String: String] {
        get { defaults.dictionary(forKey: Self.customShortcutsKey) as? [String: String] ?? [:] }
        set { set(newValue.isEmpty ? nil : newValue, forKey: Self.customShortcutsKey) }
    }

    /// A notification when a command that ran at least this many seconds finishes in a pane you are not looking at
    /// (Settings › General › Terminal); 0 = never. Default `LongCommand.defaultSeconds`.
    var longCommandSeconds: Int {
        get {
            guard let value = (defaults.object(forKey: Self.longCommandKey) as? NSNumber)?.intValue else {
                return LongCommand.defaultSeconds
            }
            return max(0, min(value, 24 * 3600))
        }
        set { set(newValue == LongCommand.defaultSeconds ? nil : newValue, forKey: Self.longCommandKey) }
    }

    /// An on-by-default switch (Settings › Sidebar, Settings › Menu Bar); only "off" is stored.
    func isOn<Option: OnByDefaultOption>(_ option: Option) -> Bool {
        defaults.object(forKey: option.rawValue) as? Bool ?? true
    }

    func set<Option: OnByDefaultOption>(_ option: Option, on: Bool) {
        set(on ? nil : false, forKey: option.rawValue)
    }

    /// One part of the sidebar the user can turn off (Settings › Sidebar, #107).
    func sidebar(_ item: SidebarItem) -> Bool { isOn(item) }

    /// Short rows in the sidebar (#1365): on for new installations (`startShortSidebarRows`), else off until the person chooses.
    /// Both choices are stored: they end the notice in the sidebar.
    var shortSidebarRows: Bool {
        get { defaults.bool(forKey: Self.shortSidebarRowsKey) }
        set { defaults.set(newValue, forKey: Self.shortSidebarRowsKey) }
    }
    var hasChosenShortSidebarRows: Bool { defaults.object(forKey: Self.shortSidebarRowsKey) != nil }

    /// The first launch of a new installation.
    func startShortSidebarRows() { if !hasChosenShortSidebarRows { shortSidebarRows = true } }

    /// One part of the menu bar item the user can turn off (Settings › Menu Bar, #105).
    func menuBar(_ option: MenuBarOption) -> Bool { isOn(option) }

    private func zoom(forKey key: String) -> Double {
        guard let value = (defaults.object(forKey: key) as? NSNumber)?.doubleValue, value > 0, value.isFinite else { return 1 }
        return min(max(value, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
    }

    /// Stores `value`, or removes the key for nil (the default).
    func set(_ value: Any?, forKey key: String) {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }

    // MARK: - Ghostty overrides

    /// Lines layered over the user's Ghostty config (empty when nothing is overridden). Values are written without
    /// quotes or newlines a config line could not hold.
    var ghosttyOverrides: String {
        var lines: [String] = []
        if let family = terminalFontFamilyName {
            // An empty value clears the font-family list (the user's config may have several), then ours.
            lines += ["font-family = \"\"", "font-family = \"\(family)\""]
        }
        if let size = terminalFontSize {
            lines.append("font-size = \(Self.format(size))")
        }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    /// `terminalFontFamily` as both terminal engines look it up; nil: their default.
    var terminalFontFamilyName: String? {
        let name = terminalFontFamily?.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\"", with: "").trimmingCharacters(in: .whitespaces)
        return name?.isEmpty == true ? nil : name
    }

    nonisolated static func format(_ size: Double) -> String {
        size == size.rounded() ? String(Int(size)) : String(format: "%.1f", size)
    }
}

extension SidebarTextSize {
    /// Current scale (main thread: sidebar layout).
    @MainActor static var scale: CGFloat { AppSettings.shared.sidebarTextSize.scale }

    /// `points` scaled for the current sidebar text size, rounded to half points.
    @MainActor static func size(_ points: CGFloat) -> CGFloat { (points * scale * 2).rounded() / 2 }
}

/// View › Bigger / Smaller / Actual Size (⌘+ / ⌘− / ⌘0) go to the first responder: a terminal changes its font size
/// (libghostty's `increase_font_size` / `decrease_font_size` / `reset_font_size`), browser and preview panes their
/// page zoom. The items are disabled when nothing in the responder chain handles them, so the keys then still reach
/// libghostty's own bindings.
@MainActor @objc protocol TextSizeActions {
    func cmdsTextBigger(_ sender: Any?)
    func cmdsTextSmaller(_ sender: Any?)
    func cmdsTextActualSize(_ sender: Any?)
}

/// Page zoom steps for ⌘+ / ⌘− in browser and preview panes (Safari's).
enum PageZoomSteps {
    static let steps: [Double] = [0.5, 0.75, 0.85, 1, 1.15, 1.25, 1.5, 1.75, 2, 2.5, 3]

    static func bigger(_ zoom: Double) -> Double { steps.first { $0 > zoom + 0.001 } ?? steps.last! }
    static func smaller(_ zoom: Double) -> Double { steps.last { $0 < zoom - 0.001 } ?? steps.first! }
}

extension Notification.Name {
    /// AppSettings.chatZoom changed: chat views draw their texts again.
    static let chatZoomChanged = Notification.Name("cmdsChatZoomChanged")
}
