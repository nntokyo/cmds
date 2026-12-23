import AppKit
import AVKit
import CmdsCore
import UniformTypeIdentifiers

/// The preview pane's video editing bar (#562), under the player: trim (AVPlayerView's own trimming), more clips to
/// join, a line of text, subtitles, the frame's shape, the format, volume, silence removal and music, then Export…
/// (a save panel, so replacing a file is always the user's choice). Renders go through `VideoJobs` like the API's.
@MainActor
final class VideoEditorBar: NSView {
    /// Show a finished render (the pane opens it in place).
    var onShow: ((String) -> Void)?

    private weak var playerView: AVPlayerView?
    private(set) var draft: VideoEditDraft
    private var jobID: String?
    private var pollTimer: Timer?

    private let rangeLabel = NSTextField(labelWithString: "")
    /// The clip the player shows: Trim… and ⊖ act on it (#570).
    private let clipPopup = NSPopUpButton()
    private var selected = 0
    private let removeClipButton = NSButton()
    private let textField = NSTextField()
    private let positionPopup = NSPopUpButton()
    private let subtitlesLabel = NSTextField(labelWithString: "")
    private let clearSubtitlesButton = NSButton()
    private let shapePopup = NSPopUpButton()
    private let fitPopup = NSPopUpButton()
    private let volumeSlider = NSSlider(value: 1, minValue: 0, maxValue: 2, target: nil, action: nil)
    private let volumeLabel = NSTextField(labelWithString: "")
    private let silenceCheckbox = NSButton(checkboxWithTitle: String(localized: "Remove silences", comment: "Video editing bar (#562)"),
                                           target: nil, action: nil)
    private let musicLabel = NSTextField(labelWithString: "")
    private let clearMusicButton = NSButton()
    private let musicSlider = NSSlider(value: 0.3, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let targetPopup = NSPopUpButton()
    private let exportButton = NSButton(title: String(localized: "Export…", comment: "Video editing bar (#562)"), target: nil, action: nil)
    private let progress = NSProgressIndicator()
    private let statusLabel = NSTextField(labelWithString: "")
    private let showButton = NSButton(title: String(localized: "Show", comment: "Video editing bar: show the exported video (#562)"),
                                      target: nil, action: nil)

    init(source: String, playerView: AVPlayerView) {
        draft = VideoEditDraft(source: source)
        self.playerView = playerView
        super.init(frame: NSRect(x: 0, y: 0, width: 480, height: 260))
        build()
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// The bar is gone: an export that is still being started goes on, but is not followed.
    private var isTornDown = false

    func tearDown() {
        isTornDown = true
        pollTimer?.invalidate()
        pollTimer = nil
    }

    // MARK: - Layout

    private func build() {
        let trimButton = Self.button(String(localized: "Trim…", comment: "Video editing bar (#562)"), self, #selector(trim))
        let addClipButton = Self.button(String(localized: "Add Clip…", comment: "Video editing bar: join another video (#562)"),
                                        self, #selector(addClip))
        Self.configureIcon(removeClipButton, "minus.circle", String(localized: "Remove this clip", comment: "Video editing bar (#570)"),
                           self, #selector(removeClip))
        textField.placeholderString = String(localized: "Text on the video", comment: "Video editing bar (#562)")
        textField.target = self
        textField.action = #selector(controlChanged)
        textField.delegate = self
        positionPopup.addItems(withTitles: [String(localized: "Top", comment: "Video text position (#562)"),
                                            String(localized: "Center", comment: "Video text position (#562)"),
                                            String(localized: "Bottom", comment: "Video text position (#562)")])
        positionPopup.selectItem(at: 2)
        let subtitlesButton = Self.button(String(localized: "Subtitles…", comment: "Video editing bar: choose an .srt file (#562)"),
                                          self, #selector(chooseSubtitles))
        Self.configureIcon(clearSubtitlesButton, "xmark.circle", String(localized: "No subtitles", comment: "Video editing bar (#562)"),
                           self, #selector(clearSubtitles))
        shapePopup.addItems(withTitles: [String(localized: "Original shape", comment: "Video frame shape (#562)"),
                                         String(localized: "16:9 landscape", comment: "Video frame shape (#562)"),
                                         String(localized: "9:16 vertical", comment: "Video frame shape (#562)"),
                                         String(localized: "1:1 square", comment: "Video frame shape (#562)"),
                                         String(localized: "4:5 portrait", comment: "Video frame shape (#562)")])
        fitPopup.addItems(withTitles: [String(localized: "Fit (bars)", comment: "Video frame fit (#562)"),
                                       String(localized: "Fill (crop)", comment: "Video frame fit (#562)")])
        volumeSlider.controlSize = .small
        volumeSlider.toolTip = String(localized: "Video volume", comment: "Video editing bar: volume of the clip's own sound (#919)")
        volumeSlider.setAccessibilityLabel(volumeSlider.toolTip)
        volumeLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        volumeLabel.textColor = .secondaryLabelColor
        volumeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let musicButton = Self.button(String(localized: "Music…", comment: "Video editing bar: choose background music (#562)"),
                                      self, #selector(chooseMusic))
        Self.configureIcon(clearMusicButton, "xmark.circle", String(localized: "No music", comment: "Video editing bar (#562)"),
                           self, #selector(clearMusic))
        musicSlider.controlSize = .small
        musicSlider.toolTip = String(localized: "Music volume", comment: "Video editing bar (#562)")
        musicSlider.setAccessibilityLabel(musicSlider.toolTip)
        targetPopup.addItems(withTitles: [String(localized: "MP4 (H.264)", comment: "Video export format (#562)"),
                                          String(localized: "MP4 (HEVC, smaller)", comment: "Video export format (#562)"),
                                          String(localized: "MOV", comment: "Video export format (#562)"),
                                          String(localized: "GIF (up to 60 s)", comment: "Video export format (#562)")])
        textField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for control in [positionPopup, shapePopup, fitPopup, targetPopup] as [NSControl] {
            control.setContentCompressionResistancePriority(control === targetPopup ? .defaultLow : .defaultHigh, for: .horizontal)
            control.target = self
            control.action = #selector(controlChanged)
            control.controlSize = .small
            control.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        }
        for control in [volumeSlider, musicSlider, silenceCheckbox] as [NSControl] {
            control.target = self
            control.action = #selector(controlChanged)
        }
        silenceCheckbox.controlSize = .small
        silenceCheckbox.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        textField.controlSize = .small
        textField.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        exportButton.target = self
        exportButton.action = #selector(export)
        exportButton.bezelStyle = .push
        exportButton.controlSize = .small
        exportButton.keyEquivalent = ""
        exportButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.controlSize = .small
        progress.isHidden = true
        statusLabel.lineBreakMode = .byTruncatingMiddle
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        showButton.target = self
        showButton.action = #selector(showResult)
        showButton.bezelStyle = .push
        showButton.controlSize = .small
        showButton.isHidden = true
        clipPopup.target = self
        clipPopup.action = #selector(clipPicked)
        clipPopup.controlSize = .small
        clipPopup.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        clipPopup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        clipPopup.toolTip = String(localized: "The clip shown in the player: Trim… and ⊖ act on it", comment: "Video editing bar (#570)")
        for label in [rangeLabel, subtitlesLabel, musicLabel, statusLabel] {
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingMiddle
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }

        func row(_ views: [NSView]) -> NSStackView {
            let stack = NSStackView(views: views)
            stack.orientation = .horizontal
            stack.spacing = 6
            stack.alignment = .centerY
            return stack
        }
        let grid = NSGridView(views: [
            [Self.label(String(localized: "Range", comment: "Video editing bar row (#562)")), row([trimButton, rangeLabel])],
            [Self.label(String(localized: "Clips", comment: "Video editing bar row (#562)")), row([clipPopup, addClipButton, removeClipButton])],
            [Self.label(String(localized: "Text", comment: "Video editing bar row (#562)")), row([textField, positionPopup])],
            [Self.label(String(localized: "Subtitles", comment: "Video editing bar row (#562)")), row([subtitlesButton, clearSubtitlesButton, subtitlesLabel])],
            [Self.label(String(localized: "Frame", comment: "Video editing bar row (#562)")), row([shapePopup, fitPopup])],
            [Self.label(String(localized: "Sound", comment: "Video editing bar row (#562)")), row([volumeSlider, volumeLabel])],
            [NSGridCell.emptyContentView, silenceCheckbox],
            [Self.label(String(localized: "Music", comment: "Video editing bar row (#562)")), row([musicButton, clearMusicButton, musicSlider, musicLabel])],
            [Self.label(String(localized: "Export", comment: "Video editing bar row (#562)")), row([targetPopup, exportButton])],
            [NSGridCell.emptyContentView, row([progress, showButton, statusLabel])],
        ])
        grid.rowSpacing = 5
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.translatesAutoresizingMaskIntoConstraints = false
        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)
        addSubview(grid)
        NSLayoutConstraint.activate([
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.topAnchor.constraint(equalTo: topAnchor),
            grid.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            grid.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 8),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            textField.widthAnchor.constraint(greaterThanOrEqualToConstant: 90),
            textField.widthAnchor.constraint(lessThanOrEqualToConstant: 320),
            volumeSlider.widthAnchor.constraint(equalToConstant: 110),
            musicSlider.widthAnchor.constraint(equalToConstant: 80),
            progress.widthAnchor.constraint(equalToConstant: 80),
        ])
    }

    private static func label(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        // Row names never shrink; the rows' contents give way in a narrow pane.
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .horizontal)
        return label
    }

    private static func button(_ title: String, _ target: AnyObject, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.bezelStyle = .push
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        return button
    }

    private static func configureIcon(_ button: NSButton, _ symbol: String, _ label: String, _ target: AnyObject, _ action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.isBordered = false
        button.toolTip = label
        button.target = target
        button.action = action
    }

    // MARK: - State

    private func refresh() {
        selected = min(selected, draft.clips.count - 1)
        rangeLabel.stringValue = Self.range(of: draft.clips[selected])
        clipPopup.removeAllItems()
        for (index, clip) in draft.clips.enumerated() {
            let name = (clip.source as NSString).lastPathComponent
            let trimmed = clip.start != nil || clip.end != nil ? "  (\(Self.range(of: clip)))" : ""
            clipPopup.addItem(withTitle: "\(index + 1). \(name)\(trimmed)")
        }
        clipPopup.selectItem(at: selected)
        // The pane's own video stays: only joined clips can be removed.
        removeClipButton.isEnabled = selected > 0
        subtitlesLabel.stringValue = draft.subtitles.map { ($0 as NSString).lastPathComponent }
            ?? String(localized: "None", comment: "Video editing bar: no subtitles / music (#562)")
        clearSubtitlesButton.isHidden = draft.subtitles == nil
        musicLabel.stringValue = draft.music.map { ($0 as NSString).lastPathComponent }
            ?? String(localized: "None", comment: "Video editing bar: no subtitles / music (#562)")
        clearMusicButton.isHidden = draft.music == nil
        musicSlider.isEnabled = draft.music != nil
        fitPopup.isEnabled = draft.shape != nil
        volumeLabel.stringValue = "\(Int((draft.volume * 100).rounded()))%"
        exportButton.isEnabled = jobID == nil
    }

    private static func range(of clip: VideoEdit.Clip) -> String {
        guard clip.start != nil || clip.end != nil else {
            return String(localized: "Whole video", comment: "Video editing bar: no trim (#562)")
        }
        let end = clip.end.map(clock) ?? String(localized: "end", comment: "Video range: to the end of the file (#562)")
        return "\(clock(clip.start ?? 0)) – \(end)"
    }

    nonisolated static func clock(_ seconds: Double) -> String {
        let total = max(0, seconds)
        return String(format: "%d:%04.1f", Int(total) / 60, total.truncatingRemainder(dividingBy: 60))
    }

    @objc private func controlChanged() {
        draft.text = textField.stringValue
        draft.textPosition = [.top, .center, .bottom][max(0, positionPopup.indexOfSelectedItem)]
        draft.shape = VideoEditDraft.shapes[max(0, shapePopup.indexOfSelectedItem)]
        draft.fit = fitPopup.indexOfSelectedItem == 1 ? .fill : .fit
        draft.target = VideoEditDraft.Target.allCases[max(0, targetPopup.indexOfSelectedItem)]
        draft.volume = (volumeSlider.doubleValue * 20).rounded() / 20
        draft.removeSilence = silenceCheckbox.state == .on
        draft.musicVolume = (musicSlider.doubleValue * 20).rounded() / 20
        refresh()
    }

    // MARK: - Actions

    @objc private func trim() {
        guard let playerView, playerView.canBeginTrimming else { return NSSound.beep() }
        playerView.beginTrimming { [weak self] result in
            MainActor.assumeIsolated {
                guard let self, result == .okButton, let item = playerView.player?.currentItem else { return }
                let start = item.reversePlaybackEndTime, end = item.forwardPlaybackEndTime
                let index = self.selected
                self.draft.clips[index].start = start.isValid && start.seconds > 0.01 ? start.seconds : nil
                let duration = item.duration.seconds
                self.draft.clips[index].end = end.isValid && end.seconds.isFinite && (!duration.isFinite || end.seconds < duration - 0.01)
                    ? end.seconds : nil
                self.refresh()
            }
        }
    }

    private func choose(_ types: [UTType], multiple: Bool, _ done: @escaping ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = multiple
        panel.directoryURL = URL(fileURLWithPath: (draft.clips[0].source as NSString).deletingLastPathComponent)
        let handler: (NSApplication.ModalResponse) -> Void = { response in
            if response == .OK { done(panel.urls) }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: handler) } else { handler(panel.runModal()) }
    }

    @objc private func addClip() {
        choose([.movie], multiple: true) { [weak self] urls in
            guard let self else { return }
            let room = VideoEditLimits.maxClips - self.draft.clips.count
            let added = urls.prefix(max(0, room)).map { VideoEdit.Clip(source: $0.path) }
            self.draft.clips += added
            // Show the first new clip, ready to be trimmed.
            if added.isEmpty { self.refresh() } else { self.show(clip: self.draft.clips.count - added.count) }
        }
    }

    @objc private func removeClip() {
        guard selected > 0, selected < draft.clips.count else { return }
        draft.clips.remove(at: selected)
        show(clip: selected - 1)
    }

    @objc private func clipPicked() {
        show(clip: max(0, clipPopup.indexOfSelectedItem))
    }

    /// The pane loaded its own video into the player again (the file changed): the first clip is the one shown.
    func playerShowsSource() {
        selected = 0
        refresh()
    }

    /// Shows clip `index` in the player, with its trimmed range as the player's play range, so Trim… starts from it.
    func show(clip index: Int) {
        guard draft.clips.indices.contains(index) else { return }
        let changed = index != selected || playerView?.player == nil
        selected = index
        if changed, let playerView {
            playerView.player?.pause()
            let clip = draft.clips[index]
            let item = AVPlayerItem(url: URL(fileURLWithPath: clip.source))
            if let start = clip.start { item.reversePlaybackEndTime = CMTime(seconds: start, preferredTimescale: 600) }
            if let end = clip.end { item.forwardPlaybackEndTime = CMTime(seconds: end, preferredTimescale: 600) }
            playerView.player = AVPlayer(playerItem: item)
        }
        refresh()
    }

    @objc private func chooseSubtitles() {
        // SubRip or WebVTT (#576).
        let types = ["srt", "vtt"].map { UTType(filenameExtension: $0) ?? .plainText }
        choose(types, multiple: false) { [weak self] urls in
            self?.draft.subtitles = urls.first?.path
            self?.refresh()
        }
    }

    @objc private func clearSubtitles() {
        draft.subtitles = nil
        refresh()
    }

    @objc private func chooseMusic() {
        choose([.audio, .movie], multiple: false) { [weak self] urls in
            self?.draft.music = urls.first?.path
            self?.refresh()
        }
    }

    @objc private func clearMusic() {
        draft.music = nil
        refresh()
    }

    @objc private func export() {
        controlChanged()
        let panel = NSSavePanel()
        let format = draft.target.format
        panel.allowedContentTypes = [format == .gif ? .gif : format == .mov ? .quickTimeMovie : .mpeg4Movie]
        panel.directoryURL = URL(fileURLWithPath: (draft.clips[0].source as NSString).deletingLastPathComponent)
        panel.nameFieldStringValue = draft.suggestedName()
        panel.canCreateDirectories = true
        let handler: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            // The save panel asked before replacing a file, so an existing one is the user's choice.
            let edit = self.draft.edit(output: url.path, overwrite: FileManager.default.fileExists(atPath: url.path))
            self.start(edit)
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: handler) } else { handler(panel.runModal()) }
    }

    private func start(_ edit: VideoEdit) {
        showButton.isHidden = true
        exportButton.isEnabled = false
        Task { @MainActor in await self.begin(edit) }
    }

    private func begin(_ edit: VideoEdit) async {
        do {
            let status = try await VideoJobs.shared.start(edit)
            guard !isTornDown else { return }
            jobID = status.id
            progress.doubleValue = 0
            progress.isHidden = false
            show(status)
            pollTimer?.invalidate()
            pollTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.poll() }
            }
        } catch {
            statusLabel.stringValue = (error as? VideoEditError)?.message ?? error.localizedDescription
            statusLabel.textColor = .systemRed
        }
        refresh()
    }

    private func poll() {
        guard let jobID, let status = VideoJobs.shared.status(jobID) else { return }
        show(status)
        guard status.state.finished else { return }
        pollTimer?.invalidate()
        pollTimer = nil
        self.jobID = nil
        progress.isHidden = true
        showButton.isHidden = status.state != .done
        lastOutput = status.state == .done ? status.output : nil
        refresh()
    }

    private var lastOutput: String?

    private func show(_ status: VideoJobStatus) {
        progress.doubleValue = status.progress
        let leftOut = status.state == .done && !(status.notes ?? []).isEmpty
        statusLabel.textColor = status.state == .failed ? .systemRed : leftOut ? .systemOrange : .secondaryLabelColor
        statusLabel.toolTip = leftOut ? status.notes?.joined(separator: "\n") : nil
        let name = (status.output as NSString).lastPathComponent
        switch status.state {
        case .queued: statusLabel.stringValue = String(localized: "Waiting for other renders…", comment: "Video export status (#562)")
        case .rendering: statusLabel.stringValue = String(localized: "Rendering \(name)…", comment: "Video export status (#562)")
        case .done where leftOut:
            statusLabel.stringValue = String(localized: "Saved \(name). Some texts or subtitles start after the end and are not shown.",
                                             comment: "Video export status when texts or subtitle cues fell after the video's end (#581)")
        case .done: statusLabel.stringValue = String(localized: "Saved \(name)", comment: "Video export status (#562)")
        case .failed: statusLabel.stringValue = status.error ?? String(localized: "Export failed", comment: "Video export status (#562)")
        case .cancelled: statusLabel.stringValue = String(localized: "Cancelled", comment: "Video export status (#562)")
        }
    }

    @objc private func showResult() {
        guard let lastOutput else { return }
        onShow?(lastOutput)
    }

    #if DEBUG
    /// Tests only: Export… without the save panel (the panel is the only part left out).
    func debugExport(to path: String, joining other: String? = nil) {
        if let other, draft.clips.count == 1 {
            draft.clips.append(VideoEdit.Clip(source: other, start: 0.5, end: 2))
            show(clip: 1)
        }
        controlChanged()
        start(draft.edit(output: path, overwrite: FileManager.default.fileExists(atPath: path)))
    }

    /// Tests only: fills the bar as a user would, for snapshots.
    func debugFill() {
        draft.clips[0].start = 1.5
        draft.clips[0].end = 4
        if draft.clips.count == 1 { draft.clips.append(VideoEdit.Clip(source: "/tmp/second-clip.mov", start: 0.5, end: 2)) }
        selected = 1
        draft.subtitles = "/tmp/captions.srt"
        textField.stringValue = "Hello"
        shapePopup.selectItem(at: 2)
        fitPopup.selectItem(at: 1)
        silenceCheckbox.state = .on
        controlChanged()
        // A finished render that left subtitle cues out (#581): the longest status line.
        var status = VideoJobStatus(id: "v000000", state: .done, progress: 1, output: "/tmp/talk-edit.mp4")
        status.notes = ["2 of 14 subtitle cues start after the end (12.4 s) and are not shown"]
        show(status)
        showButton.isHidden = false
    }
    #endif
}

extension VideoEditorBar: NSTextFieldDelegate {
    func controlTextDidChange(_ obj: Notification) { controlChanged() }
}
