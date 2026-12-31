import AVFoundation
import os

private let microphoneLog = Logger(subsystem: "tokyo.n-n.cmds", category: "assistant")

/// One run of the assistant's microphone: an `AVAudioEngine` from its setup to its stop, all on a queue of its own.
/// Setting it up with the system's voice processing alone held the main thread for 2.9 s (#1155). The queue is shared
/// by all runs: the one before has stopped before the next one is set up.
@available(macOS 26.0, *)
final class AssistantMicrophone: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "tokyo.n-n.cmds.assistant-microphone", qos: .userInitiated)
    /// Only on `queue`.
    private var engine: AVAudioEngine?
    private var configurationChanges: NSObjectProtocol?

    /// An engine on the device with the UID `device` (nil: the system's input), with voice processing for
    /// `reducesNoise`. Gives the format its buffers will have.
    func prepare(device: String?, reducesNoise: Bool) async throws -> AVAudioFormat {
        try await onQueue {
            let engine = AVAudioEngine()
            let node = engine.inputNode
            if let device { AssistantAudioDevices.select(uid: device, on: node) }
            if reducesNoise { Self.reduceNoise(on: node) }
            self.engine = engine
            return node.outputFormat(forBus: 0)
        }
    }

    /// Starts it: `tap` gets each buffer on the audio thread. `stoppedByChange` is called on `queue` when its devices
    /// changed and it stopped for that (the system's input, a headset connected or gone). Not after `stop()`.
    func run(format: AVAudioFormat, tap: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
             stoppedByChange: @escaping @Sendable () -> Void) async throws {
        try await onQueue { [self] in
            guard let engine = self.engine else { throw CancellationError() }
            engine.inputNode.installTap(onBus: 0, bufferSize: AssistantTuning.tapBufferSize, format: format) { buffer, _ in tap(buffer) }
            engine.prepare()
            self.configurationChanges = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                                                               queue: nil) { [weak self] _ in
                // Not in the engine's own notification; behind a start that is still going on.
                Self.queue.async {
                    // Only when it did stop (a change it made itself while starting is no reason).
                    guard let self, self.engine?.isRunning == false else { return }
                    stoppedByChange()
                }
            }
            try engine.start()
        }
    }

    /// Ends it, after a setup or start that is still going on. Returns at once.
    func stop() {
        Self.queue.async {
            if let changes = self.configurationChanges { NotificationCenter.default.removeObserver(changes) }
            self.configurationChanges = nil
            guard let engine = self.engine else { return }
            self.engine = nil
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
    }

    /// The system's voice processing on the input (noise suppression, echo cancellation), before the engine starts.
    private static func reduceNoise(on node: AVAudioInputNode) {
        do {
            try node.setVoiceProcessingEnabled(true)
            // Other apps' sound (music, a call) stays as loud as it was.
            node.voiceProcessingOtherAudioDuckingConfiguration =
                AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
        } catch {
            microphoneLog.error("assistant voice processing not on: \(String(describing: error), privacy: .public)")
        }
    }

    private func onQueue<Value>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            Self.queue.async { continuation.resume(with: Result(catching: work)) }
        }
    }
}
