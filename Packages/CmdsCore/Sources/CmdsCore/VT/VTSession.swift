import Foundation
#if os(macOS)
// macOS only, like VTPTY.

/// A terminal session of the own engine (#1047, docs/internals/terminal-engine.md stage 3): a program on a pty
/// (`VTPTY`), its output fed to a `VTTerminal`, the terminal's replies written back, and the view's input (keys,
/// mouse, paste, focus) encoded for the program. Thread-safe: output is read on a queue of its own, input may come
/// from any thread; `onEvents` and `onExit` are called on `delegateQueue`.
public final class VTSession: @unchecked Sendable {
    public let pty: VTPTY
    /// Called with what the program asked of the host besides drawing (replies are already answered).
    public var onEvents: (([VTEvent]) -> Void)?
    /// Called once the program has ended and its output is read.
    public var onExit: ((VTPTY.ExitStatus) -> Void)?
    /// Called after output changed the screen.
    public var onOutput: (() -> Void)?
    public var optionAsAlt: VTKeyOptions.OptionAsAlt {
        get { lock.withLock { _optionAsAlt } }
        set { lock.withLock { _optionAsAlt = newValue } }
    }

    private let lock = NSLock()
    private var terminal: VTTerminal
    private var mouse = VTMouseEncoder()
    private var _optionAsAlt = VTKeyOptions.OptionAsAlt.no
    private let readQueue = DispatchQueue(label: "cmds.vt.session.read")
    private let delegateQueue: DispatchQueue
    private var source: DispatchSourceRead?
    private var ended = false

    /// Starts reading `pty` into a terminal of the pty's size.
    public init(pty: VTPTY, rows: Int, columns: Int, scrollbackLimit: Int = 10_000, delegateQueue: DispatchQueue = .main) {
        self.pty = pty
        self.delegateQueue = delegateQueue
        terminal = VTTerminal(rows: rows, columns: columns, scrollbackLimit: scrollbackLimit)
    }

    /// Begins reading the program's output (after the callbacks are set).
    public func start() {
        let source = DispatchSource.makeReadSource(fileDescriptor: pty.masterFD, queue: readQueue)
        source.setEventHandler { [weak self] in self?.readAvailable() }
        lock.withLock { self.source = source }
        source.resume()
    }

    deinit {
        source?.cancel()
    }

    // MARK: Output

    private func readAvailable() {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        let count = read(pty.masterFD, &buffer, buffer.count)
        if count < 0, errno == EINTR || errno == EAGAIN { return }
        guard count > 0 else {
            // EOF, or EIO once the program and everything holding the tty are gone.
            finish()
            return
        }
        let events = lock.withLock { terminal.feed(buffer[0..<count]) }
        var others: [VTEvent] = []
        for event in events {
            if case .reply(let bytes) = event { try? pty.write(bytes) } else { others.append(event) }
        }
        delegateQueue.async { [weak self] in
            guard let self else { return }
            if !others.isEmpty { self.onEvents?(others) }
            self.onOutput?()
        }
    }

    private func finish() {
        let source: DispatchSourceRead? = lock.withLock {
            guard !ended else { return nil }
            ended = true
            return self.source
        }
        guard let source else { return }
        source.cancel()
        let pty = self.pty
        // The status is waited for off the read queue (the program may outlive its tty for a moment).
        DispatchQueue.global().async { [weak self] in
            let status = pty.exitStatus(wait: true) ?? .exited(-1)
            self?.delegateQueue.async { self?.onExit?(status) }
        }
    }

    // MARK: Screen

    /// Reads the terminal under the session's lock (a copy of what is needed should be taken inside).
    public func withTerminal<T>(_ body: (VTTerminal) throws -> T) rethrows -> T {
        try lock.withLock { try body(terminal) }
    }

    /// A new size for the terminal and the pty (the program gets SIGWINCH).
    public func resize(rows: Int, columns: Int, cellWidth: Int = 0, cellHeight: Int = 0) {
        lock.withLock { terminal.resize(rows: rows, columns: columns) }
        let size = VTPTYSize(rows: UInt16(clamping: rows), columns: UInt16(clamping: columns),
                             pixelWidth: UInt16(clamping: columns * cellWidth), pixelHeight: UInt16(clamping: rows * cellHeight))
        try? pty.resize(size)
    }

    // MARK: Input

    /// A key press, repeat or release; returns whether it sent anything.
    @discardableResult
    public func key(_ event: VTKeyEvent) -> Bool {
        let bytes = lock.withLock { VTKeyEncoder.encode(event, terminal.keyOptions(optionAsAlt: _optionAsAlt)) }
        return send(bytes)
    }

    /// A mouse event in the view (`geometry` in pixels); returns whether the program was told.
    @discardableResult
    public func mouse(_ event: VTMouseEvent, geometry: VTMouseGeometry, anyButtonPressed: Bool) -> Bool {
        let bytes = lock.withLock {
            mouse.encode(event, terminal.mouseOptions(geometry: geometry, anyButtonPressed: anyButtonPressed))
        }
        return send(bytes)
    }

    /// Whether the program reports the mouse at all (else the view selects text).
    public var reportsMouse: Bool { lock.withLock { terminal.mouseTracking != nil } }

    /// Pasted text, framed or with newlines as returns as the terminal's mode asks.
    public func paste(_ text: String) {
        let bytes = lock.withLock { terminal.paste(Array(text.utf8)) }
        send(bytes)
    }

    /// The view gained or lost focus.
    public func focus(_ focused: Bool) {
        let bytes = lock.withLock { terminal.focusReport(focused: focused) }
        send(bytes)
    }

    /// Bytes as they are (text an agent types, a committed input-method string).
    @discardableResult
    public func send(_ bytes: [UInt8]) -> Bool {
        guard !bytes.isEmpty else { return false }
        do {
            try pty.write(bytes)
            return true
        } catch {
            return false
        }
    }

    /// Ends the program as closing a terminal does (SIGHUP to its process group).
    public func close() {
        pty.signal(SIGHUP)
    }
}
#endif
