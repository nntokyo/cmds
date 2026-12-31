import AVFoundation
import os

private let microphoneLog = Logger(subsystem: "tokyo.n-n.cmds", category: "assistant")

/// One run of the assistant's microphone: an `AVAudioEngine` from its setup to its stop, all on a queue of its own.
/// Setting it up with the system's voice processing alone held the main thread for 2.9 s (#1155). The queue is shared
/// by all runs: the one before has stopped before the next one is set up.
///
/// The system needs a moment after voice processing was stopped: until then the input has no format, a tap ends the
/// app, or the engine runs and gives nothing. So an engine is only started on an input that is ready, and one that
/// gives nothing counts as stopped by a change.
@available(macOS 26.0, *)
final class AssistantMicrophone: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "tokyo.n-n.cmds.assistant-microphone", qos: .userInitiated)
    /// Only on `queue`.
    private var engine: AVAudioEngine?
    private var configurationChanges: NSObjectProtocol?
    /// Set by `stop()` at once, so that a setup that waits for the input sees it.
    private let isStopped = OSAllocatedUnfairLock(initialState: false)
    private let heard = OSAllocatedUnfairLock(initialState: false)

    struct NoInput: Error {}

    /// An engine on the device with the UID `device` (nil: the system's input), with voice processing for
    /// `reducesNoise`. Gives the format its buffers will have.
    func prepare(device: String?, reducesNoise: Bool) async throws -> AVAudioFormat {
        try await onQueue { [self] in
            let deadline = ContinuousClock.now + .seconds(2)
            var looks = 0
            while true {
                guard !isStopped.withLock({ $0 }) else { throw CancellationError() }
                looks += 1
                let engine = AVAudioEngine()
                let node = engine.inputNode
                if let device { AssistantAudioDevices.select(uid: device, on: node) }
                if reducesNoise { Self.reduceNoise(on: node) }
                if Self.isReady(node) {
                    self.engine = engine
                    return node.outputFormat(forBus: 0)
                }
                Self.retire(engine)
                // Three looks at least: voice processing alone can take longer than the 2 s.
                guard looks < 3 || ContinuousClock.now < deadline else { throw NoInput() }
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
    }

    /// Starts it: `tap` gets each buffer on the audio thread. `stoppedByChange` is called on `queue` when its devices
    /// changed since `prepare`, so it was not started, or it stopped for that (the system's
    /// input, a headset connected or gone), or when it gives nothing. Not after `stop()`.
    func run(format: AVAudioFormat, tap: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
             stoppedByChange: @escaping @Sendable () -> Void) async throws {
        try await onQueue { [self] in
            guard !isStopped.withLock({ $0 }), let engine = self.engine else { throw CancellationError() }
            // A tap in a format the input no longer has ends the app.
            guard Self.isReady(engine.inputNode), engine.inputNode.outputFormat(forBus: 0) == format else { return stoppedByChange() }
            let heard = self.heard
            engine.inputNode.installTap(onBus: 0, bufferSize: AssistantTuning.tapBufferSize, format: format) { buffer, _ in
                heard.withLock { $0 = true }
                tap(buffer)
            }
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
            // Built-in and virtual inputs gave the first sound within 0.2 s, or never. Bluetooth was not measured.
            Self.queue.asyncAfter(deadline: .now() + 4) { [weak self] in
                guard let self, !self.isStopped.withLock({ $0 }), !heard.withLock({ $0 }) else { return }
                microphoneLog.error("assistant microphone runs but gives nothing")
                stoppedByChange()
            }
        }
    }

    /// Ends it, after a setup or start that is still going on. Returns at once.
    func stop() {
        isStopped.withLock { $0 = true }
        Self.queue.async {
            if let changes = self.configurationChanges { NotificationCenter.default.removeObserver(changes) }
            self.configurationChanges = nil
            guard let engine = self.engine else { return }
            self.engine = nil
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            Self.retire(engine)
        }
    }

    /// Lets a stopped engine go. Not at once: the system may still be telling it about its devices, and that ends the
    /// app when the engine is gone.
    private static func retire(_ engine: AVAudioEngine) {
        if engine.inputNode.isVoiceProcessingEnabled { try? engine.inputNode.setVoiceProcessingEnabled(false) }
        queue.asyncAfter(deadline: .now() + 5) { withExtendedLifetime(engine) {} }
    }

    /// The device gives sound in the format the engine expects.
    private static func isReady(_ node: AVAudioInputNode) -> Bool {
        let device = node.inputFormat(forBus: 0), engine = node.outputFormat(forBus: 0)
        return device.channelCount > 0 && device.sampleRate > 0 && device.sampleRate == engine.sampleRate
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
