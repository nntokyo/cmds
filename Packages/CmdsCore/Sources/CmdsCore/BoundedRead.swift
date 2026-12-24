import Foundation

/// Asks macOS something that usually takes microseconds and, on a Mac short of memory, has taken 45 seconds (#1291: the
/// start arguments of a program whose memory is swapped out). The caller, the main thread, waits at most `limit`; the
/// question goes on by itself, and until it has its answer the same key is late at once, so one slow program costs
/// `limit` once and not at every look. At most `maxPending` questions stay open.
public final class BoundedRead<Key: Hashable & Sendable, Value: Sendable>: @unchecked Sendable {
    public let limit: TimeInterval
    private let maxPending: Int
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var pending: Set<Key> = []

    public init(label: String, limit: TimeInterval, maxPending: Int = 8) {
        self.limit = limit
        self.maxPending = maxPending
        queue = DispatchQueue(label: label, qos: .userInteractive, attributes: .concurrent)
    }

    private final class Box: @unchecked Sendable {
        var value: Value?
        let done = DispatchSemaphore(value: 0)
    }

    /// `read`'s answer, or nil when it is late.
    public func callAsFunction(_ key: Key, _ read: @escaping @Sendable () -> Value) -> Value? {
        let mayAsk = lock.withLock { () -> Bool in
            guard !pending.contains(key), pending.count < maxPending else { return false }
            pending.insert(key)
            return true
        }
        guard mayAsk else { return nil }
        let box = Box()
        queue.async { [self] in
            box.value = read()
            lock.withLock { _ = pending.remove(key) }
            box.done.signal()
        }
        // The value is written before the signal, so it is read only after a wait that got it.
        return box.done.wait(timeout: .now() + limit) == .success ? box.value : nil
    }
}
