import AppKit
import AVFoundation
import CmdsCore

/// Settings › Assistant (#243, macOS 26 and later): on / off, the name it answers to, the HUD's style, the voice and
/// its rate, muting, the listen shortcut; the beta note (free for now, #244) and privacy notes.
@MainActor
final class AssistantSettingsPane: NSObject, NSTextFieldDelegate, NSMenuDelegate {
    private let settings = AppSettings.shared
    private let enabledCheckbox = NSButton(checkboxWithTitle: String(localized: "Turn on the assistant", comment: "Settings › Assistant"),
                                           target: nil, action: nil)
    private let namesField = NSTextField()
    private let stylePopup = NSPopUpButton()
    private let waitingCheckbox = NSButton(checkboxWithTitle: String(localized: "Show while waiting", comment: "Settings › Assistant: a small orb shows while the assistant waits for its name"),
                                           target: nil, action: nil)
    private let orbSizePopup = NSPopUpButton()
    private let voicePopup = NSPopUpButton()
    private let rateSlider = NSSlider()
    private let volumeSlider = NSSlider()
    private let mutedCheckbox = NSButton(checkboxWithTitle: String(localized: "Show answers without speaking", comment: "Settings › Assistant"),
                                         target: nil, action: nil)
    /// Quiet times (#243 P2): silent while a camera is on, and during set hours.
    private let quietCameraCheckbox = NSButton(checkboxWithTitle: String(localized: "Silent while a camera is on", comment: "Settings › Assistant: no spoken answers or reports during a video call"),
                                               target: nil, action: nil)
    private let quietHoursCheckbox = NSButton(checkboxWithTitle: String(localized: "Silent from", comment: "Settings › Assistant: quiet hours, followed by a start time, “to” and an end time"),
                                              target: nil, action: nil)
    private let quietStartPicker = AssistantSettingsPane.timePicker()
    private let quietEndPicker = AssistantSettingsPane.timePicker()
    private lazy var quietHoursRow: NSStackView = {
        let to = NSTextField(labelWithString: String(localized: "to", comment: "Settings › Assistant: quiet hours, between the start and end times"))
        let row = NSStackView(views: [quietHoursCheckbox, quietStartPicker, to, quietEndPicker])
        row.spacing = 6
        return row
    }()
    private let webCheckbox = NSButton(checkboxWithTitle: String(localized: "Use Claude for web questions", comment: "Settings › Assistant: weather, news, “search…” go to claude -p with web search"),
                                       target: nil, action: nil)
    private let interpreterCheckbox = NSButton(checkboxWithTitle: String(localized: "Use Claude to understand free commands", comment: "Settings › Assistant: commands in free words are interpreted by claude -p without tools"),
                                               target: nil, action: nil)
    private let agentMessagesCheckbox = NSButton(checkboxWithTitle: String(localized: "Read out agents’ messages", comment: "Settings › Assistant: read out what agents send the user with notify_user (#551)"),
                                                 target: nil, action: nil)
    private let reportTasksCheckbox = NSButton(checkboxWithTitle: String(localized: "Report on tasks I gave", comment: "Settings › Assistant: say when a session the assistant started or instructed is done or needs you"),
                                               target: nil, action: nil)
    private let announceLimitsCheckbox = NSButton(checkboxWithTitle: String(localized: "Tell me when an agent hits its usage limit", comment: "Settings › Assistant: say when an agent hits its usage limit (#612), off by default"),
                                                  target: nil, action: nil)
    private let announceDoneCheckbox = NSButton(checkboxWithTitle: String(localized: "Tell me when any agent is done", comment: "Settings › Assistant: say when any agent finishes its turn (#610), off by default"),
                                                target: nil, action: nil)
    private let announceWaitingCheckbox = NSButton(checkboxWithTitle: String(localized: "Tell me when any agent needs me", comment: "Settings › Assistant: say when any agent starts waiting for the user (#243 P2), off by default"),
                                                   target: nil, action: nil)
    private let phoneCheckbox = NSButton(checkboxWithTitle: String(localized: "Allow requests from iPhone", comment: "Settings › Assistant: a paired iPhone may ask the assistant"),
                                         target: nil, action: nil)
    private let shareCheckbox = NSButton(checkboxWithTitle: String(localized: "Pause while another app uses the microphone", comment: "Settings › Assistant: stop listening during a call in another app"),
                                         target: nil, action: nil)
    /// The apps that never pause it (#295: "Don't Pause for …" in the menu bar), with a Remove menu (one app or all,
    /// #305); hidden while none.
    private let ignoredNote = NSTextField(wrappingLabelWithString: "")
    private let removeIgnoredPopup = NSPopUpButton(frame: .zero, pullsDown: true)
    private lazy var ignoredRow: NSStackView = {
        let row = NSStackView(views: [ignoredNote, removeIgnoredPopup])
        row.spacing = 8
        row.alignment = .firstBaseline
        return row
    }()
    private let foldersField = NSTextField()
    private let hotkeyPopup = NSPopUpButton()
    private let dictationPopup = NSPopUpButton()
    private let morningPopup = NSPopUpButton()
    private let eveningPopup = NSPopUpButton()
    private let listeningPopup = NSPopUpButton()
    private let microphonePopup = NSPopUpButton()
    /// The microphone list is rebuilt when the connected devices change.
    private var microphoneListKey = ""
    private let statusNote = NSTextField(wrappingLabelWithString: "")
    private let personalButton = NSButton(title: String(localized: "Use my Personal Voice…", comment: "Settings › Assistant: asks macOS whether cmds may use the user's Personal Voice"),
                                          target: nil, action: nil)
    private let personalSettingsButton = NSButton(title: String(localized: "Personal Voice Settings…", comment: "Settings › Assistant: opens System Settings › Accessibility › Personal Voice"),
                                                  target: nil, action: nil)
    private let personalNote = NSTextField(wrappingLabelWithString: "")
    /// The user's NVIDIA API key for NVIDIA's voices (`NvidiaKey`): typed, stored in the keychain, never shown again.
    private let nvidiaKeyField = NSSecureTextField()
    private let nvidiaNote = NSTextField(wrappingLabelWithString: "")
    /// Takes the saved key out of the keychain (#1413); shown only while one is saved.
    private let nvidiaRemoveButton = NSButton(title: String(localized: "Remove Key…", comment: "Settings › Assistant: removes the saved NVIDIA API key from the keychain, after a question (#1413)"),
                                              target: nil, action: nil)
    /// NVIDIA's voices as the service listed them (nil: not asked yet; the known Japanese ones are offered meanwhile).
    private static var nvidiaVoices: [String]?
    private var nvidiaVoicesLoading = false
    /// The voice list was asked for with this key (#1135): not again until a key is saved, so a key cmds may not read
    /// yet, or no connection, does not start one read after another.
    private static var nvidiaVoicesTried = false
    /// How the last save of a key ended (nil: none yet, or it worked).
    private static var nvidiaSaveFailure: NvidiaSpeech.SaveResult?
    /// A save is under way (off the main thread; macOS may be asking): the field waits.
    private static var nvidiaSaving = false
    /// The change under way, or the last one, takes the key out (#1413): for the field and the note.
    private static var nvidiaRemoving = false
    private var voiceMenuOpen = false
    /// Counts the keys saved and removed: a voice list asked for before one is dropped.
    private static var nvidiaKeyChanges = 0
    /// The voice list is rebuilt when the language or the Personal Voices change.
    private var voiceListKey = ""

    /// The grid rows and which of them are section headers (#264: Spoken Answers, Claude Code, Privacy and Safety, so the
    /// long tab reads in parts; Settings scrolls it).
    func rows(label: (String) -> NSTextField, note: (String) -> NSTextField,
              header: (String) -> NSTextField) -> (rows: [[NSView]], headers: [Int]) {
        enabledCheckbox.target = self
        enabledCheckbox.action = #selector(enabledToggled)
        namesField.placeholderString = AssistantAddressing.defaultNames.joined(separator: ", ")
        namesField.delegate = self
        namesField.widthAnchor.constraint(equalToConstant: 240).isActive = true
        namesField.setAccessibilityLabel(String(localized: "Name", comment: "Settings › Assistant"))
        for style in AssistantStyle.allCases {
            stylePopup.addItem(withTitle: style.title)
            stylePopup.lastItem?.representedObject = style.rawValue
        }
        stylePopup.target = self
        stylePopup.action = #selector(styleChanged)
        waitingCheckbox.target = self
        waitingCheckbox.action = #selector(waitingToggled)
        for size in AssistantPresence.Size.allCases {
            orbSizePopup.addItem(withTitle: size.title)
            orbSizePopup.lastItem?.representedObject = size.rawValue
        }
        orbSizePopup.target = self
        orbSizePopup.action = #selector(orbSizeChanged)
        orbSizePopup.setAccessibilityLabel(String(localized: "Orb size", comment: "Settings › Assistant: the size of the orb shown while waiting (VoiceOver)"))
        voicePopup.target = self
        voicePopup.action = #selector(voiceChanged)
        for button in [personalButton, personalSettingsButton] {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            button.target = self
        }
        personalButton.action = #selector(personalVoiceClicked)
        nvidiaKeyField.delegate = self
        nvidiaKeyField.widthAnchor.constraint(equalToConstant: 240).isActive = true
        nvidiaKeyField.setAccessibilityLabel(String(localized: "NVIDIA API key", comment: "Settings › Assistant"))
        nvidiaRemoveButton.bezelStyle = .rounded
        nvidiaRemoveButton.controlSize = .small
        nvidiaRemoveButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        nvidiaRemoveButton.target = self
        nvidiaRemoveButton.action = #selector(removeNvidiaKeyClicked)
        let nvidiaKeyRow = NSStackView(views: [nvidiaKeyField, nvidiaRemoveButton])
        nvidiaKeyRow.spacing = 8
        voicePopup.menu?.delegate = self
        personalSettingsButton.action = #selector(personalVoiceSettingsClicked)
        personalNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        personalNote.textColor = .secondaryLabelColor
        personalNote.preferredMaxLayoutWidth = 300
        // Like the other notes (it was body text across the whole pane).
        nvidiaNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        nvidiaNote.textColor = .secondaryLabelColor
        nvidiaNote.preferredMaxLayoutWidth = 300
        let personalButtons = NSStackView(views: [personalButton, personalSettingsButton])
        personalButtons.spacing = 8
        rateSlider.minValue = AppSettings.assistantRateRange.lowerBound
        rateSlider.maxValue = AppSettings.assistantRateRange.upperBound
        rateSlider.target = self
        rateSlider.isContinuous = false  // once on letting go: the sample (#634) is said then
        rateSlider.action = #selector(rateChanged)
        rateSlider.widthAnchor.constraint(equalToConstant: 200).isActive = true
        rateSlider.setAccessibilityLabel(String(localized: "Speaking rate", comment: "Settings › Assistant"))
        volumeSlider.minValue = AppSettings.assistantVolumeRange.lowerBound
        volumeSlider.maxValue = AppSettings.assistantVolumeRange.upperBound
        volumeSlider.target = self
        volumeSlider.isContinuous = false
        volumeSlider.action = #selector(volumeChanged)
        volumeSlider.widthAnchor.constraint(equalToConstant: 200).isActive = true
        volumeSlider.setAccessibilityLabel(String(localized: "Speaking volume", comment: "Settings › Assistant"))
        mutedCheckbox.target = self
        mutedCheckbox.action = #selector(mutedToggled)
        webCheckbox.target = self
        webCheckbox.action = #selector(webToggled)
        interpreterCheckbox.target = self
        interpreterCheckbox.action = #selector(interpreterToggled)
        phoneCheckbox.target = self
        phoneCheckbox.action = #selector(phoneToggled)
        reportTasksCheckbox.target = self
        reportTasksCheckbox.action = #selector(reportTasksToggled)
        announceWaitingCheckbox.target = self
        announceWaitingCheckbox.action = #selector(announceWaitingToggled)
        announceDoneCheckbox.target = self
        announceLimitsCheckbox.target = self
        announceLimitsCheckbox.action = #selector(announceLimitsToggled)
        announceDoneCheckbox.action = #selector(announceDoneToggled)
        agentMessagesCheckbox.target = self
        agentMessagesCheckbox.action = #selector(agentMessagesToggled)
        shareCheckbox.target = self
        shareCheckbox.action = #selector(shareToggled)
        quietCameraCheckbox.target = self
        quietCameraCheckbox.action = #selector(quietChanged)
        quietHoursCheckbox.target = self
        quietHoursCheckbox.action = #selector(quietChanged)
        for picker in [quietStartPicker, quietEndPicker] {
            picker.target = self
            picker.action = #selector(quietChanged)
        }
        quietStartPicker.setAccessibilityLabel(String(localized: "Quiet hours start", comment: "Settings › Assistant: accessibility"))
        quietEndPicker.setAccessibilityLabel(String(localized: "Quiet hours end", comment: "Settings › Assistant: accessibility"))
        ignoredNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        ignoredNote.textColor = .secondaryLabelColor
        ignoredNote.preferredMaxLayoutWidth = 230
        removeIgnoredPopup.controlSize = .small
        removeIgnoredPopup.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        foldersField.placeholderString = AssistantPlaces.defaultRoots.joined(separator: ", ")
        foldersField.delegate = self
        foldersField.widthAnchor.constraint(equalToConstant: 300).isActive = true
        foldersField.setAccessibilityLabel(String(localized: "Project folders", comment: "Settings › Assistant"))
        for hotkey in AssistantHotkey.listenChoices {
            hotkeyPopup.addItem(withTitle: hotkey.title)
            hotkeyPopup.lastItem?.representedObject = hotkey.rawValue
        }
        hotkeyPopup.target = self
        hotkeyPopup.action = #selector(hotkeyChanged)
        for hotkey in AssistantHotkey.dictationChoices {
            dictationPopup.addItem(withTitle: hotkey.title)
            dictationPopup.lastItem?.representedObject = hotkey.rawValue
        }
        dictationPopup.target = self
        dictationPopup.action = #selector(dictationChanged)
        for (popup, kind) in [(morningPopup, AssistantDailySummary.morning), (eveningPopup, .evening)] {
            popup.addItem(withTitle: String(localized: "Off", comment: "Settings › Assistant: no morning / evening summary (#614)"))
            popup.lastItem?.representedObject = -1
            for minute in kind.choices {
                popup.addItem(withTitle: Self.clock(minute))
                popup.lastItem?.representedObject = minute
            }
            popup.target = self
            popup.action = #selector(summaryChanged)
        }
        for mode in AssistantListening.allCases {
            listeningPopup.addItem(withTitle: mode.title)
            listeningPopup.lastItem?.representedObject = mode.rawValue
        }
        listeningPopup.target = self
        listeningPopup.action = #selector(listeningChanged)
        microphonePopup.target = self
        microphonePopup.action = #selector(microphoneChanged)
        microphonePopup.menu?.delegate = self
        statusNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusNote.textColor = .systemOrange
        statusNote.preferredMaxLayoutWidth = 300

        let names = AssistantAddressing.defaultNames
        var headers: [NSView] = []
        func section(_ title: String) -> [NSView] {
            let view = header(title)
            headers.append(view)
            return [view, NSGridCell.emptyContentView]
        }
        let rows: [[NSView]] = [
            [NSGridCell.emptyContentView, enabledCheckbox],
            [NSGridCell.emptyContentView, note(String(localized: "Beta: free for now. The assistant will later be part of a cmds subscription.", comment: "Settings › Assistant: the assistant is in a free beta (#244)"))],
            [NSGridCell.emptyContentView, statusNote],
            [label(String(localized: "Name:", comment: "Settings › Assistant: the name it answers to")), namesField],
            [NSGridCell.emptyContentView, note(String(localized: "It answers only when you start with its name (\(names[0]) or \(names[1]) unless you set others, separated by commas), or right after it spoke. Everything else is dropped at once; nothing heard is stored.", comment: "Settings › Assistant"))],
            [label(String(localized: "Shortcut:", comment: "Settings › Assistant: listen for one command")), hotkeyPopup],
            [label(String(localized: "Dictation:", comment: "Settings › Assistant: hold this shortcut to dictate into the focused pane (#607)")), dictationPopup],
            [NSGridCell.emptyContentView, note(String(localized: "Hold the shortcut and speak: when you let go, what you said is typed into the focused terminal pane, without Return, for you to check and send. Fillers such as “um” are left out. It works while the assistant is on.", comment: "Settings › Assistant: under Dictation (#607)"))],
            [label(String(localized: "Listening:", comment: "Settings › Assistant: automatic / with noise reduction / push to talk")), listeningPopup],
            [NSGridCell.emptyContentView, note(String(localized: "Noise reduction suppresses the noise around you (a café, a station) and its own voice. Push to talk hears only while you hold the shortcut, without its name; letting go ends what you said at once. Best in very loud places.", comment: "Settings › Assistant: under Listening"))],
            [label(String(localized: "Microphone:", comment: "Settings › Assistant: which input it listens to")), microphonePopup],
            [NSGridCell.emptyContentView, note(String(localized: "Automatic uses a headset such as AirPods when one is connected: it is close to your mouth and hears much less of a loud room.", comment: "Settings › Assistant: under Microphone"))],
            [NSGridCell.emptyContentView, shareCheckbox],
            [NSGridCell.emptyContentView, note(String(localized: "During a call or a recording in another app it stops listening, and listens again when that ends. Resume Listening in the menu bar during the call keeps it on until the call ends.", comment: "Settings › Assistant: under Pause while another app uses the microphone"))],
            [NSGridCell.emptyContentView, ignoredRow],
            [label(String(localized: "Style:", comment: "Settings › Assistant")), stylePopup],
            [NSGridCell.emptyContentView, waitingCheckbox],
            [label(String(localized: "Orb size:", comment: "Settings › Assistant: the size of the orb shown while waiting")), orbSizePopup],
            [NSGridCell.emptyContentView, note(String(localized: "A small orb at the bottom right while it waits for its name: dim while paused, orange when a workspace needs you. It grows into the HUD when you speak to it. Click it for the last answer; drag it anywhere.", comment: "Settings › Assistant: under Show while waiting"))],
            section(String(localized: "Spoken Answers", comment: "Settings › Assistant: section header (the voice, its rate, muting)")),
            [label(String(localized: "Voice:", comment: "Settings › Assistant")), voicePopup],
            [NSGridCell.emptyContentView, personalButtons],
            [NSGridCell.emptyContentView, personalNote],
            [label(String(localized: "NVIDIA API key:", comment: "Settings › Assistant: the key for NVIDIA's voices")), nvidiaKeyRow],
            [NSGridCell.emptyContentView, nvidiaNote],
            [label(String(localized: "Rate:", comment: "Settings › Assistant: speaking rate")), rateSlider],
            [label(String(localized: "Volume:", comment: "Settings › Assistant: speaking volume (of the Mac's volume)")), volumeSlider],
            [NSGridCell.emptyContentView, mutedCheckbox],
            [NSGridCell.emptyContentView, quietCameraCheckbox],
            [NSGridCell.emptyContentView, quietHoursRow],
            [NSGridCell.emptyContentView, note(String(localized: "During a video call (any app using a camera) and in the quiet hours, answers and reports show as text only.", comment: "Settings › Assistant: under the quiet-time settings"))],
            section(String(localized: "Claude Code", comment: "Settings › Assistant: section header (what the assistant asks Claude Code)")),
            [NSGridCell.emptyContentView, webCheckbox],
            [NSGridCell.emptyContentView, note(String(localized: "Weather, news, prices and “search…” go to Claude Code (claude -p) with web search only. This uses your Claude Code usage.", comment: "Settings › Assistant: under Use Claude for web questions"))],
            [NSGridCell.emptyContentView, interpreterCheckbox],
            [NSGridCell.emptyContentView, note(String(localized: "Instructions in your own words (“tell api's Claude to write the login tests”) are worked out by Claude Code without any tools, from your words and the workspaces' names only, and shown on a card before anything is sent. This uses your Claude Code usage.", comment: "Settings › Assistant: under Use Claude to understand free commands"))],
            [label(String(localized: "Project folders:", comment: "Settings › Assistant: where folders said by name are looked for")), foldersField],
            [NSGridCell.emptyContentView, note(String(localized: "“Start Claude in cmds and have it write the login tests”: a workspace of that name, else a folder of that name up to three levels inside these folders (comma separated; repositories first). The card shows the folder and the first prompt before anything starts.", comment: "Settings › Assistant: under Project folders"))],
            section(String(localized: "Reports", comment: "Settings › Assistant: section header (what it tells you by itself: tasks, waiting, done, limits, summaries, agents’ messages; #617)")),
            [NSGridCell.emptyContentView, reportTasksCheckbox],
            [NSGridCell.emptyContentView, note(String(localized: "Says in one sentence when a session it started with a task, or gave an instruction to, is done or asks you something. Other sessions only with the next setting.", comment: "Settings › Assistant: under Report on tasks I gave"))],
            [NSGridCell.emptyContentView, announceWaitingCheckbox],
            [NSGridCell.emptyContentView, note(String(localized: "Says in one sentence when any agent starts waiting for you (a question, a permission), with its workspace’s name, at most once a minute per pane. Agents already waiting when it is turned on are not announced. Quiet times and calls apply.", comment: "Settings › Assistant: under Tell me when any agent needs me (#243 P2)"))],
            [NSGridCell.emptyContentView, announceDoneCheckbox],
            [NSGridCell.emptyContentView, note(String(localized: "Says in one sentence when any agent finishes a turn with at least half a minute of work (time waiting for you does not count), only if it is still done when it can speak, at most once a minute per pane. Quiet times and calls apply.", comment: "Settings › Assistant: under Tell me when any agent is done (#610)"))],
            [NSGridCell.emptyContentView, announceLimitsCheckbox],
            [NSGridCell.emptyContentView, note(String(localized: "Says in one sentence when an agent in a pane (Claude Code, Codex) hits its usage limit, with when it resets, once per limit, and when cmds moves a session to another account by itself. Quiet times and calls apply.", comment: "Settings › Assistant: under Tell me when an agent hits its usage limit (#612)"))],
            [label(String(localized: "Morning summary:", comment: "Settings › Assistant: when it says the morning summary by itself (#614)")), morningPopup],
            [label(String(localized: "Evening summary:", comment: "Settings › Assistant: when it says the evening summary by itself (#614)")), eveningPopup],
            [NSGridCell.emptyContentView, note(String(localized: "At that time it greets you and says which agents wait for you and which work, once a day; up to an hour later if the Mac was asleep or the assistant off then. Quiet times and calls apply.", comment: "Settings › Assistant: under Morning / Evening summary (#614)"))],
            [NSGridCell.emptyContentView, agentMessagesCheckbox],
            [NSGridCell.emptyContentView, note(String(localized: "Reads out what an agent sends you with the notify_user tool, with its workspace’s name, at most one message per workspace every 30 seconds. Quiet times and calls apply.", comment: "Settings › Assistant: under Read out agents’ messages (#551)"))],
            section(String(localized: "iPhone", comment: "Settings › Assistant: section header (requests from a paired iPhone)")),
            [NSGridCell.emptyContentView, phoneCheckbox],
            [NSGridCell.emptyContentView, note(String(localized: "A paired iPhone can ask by voice or in writing while the assistant is on (also while listening is paused). The iPhone recognises the speech and sends only the text; the Mac answers without speaking, and the iPhone reads the answer out. Anything it would do waits for your OK on the Mac.", comment: "Settings › Assistant: under Allow requests from iPhone"))],
            section(String(localized: "Privacy and Safety", comment: "Settings › Assistant: section header (what is heard, where answers come from, confirmations)")),
            [NSGridCell.emptyContentView, note(String(localized: "Speech is recognised on this Mac in the app's language (cmds › Language). Answers come from the workspaces and Apple's on-device model; a detailed summary and web questions ask Claude Code (claude -p). Anything that types into a pane or starts a session is shown first and runs only after you say yes or press Return; deletes, pushes, deploys and SSH panes need Return or a click.", comment: "Settings › Assistant"))],
        ]
        return (rows, rows.indices.filter { index in headers.contains { $0 === rows[index][0] } })
    }

    func refresh() {
        let unlocked = PaidFeatures.isUnlocked(.assistant)
        enabledCheckbox.state = settings.assistantEnabled ? .on : .off
        enabledCheckbox.isEnabled = unlocked
        if namesField.currentEditor() == nil { namesField.stringValue = settings.assistantNames }
        stylePopup.selectItem(at: stylePopup.indexOfItem(withRepresentedObject: settings.assistantStyle.rawValue))
        waitingCheckbox.state = settings.assistantShowWhileWaiting ? .on : .off
        orbSizePopup.selectItem(at: orbSizePopup.indexOfItem(withRepresentedObject: settings.assistantOrbSize.rawValue))
        orbSizePopup.isEnabled = settings.assistantShowWhileWaiting
        fillVoices()
        rateSlider.doubleValue = settings.assistantRate
        volumeSlider.doubleValue = settings.assistantVolume
        mutedCheckbox.state = settings.assistantMuted ? .on : .off
        quietCameraCheckbox.state = settings.assistantQuietCamera ? .on : .off
        quietHoursCheckbox.state = settings.assistantQuietHours ? .on : .off
        quietStartPicker.dateValue = Self.date(minute: settings.assistantQuietStart)
        quietEndPicker.dateValue = Self.date(minute: settings.assistantQuietEnd)
        quietStartPicker.isEnabled = settings.assistantQuietHours
        quietEndPicker.isEnabled = settings.assistantQuietHours
        webCheckbox.state = settings.assistantWeb ? .on : .off
        interpreterCheckbox.state = settings.assistantInterpreter ? .on : .off
        reportTasksCheckbox.state = settings.assistantReportTasks ? .on : .off
        announceWaitingCheckbox.state = settings.assistantAnnounceWaiting ? .on : .off
        announceDoneCheckbox.state = settings.assistantAnnounceDone ? .on : .off
        announceLimitsCheckbox.state = settings.assistantAnnounceLimits ? .on : .off
        for (popup, kind) in [(morningPopup, AssistantDailySummary.morning), (eveningPopup, .evening)] {
            let minute = settings.assistantSummaryTime(kind) ?? -1
            if popup.indexOfItem(withRepresentedObject: minute) < 0 {
                // A time set another way (defaults): shown as it is.
                popup.addItem(withTitle: Self.clock(minute))
                popup.lastItem?.representedObject = minute
            }
            popup.selectItem(at: popup.indexOfItem(withRepresentedObject: minute))
        }
        agentMessagesCheckbox.state = settings.assistantAgentMessages ? .on : .off
        phoneCheckbox.state = settings.assistantFromPhone ? .on : .off
        shareCheckbox.state = settings.assistantShareMicrophone ? .on : .off
        refreshIgnored()
        if foldersField.currentEditor() == nil { foldersField.stringValue = settings.assistantProjectFolders }
        hotkeyPopup.selectItem(at: hotkeyPopup.indexOfItem(withRepresentedObject: settings.assistantHotkey.rawValue))
        dictationPopup.selectItem(at: dictationPopup.indexOfItem(withRepresentedObject: settings.assistantDictationHotkey.rawValue))
        listeningPopup.selectItem(at: listeningPopup.indexOfItem(withRepresentedObject: settings.assistantListening.rawValue))
        fillMicrophones()
        refreshProblem()
    }

    /// Automatic, System Default and the connected inputs (#270); a chosen one that is not connected stays listed.
    private func fillMicrophones() {
        let devices = AssistantAudioDevices.inputs()
        let chosen = settings.assistantMicrophone
        let missing = AssistantInputDevice.isDevice(chosen) && !devices.contains { $0.uid == chosen }
        let key = (devices.map { $0.uid + $0.name } + [missing ? chosen : ""]).joined(separator: "|")
        if key != microphoneListKey {
            microphoneListKey = key
            microphonePopup.removeAllItems()
            addMicrophone(String(localized: "Automatic (headset when connected)", comment: "Settings › Assistant › Microphone"),
                          setting: AssistantInputDevice.automatic)
            addMicrophone(String(localized: "System Default", comment: "Settings › Assistant › Microphone: the input chosen in System Settings › Sound"),
                          setting: AssistantInputDevice.systemDefault)
            microphonePopup.menu?.addItem(.separator())
            for device in devices {
                addMicrophone(device.name, setting: device.uid)
            }
            if missing {
                addMicrophone(String(localized: "Not connected", comment: "Settings › Assistant › Microphone: the chosen microphone is not connected now"),
                              setting: chosen)
            }
        }
        microphonePopup.selectItem(at: max(0, microphonePopup.indexOfItem(withRepresentedObject: chosen)))
    }

    /// An item of the Microphone menu for a value of `AppSettings.assistantMicrophone`.
    private func addMicrophone(_ title: String, setting: String) {
        microphonePopup.addItem(withTitle: title)
        microphonePopup.lastItem?.representedObject = setting
    }

    /// The assistant's problem (microphone denied…) above the settings; also when it comes or goes while Settings is
    /// open (`AssistantController.didChange`). The scrolled page grows or shrinks with the row (#264) until
    /// Settings is resized by the person (#597); then the page scrolls.
    func refreshProblem() {
        var problem: String?
        if #available(macOS 26.0, *) { problem = AssistantController.shared?.problem }
        guard statusNote.stringValue != (problem ?? "") || statusNote.isHidden != (problem == nil) else { return }
        statusNote.stringValue = problem ?? ""
        statusNote.isHidden = problem == nil
        // The whole grid row, so no empty gap (with its row spacing) stays where the note would be.
        if let grid = statusNote.superview as? NSGridView { grid.cell(for: statusNote)?.row?.isHidden = problem == nil }
    }

    /// The voices for the app's language (the system's, then the user's Personal Voices that speak it), rebuilt when
    /// the language or the Personal Voices change; and the Personal Voice note.
    private func fillVoices() {
        let language = AssistantLanguage.current.voiceLanguage
        let voices = AssistantVoice.all
        let authorization = AssistantVoice.personalVoiceAuthorization
        let personal = AssistantVoices.personal(voices, language: language)
        let nvidia = Self.nvidiaVoices(language: language)
        let key = ([language, "\(authorization)"] + personal.map(\.identifier) + nvidia).joined(separator: "|")
        // Not while the list is open: the item under the pointer would go (#1413).
        if key != voiceListKey, !voiceMenuOpen {
            voiceListKey = key
            voicePopup.removeAllItems()
            voicePopup.addItem(withTitle: String(localized: "System Voice", comment: "Settings › Assistant › Voice"))
            voicePopup.lastItem?.representedObject = nil
            for voice in AssistantVoices.system(voices, language: language) {
                let quality = voice.quality == AVSpeechSynthesisVoiceQuality.premium.rawValue ? " (Premium)"
                    : voice.quality == AVSpeechSynthesisVoiceQuality.enhanced.rawValue ? " (Enhanced)" : ""
                voicePopup.addItem(withTitle: voice.name + quality)
                voicePopup.lastItem?.representedObject = voice.identifier
            }
            if !personal.isEmpty { voicePopup.menu?.addItem(.separator()) }
            for voice in personal {
                voicePopup.addItem(withTitle: String(localized: "\(voice.name) (Personal Voice)", comment: "Settings › Assistant › Voice: the user's own Personal Voice"))
                voicePopup.lastItem?.representedObject = voice.identifier
            }
            if !nvidia.isEmpty { voicePopup.menu?.addItem(.separator()) }
            for name in nvidia { addNvidiaVoice(name) }
        }
        let index = settings.assistantVoice.map { voicePopup.indexOfItem(withRepresentedObject: $0) } ?? 0
        if !voiceMenuOpen { voicePopup.selectItem(at: max(index, 0)) }

        let state = AssistantVoices.personalVoiceState(authorization, voices: voices, language: language)
        personalButton.isHidden = state != .notRequested
        personalSettingsButton.isHidden = state == .unsupported
        personalNote.stringValue = Self.personalNote(state, chosenMissing: index < 0)
        refreshNvidia()
    }

    private func addNvidiaVoice(_ name: String) {
        voicePopup.addItem(withTitle: String(localized: "\(NvidiaSpeech.displayName(ofVoice: name)) (NVIDIA)", comment: "Settings › Assistant › Voice: one of NVIDIA's voices, spoken by NVIDIA's service"))
        voicePopup.lastItem?.representedObject = NvidiaSpeech.setting(forVoice: name)
    }

    /// The service's voices the open list does not have yet, at its end (`fillVoices` puts it in order at the next refresh).
    private func appendNvidiaVoices() {
        let new = Self.nvidiaVoices(language: AssistantLanguage.current.voiceLanguage)
            .filter { voicePopup.indexOfItem(withRepresentedObject: NvidiaSpeech.setting(forVoice: $0)) < 0 }
        guard !new.isEmpty else { return }
        if NvidiaSpeech.voiceName(fromSetting: voicePopup.lastItem?.representedObject as? String) == nil { voicePopup.menu?.addItem(.separator()) }
        for name in new { addNvidiaVoice(name) }
        // The chosen voice may be one of them: the closed button must not say System Voice while NVIDIA speaks.
        let chosen = settings.assistantVoice.map { voicePopup.indexOfItem(withRepresentedObject: $0) } ?? -1
        if chosen >= 0 { voicePopup.selectItem(at: chosen) }
    }

    /// NVIDIA's voices for `language`: as the service listed them, else the known ones.
    private static func nvidiaVoices(language: String) -> [String] {
        let known = ["HouZhen", "Isabela", "Jason", "Long", "Louise", "Pascal", "Ray", "Siwei"].map { "Magpie-Multilingual.JA-JP.\($0)" }
        return (nvidiaVoices ?? known).filter { NvidiaSpeech.language(ofVoice: $0)?.lowercased() == language.lowercased() }
    }

    /// The key field's placeholder, the note (what is sent, the last failure), and the voice list once a key is set.
    private func refreshNvidia() {
        let state = Self.nvidiaSaving ? .missing : NvidiaKey.state
        let set = state != .missing
        nvidiaKeyField.isEnabled = !Self.nvidiaSaving
        nvidiaRemoveButton.isHidden = !set
        nvidiaKeyField.placeholderString = Self.nvidiaSaving
            ? Self.nvidiaRemoving
                ? String(localized: "Removing…", comment: "Settings › Assistant: NVIDIA API key field while the key is being removed (#1413)")
                : String(localized: "Saving…", comment: "Settings › Assistant: NVIDIA API key field while the key is being saved (#1135)")
            : set
            ? String(localized: "Saved (type a new key to replace it)", comment: "Settings › Assistant: NVIDIA API key field when a key is stored")
            : "nvapi-…"
        var lines = [String(localized: "NVIDIA's voices speak through build.nvidia.com with your own API key (free; get one there). With one of them chosen, the text of everything the assistant says is sent to NVIDIA, also your own words when it repeats them; audio from the microphone never is. cmds also asks NVIDIA for its list of voices then, or when you open the Voice list with a key saved. Without the key or a connection the system voice speaks.", comment: "Settings › Assistant: under NVIDIA API key")]
        if Self.nvidiaSaveFailure == .failedKeptOld, Self.nvidiaRemoving {
            lines.append(String(localized: "The key could not be removed from the keychain; it is still saved.", comment: "Settings › Assistant: removing the NVIDIA API key failed (#1413)"))
        } else if Self.nvidiaSaveFailure == .failedKeptOld {
            lines.append(String(localized: "The key could not be saved in the keychain; the one saved before stays.", comment: "Settings › Assistant: saving the NVIDIA API key failed (#1135)"))
        } else if Self.nvidiaSaveFailure == .failedNone {
            lines.append(String(localized: "The key could not be saved in the keychain; no key is stored now.", comment: "Settings › Assistant: saving the NVIDIA API key failed after the old one was removed (#1135)"))
        } else if state == .needsPermission {
            lines.append(String(localized: "A key is saved, but cmds may not read it yet (it was stored by another program): macOS asks when an answer is first spoken with an NVIDIA voice. Or type the key here again.", comment: "Settings › Assistant: an NVIDIA API key cmds may read only after macOS asks (#1135)"))
        }
        if let error = AssistantNvidiaVoice.lastError {
            lines.append(String(localized: "Last problem: \(error)", comment: "Settings › Assistant: why NVIDIA's voice did not speak last time"))
        }
        nvidiaNote.stringValue = lines.joined(separator: "\n")
        listNvidiaVoices(key: state, opened: voiceMenuOpen)
    }

    /// Asks the service for its voices, once per key, and only when `NvidiaSpeech.mayListVoices` says so (#1413).
    private func listNvidiaVoices(key: NvidiaSpeech.KeyRead, opened: Bool) {
        guard !Self.nvidiaSaving, !nvidiaVoicesLoading,
              NvidiaSpeech.mayListVoices(chosen: settings.assistantVoice, listOpened: opened, key: key,
                                         asked: Self.nvidiaVoices != nil || Self.nvidiaVoicesTried) else { return }
        nvidiaVoicesLoading = true
        Self.nvidiaVoicesTried = true
        let changes = Self.nvidiaKeyChanges
        Task { [weak self] in
            let result = await NvidiaSynthesis.voices()
            guard let self else { return }
            self.nvidiaVoicesLoading = false
            // The key was removed or replaced meanwhile: this list is not its, and the new key's may be due.
            guard Self.nvidiaKeyChanges == changes else { return self.refresh() }
            // Only a list redraws Settings: a failure keeps the known voices and does not start another read.
            guard case .success(let voices) = result, !voices.isEmpty else { return }
            Self.nvidiaVoices = voices
            // An open list is not rebuilt under the pointer: the new voices come at its end, the order at the next refresh.
            if self.voiceMenuOpen { self.appendNvidiaVoices() }
            self.refresh()
        }
    }

    private static func personalNote(_ state: AssistantVoices.PersonalVoiceState, chosenMissing: Bool) -> String {
        var lines: [String] = []
        switch state {
        case .notRequested:
            lines.append(String(localized: "Your own Personal Voice can speak the answers. cmds asks macOS first; it never records or copies a voice.", comment: "Settings › Assistant: Personal Voice not asked yet"))
        case .denied:
            lines.append(String(localized: "cmds may not use your Personal Voice. Allow it in System Settings › Accessibility › Personal Voice.", comment: "Settings › Assistant: Personal Voice denied"))
        case .unsupported:
            lines.append(String(localized: "Personal Voice is not available on this Mac.", comment: "Settings › Assistant"))
        case .noneCreated:
            lines.append(String(localized: "You have no Personal Voice yet. Create one in System Settings › Accessibility › Personal Voice.", comment: "Settings › Assistant"))
        case .available:
            lines.append(String(localized: "Your Personal Voice is in the list above.", comment: "Settings › Assistant"))
        case .otherLanguagesOnly(let languages):
            let names = languages.map { Locale.current.localizedString(forIdentifier: $0) ?? $0 }
            lines.append(String(localized: "Your Personal Voice speaks \(AssistantLanguage.current.list(names)) only, so answers in this language use the system voice.", comment: "Settings › Assistant: the Personal Voice cannot speak the app's language"))
        }
        if chosenMissing {
            lines.append(String(localized: "The chosen voice is not available: the system voice speaks.", comment: "Settings › Assistant"))
        }
        return lines.joined(separator: AssistantLanguage.current.sentenceSeparator)
    }

    @objc private func personalVoiceClicked() {
        AssistantVoice.requestPersonalVoice { [weak self] in self?.refresh() }
    }

    @objc private func personalVoiceSettingsClicked() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func enabledToggled() {
        let on = enabledCheckbox.state == .on
        if #available(macOS 26.0, *), let assistant = AssistantController.shared {
            on ? assistant.turnOn() : assistant.turnOff()
        } else {
            settings.assistantEnabled = on
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        if (notification.object as? NSTextField) === nvidiaKeyField {
            let key = nvidiaKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            nvidiaKeyField.stringValue = ""
            guard !key.isEmpty, !Self.nvidiaSaving else { return }
            storeNvidiaKey(key)
        } else if (notification.object as? NSTextField) === foldersField {
            settings.assistantProjectFolders = foldersField.stringValue
        } else {
            settings.assistantNames = namesField.stringValue
        }
    }

    @objc private func styleChanged() {
        settings.assistantStyle = (stylePopup.selectedItem?.representedObject as? String).flatMap(AssistantStyle.init(rawValue:)) ?? .jarvis
    }

    @objc private func waitingToggled() {
        settings.assistantShowWhileWaiting = waitingCheckbox.state == .on
    }

    @objc private func orbSizeChanged() {
        settings.assistantOrbSize = (orbSizePopup.selectedItem?.representedObject as? String).flatMap(AssistantPresence.Size.init(rawValue:)) ?? .small
    }

    /// Saves `key`, or removes the saved one when it is empty.
    private func storeNvidiaKey(_ key: String) {
        // Off the main thread: macOS may ask about an item another program stored, and its dialog must not hold the
        // window (and every terminal in it) up (#1135).
        Self.nvidiaSaving = true
        Self.nvidiaRemoving = key.isEmpty
        Self.nvidiaKeyChanges += 1
        refresh()
        Task { [weak self] in
            let result = await NvidiaKey.save(key)
            await NvidiaSynthesis.reset()
            Self.nvidiaSaving = false
            Self.nvidiaSaveFailure = result == .saved ? nil : result
            if result == .saved { AssistantNvidiaVoice.forgetLastError() }
            Self.nvidiaVoices = nil
            Self.nvidiaVoicesTried = false
            self?.refresh()
        }
    }

    @objc private func removeNvidiaKeyClicked() {
        guard let window = nvidiaRemoveButton.window, !Self.nvidiaSaving else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Remove the NVIDIA API key from this Mac?", comment: "Settings › Assistant: question before the saved key is removed (#1413)")
        alert.informativeText = String(localized: "It is deleted from the keychain, and cmds no longer connects to NVIDIA. If one of NVIDIA's voices is chosen, the system voice speaks instead. To use NVIDIA's voices again, type a key.", comment: "Settings › Assistant: under Remove the NVIDIA API key (#1413)")
        alert.addButton(withTitle: String(localized: "Remove", comment: "Settings › Assistant: removes the saved NVIDIA API key"))
        alert.buttons.first?.hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel", comment: "button"))
        alert.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .alertFirstButtonReturn, !Self.nvidiaSaving else { return }
            self?.storeNvidiaKey("")
        }
    }

    @objc private func voiceChanged() {
        settings.assistantVoice = voicePopup.selectedItem?.representedObject as? String
        speakSample()
    }

    @objc private func rateChanged() {
        settings.assistantRate = (rateSlider.doubleValue * 100).rounded() / 100
        speakSample()
    }

    @objc private func volumeChanged() {
        settings.assistantVolume = (volumeSlider.doubleValue * 100).rounded() / 100
        speakSample()
    }

    /// How the assistant sounds with the new voice, rate or volume (#634).
    private func speakSample() {
        if #available(macOS 26.0, *) { AssistantController.shared?.speakSample() }
    }

    #if DEBUG
    /// Tests (`debug.show_settings` `assistantRate` / `assistantVolume`): the slider moved to `value`, then let go.
    func debugSlide(rate: Double?, volume: Double?) {
        for (slider, value) in [(rateSlider, rate), (volumeSlider, volume)] {
            guard let value else { continue }
            slider.doubleValue = value
            slider.sendAction(slider.action, to: slider.target)
        }
    }

    /// Tests (`debug.show_settings` `nvidia`, #1413): `type:KEY` ends editing the key field with KEY in it, `open` and
    /// `close` are the Voice list's, `ask` clicks Remove Key… and `confirm` the question's Remove.
    func debugNvidia(_ step: String) {
        switch step {
        case let step where step.hasPrefix("type:"):
            nvidiaKeyField.stringValue = String(step.dropFirst(5))
            controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: nvidiaKeyField))
        case "open": voicePopup.menu.map(menuWillOpen)
        case "close": voicePopup.menu.map(menuDidClose)
        case "ask": nvidiaRemoveButton.performClick(nil)
        case "confirm":
            guard let window = nvidiaRemoveButton.window, let sheet = window.attachedSheet else { return }
            window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        default: break
        }
    }

    /// What the NVIDIA rows show (tests): the note, whether Remove Key… is there, and the Voice list.
    var debugNvidiaState: (note: String, removable: Bool, voices: [String]) {
        (nvidiaNote.stringValue, !nvidiaRemoveButton.isHidden, voicePopup.itemTitles)
    }
    #endif

    @objc private func quietChanged() {
        settings.assistantQuietCamera = quietCameraCheckbox.state == .on
        settings.assistantQuietHours = quietHoursCheckbox.state == .on
        settings.assistantQuietStart = AssistantQuiet.minute(of: quietStartPicker.dateValue)
        settings.assistantQuietEnd = AssistantQuiet.minute(of: quietEndPicker.dateValue)
        quietStartPicker.isEnabled = settings.assistantQuietHours
        quietEndPicker.isEnabled = settings.assistantQuietHours
    }

    /// An hours-and-minutes field (the user's clock format).
    private static func timePicker() -> NSDatePicker {
        let picker = NSDatePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = .hourMinute
        picker.datePickerMode = .single
        picker.isBordered = true
        return picker
    }

    /// `minute` after midnight on a fixed day without a clock change, for a time picker.
    private static func date(minute: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: 2001, month: 1, day: 2, hour: minute / 60, minute: minute % 60)) ?? Date()
    }

    @objc private func mutedToggled() {
        settings.assistantMuted = mutedCheckbox.state == .on
    }

    @objc private func webToggled() {
        settings.assistantWeb = webCheckbox.state == .on
    }

    @objc private func interpreterToggled() {
        settings.assistantInterpreter = interpreterCheckbox.state == .on
    }

    @objc private func phoneToggled() {
        settings.assistantFromPhone = phoneCheckbox.state == .on
    }

    @objc private func agentMessagesToggled() {
        settings.assistantAgentMessages = agentMessagesCheckbox.state == .on
    }

    @objc private func reportTasksToggled() {
        settings.assistantReportTasks = reportTasksCheckbox.state == .on
    }

    /// A time of day in the user's format, minutes after midnight.
    private static func clock(_ minute: Int) -> String {
        let date = Calendar.current.date(from: DateComponents(year: 2001, month: 1, day: 2, hour: minute / 60, minute: minute % 60)) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }

    @objc private func summaryChanged(_ sender: NSPopUpButton) {
        let minute = sender.selectedItem?.representedObject as? Int ?? -1
        settings.setAssistantSummaryTime(sender === morningPopup ? .morning : .evening, minute < 0 ? nil : minute)
    }

    @objc private func announceLimitsToggled() {
        settings.assistantAnnounceLimits = announceLimitsCheckbox.state == .on
    }

    @objc private func announceDoneToggled() {
        settings.assistantAnnounceDone = announceDoneCheckbox.state == .on
    }

    @objc private func announceWaitingToggled() {
        settings.assistantAnnounceWaiting = announceWaitingCheckbox.state == .on
    }

    @objc private func shareToggled() {
        settings.assistantShareMicrophone = shareCheckbox.state == .on
    }

    /// The apps that never pause it, by name (#295); the row is hidden while there are none.
    private func refreshIgnored() {
        let ignored = settings.assistantIgnoredRecorders
        var names = ignored
        if #available(macOS 26.0, *) { names = ignored.map(AssistantController.ignoredAppName(bundleID:)) }
        let list = names.formatted(.list(type: .and))
        ignoredNote.stringValue = String(localized: "Never pauses for \(list).", comment: "Settings › Assistant: apps chosen with Don't Pause for … in the menu bar")
        // The whole grid row, so no empty gap stays where the list would be.
        if let grid = ignoredRow.superview as? NSGridView { grid.cell(for: ignoredRow)?.row?.isHidden = ignored.isEmpty }
        ignoredRow.isHidden = ignored.isEmpty
        // Remove ▾: each app (#305), then Remove All. A pull-down's first item is its title.
        let menu = NSMenu()
        menu.addItem(withTitle: String(localized: "Remove", comment: "Settings › Assistant: pull-down to take apps off the list of apps that never pause the assistant"),
                     action: nil, keyEquivalent: "")
        for (id, name) in zip(ignored, names) {
            let item = NSMenuItem(title: name, action: #selector(removeIgnoredClicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
            menu.addItem(item)
        }
        if ignored.count > 1 {
            menu.addItem(.separator())
            let all = NSMenuItem(title: String(localized: "Remove All", comment: "Settings › Assistant: empties the list of apps that never pause the assistant"),
                                 action: #selector(removeIgnoredClicked(_:)), keyEquivalent: "")
            all.target = self
            menu.addItem(all)
        }
        removeIgnoredPopup.menu = menu
    }

    /// One app off the list, or all of them (no app: Remove All) (#305).
    @objc private func removeIgnoredClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else {
            settings.assistantIgnoredRecorders = []
            return
        }
        settings.assistantIgnoredRecorders.removeAll { $0 == id }
    }

    @objc private func listeningChanged() {
        settings.assistantListening = (listeningPopup.selectedItem?.representedObject as? String).flatMap(AssistantListening.init(rawValue:)) ?? .standard
    }

    @objc private func microphoneChanged() {
        settings.assistantMicrophone = microphonePopup.selectedItem?.representedObject as? String ?? AssistantInputDevice.automatic
    }

    /// The list is current when it opens (a headset connected while Settings was open).
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu !== voicePopup.menu else { return }
        fillMicrophones()
    }

    /// The Voice list offers NVIDIA's voices when a key is saved: the person who opens it wants to see them (#1413).
    func menuWillOpen(_ menu: NSMenu) {
        guard menu === voicePopup.menu else { return }
        voiceMenuOpen = true
        listNvidiaVoices(key: Self.nvidiaSaving ? .missing : NvidiaKey.state, opened: true)
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === voicePopup.menu else { return }
        // No refresh here: the choice is sent after this, and a rebuilt list would drop it.
        voiceMenuOpen = false
    }

    @objc private func dictationChanged() {
        settings.assistantDictationHotkey = (dictationPopup.selectedItem?.representedObject as? String).flatMap(AssistantHotkey.init(rawValue:)) ?? .controlOptionCommandD
    }

    @objc private func hotkeyChanged() {
        settings.assistantHotkey = (hotkeyPopup.selectedItem?.representedObject as? String).flatMap(AssistantHotkey.init(rawValue:)) ?? .optionCommandJ
    }
}
