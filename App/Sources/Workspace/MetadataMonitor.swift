import Foundation
import Darwin
import CmdsCore
import os

struct WorkspaceMetadata: Sendable, Equatable {
    var workingDirectory: String?
    var gitBranch: String?
    var ports: [Int]
    var gitSummary: GitSummary? = nil
    var gitOverlaps: [GitOverlap] = []
}

/// `git status` per working directory for the sidebar (#174 G16), on the metadata queue only. A folder is read at
/// most every `interval`; a repository whose status does not answer within `timeout` is left alone for `backoff`.
/// git runs without optional locks, so it never holds the index lock against the user's own git commands.
final class GitSummaryCache: @unchecked Sendable {
    static let interval: TimeInterval = 15
    static let timeout: TimeInterval = 2
    static let backoff: TimeInterval = 300

    private struct Entry {
        var summary: GitSummary?
        var paths: Set<String> = []
        var readAt: Date
        var slowUntil: Date?
    }
    private var entries: [String: Entry] = [:]

    /// The summary of `directory` (a repository's folder: `branch` is not nil) and its changed paths, read again when
    /// due.
    func summary(of directory: String, branch: String?, now: Date = Date()) -> (summary: GitSummary, paths: Set<String>)? {
        guard branch != nil else {
            entries[directory] = nil
            return nil
        }
        if let entry = entries[directory] {
            let due = !(entry.slowUntil.map { now < $0 } ?? false) && now.timeIntervalSince(entry.readAt) >= Self.interval
            if !due { return entry.summary.map { ($0, entry.paths) } }
        }
        guard let git = Git.executable else { return nil }
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        let output = CommandOutput.run(git, ["-C", directory] + GitSummary.statusArguments, environment: environment,
                                       timeout: Self.timeout)
        let parsed = output.flatMap(GitSummary.parseWithPaths)
        let slow = output == nil ? now.addingTimeInterval(Self.backoff) : nil
        let previous = entries[directory]
        let entry = Entry(summary: parsed?.summary ?? (slow != nil ? previous?.summary : nil),
                          paths: parsed.map { Set($0.paths) } ?? (slow != nil ? previous?.paths ?? [] : []),
                          readAt: now, slowUntil: slow)
        entries[directory] = entry
        return entry.summary.map { ($0, entry.paths) }
    }

    /// Forgets folders no workspace shows any more.
    func keep(only directories: Set<String>) {
        entries = entries.filter { directories.contains($0.key) }
    }
}

private let metadataLog = Logger(subsystem: "tokyo.n-n.cmds", category: "metadata")

/// Periodically refreshes git branches, listening ports and CPU/memory (per workspace and machine-wide)
/// on a background queue. One process scan feeds both ports and usage. Every `ScanPace.interval` while someone looks or
/// something waits for it (`isWatched`, `AppController.needsTimelyScan`), every `ScanPace.quietInterval` otherwise
/// (#1158). It never stops: it also ends agents whose process exited and reads Codex's state and the screens' limit
/// lines, which a notification or an account switch waits for.
@MainActor
final class MetadataMonitor {
    /// Whether anyone sees the figures now (AppDelegate: a window on screen, a phone, the menu bar menu).
    var isWatched: () -> Bool = { true }
    /// A scan started by `noteWatched` (someone looks again) has been applied (AppDelegate: the Dashboard window).
    var onCatchUp: (() -> Void)?
    private var interval = ScanPace.interval
    /// When the last scan started (system uptime).
    private var lastScanAt: TimeInterval = -.infinity
    /// Whether the last tick kept the full pace (false: scans at the quiet pace).
    private var watched = true
    private var catchingUp = false
    private let controller: AppController
    private let scanner: ProcessScanner
    private let systemSampler = SystemSampler()
    private let codexWatcher = CodexSessionWatcher()
    private let gitSummaries = GitSummaryCache()
    /// Branch and roots per folder, read again only when its `.git`/`HEAD` files change (#1172).
    private let gitInfo = GitInfoCache()
    private let queue = DispatchQueue(label: "cmds.metadata", qos: .utility)
    private var timer: Timer?
    private var scanning = false

    init(controller: AppController) {
        self.controller = controller
        scanner = ProcessScanner(socketPath: controller.socketPath)
    }

    func start(interval: TimeInterval = ScanPace.interval) {
        timer?.invalidate()
        self.interval = interval
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = 0.5
        refresh()
        // CPU figures need two samples; take the second one soon rather than a full interval later.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// The timer: a scan every tick at the full pace, else every `ScanPace.quietInterval` (`ScanPace.due`).
    private func tick() {
        watched = isWatched() || controller.needsTimelyScan()
        guard ScanPace.due(watched: watched, sinceLastScan: ProcessInfo.processInfo.systemUptime - lastScanAt,
                           interval: interval) else { return }
        refresh()
    }

    /// Someone looks again (a window shows, cmds comes forward, the menu bar menu opens, a phone connects): back to the
    /// full pace, with a scan now when the figures are older than half a tick.
    func noteWatched() {
        guard timer != nil else { return }
        let stale = !watched || ProcessInfo.processInfo.systemUptime - lastScanAt >= interval / 2
        watched = true
        guard stale else { return }
        // A scan under way reports the catch-up when it is applied; else one starts now.
        catchingUp = true
        if !scanning { refresh() }
    }

    func refresh() {
        guard !scanning else { return }
        lastScanAt = ProcessInfo.processInfo.systemUptime
        // Runs without workspaces too: the sidebar footer shows machine-wide usage regardless.
        // Remote workspaces (focused SSH pane): their cwd is on the server, never look it up here.
        let directories = Dictionary(uniqueKeysWithValues: controller.workspaces.map {
            ($0.id, $0.isRemote ? nil : $0.workingDirectory)
        })
        // Each pane's pty foreground group identifies its tty, hence every process running in it.
        var foregroundGroups: [pid_t: String] = [:]
        var paneGroups: [pid_t: String] = [:]
        var paneWorkspaces: [String: String] = [:]
        // Agents on a local model (#1121): their Codex session files say nothing about the account's limits.
        var localPanes = Set<String>()
        for workspace in controller.workspaces {
            for pane in workspace.panes.values {
                paneWorkspaces[pane.id] = workspace.id
                if pane.localModel != nil { localPanes.insert(pane.id) }
                if let group = pane.terminal?.foregroundProcessGroupID {
                    foregroundGroups[group] = workspace.id
                    paneGroups[group] = pane.id
                }
            }
        }
        scanning = true
        let scanner = scanner
        let systemSampler = systemSampler
        let codexWatcher = codexWatcher
        let gitSummaries = gitSummaries
        let gitInfo = gitInfo
        let showsBranch = AppSettings.shared.sidebar(.branch)
        queue.async { [weak self] in
            PerfProbe.count("metadata.tick")
            let started = DispatchTime.now().uptimeNanoseconds
            let scan = scanner.scan(foregroundGroups: foregroundGroups, paneGroups: paneGroups,
                                    paneWorkspaces: paneWorkspaces)
            let codex = codexWatcher.update(scan.codexProcesses, localPanes: localPanes)
            let system = systemSampler.sample()
            let scanned = DispatchTime.now().uptimeNanoseconds
            var result: [String: WorkspaceMetadata] = [:]
            var checkouts: [GitOverlap.Checkout] = []
            for (id, cwd) in directories {
                let info = cwd.map(gitInfo.info(at:))
                let branch = info?.branch
                // Only while the sidebar shows the branch line: nothing else reads it.
                let read = showsBranch ? cwd.flatMap { gitSummaries.summary(of: $0, branch: branch) } : nil
                result[id] = WorkspaceMetadata(workingDirectory: cwd, gitBranch: branch, ports: scan.ports[id] ?? [],
                                               gitSummary: read?.summary)
                if let read, !read.paths.isEmpty, let project = info?.projectRoot, let worktree = info?.worktreeRoot {
                    // Real paths: a cwd under /tmp and git's /private/tmp in a worktree's `.git` file are one folder.
                    checkouts.append(.init(workspace: id, project: CLIHandoff.resolvedPath(project),
                                           worktree: CLIHandoff.resolvedPath(worktree), paths: read.paths))
                }
            }
            for (id, overlaps) in GitOverlap.find(checkouts) { result[id]?.gitOverlaps = overlaps }
            let shown = Set(directories.values.compactMap { $0 })
            gitSummaries.keep(only: shown)
            gitInfo.keep(only: shown)
            let finished = DispatchTime.now().uptimeNanoseconds
            PerfProbe.add("metadata.bg.processes", nanoseconds: scanned - started)
            PerfProbe.add("metadata.bg.git", nanoseconds: finished - scanned)
            metadataLog.debug("""
                scan: \(scan.listedProcesses, privacy: .public) pids, \(scan.workspaceProcesses, privacy: .public) \
                in workspaces, processes+system \(Double(scanned - started) / 1e6, format: .fixed(precision: 2), privacy: .public) ms, \
                git \(Double(finished - scanned) / 1e6, format: .fixed(precision: 2), privacy: .public) ms
                """)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.scanning = false
                    PerfProbe.measure("metadata.apply") { self?.controller.applyMetadata(result) }
                    PerfProbe.measure("metadata.agentScan") { self?.controller.applyAgentScan(codex) }
                    PerfProbe.measure("metadata.claudeLimits") { self?.controller.scanClaudeLimits() }
                    PerfProbe.measure("metadata.resourceUsage") {
                        self?.controller.applyResourceUsage(scan.usage, system: system, processes: scan.processes)
                    }
                    if self?.catchingUp == true {
                        self?.catchingUp = false
                        self?.onCatchUp?()
                    }
                }
            }
        }
    }
}
