import Foundation

/// Asks macOS something that usually takes microseconds and may take long on a Mac under heavy load (#1291: the start
/// arguments of a program, whose memory may be swapped out). The caller, the main thread, waits at most `limit`; the
/// question goes on by itself, and until it has its answer the same key is late at once, so one slow program costs
/// `limit` once and not at every look. While one is late, others get a tenth of `limit`: a look at many programs of a
/// Mac short of memory ends soon too. At most `maxPending` questions stay open.
/// Handing a question to another thread costs more than most answers, so a key that answered at once within the last
/// `trust` seconds is asked directly: what macOS just read is still in memory. Only that is remembered, never an answer.
/// Such a direct question has no limit; one slow answer, or a late one, ends the trust in every key.
public final class BoundedRead<Key: Hashable & Sendable, Value: Sendable>: @unchecked Sendable {
    public let limit: TimeInterval
    private let maxPending: Int
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var pending: Set<Key> = []
    /// Those of `pending` the caller gave up on.
    private var late: Set<Key> = []
    private let trust: TimeInterval
    /// When a key last answered at once (`promptly`).
    private var prompt: [Key: TimeInterval] = [:]
    private static var promptly: TimeInterval { 0.005 }
    /// Goes on while the Mac sleeps: what was in memory before may not be any more.
    private static var now: TimeInterval { TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }

    public init(label: String, limit: TimeInterval, maxPending: Int = 8, trust: TimeInterval = 2) {
        self.limit = limit
        self.trust = trust
        self.maxPending = maxPending
        queue = DispatchQueue(label: label, qos: .userInteractive, attributes: .concurrent)
    }

    private final class Box: @unchecked Sendable {
        var value: Value?
        let done = DispatchSemaphore(value: 0)
    }

    /// `read`'s answer, or nil when it is late.
    public func callAsFunction(_ key: Key, _ read: @escaping @Sendable () -> Value) -> Value? {
        let start = Self.now
        if lock.withLock({ late.isEmpty && (prompt[key].map { start - $0 < trust } ?? false) }) {
            let value = read()
            note(key, since: start)
            return value
        }
        let patience = lock.withLock { () -> TimeInterval? in
            guard !pending.contains(key), pending.count < maxPending else { return nil }
            pending.insert(key)
            return late.isEmpty ? limit : limit / 10
        }
        guard let patience else { return nil }
        let box = Box()
        queue.async { [self] in
            let start = Self.now
            box.value = read()
            note(key, since: start)
            lock.withLock {
                pending.remove(key)
                late.remove(key)
            }
            box.done.signal()
        }
        // The value is written before the signal, so it is read only after a wait that got it.
        if box.done.wait(timeout: .now() + patience) == .success { return box.value }
        lock.withLock { if pending.contains(key) { late.insert(key) } }
        return nil
    }

    private func note(_ key: Key, since start: TimeInterval) {
        let now = Self.now
        lock.withLock {
            // One slow answer: the Mac may be short of memory, so no key is trusted.
            guard now - start < Self.promptly else { return prompt.removeAll() }
            prompt[key] = now
            if prompt.count > 256 { prompt = prompt.filter { now - $0.value < trust } }
        }
    }
}
