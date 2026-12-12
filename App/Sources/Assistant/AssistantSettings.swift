import AppKit
import Carbon.HIToolbox
import CmdsCore

/// How the HUD looks (Settings › Assistant).
enum AssistantStyle: String, CaseIterable {
    /// The orb with its rings, waveform and the workspaces' status rings.
    case jarvis
    /// A plain panel with the text only.
    case quiet

    var title: String {
        switch self {
        case .jarvis: return String(localized: "JARVIS (animated)", comment: "Settings › Assistant › Style")
        case .quiet: return String(localized: "Quiet (text only)", comment: "Settings › Assistant › Style")
        }
    }
}

/// Settings › Assistant values a test sets with `debug.assistant` `on {…}` (#243): in effect until the assistant is
/// turned off or the app quits, never written to the settings. nil: the setting.
struct AssistantOverrides: Equatable {
    var muted: Bool?
    var style: AssistantStyle?
    var web: Bool?
    var interpreter: Bool?
    var reportTasks: Bool?
    var announceWaiting: Bool?
    var announceDone: Bool?
    var announceLimits: Bool?
    /// Morning / evening summary times (`debug.assistant on`), minutes after midnight; -1: off.
    var summaryTimes: [AssistantDailySummary: Int] = [:]
    var agentMessages: Bool?
    var projectFolders: String?
    var showWhileWaiting: Bool?
    var orbSize: AssistantPresence.Size?
    var listening: AssistantListening?
    /// Bundle IDs of apps to take as recording instead of Core Audio's (#278: `on {recorders}`).
    var recorders: [String]?
    /// A camera in use or not instead of Core Media IO's, and the minute of the day for the quiet hours (#243 P2:
    /// `quiet {camera, clock}`).
    var camera: Bool?
    var minute: Int?
}

extension AssistantListening {
    var title: String {
        switch self {
        case .automatic: return String(localized: "Automatic", comment: "Settings › Assistant › Listening: always listening for its name")
        case .noiseReduction: return String(localized: "Automatic with noise reduction", comment: "Settings › Assistant › Listening: always listening, with the system's voice processing")
        case .pushToTalk: return String(localized: "Push to talk (hold the shortcut)", comment: "Settings › Assistant › Listening: only while the shortcut is held")
        }
    }
}

extension AssistantPresence.Size {
    var title: String {
        switch self {
        case .small: return String(localized: "Small (56 pt)", comment: "Settings › Assistant › Orb size")
        case .medium: return String(localized: "Medium (72 pt)", comment: "Settings › Assistant › Orb size")
        }
    }
}

/// The global shortcut that makes the assistant listen for one command (Settings › Assistant). A few fixed choices:
/// each is a Carbon hot key, which needs no Accessibility permission.
enum AssistantHotkey: String, CaseIterable {
    case optionCommandJ
    case controlOptionSpace
    case optionCommandSpace
    /// Dictation (#607).
    case controlOptionCommandD
    case controlOptionD
    case controlOptionV
    case off

    /// Settings › Assistant › Shortcut.
    static let listenChoices: [AssistantHotkey] = [.optionCommandJ, .controlOptionSpace, .optionCommandSpace, .off]
    /// Settings › Assistant › Dictation (#607).
    static let dictationChoices: [AssistantHotkey] = [.controlOptionCommandD, .controlOptionD, .controlOptionV, .off]

    var title: String {
        switch self {
        case .optionCommandJ: return "⌥⌘J"
        case .controlOptionSpace: return "⌃⌥Space"
        case .optionCommandSpace: return "⌥⌘Space"
        case .controlOptionCommandD: return "⌃⌥⌘D"
        case .controlOptionD: return "⌃⌥D"
        case .controlOptionV: return "⌃⌥V"
        case .off: return String(localized: "None", comment: "Settings › Assistant › Shortcut: no shortcut")
        }
    }

    /// Carbon key code and modifiers; nil for `off`.
    var carbon: (keyCode: UInt32, modifiers: UInt32)? {
        switch self {
        case .optionCommandJ: return (UInt32(kVK_ANSI_J), UInt32(optionKey | cmdKey))
        case .controlOptionSpace: return (UInt32(kVK_Space), UInt32(controlKey | optionKey))
        case .optionCommandSpace: return (UInt32(kVK_Space), UInt32(optionKey | cmdKey))
        case .controlOptionCommandD: return (UInt32(kVK_ANSI_D), UInt32(controlKey | optionKey | cmdKey))
        case .controlOptionD: return (UInt32(kVK_ANSI_D), UInt32(controlKey | optionKey))
        case .controlOptionV: return (UInt32(kVK_ANSI_V), UInt32(controlKey | optionKey))
        case .off: return nil
        }
    }
}

extension AppSettings {
    static let assistantEnabledKey = "AssistantEnabled"
    static let assistantNamesKey = "AssistantNames"
    static let assistantStyleKey = "AssistantStyle"
    static let assistantVoiceKey = "AssistantVoice"
    static let assistantRateKey = "AssistantRate"
    static let assistantVolumeKey = "AssistantVolume"
    static let assistantMutedKey = "AssistantMuted"
    static let assistantHotkeyKey = "AssistantHotkey"
    static let assistantDictationHotkeyKey = "AssistantDictationHotkey"
    static let assistantWebKey = "AssistantWeb"
    static let assistantInterpreterKey = "AssistantInterpreter"
    static let assistantReportTasksKey = "AssistantReportTasks"
    static let assistantAnnounceWaitingKey = "AssistantAnnounceWaiting"
    static let assistantAnnounceDoneKey = "AssistantAnnounceDone"
    static let assistantAnnounceLimitsKey = "AssistantAnnounceLimits"
    static let assistantMorningSummaryKey = "AssistantMorningSummary"
    static let assistantEveningSummaryKey = "AssistantEveningSummary"
    static let assistantAgentMessagesKey = "AssistantAgentMessages"
    static let assistantProjectFoldersKey = "AssistantProjectFolders"
    static let assistantShowWhileWaitingKey = "AssistantShowWhileWaiting"
    static let assistantOrbSizeKey = "AssistantOrbSize"
    static let assistantListeningKey = "AssistantListening"
    static let assistantMicrophoneKey = "AssistantMicrophone"
    static let assistantShareMicrophoneKey = "AssistantShareMicrophone"
    static let assistantIgnoredRecordersKey = "AssistantIgnoredRecorders"
    static let assistantFromPhoneKey = "AssistantFromPhone"
    static let assistantQuietCameraKey = "AssistantQuietCamera"
    static let assistantQuietHoursKey = "AssistantQuietHours"
    static let assistantQuietStartKey = "AssistantQuietStart"
    static let assistantQuietEndKey = "AssistantQuietEnd"
    /// Where the user dragged the waiting orb ("x,y", its centre in screen points). Not observed: dragging it is no
    /// settings change.
    static let assistantOrbCenterKey = "AssistantOrbCenter"
    static let assistantKeys = [assistantEnabledKey, assistantNamesKey, assistantStyleKey, assistantVoiceKey, assistantRateKey, assistantVolumeKey,
                                assistantMutedKey, assistantHotkeyKey, assistantDictationHotkeyKey, assistantWebKey, assistantInterpreterKey,
                                assistantReportTasksKey, assistantAnnounceWaitingKey, assistantAnnounceDoneKey, assistantAnnounceLimitsKey, assistantMorningSummaryKey, assistantEveningSummaryKey, assistantAgentMessagesKey, assistantProjectFoldersKey, assistantShowWhileWaitingKey,
                                assistantOrbSizeKey, assistantListeningKey, assistantMicrophoneKey,
                                assistantShareMicrophoneKey, assistantIgnoredRecordersKey, assistantFromPhoneKey,
                                assistantQuietCameraKey, assistantQuietHoursKey, assistantQuietStartKey, assistantQuietEndKey]

    /// The rates the voice may take (AVSpeechUtterance rates; 0.5 is the system default).
    static let assistantRateRange: ClosedRange<Double> = 0.35...0.65
    /// The voice's volume, a share of the Mac's output volume (#631; 1: as loud as the Mac).
    static let assistantVolumeRange: ClosedRange<Double> = 0.1...1

    /// The assistant listens (#243). Off until the user turns it on; then remembered across launches.
    var assistantEnabled: Bool {
        get { defaults.bool(forKey: Self.assistantEnabledKey) }
        set { set(newValue ? true : nil, forKey: Self.assistantEnabledKey) }
    }

    /// The names it answers to, comma separated; empty: ジャービス and Jarvis.
    var assistantNames: String {
        get { defaults.string(forKey: Self.assistantNamesKey) ?? "" }
        set { set(newValue.trimmingCharacters(in: .whitespaces).isEmpty ? nil : newValue, forKey: Self.assistantNamesKey) }
    }

    var assistantStyle: AssistantStyle {
        get { defaults.string(forKey: Self.assistantStyleKey).flatMap(AssistantStyle.init(rawValue:)) ?? .jarvis }
        set { set(newValue == .jarvis ? nil : newValue.rawValue, forKey: Self.assistantStyleKey) }
    }

    /// An `AVSpeechSynthesisVoice` identifier; nil: the system's voice for the language.
    var assistantVoice: String? {
        get { defaults.string(forKey: Self.assistantVoiceKey).flatMap { $0.isEmpty ? nil : $0 } }
        set { set(newValue, forKey: Self.assistantVoiceKey) }
    }

    var assistantRate: Double {
        get {
            guard let value = (defaults.object(forKey: Self.assistantRateKey) as? NSNumber)?.doubleValue, value.isFinite else { return 0.5 }
            return min(max(value, Self.assistantRateRange.lowerBound), Self.assistantRateRange.upperBound)
        }
        set { set(newValue == 0.5 ? nil : newValue, forKey: Self.assistantRateKey) }
    }

    /// How loud the assistant speaks, relative to the Mac's volume (#631); 1 (the default) is not stored.
    var assistantVolume: Double {
        get {
            guard let value = (defaults.object(forKey: Self.assistantVolumeKey) as? NSNumber)?.doubleValue, value.isFinite else { return 1 }
            return min(max(value, Self.assistantVolumeRange.lowerBound), Self.assistantVolumeRange.upperBound)
        }
        set { set(newValue >= 1 ? nil : newValue, forKey: Self.assistantVolumeKey) }
    }

    /// Answers are only shown, not spoken.
    var assistantMuted: Bool {
        get { defaults.bool(forKey: Self.assistantMutedKey) }
        set { set(newValue ? true : nil, forKey: Self.assistantMutedKey) }
    }

    /// Questions that need the web (weather, news, "search…") go to Claude Code with web search (`AssistantWeb`). On
    /// unless the user turns it off.
    var assistantWeb: Bool {
        get { defaults.object(forKey: Self.assistantWebKey) == nil ? true : defaults.bool(forKey: Self.assistantWebKey) }
        set { set(newValue ? nil : false, forKey: Self.assistantWebKey) }
    }

    /// Commands in free words ("api の Claude にテストを書くよう指示して") are interpreted by Claude Code without tools
    /// (`AssistantInterpretation`). On unless the user turns it off.
    var assistantInterpreter: Bool {
        get { defaults.object(forKey: Self.assistantInterpreterKey) == nil ? true : defaults.bool(forKey: Self.assistantInterpreterKey) }
        set { set(newValue ? nil : false, forKey: Self.assistantInterpreterKey) }
    }

    /// A paired iPhone may ask the assistant (#243 P3; `SyncFeature.assistant`). On by default.
    var assistantFromPhone: Bool {
        get { defaults.object(forKey: Self.assistantFromPhoneKey) as? Bool ?? true }
        set { set(newValue ? nil : false, forKey: Self.assistantFromPhoneKey) }
    }

    /// Say when a session the assistant started with a task, or gave an instruction to, is done or needs the user
    /// (`AssistantTaskWatch`). On unless the user turns it off.
    var assistantReportTasks: Bool {
        get { defaults.object(forKey: Self.assistantReportTasksKey) == nil ? true : defaults.bool(forKey: Self.assistantReportTasksKey) }
        set { set(newValue ? nil : false, forKey: Self.assistantReportTasksKey) }
    }

    /// Say when any agent starts waiting for the user (`AssistantWaitWatch`, #243 P2). Off unless the user turns it on.
    var assistantAnnounceWaiting: Bool {
        get { defaults.bool(forKey: Self.assistantAnnounceWaitingKey) }
        set { set(newValue ? true : nil, forKey: Self.assistantAnnounceWaitingKey) }
    }

    /// Say when any agent finishes a turn of some length (`AssistantWaitWatch`, #610). Off unless the user turns it on.
    var assistantAnnounceDone: Bool {
        get { defaults.bool(forKey: Self.assistantAnnounceDoneKey) }
        set { set(newValue ? true : nil, forKey: Self.assistantAnnounceDoneKey) }
    }

    /// When the assistant says the morning / evening summary (#614), minutes after midnight; nil: off (the default).
    func assistantSummaryTime(_ kind: AssistantDailySummary) -> Int? {
        let key = kind == .morning ? Self.assistantMorningSummaryKey : Self.assistantEveningSummaryKey
        guard let minute = (defaults.object(forKey: key) as? NSNumber)?.intValue, (0..<24 * 60).contains(minute) else { return nil }
        return minute
    }

    /// The day the morning / evening summary was last noted (#614): kept across launches, so a relaunch within its
    /// hour does not say it again. Not a setting (no `didChange`).
    func assistantSummarySaid(_ kind: AssistantDailySummary) -> Date? {
        defaults.object(forKey: "AssistantSummarySaid." + kind.rawValue) as? Date
    }

    func setAssistantSummarySaid(_ kind: AssistantDailySummary, _ day: Date) {
        defaults.set(day, forKey: "AssistantSummarySaid." + kind.rawValue)
    }

    func setAssistantSummaryTime(_ kind: AssistantDailySummary, _ minute: Int?) {
        set(minute.map { NSNumber(value: $0) }, forKey: kind == .morning ? Self.assistantMorningSummaryKey : Self.assistantEveningSummaryKey)
    }

    /// Say when an agent hits its usage limit (#612). Off unless the user turns it on.
    var assistantAnnounceLimits: Bool {
        get { defaults.bool(forKey: Self.assistantAnnounceLimitsKey) }
        set { set(newValue ? true : nil, forKey: Self.assistantAnnounceLimitsKey) }
    }

    /// Read out what agents send the user with `notify_user` (#551). On by default.
    var assistantAgentMessages: Bool {
        get { defaults.object(forKey: Self.assistantAgentMessagesKey) == nil ? true : defaults.bool(forKey: Self.assistantAgentMessagesKey) }
        set { set(newValue ? nil : false, forKey: Self.assistantAgentMessagesKey) }
    }

    /// Where a folder said by name is looked for when an agent is started there (`AssistantPlaces`), comma separated;
    /// empty: ~/Source, ~/Developer, ~/Projects and ~/src.
    var assistantProjectFolders: String {
        get { defaults.string(forKey: Self.assistantProjectFoldersKey) ?? "" }
        set { set(newValue.trimmingCharacters(in: .whitespaces).isEmpty ? nil : newValue, forKey: Self.assistantProjectFoldersKey) }
    }

    /// Stop listening while another app records, a call for one (#278: `AssistantMicrophoneShare`). On unless the
    /// user turns it off.
    var assistantShareMicrophone: Bool {
        get { defaults.object(forKey: Self.assistantShareMicrophoneKey) == nil ? true : defaults.bool(forKey: Self.assistantShareMicrophoneKey) }
        set { set(newValue ? nil : false, forKey: Self.assistantShareMicrophoneKey) }
    }

    /// Silent while a camera is on, a video call for one (#243 P2: `AssistantQuiet`). On unless the user turns it off.
    var assistantQuietCamera: Bool {
        get { defaults.object(forKey: Self.assistantQuietCameraKey) == nil ? true : defaults.bool(forKey: Self.assistantQuietCameraKey) }
        set { set(newValue ? nil : false, forKey: Self.assistantQuietCameraKey) }
    }

    /// Silent during the quiet hours (#243 P2). Off until the user turns it on.
    var assistantQuietHours: Bool {
        get { defaults.bool(forKey: Self.assistantQuietHoursKey) }
        set { set(newValue ? true : nil, forKey: Self.assistantQuietHoursKey) }
    }

    /// The quiet hours, minutes after midnight (default 22:00 to 07:00).
    var assistantQuietStart: Int {
        get { (defaults.object(forKey: Self.assistantQuietStartKey) as? Int).map { min(max($0, 0), 1439) } ?? AssistantQuiet.defaultHours.start }
        set { set(newValue == AssistantQuiet.defaultHours.start ? nil : newValue, forKey: Self.assistantQuietStartKey) }
    }

    var assistantQuietEnd: Int {
        get { (defaults.object(forKey: Self.assistantQuietEndKey) as? Int).map { min(max($0, 0), 1439) } ?? AssistantQuiet.defaultHours.end }
        set { set(newValue == AssistantQuiet.defaultHours.end ? nil : newValue, forKey: Self.assistantQuietEndKey) }
    }

    /// The rules the settings make.
    var assistantQuiet: AssistantQuiet {
        AssistantQuiet(whileCamera: assistantQuietCamera,
                       hours: assistantQuietHours ? (assistantQuietStart, assistantQuietEnd) : nil)
    }

    /// Bundle IDs of apps that never pause it although they record (#295: voice control, a noise filter, OBS keep the
    /// microphone open all the time), added by the menu bar's "Don't Pause for …"; a helper's app ID
    /// (`AssistantMicrophoneShare.ignoreID(for:)`). Empty: none.
    var assistantIgnoredRecorders: [String] {
        get { defaults.stringArray(forKey: Self.assistantIgnoredRecordersKey) ?? [] }
        set { set(newValue.isEmpty ? nil : newValue, forKey: Self.assistantIgnoredRecordersKey) }
    }

    /// The small orb shows while the assistant waits for its name (`AssistantPresence`). On unless the user turns it
    /// off.
    var assistantShowWhileWaiting: Bool {
        get { defaults.object(forKey: Self.assistantShowWhileWaitingKey) == nil ? true : defaults.bool(forKey: Self.assistantShowWhileWaitingKey) }
        set { set(newValue ? nil : false, forKey: Self.assistantShowWhileWaitingKey) }
    }

    var assistantOrbSize: AssistantPresence.Size {
        get { defaults.string(forKey: Self.assistantOrbSizeKey).flatMap(AssistantPresence.Size.init(rawValue:)) ?? .small }
        set { set(newValue == .small ? nil : newValue.rawValue, forKey: Self.assistantOrbSizeKey) }
    }

    /// nil: the default place, bottom right above the Dock.
    var assistantOrbCenter: CGPoint? {
        get { AssistantPresence.parse(defaults.string(forKey: Self.assistantOrbCenterKey)) }
        set { set(newValue.map(AssistantPresence.format), forKey: Self.assistantOrbCenterKey) }
    }

    /// How it listens (#270): automatic (the default), with noise reduction, or push to talk.
    var assistantListening: AssistantListening {
        get { defaults.string(forKey: Self.assistantListeningKey).flatMap(AssistantListening.init(rawValue:)) ?? .standard }
        set { set(newValue == .standard ? nil : newValue.rawValue, forKey: Self.assistantListeningKey) }
    }

    /// The microphone (#270): `AssistantInputDevice.automatic` (a headset when connected; the default),
    /// `.systemDefault`, or a device's Core Audio UID.
    var assistantMicrophone: String {
        get { defaults.string(forKey: Self.assistantMicrophoneKey) ?? AssistantInputDevice.automatic }
        set { set(newValue == AssistantInputDevice.automatic ? nil : newValue, forKey: Self.assistantMicrophoneKey) }
    }

    var assistantHotkey: AssistantHotkey {
        get { defaults.string(forKey: Self.assistantHotkeyKey).flatMap(AssistantHotkey.init(rawValue:)) ?? .optionCommandJ }
        set { set(newValue == .optionCommandJ ? nil : newValue.rawValue, forKey: Self.assistantHotkeyKey) }
    }

    /// Hold to dictate into the focused pane (#607). ⌃⌥⌘D unless changed (⌃⌥D is a common window manager's key).
    var assistantDictationHotkey: AssistantHotkey {
        get {
            defaults.string(forKey: Self.assistantDictationHotkeyKey).flatMap(AssistantHotkey.init(rawValue:))
                .flatMap { AssistantHotkey.dictationChoices.contains($0) ? $0 : nil } ?? .controlOptionCommandD
        }
        set { set(newValue == .controlOptionCommandD ? nil : newValue.rawValue, forKey: Self.assistantDictationHotkeyKey) }
    }
}
