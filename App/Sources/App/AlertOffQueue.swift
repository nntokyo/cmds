import AppKit

extension NSAlert {
    /// Asks without a window to show it on, and calls `then` with the answer. Never `runModal()` in a block of the main queue: the queue does the next block
    /// only when that one ends, so requests, agents and windows wait until somebody answers (#1398).
    /// `unless`: asked right before it comes up; true: the question is not needed any more, and `then` gets `.cancel`.
    @MainActor func ask(unless isOver: @escaping @MainActor () -> Bool = { false }, then: @escaping @MainActor (NSApplication.ModalResponse) -> Void = { _ in }) {
        // By the run loop itself, not by the queue; in its default mode, so after another question that is open.
        RunLoop.main.perform(inModes: [.default]) { MainActor.assumeIsolated { then(isOver() ? .cancel : self.runModal()) } }
    }
}
