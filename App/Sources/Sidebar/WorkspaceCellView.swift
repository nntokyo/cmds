import AppKit
import CmdsCore

/// Sidebar row: state dot/spinner + title + agent state + ⌘N hint (× on hover), the agent's task (else the cwd), branch,
/// ports, agent figures, CPU/memory, latest notification (≤ 2 lines).
final class WorkspaceCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("WorkspaceCell")

    // Fonts, line heights and the usage tab stop follow cmds › Settings… › Sidebar text size.
    private static var titleFont: NSFont { .systemFont(ofSize: SidebarTextSize.size(13), weight: .semibold) }
    private static var detailFont: NSFont { .systemFont(ofSize: SidebarTextSize.size(11)) }
    private static var badgeFont: NSFont { .systemFont(ofSize: SidebarTextSize.size(10), weight: .medium) }
    private static var monoFont: NSFont { .monospacedSystemFont(ofSize: SidebarTextSize.size(10.5), weight: .regular) }
    private static var usageFont: NSFont { .monospacedDigitSystemFont(ofSize: SidebarTextSize.size(10.5), weight: .regular) }
    /// Memory starts at a fixed tab stop so changing CPU digits never shift it.
    private static var usageTabStop: CGFloat { (64 * SidebarTextSize.scale).rounded() }
    private static let horizontalInset: CGFloat = 10
    /// Members of a named group (#525) are indented under its header by this much.
    static let groupIndent: CGFloat = 12
    private lazy var stackLeading = stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.horizontalInset)
    private lazy var stripLeading = progressStrip.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.horizontalInset)
    /// Extra space at the left (a group member: `groupIndent`).
    var indent: CGFloat = 0 {
        didSet {
            guard indent != oldValue else { return }
            stackLeading.constant = Self.horizontalInset + indent
            stripLeading.constant = Self.horizontalInset + indent
        }
    }
    private static let verticalInset: CGFloat = 6
    private static let spacing: CGFloat = 2
    private static var titleHeight: CGFloat { (17 * SidebarTextSize.scale).rounded() }
    private static var detailHeight: CGFloat { (14 * SidebarTextSize.scale).rounded() }
    /// Sidebar text size scale the label fonts were set for.
    private var appliedScale: CGFloat = 0

    /// The row's × was clicked (the sidebar confirms and closes the workspace).
    var onClose: ((String) -> Void)?
    /// A listening port was clicked (the sidebar opens it in a browser split of the workspace; #171).
    var onOpenPort: ((_ workspaceID: String, _ port: Int) -> Void)?
    private var workspaceID: String?
    /// The agent works: the spinner turns while the window is seen (an unseen one still commits frames, #1158).
    private var spinnerWanted = false
    private lazy var spinnerVisibility = AnimationVisibility(whileActive: false) { [weak self] in self?.applySpinner() }

    /// Holds the state dot or, while the agent works, a small spinner (the slot keeps its width so the title never moves).
    private let indicator = NSView()
    private let dot = NSView()
    private let spinner = NSProgressIndicator()
    private let titleLabel = NSTextField(labelWithString: "")
    /// `Working` / `Needs Input` / `Done` / `Idle` / `Stopped`.
    private let stateLabel = NSTextField(labelWithString: "")
    /// `Sub 3`: running Claude Code subagents (hidden with Show Subagents off).
    private let subagentLabel = NSTextField(labelWithString: "")
    private let shortcutLabel = NSTextField(labelWithString: "")
    private let closeButton = NSButton()
    private var hovering = false
    private var trackingArea: NSTrackingArea?
    /// The agent's task (its terminal title); replaces the cwd line, which moves to the tooltip.
    private let topicLabel = NSTextField(labelWithString: "")
    private let statusRow = NSStackView()
    /// `ssh home` (hosts of the workspace's SSH panes; "disconnected" while one is down).
    private let hostLabel = NSTextField(labelWithString: "")
    private let branchLabel = NSTextField(labelWithString: "")
    private let directoryLabel = PathLabel(labelWithString: "")
    private let portsLabel = PortsLabel(labelWithString: "")
    private let usageLabel = NSTextField(labelWithString: "")
    /// The workspace's agent pane: `Claude Opus 4.5` over `ctx 53% · $117.99` (account limits are in the footer).
    private let agentNameLabel = NSTextField(labelWithString: "")
    private let agentLabel = NSTextField(labelWithString: "")
    /// The Claude account of the agent's session (`ClaudeAccountMenu`): its colour and name; a click opens the menu
    /// to continue the session with another account.
    private let accountButton = NSButton()
    private var accountKey: String?
    private var agentRow = NSStackView()
    private var agentKey: String?
    private var agentTooltip: String?
    /// What the agent tooltip was built from (`updateAgent`, #1158): each agent pane's figures and the age shown, and
    /// the account's windows with what of them changes with time alone (`AgentFormat.limitLinesClock`).
    private struct TooltipPane: Equatable {
        var id: String
        var usage: AgentUsage
        var localModel: String?
        var account: String?
        var shown: Bool
        var age: String
    }
    private struct TooltipLimits: Equatable {
        var name: String
        var windows: [UsageLimit]
        var clock: [String]
    }
    private var paneBlocks = Memo<[TooltipPane], [String]>()
    private var limitsBlock = Memo<TooltipLimits?, String?>()
    private let notificationLabel = NSTextField(wrappingLabelWithString: "")
    /// The workspace's progress report (OSC 9;4) along the row's bottom edge.
    private let progressStrip = ProgressStripView()
    private let stack = NSStackView()
    /// What `usageLabel` currently shows; samples that change nothing visible skip the update.
    private var usageKey: String?

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier

        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.layer?.backgroundColor = NSColor.systemOrange.cgColor
        spinner.style = .spinning
        spinner.controlSize = .mini
        spinner.isIndeterminate = true
        spinner.isDisplayedWhenStopped = false
        for view in [dot, spinner] {
            view.translatesAutoresizingMaskIntoConstraints = false
            indicator.addSubview(view)
        }
        indicator.translatesAutoresizingMaskIntoConstraints = false

        appliedScale = SidebarTextSize.scale
        titleLabel.font = Self.titleFont
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stateLabel.font = Self.badgeFont
        stateLabel.setContentHuggingPriority(.required, for: .horizontal)
        stateLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        shortcutLabel.font = .systemFont(ofSize: SidebarTextSize.size(10))
        shortcutLabel.textColor = .tertiaryLabelColor
        shortcutLabel.alignment = .right
        shortcutLabel.setContentHuggingPriority(.required, for: .horizontal)
        shortcutLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: String(localized: "Close Workspace"))?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        closeButton.isBordered = false
        closeButton.imagePosition = .imageOnly
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.toolTip = String(localized: "Close Workspace")
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.isHidden = true
        closeButton.translatesAutoresizingMaskIntoConstraints = false

        topicLabel.font = Self.detailFont
        topicLabel.textColor = .labelColor.dynamicAlpha(0.85)
        topicLabel.lineBreakMode = .byTruncatingMiddle
        topicLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for label in [hostLabel, branchLabel, directoryLabel, portsLabel] {
            label.font = Self.detailFont
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingMiddle
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        directoryLabel.lineBreakMode = .byTruncatingHead
        portsLabel.font = Self.monoFont
        portsLabel.textColor = .systemGreen
        portsLabel.toolTip = String(localized: "Click a port to open it in a browser split")
        portsLabel.onClick = { [weak self] port in
            guard let self, let id = self.workspaceID else { return }
            self.onOpenPort?(id, port)
        }
        usageLabel.font = Self.usageFont
        usageLabel.lineBreakMode = .byClipping
        usageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for label in [agentNameLabel, agentLabel] {
            label.font = Self.usageFont
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        notificationLabel.font = Self.detailFont
        notificationLabel.textColor = .labelColor.withAlphaComponent(0.8)
        notificationLabel.maximumNumberOfLines = 2
        notificationLabel.lineBreakMode = .byWordWrapping
        notificationLabel.cell?.truncatesLastVisibleLine = true
        notificationLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        notificationLabel.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        accountButton.isBordered = false
        accountButton.imagePosition = .imageLeading
        accountButton.imageHugsTitle = true
        accountButton.target = self
        accountButton.action = #selector(accountClicked)
        accountButton.setContentHuggingPriority(.required, for: .horizontal)
        accountButton.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        accountButton.isHidden = true
        agentRow = NSStackView(views: [agentNameLabel, accountButton])
        agentRow.orientation = .horizontal
        agentRow.spacing = 6
        agentRow.alignment = .centerY
        agentRow.detachesHiddenViews = true

        let titleRow = NSStackView(views: [indicator, titleLabel, shortcutLabel])
        titleRow.orientation = .horizontal
        titleRow.spacing = 6
        titleRow.alignment = .centerY
        // Second line: `Working  <task>` (the task replaces the cwd line).
        subagentLabel.font = Self.badgeFont
        subagentLabel.textColor = .systemPurple
        subagentLabel.setContentHuggingPriority(.required, for: .horizontal)
        subagentLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        subagentLabel.isHidden = true
        statusRow.setViews([stateLabel, subagentLabel, topicLabel, directoryLabel], in: .leading)
        for label in [topicLabel, directoryLabel] {
            label.setContentHuggingPriority(.init(1), for: .horizontal)
        }
        statusRow.orientation = .horizontal
        statusRow.spacing = 5
        statusRow.alignment = .firstBaseline
        statusRow.detachesHiddenViews = true
        NSLayoutConstraint.activate([
            indicator.widthAnchor.constraint(equalToConstant: 10),
            indicator.heightAnchor.constraint(equalToConstant: 10),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
            dot.centerXAnchor.constraint(equalTo: indicator.centerXAnchor),
            dot.centerYAnchor.constraint(equalTo: indicator.centerYAnchor),
            spinner.centerXAnchor.constraint(equalTo: indicator.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: indicator.centerYAnchor),
            spinner.widthAnchor.constraint(equalToConstant: 10),
            spinner.heightAnchor.constraint(equalToConstant: 10),
            shortcutLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 16),
        ])

        stack.setViews([titleRow, statusRow, hostLabel, branchLabel, portsLabel, agentRow, agentLabel, usageLabel, notificationLabel], in: .top)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Self.spacing
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        // The × sits over the ⌘N hint (shown instead of it while hovering), so nothing moves.
        addSubview(closeButton)
        progressStrip.translatesAutoresizingMaskIntoConstraints = false
        addSubview(progressStrip)
        NSLayoutConstraint.activate([
            stripLeading,
            progressStrip.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.horizontalInset),
            progressStrip.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            progressStrip.heightAnchor.constraint(equalToConstant: ProgressStripView.height),
        ])
        NSLayoutConstraint.activate([
            stackLeading,
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.horizontalInset),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: Self.verticalInset),
            titleRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            statusRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            notificationLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            agentLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            agentRow.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            closeButton.centerYAnchor.constraint(equalTo: shortcutLabel.centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: shortcutLabel.trailingAnchor, constant: 2),
            closeButton.widthAnchor.constraint(equalToConstant: 16),
            closeButton.heightAnchor.constraint(equalToConstant: 16),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Attributed strings are built when the cell may not be in the window yet (other appearance); rebuild them
    /// once it is (right after the table put it there: rows are no longer filled in again on every state change,
    /// #1170).
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        agentKey = nil
        usageKey = nil
        spinnerVisibility.follow(window)
        // Only a window it was not filled in for (its first, or another one, with another appearance): a cell the
        // table recycles within its window was just filled in by `tableView(_:viewFor:)`.
        if let window, window !== appliedWindow {
            appliedWindow = window
            scheduleReapply()
        }
    }

    private weak var appliedWindow: NSWindow?

    /// The spinner while the agent works and the window is seen. Unseen, the working (accent) dot takes its place, as
    /// in a picture of the row (`debug.sidebar_row`); the dot of the other states otherwise.
    @MainActor
    private func applySpinner() {
        if spinnerWanted, spinnerVisibility.isLive {
            dot.isHidden = true
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
            let color = spinnerWanted ? NSColor.controlAccentColor : dotColor
            dot.isHidden = color == nil
            if let color { LayerColors.set(dot, background: color) }
        }
    }
    /// The state dot's colour when the agent does not work (`applyState`).
    private var dotColor: NSColor?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        agentKey = nil
        usageKey = nil
        // Out of a window: the next window it enters gets a full re-apply.
        if window != nil { scheduleReapply() } else { appliedWindow = nil }
    }

    // MARK: Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        setHovering(true)
    }

    override func mouseExited(with event: NSEvent) {
        setHovering(false)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        setHovering(false)
    }

    private func setHovering(_ hovering: Bool) {
        guard hovering != self.hovering else { return }
        self.hovering = hovering
        closeButton.isHidden = !hovering
        shortcutLabel.alphaValue = hovering ? 0 : 1
    }

    @objc private func closeClicked() {
        guard let workspaceID else { return }
        onClose?(workspaceID)
    }

    // MARK: Content

    /// Re-sets the label fonts after the sidebar text size changed (init sets them for the size at creation).
    @MainActor
    private func applyTextSize() {
        let scale = SidebarTextSize.scale
        guard scale != appliedScale else { return }
        appliedScale = scale
        titleLabel.font = Self.titleFont
        stateLabel.font = Self.badgeFont
        subagentLabel.font = Self.badgeFont
        shortcutLabel.font = .systemFont(ofSize: SidebarTextSize.size(10))
        for label in [topicLabel, hostLabel, branchLabel, directoryLabel, notificationLabel] { label.font = Self.detailFont }
        portsLabel.font = Self.monoFont
        for label in [usageLabel, agentNameLabel, agentLabel] { label.font = Self.usageFont }
        agentKey = nil
        usageKey = nil
    }

    #if DEBUG
    /// For `debug.sidebar_port`: the row's ports label, as shown.
    var debugPortsLabel: PortsLabel? { portsLabel.isHidden ? nil : portsLabel }
    #endif

    /// The sidebar settings a row depends on (Settings › Sidebar, Show Subagents, the text size), read once per
    /// refresh by the sidebar instead of once per row and line (#1170).
    struct Settings: Equatable {
        var directory: Bool
        var branch: Bool
        var ports: Bool
        var pullRequest: Bool
        var notification: Bool
        var agentUsage: Bool
        var workspaceUsage: Bool
        var subagents: Bool
        var scale: CGFloat

        @MainActor
        static var current: Settings {
            let settings = AppSettings.shared
            return Settings(directory: settings.sidebar(.directory), branch: settings.sidebar(.branch),
                            ports: settings.sidebar(.ports), pullRequest: settings.sidebar(.pullRequest),
                            notification: settings.sidebar(.notification), agentUsage: settings.sidebar(.agentUsage),
                            workspaceUsage: SidebarPreferences.showsWorkspaceUsage,
                            subagents: settings.showSubagents != .off, scale: SidebarTextSize.scale)
        }
    }

    /// What a row shows apart from its usage and agent lines (`updateUsage`, which keep keys of their own), with
    /// everything it is made from (#1170). Made on every refresh; only what differs from the model applied last is set
    /// again, so a row that did not change keeps its labels, attributed strings, images and tooltips as they are.
    struct Model: Equatable {
        struct Host: Equatable {
            var label: String
            var otherHosts: Int
            var connected: Bool
        }

        /// The branch line and its tooltip.
        struct Branch: Equatable {
            var name: String?
            var isRemote: Bool
            var summary: GitSummary?
            /// nil with the pull request line off (Settings › Sidebar).
            var pullRequest: PullRequestSummary?
            var overlaps: [GitOverlap]
            var overlapTitles: [String: String]
        }

        var scale: CGFloat
        var title: String
        var shortcut: String
        var badge: AgentActivityStyle.Badge?
        var working: Bool
        var attention: Bool
        var activity: AgentActivity
        var subagents: Int
        var topic: String?
        var directory: String?
        var showsDirectory: Bool
        var host: Host?
        var branch: Branch
        var showsBranch: Bool
        var progress: TerminalProgress?
        var ports: [Int]
        var showsPorts: Bool
        var showsUsage: Bool
        var showsAgent: Bool
        var showsStatusRow: Bool
        var notification: String?
        var notificationLevel: NotificationLevel
    }

    @MainActor
    static func model(for workspace: Workspace, index: Int, settings: Settings) -> Model {
        let badge = AgentActivityStyle.badge(for: workspace)
        let topic = workspace.agentTopic
        let subagents = subagentCount(workspace, settings)
        // A remote path is shown as is (`~` abbreviation is for this Mac's home).
        let directory = workspace.isRemote ? workspace.workingDirectory : workspace.workingDirectory?.abbreviatingHome
        let ssh = workspace.sshPanes
        var host: Model.Host?
        if let shown = ssh.first(where: { $0.id == workspace.focusedPaneID }) ?? ssh.first, let session = shown.ssh {
            let others = Set(ssh.compactMap { $0.ssh?.launch.host }).subtracting([session.launch.host]).count
            host = Model.Host(label: session.launch.label, otherHosts: others, connected: session.connected)
        }
        let branch = Model.Branch(name: workspace.gitBranch, isRemote: workspace.isRemote,
                                  summary: workspace.gitSummary,
                                  pullRequest: settings.pullRequest ? workspace.pullRequest : nil,
                                  overlaps: workspace.gitOverlaps,
                                  overlapTitles: workspace.gitOverlaps.isEmpty ? [:] : workspace.gitOverlapTitles)
        return Model(scale: settings.scale, title: workspace.displayTitle, shortcut: index < 9 ? "⌘\(index + 1)" : "",
                     badge: badge, working: AgentActivityStyle.isWorking(workspace), attention: workspace.attention,
                     activity: workspace.agentActivity, subagents: subagents, topic: topic, directory: directory,
                     showsDirectory: settings.directory, host: host, branch: branch,
                     showsBranch: showsBranch(workspace, settings), progress: workspace.progress,
                     ports: workspace.ports,
                     showsPorts: showsPorts(workspace, settings), showsUsage: showsUsage(workspace, settings),
                     showsAgent: showsAgent(workspace, settings),
                     showsStatusRow: showsStatusRow(workspace, settings),
                     notification: notificationText(workspace, settings),
                     notificationLevel: workspace.notificationLevel)
    }

    /// Bumped when the system accent colour changes (`SidebarViewController`): each row then re-applies in full.
    @MainActor static var colorGeneration = 0
    private var appliedColorGeneration = 0

    /// The model last applied (nil: set everything on the next `configure`).
    private var applied: Model?
    /// The ⌘N index of the last `configure`, for a re-apply of its own (`reapply`).
    private var appliedIndex = 0
    private var reapplyScheduled = false

    /// `usage`: also the usage and agent lines (their workspace changed, or every row is refreshed); other rows get
    /// those with the next usage sample, or now when their model changed. Returns whether it did.
    @MainActor @discardableResult
    func configure(with workspace: Workspace, index: Int, settings: Settings? = nil, usage: Bool = true) -> Bool {
        let settings = settings ?? .current
        applyTextSize()
        if appliedColorGeneration != Self.colorGeneration {
            // The system accent colour changed: everything again, with the progress strip's colours.
            appliedColorGeneration = Self.colorGeneration
            applied = nil
            agentKey = nil
            usageKey = nil
            accountKey = nil
            progressStrip.refreshColors()
        }
        workspaceID = workspace.id
        appliedIndex = index
        let model = Self.model(for: workspace, index: index, settings: settings)
        let old = applied
        let changed = model != old
        if changed {
            applied = model
            apply(model, old: old, workspace: workspace)
        }
        if usage || changed { updateUsage(with: workspace) }
        return changed
    }

    /// Sets everything again from the workspace: the row's background or appearance changed, or it moved to a window
    /// (attributed strings and colours are made again for it). About as much as a row's share of master's reload on
    /// every state change, but only on a selection, appearance or window change of this row.
    @MainActor
    private func reapply() {
        applied = nil
        agentKey = nil
        usageKey = nil
        accountKey = nil
        guard let workspaceID, let workspace = AppController.shared.workspace(id: workspaceID) else { return }
        configure(with: workspace, index: appliedIndex)
    }

    /// `reapply` once, after what is going on now (a table reload putting the row in its window).
    private func scheduleReapply() {
        guard !reapplyScheduled else { return }
        reapplyScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.reapplyScheduled = false
                if self.window != nil { self.reapply() }
            }
        }
    }

    /// Sets what differs between `model` and `old` (all of it without `old`).
    @MainActor
    private func apply(_ model: Model, old: Model?, workspace: Workspace) {
        func changed<T: Equatable>(_ path: KeyPath<Model, T>) -> Bool {
            old.map { $0[keyPath: path] != model[keyPath: path] } ?? true
        }
        if changed(\.title) { titleLabel.stringValue = model.title }
        if changed(\.shortcut) { shortcutLabel.stringValue = model.shortcut }
        if changed(\.badge) || changed(\.working) || changed(\.attention) || changed(\.activity)
            || changed(\.subagents) {
            applyState(workspace, model)
        }
        if changed(\.topic) || changed(\.directory) {
            topicLabel.isHidden = model.topic == nil
            topicLabel.stringValue = model.topic ?? ""
            topicLabel.toolTip = [model.topic, model.directory].compactMap { $0 }.joined(separator: "\n")
        }
        if changed(\.host) || changed(\.scale) {
            hostLabel.isHidden = model.host == nil
            hostLabel.attributedStringValue = Self.hostText(model.host)
        }
        if changed(\.showsBranch) { branchLabel.isHidden = !model.showsBranch }
        if changed(\.progress) {
            progressStrip.progress = model.progress
            progressStrip.toolTip = model.progress.map(Self.progressToolTip)
        }
        if changed(\.branch) || changed(\.scale) {
            branchLabel.attributedStringValue = Self.branchText(model.branch)
            branchLabel.toolTip = Self.branchToolTip(model.branch)
        }
        // The agent's task takes the directory's place (the cwd is then in the task's tooltip).
        if changed(\.directory) || changed(\.topic) || changed(\.showsDirectory) {
            directoryLabel.path = model.directory ?? ""
            directoryLabel.toolTip = model.directory
            directoryLabel.isHidden = model.directory == nil || model.topic != nil || !model.showsDirectory
        }
        if changed(\.showsStatusRow) { statusRow.isHidden = !model.showsStatusRow }
        if changed(\.showsPorts) { portsLabel.isHidden = !model.showsPorts }
        portsLabel.ports = model.ports // sets its text only when they differ
        if changed(\.showsUsage) { usageLabel.isHidden = !model.showsUsage }
        if changed(\.showsAgent) {
            agentLabel.isHidden = !model.showsAgent
            agentNameLabel.isHidden = agentLabel.isHidden
            agentRow.isHidden = agentLabel.isHidden
        }
        if changed(\.notification) {
            notificationLabel.isHidden = model.notification == nil
            notificationLabel.stringValue = model.notification ?? ""
        }
        if changed(\.notificationLevel) || changed(\.attention) {
            notificationColor = Self.notificationColor(level: model.notificationLevel, attention: model.attention)
            applyNotificationColor()
        }
    }

    /// Dot / spinner and the state text. The spinner runs only while the agent works.
    @MainActor
    private func applyState(_ workspace: Workspace, _ model: Model) {
        spinnerWanted = model.working
        dotColor = AgentActivityStyle.dotColor(for: workspace)
        applySpinner()
        let badge = model.badge
        self.badge = badge
        stateLabel.isHidden = badge == nil
        if let badge {
            if stateLabel.stringValue != badge.text { stateLabel.stringValue = badge.text }
            applyBadgeColor()
        }
        indicator.setAccessibilityElement(badge != nil || model.attention)
        indicator.setAccessibilityLabel(badge?.text)
        let subagents = model.subagents
        subagentLabel.isHidden = subagents == 0
        subagentLabel.stringValue = subagents == 0 ? "" : String(localized: "Sub \(subagents)", comment: "sidebar: running subagents")
        subagentLabel.toolTip = subagents == 0 ? nil : String(localized: "\(subagents) subagents running")
    }

    /// Running subagents, 0 with Show Subagents off.
    @MainActor
    private static func subagentCount(_ workspace: Workspace, _ settings: Settings) -> Int {
        settings.subagents ? workspace.runningSubagentCount : 0
    }

    private var badge: AgentActivityStyle.Badge?

    /// On an emphasized (accent) selection the state colours would vanish: use the label colour there.
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            applyBadgeColor()
            applyNotificationColor()
            // A provider colour gets no automatic selected-text swap: set by hand, as for the notification line.
            topicLabel.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor
                : .labelColor.dynamicAlpha(0.85)
            progressStrip.emphasized = backgroundStyle == .emphasized
            // The coloured runs are made again for the row's new background (#1170: a row is no longer filled in again
            // on every state change, which did this before).
            if backgroundStyle != oldValue { reapply() }
        }
    }

    private var notificationColor = NSColor.secondaryLabelColor

    /// Like the state badge: the level's colour would vanish on an emphasized selection (the ✓ ⚠︎ ✗ stay).
    private func applyNotificationColor() {
        notificationLabel.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : notificationColor
    }

    private func applyBadgeColor() {
        guard let badge else { return }
        stateLabel.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : badge.color
    }

    @MainActor
    static func height(for workspace: Workspace, width: CGFloat, settings: Settings? = nil) -> CGFloat {
        let settings = settings ?? .current
        var lines: [CGFloat] = [titleHeight]
        if showsStatusRow(workspace, settings) { lines.append(detailHeight) }
        if !workspace.sshPanes.isEmpty { lines.append(detailHeight) }
        if showsBranch(workspace, settings) { lines.append(detailHeight) }
        if showsPorts(workspace, settings) { lines.append(detailHeight) }
        if showsUsage(workspace, settings) { lines.append(detailHeight) }
        if showsAgent(workspace, settings) { lines += [detailHeight, detailHeight] }
        if let text = notificationText(workspace, settings) {
            let available = max(width - 2 * horizontalInset - 24, 40) // source-list rows are inset
            let bounds = (text as NSString).boundingRect(
                with: NSSize(width: available, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin], attributes: [.font: detailFont])
            lines.append(bounds.height > detailHeight * 1.5 ? detailHeight * 2 : detailHeight)
        }
        return lines.reduce(0, +) + CGFloat(lines.count - 1) * spacing + 2 * verticalInset
    }

    /// Second line: agent state + task, else the cwd.
    @MainActor
    private static func showsStatusRow(_ workspace: Workspace, _ settings: Settings) -> Bool {
        AgentActivityStyle.badge(for: workspace) != nil || workspace.agentTopic != nil
            || (workspace.workingDirectory != nil && settings.directory) || subagentCount(workspace, settings) > 0
    }

    // Lines the user can hide in Settings › Sidebar (#107).
    @MainActor
    private static func showsBranch(_ workspace: Workspace, _ settings: Settings) -> Bool {
        workspace.gitBranch != nil && settings.branch
    }

    @MainActor
    private static func showsPorts(_ workspace: Workspace, _ settings: Settings) -> Bool {
        !workspace.ports.isEmpty && settings.ports
    }

    /// A success, warning or error in its colour (#174 G21); other text brighter while the ring is lit.
    static func notificationColor(level: NotificationLevel, attention: Bool) -> NSColor {
        switch level {
        case .success: return .systemGreen
        case .warning: return .systemOrange
        case .error: return .systemRed
        case .info: return attention ? .labelColor : .secondaryLabelColor
        }
    }

    @MainActor
    private static func notificationText(_ workspace: Workspace, _ settings: Settings) -> String? {
        settings.notification ? workspace.notificationText.map(workspace.notificationLevel.decorate) : nil
    }

    /// The usage line depends only on structure (a terminal exists), never on sampled values, so new
    /// samples never change row heights.
    /// Per-workspace CPU/memory is off by default: everything runs on this Mac and the footer already shows the
    /// Mac's totals. SSH workspaces never show it (the local numbers would only be the ssh client).
    /// The rail's tooltip lists it under the same condition.
    @MainActor
    static func showsUsage(_ workspace: Workspace) -> Bool {
        showsUsage(workspace, workspaceUsage: SidebarPreferences.showsWorkspaceUsage)
    }

    @MainActor
    private static func showsUsage(_ workspace: Workspace, _ settings: Settings) -> Bool {
        showsUsage(workspace, workspaceUsage: settings.workspaceUsage)
    }

    @MainActor
    private static func showsUsage(_ workspace: Workspace, workspaceUsage: Bool) -> Bool {
        workspaceUsage && workspace.hasTerminal && workspace.remoteHost == nil
    }

    /// The agent line appears/disappears only with structural changes (an agent pane appears or goes away).
    @MainActor
    private static func showsAgent(_ workspace: Workspace, _ settings: Settings) -> Bool {
        settings.agentUsage && !workspace.agentPanes.isEmpty
    }

    /// Agent line: the focused (else latest) agent pane's model, context and cost; account limits (tooltip only)
    /// come from the newest report of that agent kind. Touches the label only when its text or colours change.
    @MainActor
    private func updateAgent(with workspace: Workspace) {
        guard let primary = workspace.primaryAgent else {
            agentKey = nil
            updateAccountButton(nil, controller: AppController.shared)
            return
        }
        let usage = primary.usage
        // Session figures only: the account limits (5h/7d) are the same for every row and shown in the footer.
        let parts = AgentFormat.summaryParts(usage, limits: [], strings: .localized)
        let others = workspace.agentPanes.count - 1
        // The Claude account the pane runs under (AppController+Accounts), after the model: `Opus @work`; with
        // accounts set up the account button shows it instead (and switches it).
        let controller = AppController.shared
        // An agent on a local model (#1121) uses no account: "local" after its model instead, no account button.
        let local = primary.pane.localModel != nil
        let accountPane = local ? nil : ClaudeAccountMenu.pane(of: workspace, controller: controller)
        updateAccountButton(accountPane, controller: controller)
        let account = accountPane == nil && !local ? primary.pane.claudeAccount : nil
        let key = "\(local)|" + parts.map { "\($0.text)\($0.level.rawValue)" }.joined() + "|\(usage.isStale)|\(others)|\(account ?? "")"
        if key != agentKey {
            agentKey = key
            var name = Array(AgentFormat.withAccount(Array(parts.prefix { $0.style == .name }), account))
            if local {
                name.append(AgentFormat.Part(String(localized: " · local", comment: "sidebar agent line (#1121): after the model of an agent on a local model"), .label))
            }
            var figures = Array(parts.drop { $0.style == .name })
            if figures.first?.style == .separator { figures.removeFirst() }
            if figures.isEmpty { figures = [AgentFormat.Part("–", .label)] }
            agentNameLabel.attributedStringValue = Self.agentText(name, stale: usage.isStale, others: others)
            agentLabel.attributedStringValue = Self.agentText(figures, stale: usage.isStale, others: 0)
        }
        let now = Date()
        // Built again only when what it says changes (#1158): a pane's figures or their age; the account's windows, the
        // time to their resets or how much of them has passed.
        let panes = workspace.agentPanes.compactMap { pane -> TooltipPane? in
            guard let usage = pane.agentUsage else { return nil }
            return TooltipPane(id: pane.id, usage: usage, localModel: pane.localModel?.launch.model, account: pane.claudeAccount,
                               shown: pane.id == primary.pane.id,
                               age: AgentFormat.age(usage.updatedAt, now: now, strings: .localized))
        }
        let blocks = paneBlocks.value(for: panes) {
            panes.map { pane in
                let usage = pane.usage
                let account = pane.localModel.map { [String(localized: "Local model: \($0)", comment: "sidebar agent tooltip (#1121)")] }
                    ?? pane.account.map { [String(localized: "Account: \($0)")] } ?? []
                // The last few tool calls (#1096): what the agent is doing, at a glance.
                let recent = usage.isStale ? [] : (usage.steps ?? []).suffix(4).map(\.summary)
                let steps = recent.isEmpty ? [] : [String(localized: "Recent steps: \(recent.joined(separator: " → "))",
                                                          comment: "sidebar agent tooltip (#1096)")]
                return (AgentFormat.detailLines(usage, now: now, strings: .localized) + steps + account + [pane.shown ? String(localized: "Pane \(pane.id) (shown)") : String(localized: "Pane \(pane.id)")])
                    .joined(separator: "\n")
            }
        }
        let limits = AppController.shared.accountLimits(of: primary.pane, agent: usage.agent, now: now)
        let limitsKey = limits.map {
            TooltipLimits(name: $0.displayName, windows: $0.limits, clock: AgentFormat.limitLinesClock($0.limits, now: now))
        }
        let limitsText = limitsBlock.value(for: limitsKey) {
            limits.map {
                ([String(localized: "\($0.displayName) account")] + AgentFormat.limitLines($0.limits, now: now, strings: .localized))
                    .joined(separator: "\n")
            }
        }
        let tooltip = (blocks + [limitsText].compactMap { $0 }).joined(separator: "\n\n")
        if tooltip != agentTooltip {
            agentTooltip = tooltip
            agentLabel.toolTip = tooltip
            agentNameLabel.toolTip = tooltip
        }
    }

    /// The account button: the account's colour and name ("switching to …" while a switch waits); hidden without
    /// accounts, for another agent or an SSH pane.
    @MainActor
    private func updateAccountButton(_ pane: Pane?, controller: AppController) {
        guard let pane else {
            accountKey = nil
            accountButton.isHidden = true
            return
        }
        let badge = ClaudeAccountMenu.badge(for: pane, controller: controller)
        let key = "\(badge.title)|\(badge.toolTip)|\(badge.color)|\(appliedScale)"
        accountButton.isHidden = false
        guard key != accountKey else { return }
        accountKey = key
        let font = Self.usageFont
        accountButton.attributedTitle = NSAttributedString(string: badge.title, attributes: [.font: font, .foregroundColor: badge.color])
        accountButton.image = ClaudeAccountMenu.image(badge.color, pointSize: font.pointSize)
        accountButton.toolTip = badge.toolTip
        accountButton.setAccessibilityLabel(badge.accessibilityLabel)
    }

    @objc private func accountClicked() {
        guard let id = workspaceID, let workspace = AppController.shared.workspace(id: id),
              let menu = ClaudeAccountMenu.menu(for: workspace, controller: AppController.shared, in: window) else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: accountButton.bounds.maxY + 2), in: accountButton)
    }

    #if DEBUG
    /// For `debug.sidebar_account`: the account button's title, nil while hidden.
    var debugAccountTitle: String? { accountButton.isHidden ? nil : accountButton.attributedTitle.string }

    /// For `debug.sidebar_row`: the branch line (nil while hidden), its tooltip, and the row drawn as PNG.
    func debugRow() -> (branch: String?, branchToolTip: String?, notification: String?, png: Data?) {
        layoutSubtreeIfNeeded()
        var png: Data?
        if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: rep)
            png = rep.representation(using: .png, properties: [:])
        }
        return (branchLabel.isHidden ? nil : branchLabel.attributedStringValue.string, branchLabel.toolTip,
                notificationLabel.isHidden ? nil : notificationLabel.stringValue, png)
    }
    #endif

    private static func agentText(_ parts: [AgentFormat.Part], stale: Bool, others: Int) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let result = NSMutableAttributedString()
        for part in parts {
            var color: NSColor
            var font = usageFont
            switch part.style {
            case .name:
                color = .labelColor.dynamicAlpha(0.85)
                font = NSFont.monospacedDigitSystemFont(ofSize: SidebarTextSize.size(10.5), weight: .medium)
            case .label, .separator: color = .tertiaryLabelColor
            case .value: color = .secondaryLabelColor
            }
            switch part.level {
            case .warning: color = .systemOrange
            case .critical: color = .systemRed
            case .normal: break
            }
            if stale { color = part.style == .name ? .secondaryLabelColor : .tertiaryLabelColor }
            result.append(NSAttributedString(string: part.text, attributes: [.font: font, .foregroundColor: color,
                                                                              .paragraphStyle: paragraph]))
        }
        if others > 0 {
            result.append(NSAttributedString(string: "  +\(others)", attributes: [
                .font: usageFont, .foregroundColor: NSColor.tertiaryLabelColor, .paragraphStyle: paragraph]))
        }
        return result
    }

    /// `CPU 12%  1.2 GB` and the agent line. Called for every sample; touches labels only when what they show changes.
    @MainActor
    func updateUsage(with workspace: Workspace) {
        updateAgent(with: workspace)
        // Per-workspace usage is off by default (`showsUsage`): nothing to make for a hidden line; it is made when the
        // line shows again (`configure` after a settings change).
        guard !usageLabel.isHidden else {
            usageKey = nil
            return
        }
        let cpu = workspace.cpuPercent.map(ResourceFormat.percent) ?? "–"
        let memory = workspace.memoryBytes.map(ResourceFormat.bytes) ?? "–"
        let busy = workspace.isCPUBusy
        let top = AppController.shared.topProcessLines(workspaceID: workspace.id)
        let key = "\(cpu)|\(memory)|\(busy)|\(workspace.processCount)|\(top.joined(separator: "|"))"
        guard key != usageKey else { return }
        usageKey = key
        usageLabel.attributedStringValue = Self.usageText(cpu: cpu, memory: memory, busy: busy)
        if workspace.memoryBytes == nil {
            usageLabel.toolTip = Self.measuringToolTip
        } else {
            let count = workspace.processCount
            let precise = workspace.cpuPercent.map { String(format: "%.1f%%", $0) } ?? "–"
            usageLabel.toolTip = String(localized: "CPU \(precise) (100% = one core)") + "\n"
                + String(localized: "Memory \(memory) (physical footprint)") + "\n"
                + String(localized: "\(count) processes in this workspace's terminals")
                + (workspace.sshPanes.isEmpty ? "" : "\n" + String(localized: "SSH panes count only the local ssh client, not the server"))
                + (top.isEmpty ? "" : "\n" + String(localized: "Heaviest:", comment: "workspace usage tooltip, before its top processes")
                    + top.map { "\n   " + $0 }.joined())
        }
    }

    private static let measuringToolTip =
        String(localized: "CPU and memory of the processes in this workspace's terminals (measuring…)")

    private static func usageText(cpu: String, memory: String, busy: Bool) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .left, location: usageTabStop)]
        paragraph.lineBreakMode = .byClipping
        let label: [NSAttributedString.Key: Any] = [.font: usageFont, .paragraphStyle: paragraph,
                                                     .foregroundColor: NSColor.tertiaryLabelColor]
        var value = label
        value[.foregroundColor] = NSColor.secondaryLabelColor
        var cpuValue = value
        if busy { cpuValue[.foregroundColor] = NSColor.systemOrange }
        let result = NSMutableAttributedString(string: "CPU ", attributes: label)
        result.append(NSAttributedString(string: cpu, attributes: cpuValue))
        result.append(NSAttributedString(string: "\t", attributes: label))
        result.append(NSAttributedString(string: memory, attributes: value))
        return result
    }

    /// `⌁ ssh home` for the focused SSH pane (else the first), `+N` for more hosts, orange "disconnected" while down.
    @MainActor
    private static func hostText(_ host: Model.Host?) -> NSAttributedString {
        guard let host else { return NSAttributedString() }
        let label = host.label + (host.otherHosts > 0 ? "  +\(host.otherHosts)" : "")
        let text = NSMutableAttributedString(attributedString: symbolText("network", label))
        if !host.connected {
            text.append(NSAttributedString(string: disconnectedText, attributes: [
                .font: detailFont, .foregroundColor: NSColor.systemOrange]))
        }
        return text
    }

    private static let disconnectedText = String(localized: " · disconnected")

    /// `⑂ main  ±3 ↑1 ↓2`: the branch, then uncommitted changes and commits ahead / behind (orange: changes).
    @MainActor
    private static func branchText(_ workspace: Model.Branch) -> NSAttributedString {
        let text = NSMutableAttributedString(attributedString: symbolText("arrow.triangle.branch",
                                                                          workspace.name ?? ""))
        guard !workspace.isRemote else { return text }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        if let summary = workspace.summary, !summary.badge.isEmpty {
            text.append(NSAttributedString(string: "  " + summary.badge, attributes: [
                .font: monoFont, .paragraphStyle: paragraph,
                .foregroundColor: summary.changes > 0 ? NSColor.systemOrange : NSColor.secondaryLabelColor,
            ]))
        }
        if let pr = workspace.pullRequest {
            let color: NSColor
            switch (pr.state, pr.checks) {
            case (.merged, _): color = .systemPurple
            case (.closed, _): color = .tertiaryLabelColor
            case (_, .failing?): color = .systemRed
            case (_, .pending?): color = .systemOrange
            case (_, .passing?): color = .systemGreen
            default: color = .secondaryLabelColor
            }
            text.append(NSAttributedString(string: "  " + pr.badge, attributes: [
                .font: monoFont, .paragraphStyle: paragraph, .foregroundColor: color]))
        }
        // Files another worktree of the repository changed too: they will conflict when the branches meet.
        let shared = Set(workspace.overlaps.flatMap(\.files)).count
        if shared > 0 {
            text.append(NSAttributedString(string: "  ⚠︎\(max(shared, workspace.overlaps.map(\.count).max() ?? 0))",
                                           attributes: [.font: monoFont, .paragraphStyle: paragraph,
                                                        .foregroundColor: NSColor.systemRed]))
        }
        // A long branch name is cut in its middle, so the badges at the end stay visible.
        let middle = NSMutableParagraphStyle()
        middle.lineBreakMode = .byTruncatingMiddle
        text.addAttribute(.paragraphStyle, value: middle, range: NSRange(location: 0, length: text.length))
        return text
    }

    private static func progressToolTip(_ progress: TerminalProgress) -> String {
        let percent = progress.percent.map { "\($0)%" } ?? ""
        switch progress.state {
        case .normal: return String(localized: "Progress: \(percent)", comment: "sidebar progress bar tooltip; argument like 42%")
        case .error: return String(localized: "Failed", comment: "sidebar progress bar tooltip: the program reported an error")
        case .indeterminate: return String(localized: "Working…", comment: "sidebar progress bar tooltip: progress unknown")
        case .paused: return String(localized: "Paused at \(percent)", comment: "sidebar progress bar tooltip; argument like 42%")
        }
    }

    private static func branchToolTip(_ workspace: Model.Branch) -> String? {
        guard !workspace.isRemote, let summary = workspace.summary else { return nil }
        var lines: [String] = []
        if let pr = workspace.pullRequest {
            let state: String
            switch pr.state {
            case .open: state = String(localized: "open", comment: "pull request state in the sidebar tooltip")
            case .draft: state = String(localized: "draft", comment: "pull request state in the sidebar tooltip")
            case .merged: state = String(localized: "merged", comment: "pull request state in the sidebar tooltip")
            case .closed: state = String(localized: "closed", comment: "pull request state in the sidebar tooltip")
            }
            var line = String(localized: "Pull request #\(pr.number) (\(state))", comment: "sidebar branch tooltip")
            if pr.passed + pr.failed + pr.pending > 0 {
                line += String(localized: ": checks \(pr.passed) passed, \(pr.failed) failed, \(pr.pending) running",
                               comment: "sidebar branch tooltip, after the pull request")
            }
            lines.append(line)
        }
        for overlap in workspace.overlaps {
            let title = overlap.workspaces.map { "“\(workspace.overlapTitles[$0] ?? $0)”" }.joined(separator: ", ")
            var files = overlap.files.joined(separator: ", ")
            if overlap.count > overlap.files.count { files += " (+\(overlap.count - overlap.files.count))" }
            lines.append(String(localized: "Also changed in \(title): \(files)",
                                comment: "sidebar branch tooltip: files another worktree of the same repository changed too; arguments: quoted workspace titles, file list"))
        }
        lines += [String(localized: "Uncommitted changes: \(summary.changes)",
                            comment: "sidebar branch tooltip; files changed, staged or untracked")]
        if let upstream = summary.upstream {
            lines.append(String(localized: "Compared with \(upstream): \(summary.ahead ?? 0) ahead, \(summary.behind ?? 0) behind",
                                comment: "sidebar branch tooltip; commits ahead / behind the upstream branch"))
        } else {
            lines.append(String(localized: "No upstream branch", comment: "sidebar branch tooltip"))
        }
        return lines.joined(separator: "\n")
    }

    /// The SF Symbols of the host and branch lines at a text size (`symbolText`), made once (#1170).
    @MainActor private static var symbolImages: [String: NSImage] = [:]

    @MainActor
    private static func symbolImage(_ symbol: String) -> NSImage? {
        let size = SidebarTextSize.size(9)
        let key = "\(symbol)@\(size)"
        if let image = symbolImages[key] { return image }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .regular))
        symbolImages[key] = image
        return image
    }

    @MainActor
    private static func symbolText(_ symbol: String, _ text: String) -> NSAttributedString {
        let result = NSMutableAttributedString()
        if let image = symbolImage(symbol) {
            let attachment = NSTextAttachment()
            attachment.image = image
            result.append(NSAttributedString(attachment: attachment))
            result.append(NSAttributedString(string: " "))
        }
        result.append(NSAttributedString(string: text))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        result.addAttributes([.font: detailFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph],
                             range: NSRange(location: 0, length: result.length))
        return result
    }
}

/// The sidebar row's `:3000  :5173` (`Workspace.portsText`): a click on a port opens it (`onClick`), with a pointing
/// hand over the label. The click does not select the row; opening the port shows the workspace anyway.
final class PortsLabel: NSTextField {
    var ports: [Int] = [] {
        didSet {
            guard ports != oldValue else { return }
            stringValue = Workspace.portsText(ports)
            window?.invalidateCursorRects(for: self)
        }
    }
    var onClick: ((Int) -> Void)?

    override func resetCursorRects() {
        if !ports.isEmpty { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func mouseDown(with event: NSEvent) {
        guard let port = port(at: convert(event.locationInWindow, from: nil).x) else { return super.mouseDown(with: event) }
        onClick?(port)
    }

    #if DEBUG
    /// For `debug.sidebar_port`: clicks the middle of port `index`'s text, as the mouse would. Returns the port opened.
    func debugClick(index: Int) -> Int? {
        let spans = portSpans()
        guard spans.indices.contains(index), let port = port(at: (spans[index].start + spans[index].end) / 2) else {
            return nil
        }
        onClick?(port)
        return port
    }
    #endif

    /// The port whose text (`:3000` plus half the gap on each side) is under `x`; the last one past the end.
    func port(at x: CGFloat) -> Int? {
        let spans = portSpans()
        guard let last = spans.last else { return nil }
        let gap = textWidth(Workspace.portSeparator) / 2
        return spans.first { x <= $0.end + gap }?.port ?? last.port
    }

    /// Where each port's `:3000` is drawn, from its start to its end in the label's coordinates.
    private func portSpans() -> [(port: Int, start: CGFloat, end: CGFloat)] {
        let inset = cell?.titleRect(forBounds: bounds).minX ?? 0
        return ports.indices.map { index in
            let before = index == 0 ? "" : Workspace.portsText(Array(ports.prefix(index))) + Workspace.portSeparator
            let through = Workspace.portsText(Array(ports.prefix(index + 1)))
            return (ports[index], inset + textWidth(before), inset + textWidth(through))
        }
    }

    private func textWidth(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font ?? NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)]).width
    }
}
