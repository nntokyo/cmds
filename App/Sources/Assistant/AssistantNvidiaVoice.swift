import AVFoundation
import CmdsCore
import Security
import os

private let nvidiaLog = Logger(subsystem: "tokyo.n-n.cmds", category: "assistant")

/// NVIDIA's hosted voices for the assistant's answers (Settings › Assistant › Voice, "NVIDIA" voices): Magpie TTS
/// Multilingual on build.nvidia.com, called with the user's own API key (`NvidiaKey`). Only the text to be spoken is sent;
/// the reply's PCM plays here through `AVAudioEngine`, at the rate chosen in Settings (`AVAudioUnitTimePitch`: the
/// service has no rate of its own). Parts are fetched as soon as they are queued and played in order. A part that
/// cannot be fetched (no key, offline, a refused key) is said by the system voice instead, so the assistant never
/// falls silent; `lastError` keeps why for Settings.
@MainActor
final class AssistantNvidiaVoice {
    /// A piece of a part: the utterance number it belongs to, whether it ends the part, its audio once fetched.
    private final class Part {
        let number: Int
        let isLast: Bool
        let text: String
        let language: String
        /// The rate and volume to fall back to the system voice with (#631).
        var rate: Float = AVSpeechUtteranceDefaultSpeechRate
        var volume: Float = 1
        var audio: AVAudioPCMBuffer?
        var failed = false
        var task: Task<Void, Never>?
        init(number: Int, isLast: Bool, text: String, language: String) {
            self.number = number
            self.isLast = isLast
            self.text = text
            self.language = language
        }
    }

    /// The part `number` started to play / was played (or given up).
    var onStart: ((Int) -> Void)?
    var onEnd: ((Int) -> Void)?
    /// The last failure, for Settings (nil after a part played).
    private(set) static var lastError: String?
    /// The key was removed or replaced (#1413): its problem is over.
    static func forgetLastError() { lastError = nil }

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let pitch = AVAudioUnitTimePitch()
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(NvidiaSpeech.sampleRate),
                                       channels: 1, interleaved: false)!
    private var queue: [Part] = []
    /// The part playing (its audio scheduled, or said by `fallback`).
    private var playing: Part?
    private var generation = 0
    private let fallback = AVSpeechSynthesizer()
    private let fallbackDelegate = FallbackDelegate()

    init() {
        engine.attach(player)
        engine.attach(pitch)
        engine.connect(player, to: pitch, format: format)
        engine.connect(pitch, to: engine.mainMixerNode, format: format)
        fallback.delegate = fallbackDelegate
        fallbackDelegate.ended = { [weak self] in self?.partEnded() }
        // An NVIDIA voice chosen: read the key and look the function up now, not while the first answer waits.
        if NvidiaSpeech.voiceName(fromSetting: AppSettings.shared.assistantVoice) != nil, NvidiaKey.isSet {
            Task { await NvidiaSynthesis.prepare() }
        }
    }

    /// Whether answers can go to NVIDIA now: an NVIDIA voice is chosen for `language` and a key is set.
    static func voice(for manner: AssistantVoice.Manner) -> String? {
        guard let name = NvidiaSpeech.voiceName(fromSetting: manner.voice),
              NvidiaSpeech.language(ofVoice: name)?.lowercased() == manner.language.lowercased(),
              NvidiaKey.isPresent else { return nil }
        return name
    }

    /// Queues `text` (cut into pieces the service takes) as parts of utterance `number`, spoken with `voice`.
    func enqueue(_ text: String, number: Int, voice: String, manner: AssistantVoice.Manner) {
        pitch.rate = Float(Self.playbackRate(manner.rate))
        player.volume = Float(manner.volume)  // #631
        let pieces = NvidiaSpeech.pieces(text)
        guard !pieces.isEmpty else { return onEnd?(number) ?? () }
        for (index, piece) in pieces.enumerated() {
            // Only the last piece ends the part.
            let part = Part(number: number, isLast: index == pieces.count - 1, text: piece, language: manner.language)
            part.rate = Float(manner.rate)
            part.volume = Float(manner.volume)
            queue.append(part)
            let generation = generation
            part.task = Task { [weak self] in
                let result = await NvidiaSynthesis.synthesize(piece, language: manner.language, voice: voice)
                guard let self, self.generation == generation else { return }
                switch result {
                case .success(let samples):
                    part.audio = self.buffer(samples)
                    if part.audio == nil { part.failed = true }
                case .failure(let error):
                    // Without a key it is no problem to show: the person removed it (#1413).
                    if NvidiaKey.isPresent { Self.lastError = error.description }
                    nvidiaLog.error("NVIDIA voice failed: \(error.description, privacy: .public)")
                    part.failed = true
                }
                self.playNext()
            }
        }
    }

    /// Stops at once; parts not played yet are dropped (their utterances end through the caller's `stop`).
    func stop() {
        generation += 1
        queue.forEach { $0.task?.cancel() }
        queue.removeAll()
        playing = nil
        player.stop()
        if fallback.isSpeaking { fallback.stopSpeaking(at: .immediate) }
    }

    var isSpeaking: Bool { playing != nil || !queue.isEmpty }

    /// AVSpeechUtterance rates (0.5 normal) as a playback rate: 0.5 → 1×, the range 0.25…2.5.
    static func playbackRate(_ rate: Double) -> Double { min(max(rate / 0.5, 0.25), 2.5) }

    private func playNext() {
        guard playing == nil, let head = queue.first, head.audio != nil || head.failed else { return }
        queue.removeFirst()
        playing = head
        onStart?(head.number)
        if let audio = head.audio {
            Self.lastError = nil
            do {
                if !engine.isRunning { try engine.start() }
            } catch {
                nvidiaLog.error("NVIDIA voice: audio engine: \(error.localizedDescription, privacy: .public)")
                return speakWithSystemVoice(head)
            }
            let generation = generation
            player.scheduleBuffer(audio, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.generation == generation else { return }
                        self.partEnded()
                    }
                }
            }
            if !player.isPlaying { player.play() }
        } else {
            speakWithSystemVoice(head)
        }
    }

    private func speakWithSystemVoice(_ part: Part) {
        let utterance = AVSpeechUtterance(string: part.text)
        utterance.voice = AVSpeechSynthesisVoice(language: part.language)
        utterance.rate = part.rate
        utterance.volume = part.volume
        fallback.speak(utterance)
    }

    private func partEnded() {
        guard let part = playing else { return }
        playing = nil
        if part.isLast { onEnd?(part.number) }
        playNext()
    }

    /// Signed 16-bit little-endian mono PCM as a float buffer.
    private func buffer(_ samples: Data) -> AVAudioPCMBuffer? {
        let count = samples.count / 2
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let channel = buffer.floatChannelData?[0] else { return nil }
        samples.withUnsafeBytes { raw in
            for index in 0..<count {
                let sample = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))
                channel[index] = Float(sample) / 32768
            }
        }
        buffer.frameLength = AVAudioFrameCount(count)
        return buffer
    }
}

/// The fallback synthesizer's end, back on the main thread.
private final class FallbackDelegate: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    @MainActor var ended: (() -> Void)?

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { end() }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {}

    private nonisolated func end() {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.ended?() } }
    }
}

/// Calls to NVIDIA's speech service: the function of Magpie TTS Multilingual (looked up once per run), synthesis and
/// the voice list. HTTP/2 through `URLSession` (gRPC's unary calls need nothing more).
enum NvidiaSynthesis {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    private static let cache = FunctionCache()

    /// The PCM samples of `text` spoken by `voice`.
    static func synthesize(_ text: String, language: String, voice: String) async -> Result<Data, Failure> {
        let request = NvidiaSpeech.synthesizeRequest(text: text, language: language, voice: voice)
        switch await call(NvidiaSpeech.synthesizePath, request, asking: true) {
        case .success(let reply):
            guard let audio = NvidiaSpeech.audio(fromResponse: reply), !audio.isEmpty else {
                return .failure(Failure(description: "the reply has no audio"))
            }
            return .success(audio)
        case .failure(let error):
            return .failure(error)
        }
    }

    /// The voices the service offers (all languages).
    static func voices() async -> Result<[String], Failure> {
        switch await call(NvidiaSpeech.configPath, NvidiaSpeech.configRequest(), asking: false) {
        case .success(let reply): return .success(NvidiaSpeech.voices(fromConfig: reply))
        case .failure(let error): return .failure(error)
        }
    }

    /// Reads the key and looks the function up (the first answer then waits only for its audio).
    static func prepare() async {
        guard let key = NvidiaKey.value else { return }
        _ = await function(key: key)
    }

    /// Forgets the function looked up (a new key).
    static func reset() async { await cache.set(nil) }

    /// `asking`: an answer is to be spoken, so macOS may ask once for a key another program stored (#1135); the voice
    /// list Settings reads never asks.
    private static func call(_ path: String, _ message: Data, asking: Bool) async -> Result<Data, Failure> {
        let read = asking ? await NvidiaKey.valueAsking() : NvidiaKey.value
        // A stopped answer: its pieces end here, once the read they waited for is done.
        if Task.isCancelled { return .failure(Failure(description: "stopped")) }
        guard let key = read else {
            return .failure(Failure(description: "no NVIDIA API key"))
        }
        let functionID: String
        switch await function(key: key) {
        case .success(let id): functionID = id
        case .failure(let error): return .failure(error)
        }
        // The key was removed or replaced while the function was looked up: nothing more is sent with it (#1413).
        guard !Task.isCancelled, NvidiaKey.value == key else { return .failure(Failure(description: "the API key changed")) }
        nvidiaLog.info("request to \(NvidiaSpeech.host, privacy: .public)\(path, privacy: .public)")
        var request = URLRequest(url: URL(string: "https://\(NvidiaSpeech.host)\(path)")!)
        request.httpMethod = "POST"
        for (name, value) in NvidiaSpeech.headers(apiKey: key, functionID: functionID) { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = NvidiaSpeech.frame(message)
        do {
            let (body, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .failure(Failure(description: "no HTTP reply")) }
            let headers = Dictionary(http.allHeaderFields.compactMap { key, value in
                (key as? String).map { ($0, "\(value)") }
            }, uniquingKeysWith: { first, _ in first })
            if http.statusCode == 401 || http.statusCode == 403 { return .failure(Failure(description: "the API key was refused (HTTP \(http.statusCode))")) }
            if let error = NvidiaSpeech.error(inHeaders: headers) { return .failure(Failure(description: error)) }
            guard http.statusCode == 200 else { return .failure(Failure(description: "HTTP \(http.statusCode)")) }
            guard let reply = NvidiaSpeech.messages(inBody: body)?.first else {
                return .failure(Failure(description: "the reply could not be read"))
            }
            return .success(reply)
        } catch {
            return .failure(Failure(description: error.localizedDescription))
        }
    }

    private static func function(key: String) async -> Result<String, Failure> {
        if let id = await cache.get() { return .success(id) }
        nvidiaLog.info("request to \(NvidiaSpeech.functionsURL.host ?? "", privacy: .public): functions")
        var request = URLRequest(url: NvidiaSpeech.functionsURL)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (body, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 || status == 403 { return .failure(Failure(description: "the API key was refused (HTTP \(status))")) }
            guard status == 200, let id = NvidiaSpeech.functionID(in: body) else {
                return .failure(Failure(description: "Magpie TTS Multilingual was not found for this key (HTTP \(status))"))
            }
            await cache.set(id)
            return .success(id)
        } catch {
            return .failure(Failure(description: error.localizedDescription))
        }
    }

    private actor FunctionCache {
        private var id: String?
        func get() -> String? { id }
        func set(_ id: String?) { self.id = id }
    }
}

/// The user's NVIDIA API key (build.nvidia.com, `nvapi-…`), in the login keychain: service "cmds NVIDIA API key",
/// account "nvidia" (the item `security add-generic-password -a nvidia -s "cmds NVIDIA API key" -w` makes too); a Debug
/// build or an isolated instance keeps its own item (`NvidiaSpeech.keyService`), never the release app's. Never logged,
/// shown or sent anywhere but NVIDIA's API.
///
/// Reads nobody asked for (whether a key is set, the look-up at launch) never put a keychain dialog up (#1135): an item
/// cmds may not read without asking (one stored from a terminal) counts as set but is read only when an answer is to be
/// spoken with an NVIDIA voice, where macOS may ask once (off the main thread); a refusal is not asked again until a
/// key is saved in Settings or cmds starts again.
enum NvidiaKey {
    static let service = NvidiaSpeech.keyService(scope: SyncIdentityStore.currentScope())
    static let account = "nvidia"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    /// Guards the state below (never held across a keychain call).
    private static let cache = NSLock()
    /// Reads that may ask run here one at a time: a dialog blocks this thread only, not the main thread or Swift's
    /// thread pool, and the pieces of an answer after the first use what the first one found (#1135).
    private static let askQueue = DispatchQueue(label: "cmds.nvidia-key.ask", qos: .userInitiated)
    nonisolated(unsafe) private static var cached: String?
    /// The user refused cmds the item when macOS asked: not asked again this run (until a key is saved).
    nonisolated(unsafe) private static var refused = false
    /// Counts saves: a read that started before one does not keep the old key.
    nonisolated(unsafe) private static var generation = 0
    /// Whether an item is stored, as last seen (nil: not looked at since it changed). `isPresent` answers from it, so
    /// the assistant does not look in the keychain for every sentence.
    nonisolated(unsafe) private static var present: Bool?

    /// The key if cmds may read it without asking (nil: none, or macOS would ask).
    static var value: String? { read(asking: false) }

    /// The key for an answer about to be spoken: macOS may ask once whether cmds may read an item another program
    /// stored. The read runs on `askQueue` (the caller only awaits); a task cancelled before its turn skips it.
    static func valueAsking() async -> String? {
        let skip = SkipFlag()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<String?, Never>) in
                askQueue.async { done.resume(returning: skip.isSet ? nil : read(asking: true)) }
            }
        } onCancel: {
            skip.set()
        }
    }

    /// Set when the task waiting for a read is cancelled (the answer was stopped).
    private final class SkipFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
        func set() { lock.lock(); value = true; lock.unlock() }
    }

    /// Whether the key is there and cmds may read it now, there but cmds may read it only after asking, or not there
    /// (never a dialog). For Settings' note.
    static var state: NvidiaSpeech.KeyRead {
        if value != nil { return .found }
        return isSet ? .needsPermission : .missing
    }

    private static func read(asking wantsToAsk: Bool) -> String? {
        cache.lock()
        if let cached { cache.unlock(); return cached }
        let started = generation
        // Only on `askQueue` (one at a time), never on the main thread.
        let mayAsk = wantsToAsk && !refused && !Thread.isMainThread
        cache.unlock()

        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        var quiet = query
        quiet[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var status = QuietKeychain.run { SecItemCopyMatching(quiet as CFDictionary, &item) }
        var askedStatus: OSStatus?
        if mayAsk, NvidiaSpeech.keyRead(status: status) == .needsPermission {
            // Outside the lock: a dialog may stay up; saving a key meanwhile does not wait on it.
            status = loudly { SecItemCopyMatching(query as CFDictionary, &item) }
            askedStatus = status
        }
        let key = NvidiaSpeech.keyRead(status: status) == .found
            ? (item as? Data).flatMap { String(data: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil

        cache.lock()
        defer { cache.unlock() }
        guard generation == started else { return cached }  // a key was saved meanwhile
        if NvidiaSpeech.keyRead(status: status) == .missing { present = false } else { present = true }
        if let askedStatus, NvidiaSpeech.isRefusal(status: askedStatus) { refused = true }
        guard let key, !key.isEmpty else { return nil }
        cached = key
        return key
    }

    /// A keychain call that may ask, tried again for up to a second while it fails only because a quiet section on
    /// another thread has dialogs off for a moment (`errSecInteractionNotAllowed`). On `askQueue` or a detached save,
    /// never the main thread.
    private static func loudly(_ body: () -> OSStatus) -> OSStatus {
        var status = body()
        var tries = 0
        while NvidiaSpeech.shouldRetryLoud(status: status, tries: tries) {
            tries += 1
            Thread.sleep(forTimeInterval: 0.05)
            status = body()
        }
        return status
    }

    /// Whether a key is stored (its attributes only, never a dialog): also one cmds may read only after asking.
    static var isSet: Bool {
        var query = query
        query[kSecReturnAttributes as String] = true
        query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        let status = QuietKeychain.run { SecItemCopyMatching(query as CFDictionary, nil) }
        let set = NvidiaSpeech.keyRead(status: status) != .missing
        cache.lock()
        present = set
        cache.unlock()
        return set
    }

    /// `isSet` as last seen (looks only when it is not known): for every sentence the assistant speaks.
    static var isPresent: Bool {
        cache.lock()
        let known = present
        cache.unlock()
        return known ?? isSet
    }

    /// Looks again next time (a settings change: a key may have been stored from a terminal meanwhile).
    static func forgetPresence() {
        cache.lock()
        present = nil
        cache.unlock()
    }

    /// Stores `key` (replacing one), or removes it when empty, off the main thread: the user saves it in Settings, so
    /// macOS may ask here about an item another program stored (its access list), and a dialog must not hold the
    /// window up.
    static func save(_ key: String) async -> NvidiaSpeech.SaveResult {
        await Task.detached(priority: .userInitiated) { set(key) }.value
    }

    private static func set(_ key: String) -> NvidiaSpeech.SaveResult {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        // The keychain calls run outside the lock (a dialog may be up; Settings reads on the main thread meanwhile);
        // the generation is bumped before and after, so no read during the save keeps a key.
        cache.lock()
        cached = nil
        refused = false
        present = nil
        generation += 1
        cache.unlock()
        defer {
            cache.lock()
            cached = nil
            present = nil
            generation += 1
            cache.unlock()
        }
        let deleted = loudly { SecItemDelete(query as CFDictionary) }
        guard !key.isEmpty else { return NvidiaSpeech.saveResult(deleted: deleted, added: nil, updated: nil) }
        var item = query
        item[kSecValueData as String] = Data(key.utf8)
        let added = loudly { SecItemAdd(item as CFDictionary, nil) }
        var updated: OSStatus?
        if added == errSecDuplicateItem {
            // The old item could not be deleted (its access list): replace its data instead.
            updated = loudly {
                SecItemUpdate(query as CFDictionary, [kSecValueData as String: Data(key.utf8)] as CFDictionary)
            }
        }
        return NvidiaSpeech.saveResult(deleted: deleted, added: added, updated: updated)
    }
}
