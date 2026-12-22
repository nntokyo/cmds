import Foundation

/// The session's lock. A thread that reads a flood of output takes it again the moment it lets go, and a plain lock lets
/// it: the main thread and the renderer then wait for hundreds of milliseconds. Here the reader lets the others go
/// first (as libghostty's `lockDemand` does), so they wait for one piece of output at most.
final class VTSessionLock: @unchecked Sendable {
    /// Held by whoever is next for `lock`; the reader passes through it.
    private let next = NSLock()
    private let lock = NSLock()

    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        next.lock()
        lock.lock()
        next.unlock()
        defer { lock.unlock() }
        return try body()
    }

    /// For the reader: waits for those who wait already.
    func withLockAfterOthers<T>(_ body: () throws -> T) rethrows -> T {
        next.lock()
        next.unlock()
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}
