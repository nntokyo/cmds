/// Carries a value that is not `Sendable` across a concurrency boundary when the code guarantees only one side uses
/// it at a time (an `NSEvent` read on the main thread, streams handed from one queue to another).
struct UncheckedSendable<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
