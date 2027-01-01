import Foundation
#if os(macOS)
// macOS only, like VTPTY.

/// A terminal session of the own engine (#1047, docs/internals/terminal-engine.md stage 3): a program on a pty
/// (`VTPTY`), its output fed to a `VTTerminal`, the terminal's replies written back, and the view's input (keys,
/// mouse, paste, focus) encoded for the program.
///
/// Thread-safe. Output is read on one queue and parsed on another, so a program that writes a lot goes on writing
/// meanwhile. Replies and input are written on a third, in the order they were made (so a program that is not reading its
/// input never stops the reading, and a caller never waits for the program). The callbacks run in order on
/// `delegateQueue`.
public final class VTSession: @unchecked Sendable {
    public let pty: VTPTY
    /// Called with what the program asked of the host besides drawing (replies are already answered).
    public var onEvents: (([VTEvent]) -> Void)? {
        get { lock.withLock { _onEvents } }
        set { lock.withLock { _onEvents = newValue } }
    }
    /// Called once when the program has ended, after the output it wrote before is shown. Programs it left running
    /// on the tty can still write afterwards.
    public var onExit: ((VTPTY.ExitStatus) -> Void)? {
        get { lock.withLock { _onExit } }
        set { lock.withLock { _onExit = newValue } }
    }
    /// Called after output changed the screen.
    public var onOutput: (() -> Void)? {
        get { lock.withLock { _onOutput } }
        set { lock.withLock { _onOutput = newValue } }
    }
    public var optionAsAlt: VTKeyOptions.OptionAsAlt {
        get { lock.withLock { _optionAsAlt } }
        set { lock.withLock { _optionAsAlt = newValue } }
    }

    /// When output last came, in ns since 1970, and another number each time; 0: none did yet.
    public var outputStamp: UInt64 { lock.withLock { _outputStamp } }

    /// The clock may be set back.
    static func stamp(after last: UInt64, now: UInt64) -> UInt64 { max(last + 1, now) }

    private let lock = VTSessionLock()
    private var terminal: VTTerminal { didSet { changes &+= 1 } }
    /// How often the terminal was written to: the same number, the same screen (`drawingState`).
    private var changes: UInt64 = 0
    private var mouse = VTMouseEncoder()
    private var _outputStamp: UInt64 = 0
    private var _optionAsAlt = VTKeyOptions.OptionAsAlt.no
    private var _onEvents: (([VTEvent]) -> Void)?
    private var _onExit: ((VTPTY.ExitStatus) -> Void)?
    private var _onOutput: (() -> Void)?
    /// Events the delegate queue has not been given yet, and whether a call for them (and `onOutput`) is on its way.
    private var undelivered: [VTEvent] = []
    private var notified = false
    /// When mode 2026 was last set, and whether a check for its end is on its way; on the parse queue only.
    private var heldSince = DispatchTime.now()
    private var endsHold = false
    /// Reads the pty: macOS hands out 1 KB at a time, and a program that writes a lot waits for each, so parsing is left
    /// to `parseQueue` then. A smaller piece is all there was, and this waits until it is parsed (`readAvailable`).
    private let readQueue = DispatchQueue(label: "cmds.vt.session.read")
    /// Parses what arrived and watches for the program's end. Not private: the tests call `exitTold` on it.
    let parseQueue = DispatchQueue(label: "cmds.vt.session.parse")
    private let writeQueue = DispatchQueue(label: "cmds.vt.session.write")
    /// Serial, so callbacks keep their order even when the caller's queue is concurrent.
    private let delegateQueue: DispatchQueue
    private var source: DispatchSourceRead?
    private var processSource: DispatchSourceProcess?
    private var started = false
    /// What was read last; on the read queue only.
    private var buffer = [UInt8](repeating: 0, count: 4096)
    /// The piece read last was as large as they get; on the read queue only.
    private var pieceIsFull = false
    /// The pty reported its end; on the read queue only.
    private var outputEnded = false
    /// Read and not parsed yet.
    private let arrived = VTArrivedOutput()
    /// What is being parsed; on the parse queue only.
    private var parsing: [UInt8] = []
    /// The program ended and its last output is being read; on the parse queue only.
    private var ending = false
    /// The find bar's search (`VTSession+Search.swift`), run on a queue of its own.
    let searchRunner = VTSearchRunner()

    /// A session for `pty` with a terminal of the pty's size; nothing is read until `start`.
    public init(pty: VTPTY, rows: Int, columns: Int, scrollbackLimit: Int = 10_000,
                scrollbackLimits: VTScrollbackLimits? = nil, delegateQueue: DispatchQueue = .main) {
        self.pty = pty
        self.delegateQueue = DispatchQueue(label: "cmds.vt.session.delegate", target: delegateQueue)
        terminal = VTTerminal(rows: rows, columns: columns, scrollbackLimit: scrollbackLimit)
        terminal.screen.scrollbackLimits = scrollbackLimits
        // Takes some milliseconds the first time: not while the first letter past ASCII waits.
        DispatchQueue.global(qos: .utility).async { _ = VTWidth.lowPlanes.count }
    }

    /// Begins reading the program's output and watching for its end (after the callbacks are set). Only the first
    /// call does anything.
    public func start() {
        let pty = self.pty
        // Made only by the first call: a source released before it was resumed traps.
        let sources: (DispatchSourceRead, DispatchSourceProcess)? = lock.withLock {
            guard !started else { return nil }
            started = true
            let source = DispatchSource.makeReadSource(fileDescriptor: pty.masterFD, queue: readQueue)
            let process = DispatchSource.makeProcessSource(identifier: pty.pid, eventMask: .exit, queue: parseQueue)
            self.source = source
            processSource = process
            return (source, process)
        }
        guard let (source, process) = sources else { return }
        source.setEventHandler { [weak self] in self?.readPieces() }
        // The pty, and so its descriptor, stays open until the source has stopped watching it.
        source.setCancelHandler { _ = pty }
        process.setEventHandler { [weak self] in self?.exitTold() }
        source.resume()
        process.resume()
        // It may have ended before the process source was watching.
        parseQueue.async { [weak self] in self?.programEnded() }
    }

    deinit {
        source?.cancel()
        processSource?.cancel()
    }

    // MARK: Output

    /// Reads on while the pieces are full, up to 64 KB: being called again for each costs more than reading it.
    private func readPieces() {
        for _ in 0..<64 {
            guard readAvailable(), pieceIsFull, hasOutput(or: 0) else { return }
        }
    }

    /// Something is there to read, or one of `events` happened (POLLHUP: nobody has the tty open any more).
    private func hasOutput(or events: Int32) -> Bool {
        var pending = pollfd(fd: pty.masterFD, events: Int16(POLLIN), revents: 0)
        return poll(&pending, 1, 0) > 0 && Int32(pending.revents) & (POLLIN | events) != 0
    }

    /// Reads one piece of what is there for the parser; false at the end of the output (or nothing read). On the read
    /// queue; waits there while much is still to be parsed, so a program that never stops writing does not fill the memory.
    private func readAvailable() -> Bool {
        guard !outputEnded else { return false }
        let count = read(pty.masterFD, &buffer, buffer.count)
        if count < 0, errno == EINTR || errno == EAGAIN { return false }
        guard count > 0 else {
            // EOF, or EIO once the program and everything holding the tty are gone.
            outputEnded = true
            lock.withLock { source }?.cancel()
            return false
        }
        pieceIsFull = count >= Self.fullPiece
        guard arrived.append(buffer[0..<count]) else { return true }
        if !pieceIsFull {
            // All there was: the program is not waiting for room. Parsed on this thread, without the cost of waking another.
            parseQueue.sync { parseArrived() }
        } else {
            parseQueue.async { [weak self] in self?.parseArrived() }
        }
        return true
    }

    /// Parses everything that arrived, a piece at a time so that others get the terminal in between. On the parse queue.
    private func parseArrived() {
        arrived.take(into: &parsing)
        var start = 0
        while start < parsing.count {
            let end = min(start + Self.parsedAtOnce, parsing.count)
            parse(parsing[start..<end])
            start = end
        }
        // A flood's memory is not kept by every pane that had one.
        if parsing.count > Self.parsedAtOnce { parsing = [] }
    }

    /// The most macOS hands out of a pty at a time; there is more after such a piece.
    private static let fullPiece = 1024
    /// Under a millisecond of work under the lock.
    private static let parsedAtOnce = 65_536

    private func parse(_ bytes: ArraySlice<UInt8>) {
        let (notifies, held): (Bool, Bool) = lock.withLockAfterOthers {
            let starts = terminal.synchronizedOutputStarts
            _outputStamp = Self.stamp(after: _outputStamp, now: clock_gettime_nsec_np(CLOCK_REALTIME))
            for event in terminal.feed(bytes) {
                // Queued under the lock, so a reply goes out before input encoded after the bytes that asked.
                if case .reply(let bytes) = event { enqueueWrite(bytes) } else { undelivered.append(event) }
            }
            let now = terminal.synchronizedOutputStarts
            defer { notified = true }
            return (!notified, terminal.synchronizedOutput && now != starts)
        }
        searchRunner.screenChanged(self)
        if held {
            heldSince = .now()
            if !endsHold { endSynchronizedOutputLater() }
        }
        guard notifies else { return }
        // One call for all the output that comes until it runs, so a flood does not pile up on the main thread.
        delegateQueue.async { [weak self] in
            guard let self else { return }
            let (events, onEvents, onOutput) = lock.withLock {
                defer { (self.undelivered, self.notified) = ([], false) }
                return (self.undelivered, self._onEvents, self._onOutput)
            }
            if !events.isEmpty { onEvents?(events) }
            onOutput?()
        }
    }

    /// Mode 2026 holds the screen for a second at most from when it was last set (libghostty's `sync_reset_ms`). One
    /// check is on its way at a time, however often a program sets the mode.
    private func endSynchronizedOutputLater() {
        endsHold = true
        let end = heldSince + .seconds(1)
        parseQueue.asyncAfter(deadline: end) { [weak self] in
            guard let self else { return }
            endsHold = false
            let isLast = heldSince + .seconds(1) <= end
            let (isHeld, ended) = updateTerminal { terminal -> (Bool, Bool) in
                guard terminal.synchronizedOutput, isLast else { return (terminal.synchronizedOutput, false) }
                terminal.endSynchronizedOutput()
                return (false, true)
            }
            if isHeld { endSynchronizedOutputLater() }
            if ended { deliver { [weak self] in self?.onOutput?() } }
        }
    }

    /// The process source told the end, which it does once, and maybe before the program can be reaped (#1213): a
    /// moment before, or, when it began to watch a program already ending, as long as that program waits for its
    /// output to be read. So this asks again and never waits. On the parse queue only.
    /// Nobody gets `onExit` when something else reaped the program (`VTPTY.isLost`).
    func exitTold(askAgainAfter milliseconds: Int = 5) {
        programEnded()
        guard !ending, !pty.isLost else { return }
        parseQueue.asyncAfter(deadline: .now() + .milliseconds(milliseconds)) { [weak self] in
            self?.exitTold(askAgainAfter: min(milliseconds * 2, 500))
        }
    }

    /// The program's process ended (or a check found it ended): its output so far is read and parsed, then `onExit`.
    private func programEnded() {
        guard !ending, let status = pty.exitStatus() else { return }
        ending = true
        // Never waited for here: the read queue may be waiting for this one to parse.
        readQueue.async { [self] in
            // What it wrote before it ended is still in the pty.
            while !outputEnded {
                guard hasOutput(or: POLLHUP), readAvailable() else { break }
            }
            parseQueue.async { [self] in tellExit(status) }
        }
    }

    /// All the program wrote is parsed.
    private func tellExit(_ status: VTPTY.ExitStatus) {
        lock.withLock { processSource }?.cancel()
        delegateQueue.async { [weak self] in
            guard let self else { return }
            lock.withLock { self._onExit }?(status)
        }
    }

    // MARK: Screen

    /// Reads the terminal under the session's lock (a copy of what is needed should be taken inside; the session's
    /// own methods must not be called from `body`).
    public func withTerminal<T>(_ body: (VTTerminal) throws -> T) rethrows -> T {
        try lock.withLock { try body(terminal) }
    }

    /// What a frame shows but for the view's options: equal ones look the same.
    struct DrawingState: Equatable {
        fileprivate(set) var changes: UInt64
        fileprivate(set) var searches: UInt64
        /// Asked for each time: the program changes it without a word.
        fileprivate(set) var readsPassword: Bool
    }

    var drawingState: DrawingState {
        let searches = searchRunner.publishedAndCount.count, readsPassword = pty.readsPassword
        return lock.withLock { DrawingState(changes: changes, searches: searches, readsPassword: readsPassword) }
    }

    /// The terminal with its state, read together; `searches` belongs to the search the caller shows.
    func withTerminalState<T>(searches: UInt64, _ body: (VTTerminal, DrawingState) throws -> T) rethrows -> T {
        let readsPassword = pty.readsPassword
        return try lock.withLock {
            try body(terminal, DrawingState(changes: changes, searches: searches, readsPassword: readsPassword))
        }
    }

    /// Lets the animations in the viewport go on to `now` (milliseconds); in how many the next frame is due, nil: none is. The
    /// terminal counts as changed only when one went on.
    func playImages(at now: UInt64) -> UInt64? {
        lock.withLock {
            guard !terminal.synchronizedOutput, terminal.screen.images.plays else { return nil }
            let (steps, delay) = terminal.screen.imageSteps(at: now)
            if !steps.isEmpty { terminal.screen.images.play(steps) }
            return delay
        }
    }

    /// Changes the terminal under the session's lock (the selection; output and resizing change it themselves).
    func updateTerminal<T>(_ body: (inout VTTerminal) throws -> T) rethrows -> T {
        try lock.withLock { try body(&terminal) }
    }

    /// What programs see of the user's config and of the view's appearance: colours they ask for, and whether the cursor
    /// blinks when they do not say. One that wants to be told (mode 2031) is, when
    /// the colours or the appearance changed.
    public func configure(_ config: VTUserConfig, isDark: Bool) {
        let colors = config.drawnColors
        lock.withLock {
            terminal.cursorBlinkDefault = config.cursorBlinks
            terminal.cursorStyleDefault = config.cursorStyle
            terminal.colorReplies = config.colorReplies
            terminal.behaviour = config.behaviour
            guard terminal.defaultColors != colors || terminal.isDark != isDark else { return }
            (terminal.defaultColors, terminal.isDark) = (colors, isDark)
            if terminal.reportsColorScheme { _ = enqueueWrite(terminal.colorSchemeReport) }
        }
    }

    /// A new size for the terminal and the pty (the program gets SIGWINCH). Both change under the lock, so two
    /// resizes cannot leave them different.
    public func resize(rows: Int, columns: Int, cellWidth: Int = 0, cellHeight: Int = 0) {
        let size = VTPTYSize(rows: UInt16(clamping: rows), columns: UInt16(clamping: columns),
                             pixelWidth: UInt16(clamping: columns * cellWidth), pixelHeight: UInt16(clamping: rows * cellHeight))
        lock.withLock {
            let before = (terminal.screen.rows, terminal.screen.columns), cell = terminal.cellSize
            terminal.resize(rows: rows, columns: columns, cellSize: (cellWidth, cellHeight))
            try? pty.resize(size)
            if terminal.reportsSize, before != (terminal.screen.rows, terminal.screen.columns) || cell != terminal.cellSize {
                _ = enqueueWrite(terminal.sizeReport(.inBand))
            }
        }
        searchRunner.screenChanged(self)
    }

    /// Runs `body` on the queue the callbacks run on.
    func deliver(_ body: @escaping () -> Void) {
        delegateQueue.async(execute: body)
    }

    // MARK: Input

    /// A key press, repeat or release; returns whether it sent anything.
    @discardableResult
    public func key(_ event: VTKeyEvent) -> Bool {
        lock.withLock { enqueueWrite(VTKeyEncoder.encode(event, terminal.keyOptions(optionAsAlt: _optionAsAlt))) }
    }

    /// A mouse event in the view (`geometry` in pixels); returns whether the program was told.
    @discardableResult
    public func mouse(_ event: VTMouseEvent, geometry: VTMouseGeometry, anyButtonPressed: Bool) -> Bool {
        lock.withLock {
            enqueueWrite(mouse.encode(event, terminal.mouseOptions(geometry: geometry, anyButtonPressed: anyButtonPressed)))
        }
    }

    /// Whether the program reports the mouse at all (else the view selects text).
    public var reportsMouse: Bool { lock.withLock { terminal.reportsMouse } }

    /// Whether a click goes to the program; with Shift most programs leave it to the selection.
    public func reportsMouse(shift: Bool) -> Bool {
        lock.withLock { terminal.reportsMouse && (!shift || terminal.capturesShift) }
    }

    /// The program tracks the mouse and does not get Shift, which takes the click back from it (`mouseModsWithCapture`).
    public var shiftOverridesMouse: Bool { lock.withLock { terminal.mouseTracking != nil && !terminal.capturesShift } }

    /// Pasted text, framed or with newlines as returns as the terminal's mode asks. The viewport goes back to the
    /// output, as libghostty's paste always scrolls to the bottom.
    public func paste(_ text: String) { _ = paste(text, ifSafe: false) }

    /// The same; with `ifSafe` only text that needs no question (`VTPaste.isSafe`). False: it does.
    public func paste(_ text: String, ifSafe: Bool) -> Bool {
        let bytes = Array(text.utf8)
        // Checked and sent under one lock: without bracketed paste line breaks run commands.
        return lock.withLock {
            guard !ifSafe || terminal.isSafeToPaste(bytes) else { return false }
            terminal.screen.scrollViewport(.active)
            _ = enqueueWrite(terminal.paste(bytes))
            return true
        }
    }

    /// The program asked for pastes in a frame (mode 2004): line breaks in them are not Return.
    public var takesPastesWhole: Bool { lock.withLock { terminal.bracketedPaste } }

    /// The program wants to be told of pastes (mode 5522), and gets no text then.
    public var reportsPastes: Bool { lock.withLock { terminal.clipboard.reportsPastes } }

    /// A paste from the clipboard, which has these types, told to a program that wants that. False: it wants the text.
    public func reportPaste(_ available: [String], _ paste: VTClipboardPaste) -> Bool {
        lock.withLock {
            guard terminal.clipboard.reportsPastes else { return false }
            return enqueueWrite(terminal.clipboard.pasteEvent(available, paste))
        }
    }

    /// The view gained or lost focus.
    public func focus(_ focused: Bool) {
        lock.withLock {
            terminal.isFocused = focused
            _ = enqueueWrite(terminal.focusReport(focused: focused))
        }
    }

    /// The view shows or is hidden.
    public func show(_ visible: Bool) {
        lock.withLock {
            guard terminal.isVisible != visible else { return }
            terminal.isVisible = visible
            if terminal.reportsVisibility { _ = enqueueWrite(terminal.visibilityReport) }
        }
    }

    /// Bytes as they are (text an agent types, a committed input-method string); returns whether there were any.
    @discardableResult
    public func send(_ bytes: [UInt8]) -> Bool {
        lock.withLock { enqueueWrite(bytes) }
    }

    /// Queues bytes for the program (called under the lock, which fixes their order). The write waits on its own
    /// queue while the program is not reading; once the program is gone it fails and the bytes are dropped.
    private func enqueueWrite(_ bytes: [UInt8]) -> Bool {
        guard !bytes.isEmpty else { return false }
        let pty = self.pty
        writeQueue.async { try? pty.write(bytes) }
        return true
    }

    /// Ends the program as closing a terminal does (SIGHUP to its process group).
    public func close() {
        pty.signal(SIGHUP)
    }
}
#endif
