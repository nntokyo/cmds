import CryptoKit
import Foundation

/// Writes the files cmds keeps while it runs (`session.json`, the agent history, the turn log) off the main thread (#1362): one at a time,
/// in the order asked. Of a file that waits only the newest content is written, so an older one never replaces it.
///
/// A write that fails stays here as not saved: it is tried again with the next one of any file, and by `finish` at the latest. Nothing
/// repeats by itself.
public final class SaveQueue: @unchecked Sendable {
    /// `encode` runs on the queue too: what it captures must be a copy.
    public struct Content: Sendable {
        let encode: @Sendable () throws -> Data
        let write: @Sendable (Data) throws -> Void
        let unchanged: @Sendable () throws -> Void

        /// `unchanged` runs in the place of `write` when the file holds the same already.
        public init(encode: @escaping @Sendable () throws -> Data, write: @escaping @Sendable (Data) throws -> Void,
                    unchanged: @escaping @Sendable () throws -> Void = {}) {
            self.encode = encode
            self.write = write
            self.unchanged = unchanged
        }
    }

    private let queue: DispatchQueue
    private let onFailure: @Sendable (_ name: String, Error) -> Void
    private let lock = NSLock()
    /// Under `lock`: not saved yet, by file.
    private var waiting: [String: Content] = [:]
    private var order: [String] = []
    /// On `queue`: what each file holds.
    private var written: [String: SHA256Digest] = [:]
    /// On `queue`: the last write of these failed, which was told.
    private var failing: Set<String> = []

    /// `onFailure` is called on the queue, once until the file could be written again.
    public init(label: String, onFailure: @escaping @Sendable (_ name: String, Error) -> Void) {
        queue = DispatchQueue(label: label, qos: .utility)
        self.onFailure = onFailure
    }

    /// Returns at once. Content equal to what was written last is not written again.
    public func save(_ name: String, _ content: Content) {
        put(name, content)
        queue.async { self.writeWaiting() }
    }

    /// Writes all that waits, then returns the names of those that could not be written: before cmds ends.
    @discardableResult
    public func finish() -> [String] {
        queue.sync { writeWaiting() }
        return lock.withLock { order }
    }

    public var unsaved: [String] { lock.withLock { order } }

    private func put(_ name: String, _ content: Content) {
        lock.withLock {
            waiting[name] = content
            if !order.contains(name) { order.append(name) }
        }
    }

    private func writeWaiting() {
        let taken = lock.withLock {
            defer { (waiting, order) = ([:], []) }
            return order.compactMap { name in waiting[name].map { (name, $0) } }
        }
        for (name, content) in taken {
            do {
                let data = try content.encode()
                let digest = SHA256.hash(data: data)
                if written[name] == digest {
                    try content.unchanged()
                } else {
                    try content.write(data)
                    written[name] = digest
                }
                failing.remove(name)
            } catch {
                written[name] = nil
                lock.withLock { // unless a newer one came meanwhile
                    guard waiting[name] == nil else { return }
                    waiting[name] = content
                    order.append(name)
                }
                if failing.insert(name).inserted { onFailure(name, error) }
            }
        }
    }
}
