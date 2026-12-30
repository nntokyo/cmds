import AppKit
import CmdsCore

/// Sidebar footer: machine-wide CPU and memory with thin meters. The memory meter follows the memory
/// pressure (green normal, yellow warning, red critical); the tooltip has the breakdown.
/// `update` only touches labels and meter fills whose value changed.
final class SystemUsageView: NSView {
    private let cpuRow = MeterRow(title: String(localized: "CPU", comment: "sidebar meter title"))
    private let memoryRow = MeterRow(title: String(localized: "Mem", comment: "sidebar meter title (memory)"))
    private var tooltipText: String?
    /// Account limits of the coding agents, above CPU/memory; hidden while none is known.
    private let agentStack = NSStackView()
    private var agentRows: [String: AgentLimitsRow] = [:]
    private let stack = NSStackView()
    /// "Awake (lid closed OK)" while closing the lid does not sleep the Mac; click to turn it off.
    private let awakeButton = KeepAwakeIndicator.makeButton()
    /// The next schedule run (`⏱ Morning tests · 09:00`); click opens Window › Schedules. Hidden when none.
    private let scheduleButton = NextScheduleIndicator.makeButton()
    /// "3 leftover processes · 1.2 GB" (#193); click lists them with Stop buttons. Hidden when none.
    private let leftoverButton = LeftoverIndicator.makeButton()
    /// That short rows exist (#1365), while the rows do not fit.
    private let shortRowsButton = ShortRowsNotice.makeButton()

    /// Title column: "CPU"/"Mem" alone, wide enough for "Claude"/"Codex" when agent rows show (meters stay aligned).
    /// Grows for longer translations ("メモリ").
    /// Both follow the sidebar text size (cmds › Settings…).
    static var titleWidth: CGFloat {
        // Measured once per text size (#1170: asked on every footer refresh); the titles' language is the app's, which
        // changes only with a restart.
        let scale = SidebarTextSize.scale
        return titleWidths.value(for: scale) {
            max((26 * scale).rounded(),
                MeterRow.measuredTitleWidth([String(localized: "CPU", comment: "sidebar meter title"),
                                             String(localized: "Mem", comment: "sidebar meter title (memory)")]))
        }
    }
    private static var titleWidths = Memo<CGFloat, CGFloat>()
    static var agentTitleWidth: CGFloat { max((34 * SidebarTextSize.scale).rounded(), titleWidth) }

    /// After the sidebar text size changed: new fonts for CPU/Mem and the awake button; agent rows are rebuilt by
    /// the next `update(agentLimits:)` (which also sets the title column width).
    func applyTextSize() {
        for row in agentRows.values { agentStack.removeView(row) }
        agentRows = [:]
        cpuRow.applyTextSize()
        memoryRow.applyTextSize()
        KeepAwakeIndicator.applyTextSize(to: awakeButton)
        NextScheduleIndicator.applyTextSize(to: scheduleButton)
        LeftoverIndicator.applyTextSize(to: leftoverButton)
        ShortRowsNotice.applyTextSize(to: shortRowsButton)
        let width = Self.titleWidth
        cpuRow.titleWidth = width
        memoryRow.titleWidth = width
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        agentStack.orientation = .vertical
        agentStack.alignment = .leading
        agentStack.spacing = 5
        agentStack.isHidden = true
        stack.setViews([shortRowsButton, scheduleButton, awakeButton, agentStack, cpuRow, memoryRow, leftoverButton], in: .top)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            cpuRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            memoryRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            // Same value column width in both rows, so the two meters line up and have equal length.
            cpuRow.valueWidthAnchor.constraint(equalTo: memoryRow.valueWidthAnchor),
            agentStack.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "System usage"))
        update(sample: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// One row per agent kind with active limits (`Claude 5h ▰▱ 40%  7d ▰▱ 12%`). Rows are added/removed only when an
    /// agent's limits appear or all of its windows reset; otherwise only values and fills change.
    func update(agentLimits: [AgentLimits], now: Date = Date()) {
        let kinds = agentLimits.map(\.id)
        for (kind, row) in agentRows where !kinds.contains(kind) {
            agentStack.removeView(row)
            agentRows[kind] = nil
        }
        for (index, limits) in agentLimits.enumerated() {
            let row: AgentLimitsRow
            if let existing = agentRows[limits.id] {
                row = existing
            } else {
                row = AgentLimitsRow(title: limits.shortName)
                agentRows[limits.id] = row
                agentStack.insertView(row, at: min(index, agentStack.views.count), in: .top)
                row.widthAnchor.constraint(equalTo: agentStack.widthAnchor).isActive = true
            }
            row.update(limits, now: now)
        }
        let labelWidth = agentRows.values.map(\.labelTextWidth).max() ?? 0
        for row in agentRows.values { row.setLabelWidth(labelWidth) }
        agentStack.isHidden = agentLimits.isEmpty
        let width = agentLimits.isEmpty ? Self.titleWidth : Self.agentTitleWidth
        cpuRow.titleWidth = width
        memoryRow.titleWidth = width
    }

    func update(keepAwake: KeepAwakeStatus) {
        KeepAwakeIndicator.apply(keepAwake, to: awakeButton, compact: false)
    }

    /// Settings › Sidebar › Footer › CPU and memory (#107).
    func setShowsSystem(_ shows: Bool) {
        guard cpuRow.isHidden == shows else { return }
        cpuRow.isHidden = !shows
        memoryRow.isHidden = !shows
    }

    func update(offersShortRows: Bool) {
        if shortRowsButton.isHidden == offersShortRows { shortRowsButton.isHidden = !offersShortRows }
    }

    func update(leftovers: ProcessList) {
        LeftoverIndicator.apply(leftovers, to: leftoverButton)
    }

    func update(nextSchedule hint: ScheduleText.NextRunHint?) {
        NextScheduleIndicator.apply(hint, to: scheduleButton)
    }

    /// The sample last shown (`showsSample`: one was): a footer refresh without a new sample (an agent report) sets
    /// nothing (#1170).
    private var shownSample: SystemSample?
    private var showsSample = false

    func update(sample: SystemSample?) {
        guard !showsSample || shownSample != sample else { return }
        showsSample = true
        shownSample = sample
        guard let sample else {
            cpuRow.set(value: "–", fraction: 0, color: Self.cpuColor)
            memoryRow.set(value: "–", fraction: 0, color: Self.color(for: .unknown))
            setTooltip(String(localized: "Measuring CPU and memory…"))
            return
        }
        let stats = sample.stats
        let pressure = stats.pressure
        cpuRow.set(value: ResourceFormat.wholePercent(stats.cpuPercent), fraction: stats.cpuPercent / 100,
                   color: Self.cpuColor)
        memoryRow.set(value: ResourceFormat.memory(used: stats.memoryUsedBytes, total: stats.memoryTotalBytes),
                      fraction: stats.memoryFraction, color: Self.color(for: pressure),
                      valueColor: pressure == .warning || pressure == .critical ? Self.color(for: pressure) : nil)
        let memory = ResourceFormat.memory(used: stats.memoryUsedBytes, total: stats.memoryTotalBytes)
        let cpu = ResourceFormat.wholePercent(stats.cpuPercent)
        let value = String(localized: "CPU \(cpu), memory \(memory), pressure \(pressure.localizedName)")
        if accessibilityValue() as? String != value { setAccessibilityValue(value) }
        setTooltip(Self.tooltip(for: sample))
    }

    private func setTooltip(_ text: String) {
        guard text != tooltipText else { return }
        tooltipText = text
        toolTip = text
        cpuRow.toolTip = text
        memoryRow.toolTip = text
    }

    private static let cpuColor = NSColor.controlAccentColor

    private static func color(for pressure: MemoryPressure) -> NSColor {
        pressure == .unknown ? .secondaryLabelColor : pressure.meterColor
    }

    private static func tooltip(for sample: SystemSample) -> String {
        let stats = sample.stats
        let bytes = ResourceFormat.bytes
        var lines = [
            String(localized: "CPU \(String(format: "%.1f", stats.cpuPercent))% of all \(sample.cpuCount) cores"),
            String(localized: "Memory used \(bytes(stats.memoryUsedBytes)) of \(bytes(stats.memoryTotalBytes))"),
            "   " + String(localized: "App \(bytes(sample.appMemoryBytes)) · Wired \(bytes(sample.wiredBytes)) · Compressed \(bytes(sample.compressedBytes))"),
        ]
        if let used = sample.swapUsedBytes, let total = sample.swapTotalBytes, total > 0 {
            lines.append(String(localized: "Swap used \(bytes(used)) of \(bytes(total))"))
        }
        lines.append(String(localized: "Memory pressure: \(stats.pressure.localizedName)"))
        return lines.joined(separator: "\n")
    }
}

/// Footer of the compact sidebar: tiny meters without text — the most used window per agent (coloured by level),
/// then CPU and memory (coloured by memory pressure). Values are in the tooltip.
final class CompactUsageView: NSView {
    private let stack = NSStackView()
    private var agentMeters: [String: MeterView] = [:]
    private let cpuMeter = MeterView()
    private let memoryMeter = MeterView()
    private var agentText: [String] = []
    private var systemText = String(localized: "Measuring CPU and memory…")
    private var awakeText: String?
    private let awakeButton = KeepAwakeIndicator.makeButton()

    /// The rail's only text-sized element is the awake icon.
    func applyTextSize() { KeepAwakeIndicator.applyTextSize(to: awakeButton) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        stack.addView(awakeButton, in: .top)
        for meter in [cpuMeter, memoryMeter] { add(meter) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "Usage"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func add(_ meter: MeterView, at index: Int? = nil) {
        if let index { stack.insertView(meter, at: index, in: .top) } else { stack.addView(meter, in: .top) }
        meter.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            meter.heightAnchor.constraint(equalToConstant: 4),
            meter.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    /// As in `SystemUsageView` (#1170).
    private var shownSample: SystemSample?
    private var showsSample = false

    func update(sample: SystemSample?) {
        guard !showsSample || shownSample != sample else { return }
        showsSample = true
        shownSample = sample
        if let stats = sample?.stats {
            cpuMeter.set(fraction: stats.cpuPercent / 100, color: .controlAccentColor)
            let pressure = stats.pressure
            memoryMeter.set(fraction: stats.memoryFraction, color: pressure.meterColor)
            let memory = ResourceFormat.memory(used: stats.memoryUsedBytes, total: stats.memoryTotalBytes)
            systemText = String(localized: "CPU \(ResourceFormat.wholePercent(stats.cpuPercent)) · Mem \(memory) (\(pressure.localizedName))")
        }
        updateTooltip()
    }

    func update(keepAwake: KeepAwakeStatus) {
        KeepAwakeIndicator.apply(keepAwake, to: awakeButton, compact: true)
        let text = awakeButton.isHidden ? nil : awakeButton.toolTip
        guard text != awakeText else { return }
        awakeText = text
        updateTooltip()
    }

    func update(agentLimits: [AgentLimits]) {
        let kinds = agentLimits.map(\.id)
        for (kind, meter) in agentMeters where !kinds.contains(kind) {
            stack.removeView(meter)
            agentMeters[kind] = nil
        }
        agentText = []
        for (index, limits) in agentLimits.enumerated() {
            let meter = agentMeters[limits.id] ?? {
                let meter = MeterView()
                add(meter, at: min(index, stack.views.count))
                agentMeters[limits.id] = meter
                return meter
            }()
            let top = limits.limits.max { $0.usedPercent < $1.usedPercent }
            let level = UsageLevel(percent: top?.usedPercent)
            meter.set(fraction: (top?.usedPercent ?? 0) / 100,
                      color: level.color)
            agentText.append("\(limits.displayName) \(AgentFormat.limitsSummary(limits.limits, strings: .localized))")
        }
        updateTooltip()
    }

    private func updateTooltip() {
        let text = ([awakeText].compactMap { $0 } + agentText + [systemText]).joined(separator: "\n")
        guard text != toolTip else { return }
        toolTip = text
        setAccessibilityValue(text)
    }
}

/// Footer indicator while closing the lid does not sleep the Mac (`SleepDisabled`): moon icon + "Awake (lid closed OK)"
/// (icon only in the compact rail). Orange because a closed Mac that never sleeps can overheat in a bag.
/// Clicking it turns the option off (if cmds turned it on) or explains the setting.
@MainActor
enum KeepAwakeIndicator {
    static func makeButton() -> NSButton {
        let button = NSButton(title: String(localized: "Awake (lid closed OK)"), target: KeepAwakeManager.shared,
                              action: #selector(KeepAwakeManager.toggleLidClose(_:)))
        button.isBordered = false
        button.bezelStyle = .inline
        button.contentTintColor = .systemOrange
        applyTextSize(to: button)
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.isHidden = true
        return button
    }

    static func applyTextSize(to button: NSButton) {
        button.font = .systemFont(ofSize: SidebarTextSize.size(10), weight: .medium)
        button.image = NSImage(systemSymbolName: "moon.zzz", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: SidebarTextSize.size(10), weight: .medium))
    }

    static func apply(_ status: KeepAwakeStatus, to button: NSButton, compact: Bool) {
        let active = status.lidCloseDisabled == true
        if button.isHidden == active { button.isHidden = !active }
        guard active else { return }
        let title = compact ? "" : String(localized: "Awake (lid closed OK)")
        if button.title != title {
            button.title = title
            button.imagePosition = compact ? .imageOnly : .imageLeading
        }
        let tip = status.lidCloseByCmds == true
            ? String(localized: "Awake (lid closed OK): cmds turned sleep off (pmset disablesleep 1). Closing the lid does not sleep this Mac until you turn it off or quit cmds. Click to turn it off.")
            : String(localized: "Awake (lid closed OK): sleep is disabled system-wide, not by cmds (SleepDisabled = 1). Restore with: \(SleepDisabledCommand.manualRestore)")
        if button.toolTip != tip {
            button.toolTip = tip
            button.setAccessibilityLabel(tip)
        }
    }
}

/// `CPU ▰▰▰▱▱▱  23%`: title, flexible meter, value.
private final class MeterRow: NSView {
    private let titleLabel: NSTextField
    private let meter = MeterView()
    private let valueLabel = NSTextField(labelWithString: "")
    private var titleWidthConstraint: NSLayoutConstraint!

    var titleWidth: CGFloat {
        get { titleWidthConstraint.constant }
        set { if titleWidthConstraint.constant != newValue { titleWidthConstraint.constant = newValue } }
    }

    static var titleFont: NSFont { .systemFont(ofSize: SidebarTextSize.size(10), weight: .medium) }

    func applyTextSize() {
        titleLabel.font = Self.titleFont
        valueLabel.font = .monospacedDigitSystemFont(ofSize: SidebarTextSize.size(10.5), weight: .regular)
    }

    /// Width the title column needs for these titles.
    static func measuredTitleWidth(_ titles: [String]) -> CGFloat {
        titles.map { ceil(($0 as NSString).size(withAttributes: [.font: titleFont]).width) + 1 }.max() ?? 0
    }

    init(title: String) {
        titleLabel = NSTextField(labelWithString: title)
        super.init(frame: .zero)
        titleWidthConstraint = titleLabel.widthAnchor.constraint(equalToConstant: SystemUsageView.titleWidth)
        applyTextSize()
        titleLabel.textColor = .tertiaryLabelColor
        valueLabel.textColor = .secondaryLabelColor
        valueLabel.alignment = .right
        // Hugging below required lets the shared value-column width stretch the narrower label.
        valueLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        meter.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for view in [titleLabel, meter, valueLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleWidthConstraint,
            titleLabel.firstBaselineAnchor.constraint(equalTo: valueLabel.firstBaselineAnchor),
            meter.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 4),
            meter.trailingAnchor.constraint(equalTo: valueLabel.leadingAnchor, constant: -8),
            meter.centerYAnchor.constraint(equalTo: valueLabel.centerYAnchor),
            meter.heightAnchor.constraint(equalToConstant: 4),
            meter.widthAnchor.constraint(greaterThanOrEqualToConstant: 16),
            valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            valueLabel.topAnchor.constraint(equalTo: topAnchor),
            valueLabel.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var valueWidthAnchor: NSLayoutDimension { valueLabel.widthAnchor }

    func set(value: String, fraction: Double, color: NSColor, valueColor: NSColor? = nil) {
        if valueLabel.stringValue != value { valueLabel.stringValue = value }
        let textColor = valueColor ?? .secondaryLabelColor
        if valueLabel.textColor != textColor { valueLabel.textColor = textColor }
        meter.set(fraction: fraction, color: color)
    }
}

/// `Claude 5h ▰▰▱ 40%` / `7d ▰▱▱ 12%` / `$ ▱▱▱ $12/$50`: one line per window (5-hour, 7-day, then spend and others).
/// Meters: green, orange from 80 %, red from 95 %. Tooltip: reset times.
private final class AgentLimitsRow: NSView {
    private let titleLabel: NSTextField
    private let lines = NSStackView()
    private var segments: [LimitSegment] = []
    private var tooltipText: String?
    /// What the tooltip says (#1158): the windows, what of them changes with time alone (`limitLinesClock`), the age.
    private struct TooltipKey: Equatable {
        var name: String
        var plan: String?
        var windows: [UsageLimit]
        var clock: [String]
        var age: String
    }
    private var tooltip = Memo<TooltipKey, String>()

    init(title: String) {
        titleLabel = NSTextField(labelWithString: title)
        super.init(frame: .zero)
        titleLabel.font = .systemFont(ofSize: SidebarTextSize.size(10), weight: .medium)
        titleLabel.textColor = .tertiaryLabelColor
        titleLabel.lineBreakMode = .byClipping
        lines.orientation = .vertical
        lines.alignment = .leading
        lines.spacing = 4
        for view in [titleLabel, lines] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.widthAnchor.constraint(equalToConstant: SystemUsageView.agentTitleWidth),
            titleLabel.topAnchor.constraint(equalTo: topAnchor),
            lines.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 4),
            lines.trailingAnchor.constraint(equalTo: trailingAnchor),
            lines.topAnchor.constraint(equalTo: topAnchor),
            lines.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(_ limits: AgentLimits, now: Date) {
        let windows = limits.ordered
        if windows.count != segments.count { rebuild(count: windows.count) }
        for (segment, limit) in zip(segments, windows) {
            let level = UsageLevel(percent: limit.usedPercent)
            segment.set(label: limit.id == UsageLimit.spend ? "$" : AgentFormat.limitLabel(limit, strings: .localized, short: true), value: limit.id == UsageLimit.spend ? AgentFormat.limitValue(limit)
                        : AgentFormat.percent(limit.usedPercent), fraction: limit.usedPercent / 100, level: level)
        }
        // Old figures (no agent ran for a while) are dimmed.
        let old = now.timeIntervalSince(limits.updatedAt) > 3600
        if alphaValue != (old ? 0.6 : 1) { alphaValue = old ? 0.6 : 1 }
        // Built again only when what it says changes (#1158).
        let age = AgentFormat.age(limits.updatedAt, now: now, strings: .localized)
        let key = TooltipKey(name: limits.displayName, plan: limits.plan, windows: windows,
                             clock: AgentFormat.limitLinesClock(windows, now: now), age: age)
        let text = tooltip.value(for: key) {
            var lines = [limits.plan.map { String(localized: "\(limits.displayName) account limits (\($0))") }
                         ?? String(localized: "\(limits.displayName) account limits")]
            lines += AgentFormat.limitLines(windows, now: now, strings: .localized)
            lines.append(String(localized: "Updated \(age)"))
            return lines.joined(separator: "\n")
        }
        if text != tooltipText {
            tooltipText = text
            toolTip = text
            setAccessibilityLabel(text)
        }
    }

    /// The width of its longest window label (`3P 5h`).
    var labelTextWidth: CGFloat { segments.map(\.labelTextWidth).max() ?? 0 }

    /// One label column for every window (the footer gives all rows the same, so all meters line up).
    func setLabelWidth(_ width: CGFloat) {
        for segment in segments { segment.labelWidth = width }
    }

    /// One window per line (meters as long as the CPU/Mem ones, readable at the narrowest sidebar).
    private func rebuild(count: Int) {
        lines.views.forEach { lines.removeView($0) }
        segments = (0..<count).map { _ in LimitSegment() }
        for segment in segments {
            lines.addView(segment, in: .top)
            segment.widthAnchor.constraint(equalTo: lines.widthAnchor).isActive = true
        }
    }
}

/// `5h ▰▰▱ 40%`.
private final class LimitSegment: NSView {
    private let label = NSTextField(labelWithString: "")
    private var labelWidthConstraint: NSLayoutConstraint!
    private static var minimumLabelWidth: CGFloat { (16 * SidebarTextSize.scale).rounded() }
    private let meter = MeterView()
    private let value = NSTextField(labelWithString: "")
    private var level: UsageLevel?

    init() {
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: SidebarTextSize.size(10), weight: .medium)
        label.textColor = .tertiaryLabelColor
        label.lineBreakMode = .byClipping
        // Label column: at least `5h` wide; the row widens it to its longest label so meters of all windows line up.
        labelWidthConstraint = label.widthAnchor.constraint(equalToConstant: Self.minimumLabelWidth)
        labelWidthConstraint.isActive = true
        value.font = .monospacedDigitSystemFont(ofSize: SidebarTextSize.size(10.5), weight: .regular)
        value.alignment = .right
        value.setContentCompressionResistancePriority(.required, for: .horizontal)
        for view in [label, meter, value] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        // Fixed value column ("100%"), so changing digits never move the meter.
        let valueWidth = ("100%" as NSString).size(withAttributes: [.font: value.font!]).width.rounded(.up) + 1
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.firstBaselineAnchor.constraint(equalTo: value.firstBaselineAnchor),
            meter.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 3),
            meter.trailingAnchor.constraint(equalTo: value.leadingAnchor, constant: -4),
            meter.centerYAnchor.constraint(equalTo: value.centerYAnchor),
            meter.heightAnchor.constraint(equalToConstant: 4),
            meter.widthAnchor.constraint(greaterThanOrEqualToConstant: 8),
            value.widthAnchor.constraint(greaterThanOrEqualToConstant: valueWidth),
            value.trailingAnchor.constraint(equalTo: trailingAnchor),
            value.topAnchor.constraint(equalTo: topAnchor),
            value.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// The label's text width now. Measured again only for another text (#1155): the footer asks at every reading and agent report.
    var labelTextWidth: CGFloat {
        if let measuredWidth { return measuredWidth }
        let width = label.intrinsicContentSize.width.rounded(.up)
        measuredWidth = width
        return width
    }

    private var measuredWidth: CGFloat?

    var labelWidth: CGFloat {
        get { labelWidthConstraint.constant }
        set {
            let width = max(Self.minimumLabelWidth, newValue)
            if labelWidthConstraint.constant != width { labelWidthConstraint.constant = width }
        }
    }

    func set(label text: String, value newValue: String, fraction: Double, level newLevel: UsageLevel) {
        if label.stringValue != text {
            label.stringValue = text
            measuredWidth = nil
        }
        if value.stringValue != newValue { value.stringValue = newValue }
        let color = newLevel.color
        if level != newLevel {
            level = newLevel
            value.textColor = newLevel == .normal ? .secondaryLabelColor : color
        }
        meter.set(fraction: fraction, color: color)
    }
}

/// Rounded track with a proportional fill (layer-backed; the fill eases to new values).
private final class MeterView: NSView {
    private let fill = CALayer()
    private var fraction: Double = 0
    private var color: NSColor = .secondaryLabelColor

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 2
        layer?.masksToBounds = true
        fill.cornerRadius = 2
        fill.anchorPoint = .zero
        layer?.addSublayer(fill)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor
            fill.backgroundColor = color.withAlphaComponent(0.85).cgColor
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true) // resizing the sidebar must not animate
        fill.frame = fillFrame
        CATransaction.commit()
    }

    func set(fraction newValue: Double, color newColor: NSColor) {
        let clamped = newValue.isFinite ? min(max(newValue, 0), 1) : 0
        if newColor != color {
            color = newColor
            needsDisplay = true
        }
        guard abs(clamped - fraction) > 0.001 else { return }
        fraction = clamped
        fill.frame = fillFrame // implicit animation eases the change
    }

    private var fillFrame: CGRect {
        CGRect(x: 0, y: 0, width: (bounds.width * fraction).rounded(), height: bounds.height)
    }
}

/// The sidebar footer's next schedule run (schedules phase 2): `⏱ Morning tests · 09:00`, the next three in the tooltip.
@MainActor
enum NextScheduleIndicator {
    static func makeButton() -> NSButton {
        let button = NSButton(title: "", target: Opener.shared, action: #selector(Opener.open(_:)))
        button.isBordered = false
        button.bezelStyle = .inline
        button.contentTintColor = .secondaryLabelColor
        applyTextSize(to: button)
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.lineBreakMode = .byTruncatingTail
        // A long schedule name is cut, never a reason for the sidebar's width: a title that resists being cut held
        // the sidebar at its widest, and its edge could not be dragged either way.
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.isHidden = true
        return button
    }

    /// Opens the Schedules window (created only when clicked).
    @MainActor final class Opener: NSObject {
        static let shared = Opener()
        @objc func open(_ sender: Any?) { SchedulesWindowController.shared.showWindow(sender) }
    }

    static func applyTextSize(to button: NSButton) {
        button.font = .systemFont(ofSize: SidebarTextSize.size(10), weight: .medium)
        button.image = NSImage(systemSymbolName: "clock", accessibilityDescription: String(localized: "Next schedule"))?
            .withSymbolConfiguration(.init(pointSize: SidebarTextSize.size(10), weight: .medium))
    }

    static func apply(_ hint: ScheduleText.NextRunHint?, to button: NSButton) {
        if button.isHidden != (hint == nil) { button.isHidden = hint == nil }
        guard let hint else { return }
        if button.title != hint.title { button.title = hint.title }
        if button.toolTip != hint.tooltip { button.toolTip = hint.tooltip }
    }
}
