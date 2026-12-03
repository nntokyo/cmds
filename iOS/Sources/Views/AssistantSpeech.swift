import AVFoundation
import Foundation
import Observation
import Speech

/// Speech for asking the Mac's assistant (#243 P3a): what the user says is recognised **on this iPhone** (never sent as
/// audio; on-device recognition only, else typing only) and the answer is read out. Only while the microphone button is
/// on; nothing is recorded or kept.
@MainActor
@Observable
final class AssistantSpeech {
    private(set) var isListening = false
    /// What was heard so far.
    private(set) var transcript = ""
    /// Why the microphone cannot be used (no permission, no on-device recognition for the language).
    private(set) var problem: String?

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let synthesizer = AVSpeechSynthesizer()

    /// The app's language for recognition and the voice.
    private var locale: Locale { Locale(identifier: Locale.preferredLanguages.first ?? "en-US") }

    func start() async {
        guard !isListening else { return }
        problem = nil
        transcript = ""
        stopSpeaking()
        guard await Self.speechAllowed(), await AVAudioApplication.requestRecordPermission() else {
            problem = String(localized: "Allow the microphone and speech recognition for cmds in Settings, or type your request.")
            return
        }
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            problem = String(localized: "Speech recognition on this iPhone is not available for this language. Type your request.")
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true
            self.request = request
            let input = engine.inputNode
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in
                request.append(buffer)
            }
            engine.prepare()
            try engine.start()
            isListening = true
            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                let text = result?.bestTranscription.formattedString
                let ended = error != nil || result?.isFinal == true
                Task { @MainActor in
                    guard let self else { return }
                    if let text { self.transcript = text }
                    if ended, self.isListening { _ = self.stop() }
                }
            }
        } catch {
            problem = String(localized: "The microphone could not be started. Type your request.")
            _ = stop()
        }
    }

    /// Stops listening; what was heard.
    @discardableResult
    func stop() -> String {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        request = nil
        task?.finish()
        task = nil
        isListening = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        return transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Reads out an answer in the language it is written in.
    func speak(_ text: String) {
        stopSpeaking()
        let utterance = AVSpeechUtterance(string: text)
        let japanese = text.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) }
        utterance.voice = AVSpeechSynthesisVoice(language: japanese ? "ja-JP" : (locale.language.languageCode?.identifier == "ja" ? "en-US" : locale.identifier))
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
    }

    private static func speechAllowed() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
            }
        default: return false
        }
    }
}
