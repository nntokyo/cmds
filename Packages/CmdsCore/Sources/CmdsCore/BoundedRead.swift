import Foundation

/// Asks macOS something that usually takes microseconds and, on a Mac short of memory, has taken 45 seconds (#1291: the
/// start arguments of a program whose memory is swapped out). The caller, the main thread, waits at most `limit`; the
/// question goes on by itself, and until it has its answer the same key is late at once, so one slow program costs
/// `limit` once and not at every look. While one is late, others get a tenth of `limit`: a look at many programs of a
/// Mac short of memory ends soon too. At most `maxPending` questions stay open.
public final class BoundedRead<Key: Hashable & Sendable, Value: Sendable>: @unchecked Sendable {
    public let limit: TimeInterval
    private let maxPending: Int
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var pending: Set<Key> = []
    /// Those of `pending` the caller gave up on.
    private var late: Set<Key> = []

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
        let patience = lock.withLock { () -> TimeInterval? in
            guard !pending.contains(key), pending.count < maxPending else { return nil }
            pending.insert(key)
            return late.isEmpty ? limit : limit / 10
        }
        guard let patience else { return nil }
        let box = Box()
        queue.async { [self] in
            box.value = read()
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
}
