import AppKit
import CmdsCore
import Combine
import os

private let assistantLog = Logger(subsystem: "tokyo.n-n.cmds", category: "assistant")

/// The voice assistant, "JARVIS" (#243; macOS 26 and later, free during its beta: `PaidFeatures`). Ties the parts
/// together: the microphone (`AssistantListener`), the rules in CmdsCore (`AssistantMachine`: addressing, states,
/// confirmation; `AssistantIntent` and `AssistantPlanner`: what was asked and what to do), the answers
/// (`AssistantBrain`: on-device model, `claude -p` on request), the voice (`AssistantVoice`), the HUD
/// (`AssistantHUD`) and the global keys (`AssistantHotkeys`).
///
/// Voice alone only answers. Everything that acts goes through `AssistantMachine.pending`: shown on the HUD's card,
/// carried out by `run(_:)` only after yes / Return / a click (Return or a click only for dangerous text and SSH
/// panes), through the same paths as the menu bar's reply panel.
///
/// Isolated instances (`CMDS_SUPPORT_DIR`) register no global keys, so a test never takes Return or ⌥⌘J from the app
/// in use; `debug.assistant` drives them with text instead of the microphone.
///
/// This file: on / off, the microphone, speaking, the HUD and the clock. The rest by responsibility:
/// `+Listening` (utterances, keys, the machine's steps), `+Thinking` (planning and answers), `+Actions` (confirmed
/// cards), `+FollowThrough` (sessions given a task) and `+Debug` (`debug.assistant`). The state they share is internal
/// for them; nothing outside the assistant changes it.
@available(macOS 26.0, *)
@MainActor
final class AssistantController {
    private(set) static var shared: AssistantController?
    /// Posted when the state changes (menu bar item, Settings).
    static let didChange = Notification.Name("AssistantDidChange")

    let controller: AppController
    var machine = AssistantMachine()
    let hud = AssistantHUD()
    /// The small orb while it waits for its name (`+Presence`).
    let orb = AssistantIdleOrb()
    /// What of it is on screen: the orb, the HUD or nothing (`+Presence`).
    var presence: AssistantPresence.Shown = .none
    /// Whether the microphone picks up speech (the orb follows the level then).
    var hearing = AssistantPresence.Hearing()
    /// A presence update is due (state changes come in bursts).
    var presenceUpdatePending = false
    private var screenChanges: NSObjectProtocol?
    /// `debug.assistant` `on {mute, style, web, …}`: test parameters in effect until off or a relaunch, never written
    /// to the settings (a test must not leave the user's assistant muted or changed).
    var overrides = AssistantOverrides()
    var muted: Bool { overrides.muted ?? settings.assistantMuted }
    var style: AssistantStyle { overrides.style ?? settings.assistantStyle }
    var usesWeb: Bool { overrides.web ?? settings.assistantWeb }
    var usesInterpreter: Bool { overrides.interpreter ?? settings.assistantInterpreter }
    var reportsTasks: Bool { overrides.reportTasks ?? settings.assistantReportTasks }
    var announcesWaiting: Bool { overrides.announceWaiting ?? settings.assistantAnnounceWaiting }
    var announcesDone: Bool { overrides.announceDone ?? settings.assistantAnnounceDone }
    var announcesLimits: Bool { overrides.announceLimits ?? settings.assistantAnnounceLimits }
    var readsAgentMessages: Bool { overrides.agentMessages ?? settings.assistantAgentMessages }
    var projectFolders: String { overrides.projectFolders ?? settings.assistantProjectFolders }
    var showsWhileWaiting: Bool { overrides.showWhileWaiting ?? settings.assistantShowWhileWaiting }
    var orbSize: AssistantPresence.Size { overrides.orbSize ?? settings.assistantOrbSize }
    var listening: AssistantListening { overrides.listening ?? settings.assistantListening }
    let voice = AssistantVoice()
    let listener = AssistantListener()
    /// The Mac's microphones, watched while the assistant is on (#270: a headset connected, the system's input changed).
    let audioDevices = AssistantAudioDevices()
    private(set) var hotkeys: AssistantHotkeys?
    private var timer: Timer?
    /// Each spoken answer's number: only the latest one's end moves the machine on.
    var speech = 0
    /// When the HUD hides, after the assistant went back to standing by (`AssistantTuning.hudLinger`).
    private var hideAt: Date?
    /// The user said yes to an action that needs Return or a click.
    var needsKey = false
    /// When the card appeared: Return / Esc are ignored just after (`AssistantTuning.confirmArmDelay`).
    var pendingShownAt: Date?
    /// Whether the microphone is used; `debug.assistant` turns the assistant on without it.
    var usesMicrophone = true
    /// The microphone runs for one command after the hotkey while paused.
    var temporaryMicrophone = false
    /// Dictation in progress (#607): the pane it goes to, and whether the microphone was started for it.
    var dictation: (paneID: String, startedMicrophone: Bool, number: Int)?
    /// Numbers dictations, so a deadline is for its own only.
    var dictationNumber = 0
    /// The last dictation typed: its pane, text and time (the next one into it moments later is joined with a space).
    var lastDictation: (paneID: String, text: String, at: Date)?
    /// The answer being worked out (`think`); cancelled when the user moves on.
    var work: Task<Void, Never>?
    /// The last thing said, and a problem to show (microphone denied…).
    private(set) var lastSpoken: String?
    private(set) var problem: String?
    /// The rest of an utterance with several requests, carried out one after the other after the first (and its card).
    var queued: [AssistantIntent] = []
    /// Workspaces started by an earlier step of the utterance: the later steps mean the workspaces as they were when
    /// it was said (a new one in api's folder is also called api).
    var createdForQueue: Set<String> = []
    /// The workspace the last request was about, and when: a start without a place goes there.
    var recent: (id: String, at: Date)?
    /// Sessions the assistant started with a task or sent an instruction to, followed until their agent is done
    /// (Settings › Assistant › Report on tasks I gave).
    var taskWatch = AssistantTaskWatch()
    var waitWatch = AssistantWaitWatch()
    /// Whether another app records, and what the user did about it (#278, `+Sharing`).
    var microphoneShare = AssistantMicrophoneShare()
    /// The name of the app that recorded when the assistant paused for it (`pausedForApp`).
    var recorderName: String?
    /// The bundle ID of that app's recording process (#295: "Don't Pause for …"; empty when Core Audio gave none).
    var recorderBundleID: String?
    /// The app the assistant paused for, while it is paused for it (the menu bar says so).
    var pausedForApp: String? { microphoneShare.pausedFor == nil ? nil : recorderName }
    /// The bundle ID of the app it paused for, while it is paused for it (#295).
    var pausedForBundleID: String? { microphoneShare.pausedFor == nil ? nil : recorderBundleID }
    /// Follow-through lines waiting for the assistant to be free.
    var announcements: [String] = []
    /// Panes that started waiting (Tell me when any agent needs me, #605), said when the assistant is free: only those
    /// still waiting then, several in one sentence. Kept apart from `announcements`, whose cap is for agents' messages.
    var waitingPanes: [String] = []
    /// Panes whose agent finished a turn (Tell me when any agent is done, #610), said the same way.
    var finishedPanes: [String] = []
    /// Which of the two announcements `waitWatch` follows (waiting, done): another choice starts it afresh.
    var watchedKinds = (waiting: false, done: false)
    /// Panes whose agent hit its usage limit (#612) and when it resets, said with the others.
    var limitedPanes: [(paneID: String, resetsAt: Date?, at: Date)] = []
    /// Panes cmds moved to another account by itself, and the account (#623): said with the limits.
    var switchedPanes: [(paneID: String, account: String)] = []
    private var accountSwitches: NSObjectProtocol?
    /// Each pane's last announced limit, until it resets (the screen line and the status line are one limit).
    var announcedLimits: [String: (reset: Date?, until: Date)] = [:]
    /// Since when limits are announced (turned on): hits on the screens then (a resumed transcript) are not new.
    var limitsWatchedSince: Date?
    /// The morning or evening summary due to be said (#614), and the day each was last said.
    var summaryDue: AssistantDailySummary?
    /// Why it speaks nothing now (#243 P2: a camera on, the quiet hours); nil: it may speak.
    var quietReason: AssistantQuiet.Reason?
    /// A camera was in use at the last check, and when to check again (`updateQuiet`).
    var cameraInUse = false
    var nextCameraCheck = Date.distantPast
    /// When the last report was shown without a voice (they are paced so each can be read).
    var lastSilentReport: Date?
    /// When each workspace's agent last had a message read out (`agentMessage`, #551): one per `agentMessageInterval`.
    var lastAgentMessage: [String: Date] = [:]
    private var stateChanges: AnyCancellable?
    private var limitHits: NSObjectProtocol?
    /// The words last handed to speech recognition as context.
    private(set) var vocabulary: [String] = []
    /// The machine's last step other than `.ignore` (`debug.assistant`).
    var lastStep: AssistantMachine.Step?
    /// The request the assistant asked back about ("Which one: api, api-v2?"), until the next command.
    var askedBack: AssistantIntent?
    /// Claude Code is working on the answer to this request (the HUD says so).
    var claudeWorkingFor: Int?
    var claudeWorking: Bool { claudeWorkingFor == machine.request }
    /// The answer being worked out came from Claude Code.
    var claudeAnswered = false
    /// The answer shown came from Claude Code (a small label on the HUD).
    private var answerByClaude = false
    /// A note shown instead of the answer (paused, goodbye, "press Return").
    private var hudNote: String?
    /// A request from a paired iPhone (`+Remote`, #243 P3): answered without speaking here, shown as from that phone.
    var remote: AssistantRemote?
    /// The current request's stage times, and the last few requests' (`+Timing`, #248).
    var timeline: AssistantTimeline?
    var timelines: [AssistantTimeline] = []
    /// When the on-device model was last warmed up (#248).
    private var prewarmedAt: Date?
    /// Web answers of the last minutes (#248).
    var webCache = AssistantWebCache()
    /// The request the short acknowledgement was said for (#248: once, and the answer follows it).
    var acknowledged: Int?
    /// The answer being spoken sentence by sentence while Claude still writes it (#248), and what was said of it.
    var streaming: (request: Int, sentences: [String])?

    /// Created at launch (AppDelegate); turns itself on when the user had it on.
    static func start(controller: AppController) {
        let assistant = AssistantController(controller: controller)
        shared = assistant
        NotificationCenter.default.addObserver(forName: AppSettings.didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AssistantController.shared?.settingsChanged() }
        }
        assistant.settingsChanged()
    }

    private init(controller: AppController) {
        self.controller = controller
        if CmdsEnv.supportDirectoryOverride() == nil {
            let hotkeys = AssistantHotkeys()
            hotkeys.onKey = { [weak self] key in self?.globalKey(key) }
            hotkeys.onRelease = { [weak self] key in self?.globalKeyReleased(key) }
            self.hotkeys = hotkeys
        }
        hud.onConfirm = { [weak self] in self?.key(.confirm) }
        hud.onCancel = { [weak self] in self?.key(.cancel) }
        listener.onUtterance = { [weak self] utterance in
            self?.hear(utterance.text, speechEnd: utterance.speechEnd, heard: utterance.heard)
        }
        audioDevices.onChange = { [weak self] in self?.microphoneChoiceChanged() }
        listener.onLevel = { [weak self] level in self?.heard(level: level) }
        orb.onClick = { [weak self] in self?.showLast() }
        orb.onMoved = { [weak self] center in self?.orbMoved(to: center) }
        screenChanges = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AssistantController.shared?.updatePresence() }
        }
        listener.onStop = { [weak self] error in self?.microphoneStopped(error) }
        listener.onSpeech = { [weak self] in self?.speechBegan() }
        limitHits = NotificationCenter.default.addObserver(forName: AppController.agentLimitHit, object: nil, queue: .main) { note in
            let paneIDs = note.userInfo?["panes"] as? [String] ?? []
            let resetsAt = note.userInfo?["resetsAt"] as? Date
            MainActor.assumeIsolated { AssistantController.shared?.limitHit(paneIDs: paneIDs, resetsAt: resetsAt) }
        }
        accountSwitches = NotificationCenter.default.addObserver(forName: AppController.agentAccountSwitched, object: nil, queue: .main) { note in
            let paneID = note.userInfo?["pane"] as? String
            let account = note.userInfo?["account"] as? String
            MainActor.assumeIsolated {
                if let paneID, let account { AssistantController.shared?.accountSwitched(paneID: paneID, account: account) }
            }
        }
        stateChanges = controller.changes.sink { [weak self] change in
            MainActor.assumeIsolated { self?.stateChanged(change) }
        }
    }

    var isUnlocked: Bool { PaidFeatures.isUnlocked(.assistant) }
    var isOn: Bool { machine.isOn }
    var isPaused: Bool { machine.phase == .paused }
    var settings: AppSettings { AppSettings.shared }
    var language: AssistantLanguage { .current }
    var names: [String] { AssistantAddressing.names(configured: settings.assistantNames) }

    private func settingsChanged() {
        NvidiaKey.forgetPresence()  // a key may have been stored from a terminal meanwhile (#1135)
        updateVocabulary()
        hotkeys?.setListen(isOn ? settings.assistantHotkey : .off)
        hotkeys?.setDictate(isOn ? settings.assistantDictationHotkey : .off)
        if settings.assistantEnabled, isUnlocked, !isOn {
            turnOn()
        } else if !settings.assistantEnabled, isOn, usesMicrophone {
            turnOff()
        }
        followListeningSettings()
        refresh()
    }

    /// Another way of listening starts the microphone again; another microphone only its input (#270).
    private func followListeningSettings() {
        if listener.isRunning, usesMicrophone, listener.mode != listening {
            listener.stop()
            startMicrophone()
        } else {
            microphoneChoiceChanged()
        }
    }

    /// The microphone to listen to (#270): Settings › Assistant › Microphone among the connected ones (nil: the
    /// system's input).
    private var chosenMicrophone: String? {
        AssistantInputDevice.choose(settings.assistantMicrophone, devices: AssistantAudioDevices.inputs())
    }

    /// Devices or the setting changed: the listener moves to the microphone that is chosen now, if another.
    private func microphoneChoiceChanged() {
        guard usesMicrophone, listener.isRunning else { return }
        let chosen = chosenMicrophone
        // The system's input changing is the engine's configuration change (`AssistantListener` follows it).
        guard chosen != listener.device else { return }
        listener.device = chosen
        listener.restartInput()
    }

    // MARK: On, off, pause

    /// `microphone` false: text only (`debug.assistant`).
    func turnOn(microphone: Bool = true) {
        guard isUnlocked else { return }
        guard !isOn else { return }
        usesMicrophone = microphone
        // Remembered for the next launch, but not the text-only mode of `debug.assistant`: a relaunched test instance
        // must never start the microphone (and with it a privacy prompt) by itself.
        if microphone, !settings.assistantEnabled { settings.assistantEnabled = true }
        machine.turnOn()
        problem = nil
        hotkeys?.setListen(settings.assistantHotkey)
        hotkeys?.setDictate(settings.assistantDictationHotkey)
        startMicrophone()
        startTimer()
        assistantLog.info("assistant on (microphone: \(microphone))")
        refresh()
    }

    func turnOff() {
        work?.cancel()
        machine.turnOff()
        listener.stop()
        audioDevices.unwatch()
        speech += 1
        streaming = nil
        voice.stop()
        hotkeys?.setListen(.off)
        hotkeys?.setDictate(.off)
        dictation = nil
        hotkeys?.setConfirmationKeys(false)
        microphoneShare.userPaused()
        timer?.invalidate()
        timer = nil
        hud.hide()
        hearing.reset()
        overrides = AssistantOverrides()
        quietReason = nil
        cameraInUse = false
        if settings.assistantEnabled { settings.assistantEnabled = false }
        assistantLog.info("assistant off")
        refresh()
    }

    /// The user pauses (menu bar, by voice): it stays paused until the user resumes, also after a call (#278).
    func pause() {
        guard isOn else { return }
        microphoneShare.userPaused()
        stopListening()
    }

    /// The user resumes; during another app's call it then stays on until that ends (#278).
    func resume() {
        guard machine.phase == .paused else { return }
        microphoneShare.userResumed()
        listenAgain()
    }

    /// Paused: what was being said or worked out stops, the microphone goes off.
    func stopListening() {
        guard isOn else { return }
        work?.cancel()
        speech += 1
        streaming = nil
        voice.stop()
        machine.pause()
        listener.stop()
        hearing.reset()
        refresh()
    }

    func listenAgain() {
        guard machine.phase == .paused else { return }
        machine.resume()
        problem = nil
        startMicrophone()
        refresh()
    }

    func startMicrophone() {
        guard usesMicrophone, !listener.isRunning, !listener.isStarting else { return }
        updateVocabulary()
        listener.mode = listening
        listener.device = chosenMicrophone
        audioDevices.watch()
        let locale = language.locale
        let stops = listener.stopNumber
        Task { [weak self] in
            guard let self, listener.stopNumber == stops else { return }
            do {
                try await listener.start(locale: locale)
                // Changed while it was starting (that can take seconds): nothing followed it then.
                followListeningSettings()
            } catch {
                microphoneStopped(error)
            }
        }
    }

    /// Someone started speaking: the on-device model is loaded meanwhile (#248), at most every
    /// `AssistantTuning.prewarmInterval`, so an answer by it does not wait for that after the utterance.
    private func speechBegan() {
        guard isOn, machine.phase != .paused else { return }
        let now = Date()
        if let prewarmedAt, now.timeIntervalSince(prewarmedAt) < AssistantTuning.prewarmInterval { return }
        prewarmedAt = now
        AssistantBrain.prewarm(language: language)
    }

    private func microphoneStopped(_ error: Error?) {
        guard let error else { return }
        assistantLog.error("assistant microphone stopped: \(String(describing: error), privacy: .public)")
        listener.stop()  // a start that failed: else the next one would do nothing
        endDictation()  // its key is no longer taken as held
        switch error {
        case AssistantListener.Failure.microphoneDenied:
            problem = String(localized: "cmds may not use the microphone. Allow it in System Settings › Privacy & Security › Microphone.", comment: "assistant problem")
        case AssistantListener.Failure.speechDenied:
            problem = String(localized: "cmds may not use speech recognition. Allow it in System Settings › Privacy & Security › Speech Recognition.", comment: "assistant problem")
        case AssistantListener.Failure.languageUnsupported:
            problem = String(localized: "Speech recognition on this Mac does not support the app's language.", comment: "assistant problem")
        case AssistantListener.Failure.microphoneUnsteady, is AssistantMicrophone.NoInput:
            problem = String(localized: "The microphone keeps stopping or changing, so cmds no longer starts it by itself. Check the microphone, then resume.", comment: "assistant problem (#1232)")
        default:
            problem = String(localized: "The microphone stopped: \(error.localizedDescription)", comment: "assistant problem")
        }
        if isOn, machine.phase != .paused { machine.pause() }
        hearing.reset()
        refresh()
    }

    // MARK: Speaking

    /// Shows and speaks an answer (for `request`: not when the user has moved on since); the machine moves on when it
    /// has been said.
    /// `open`: the first part of an answer still being written (`+Thinking`: `streamed`), the rest follows with
    /// `voice.append` and the machine moves on after `voice.close()` and the last part.
    func say(_ text: String, proposing action: AssistantAction? = nil, request: Int? = nil, capped: Bool = false,
             byClaude: Bool = false, open: Bool = false) {
        guard machine.answer(text, proposing: action, request: request, now: Date()) else { return }
        if streaming?.request != machine.request { streaming = nil }
        answerByClaude = byClaude
        refresh()
        speech += 1
        let number = speech
        speak(capped ? AssistantBrevity.spoken(text) : text, open: open) { [weak self] in
            guard let self, self.speech == number else { return }
            self.machine.speechFinished(now: Date())
            self.refresh()
            self.continueQueue()
        }
    }

    /// Settings › Assistant changed the voice, rate or volume (#634): a short sentence with them, so the user hears the
    /// change. Not while it listens to a command, thinks, answers or says anything else (an announcement is never cut
    /// off, and none starts over it: the machine knows the voice is busy); silent when muted or in a quiet time.
    func speakSample() {
        guard [.off, .paused, .idle].contains(machine.phase), !machine.voiceActive else { return }
        let text = AssistantStrings.localized(.voiceSample)
        let manner = manner()
        lastSample = (text, manner)
        guard !manner.muted else { return }
        machine.voiceStarted(text)
        speakAside(text, muted: false)
    }

    /// Tests: the last sample and how it was said (`debug.assistant state` `sample`).
    private(set) var lastSample: (text: String, manner: AssistantVoice.Manner)?

    /// Speaks without changing the state (a note while a card waits, or after turning off).
    /// `muted`: as muted was before turning off (the goodbye of a test muted by `debug.assistant` stays silent).
    func speakOnly(_ text: String, muted: Bool? = nil) {
        lastSpoken = text
        if isOn { hideAt = Date().addingTimeInterval(AssistantTuning.hudLinger) }
        hudNote = text
        machine.voiceStarted(text)
        refresh()
        speakAside(text, muted: muted ?? self.muted)
    }

    private func speak(_ text: String, open: Bool, finished: @escaping () -> Void) {
        lastSpoken = text
        hudNote = nil
        mark(.speechStart)
        let request = machine.request
        // After the acknowledgement of this request, not over it.
        voice.speak(text, manner(), open: open, queued: acknowledged == request,
                    started: { [weak self] in self?.mark(.voiceStart, request: request) }, finished: finished)
    }

    /// Speaks beside the answer (a note, the acknowledgement; the machine was told the voice started): its end only
    /// frees the voice.
    private func speakAside(_ text: String, muted: Bool) {
        speech += 1
        let number = speech
        voice.speak(text, manner(muted: muted)) { [weak self] in
            guard let self, self.speech == number else { return }
            self.machine.voiceFinished(now: Date())
        }
    }

    /// The voice, rate, volume and language from the settings; muted as in effect unless given.
    func manner(muted: Bool? = nil) -> AssistantVoice.Manner {
        AssistantVoice.Manner(language: language.voiceLanguage, voice: settings.assistantVoice, rate: settings.assistantRate,
                              volume: settings.assistantVolume, muted: (muted ?? (self.muted || remoteIsCurrent)) || quietReason != nil)
    }

    /// Another sentence of the answer being spoken while it is written; `text` is all of it so far (HUD, echo).
    func speakMore(_ sentence: String, answer text: String) {
        guard machine.extendAnswer(text, request: machine.request) else { return }
        lastSpoken = text
        voice.append(sentence, manner())
        refresh()
    }

    /// The short acknowledgement of a slow answer (#248: 「調べます。」), for `request`: said without changing the
    /// state or the HUD; the answer follows it rather than cutting it off.
    func acknowledge(_ request: Int) {
        guard machine.request == request, machine.phase == .thinking, !machine.voiceActive, acknowledged != request else { return }
        acknowledged = request
        let text = AssistantStrings.localized(.checking)
        mark(.ack, request: request)
        machine.voiceStarted(text)
        speakAside(text, muted: muted)
    }

    // MARK: HUD and clock

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: AssistantTuning.tickInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func tick() {
        let before = machine.phase
        let step = machine.tick(now: Date())
        if step != .ignore { perform(step) }
        taskWatch.expire(now: Date())
        // A finished turn is announced once its agent stayed idle a moment: looked at again without a state change.
        if waitWatch.isSettling { announceWaitingAgents(fromTick: true) }
        shareMicrophone()
        updateQuiet()
        checkSummaries()
        // Never into another app's call: reports wait until it has ended (not even as text: a shared screen would show
        // them). In the quiet hours they show as text, one per HUD linger so each can be read.
        let silent = manner().muted
        let paced = !silent || lastSilentReport.map { Date() >= $0.addingTimeInterval(AssistantTuning.hudLinger) } ?? true
        if !announcements.isEmpty || !waitingPanes.isEmpty || !finishedPanes.isEmpty || !limitedPanes.isEmpty || !switchedPanes.isEmpty || summaryDue != nil, paced, pausedForApp == nil || quietReason == .hours, [.idle, .listening, .paused].contains(machine.phase), !machine.voiceActive,
           let text = announcements.isEmpty ? summaryReport() ?? waitingReport() : announcements.removeFirst() {
            speakOnly(text)
            lastSilentReport = silent ? Date() : nil
        }
        if machine.phase != before || hideAt.map({ Date() > $0 }) == true { refresh() }
    }

    /// The HUD shows while the assistant is addressed, thinks, speaks or waits, and a few seconds after (or after a
    /// click on the waiting orb); else the orb, when wanted.
    func refresh() {
        watchLimits()
        let phase = machine.phase
        let active = [.listening, .thinking, .speaking, .confirming].contains(phase)
        if active {
            hideAt = nil
        } else if hideAt == nil, hud.isVisible {
            hideAt = Date().addingTimeInterval(AssistantTuning.hudLinger)
        }
        // The microphone taken by the hotkey while paused goes off again.
        if temporaryMicrophone, phase == .paused {
            temporaryMicrophone = false
            listener.stop()
        }
        if !active, phase != .confirming { needsKey = false }
        hotkeys?.setConfirmationKeys(machine.pending != nil)
        if (active || hideAt.map { Date() < $0 } == true) && (isOn || hudNote != nil) {
            hud.show(hudContent)
        } else {
            hud.hide()
            hudNote = nil
            hideAt = nil
        }
        updatePresence()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// A click on the waiting orb: the HUD with the last thing said, for a few seconds.
    func showLast() {
        guard isOn else { return }
        hudNote = lastSpoken
        hideAt = Date().addingTimeInterval(AssistantTuning.hudLinger)
        refresh()
    }

    var hudContent: AssistantHUDContent {
        let world = AgentOverview.summary(controller)
        let rings = world.entries.compactMap { entry -> AssistantRingsView.Ring? in
            controller.workspace(id: entry.id).map { .init(title: $0.displayTitle, state: entry.state) }
        }
        return AssistantHUDContent(phase: machine.phase, attention: world.needingUserCount > 0,
                                   transcript: remoteTranscript ?? machine.transcript, answer: hudNote ?? machine.answer ?? problem,
                                   pending: machine.pending, needsKey: needsKey, rings: rings, style: style,
                                   claude: claudeMark)
    }

    /// "Asking Claude" while it works on the answer; "Claude" under an answer that came from it.
    private var claudeMark: AssistantHUDContent.ClaudeMark {
        if machine.phase == .thinking { return claudeWorking ? .working : .none }
        return answerByClaude && machine.answer != nil && hudNote == nil ? .answered : .none
    }

    // MARK: Recognition

    /// Hands speech recognition the words to expect: the names, Claude Code, Codex, cmds, the workspaces and agents.
    func updateVocabulary() {
        let workspaces = controller.workspaces
        let words = AssistantVocabulary.contextualStrings(
            names: names, titles: workspaces.map(\.displayTitle),
            agents: workspaces.compactMap { $0.primaryAgent?.usage.agent.displayName })
        guard words != vocabulary else { return }
        vocabulary = words
        listener.setVocabulary(words)
    }

    #if DEBUG
    /// `debug.assistant` `speak`: the assistant "says" `text` without a voice and stays speaking until `spoken`, to
    /// test what it hears meanwhile (its own voice, barge-in). `card`: the card that waits is being read out (a yes or
    /// no without the name answers it).
    func debugSpeak(_ text: String, card: Bool = false) {
        let pending = card ? machine.pending : nil
        interrupt()
        guard machine.answer(text, proposing: pending, now: Date()) else { return }
        answerByClaude = false
        lastSpoken = text
        hudNote = nil
        refresh()
    }

    func debugSpeechEnded() {
        machine.speechFinished(now: Date())
        refresh()
    }

    /// `debug.assistant` `problem`: shows `text` as the problem (microphone denied…) without touching the microphone;
    /// nil clears it.
    func debugSetProblem(_ text: String?) {
        problem = text
        refresh()
    }
    #endif
}
