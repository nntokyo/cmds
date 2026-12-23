import Foundation

/// Output on its way from the thread that reads the pty to the one that parses it.
final class VTArrivedOutput: @unchecked Sendable {
    /// The reader waits while this much is to be parsed: some milliseconds of work.
    static let limit = 1 << 18
    private let condition = NSCondition()
    private var bytes: [UInt8] = []

    /// Adds `piece`, waiting first while there is no room; true when nothing was there, so the parser must be called.
    func append(_ piece: ArraySlice<UInt8>) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        while bytes.count >= Self.limit { condition.wait() }
        defer { bytes.append(contentsOf: piece) }
        return bytes.isEmpty
    }

    /// Hands over all that is there; `parsed`'s memory is used for what comes next.
    func take(into parsed: inout [UInt8]) {
        parsed.removeAll(keepingCapacity: true)
        condition.lock()
        swap(&bytes, &parsed)
        condition.signal()
        condition.unlock()
    }
}
