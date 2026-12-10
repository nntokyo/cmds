import CmdsCore
import Foundation

/// Renders started from the API, the CLI, MCP or the preview pane (#562): one at a time, in the order asked, kept for
/// an hour after they end so `video.status` can still answer.
@MainActor
final class VideoJobs {
    static let shared = VideoJobs()

    private struct Job {
        var status: VideoJobStatus
        let edit: VideoEdit
        var task: Task<Void, Never>?
        var finishedAt: Date?
    }

    private var jobs: [String: Job] = [:]
    private var order: [String] = []
    private var running: String?
    /// Called on the main actor when a job ends (the preview pane's export shows the result).
    var onFinish: ((VideoJobStatus) -> Void)?

    /// Checks the edit and its files now (errors come back at once), then queues it.
    func start(_ edit: VideoEdit) async throws -> VideoJobStatus {
        forgetOld()
        // File checks off the main thread: a path on a stalled network share must not freeze the window.
        try await Task.detached(priority: .userInitiated) { try VideoRenderer.preflight(edit) }.value
        let pending = jobs.values.filter { !$0.status.state.finished }
        guard pending.count < VideoJobLimits.maxPending else {
            throw VideoEditError("\(pending.count) renders are already waiting; wait for them or cancel one")
        }
        if pending.contains(where: { $0.edit.output.path == edit.output.path }) {
            throw VideoEditError("output: another render is writing \(edit.output.path)")
        }
        if AppController.shared.systemStats?.pressure == .critical {
            throw VideoEditError("the Mac is short of memory (pressure critical); try again when it is lower")
        }
        let id = "v" + String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(6))
        jobs[id] = Job(status: VideoJobStatus(id: id, state: .queued, progress: 0, output: edit.output.path), edit: edit)
        order.append(id)
        runNext()
        return status(id)!
    }

    func status(_ id: String) -> VideoJobStatus? {
        guard var status = jobs[id]?.status else { return nil }
        if status.state == .queued {
            status.waitingFor = order.prefix { $0 != id }.filter { jobs[$0]?.status.state.finished == false }.count
        }
        return status
    }

    var all: [VideoJobStatus] { order.compactMap(status) }

    /// Waits up to `seconds` for the job to end, then answers with where it is.
    func wait(_ id: String, seconds: Double) async -> VideoJobStatus? {
        let deadline = Date().addingTimeInterval(min(max(seconds, 0), VideoJobLimits.maxWait))
        while let current = status(id), !current.state.finished, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(250))
        }
        return status(id)
    }

    /// Renders not finished yet (rendering or waiting): quitting cmds asks first.
    var unfinishedCount: Int { jobs.values.filter { !$0.status.state.finished }.count }

    /// Quitting: stop every render and delete their temporary files (nothing half-written is left in the folders).
    func stopAllForQuit() {
        for job in jobs.values where !job.status.state.finished { job.task?.cancel() }
        VideoRenderer.temporaryFiles.removeAll()
    }

    func cancel(_ id: String) -> VideoJobStatus? {
        guard var job = jobs[id] else { return nil }
        if job.status.state == .queued {
            job.status.state = .cancelled
            job.finishedAt = Date()
            jobs[id] = job
            onFinish?(job.status)
        } else {
            job.task?.cancel()
        }
        return status(id)
    }

    private func runNext() {
        guard running == nil, let id = order.first(where: { jobs[$0]?.status.state == .queued }), var job = jobs[id] else { return }
        running = id
        job.status.state = .rendering
        let edit = job.edit
        job.task = Task { [weak self] in
            var renderer = VideoRenderer(edit: edit)
            renderer.progress = { value in
                Task { @MainActor in self?.update(id) { $0.progress = min(max(value, $0.progress), 1) } }
            }
            do {
                let result = try await renderer.render()
                self?.finish(id) {
                    $0.state = .done
                    $0.progress = 1
                    $0.duration = result.duration
                    $0.bytes = result.bytes
                    $0.notes = result.notes.isEmpty ? nil : result.notes
                }
            } catch is CancellationError {
                self?.finish(id) { $0.state = .cancelled }
            } catch {
                self?.finish(id) {
                    $0.state = .failed
                    $0.error = (error as? VideoEditError)?.message ?? error.localizedDescription
                }
            }
        }
        jobs[id] = job
    }

    private func update(_ id: String, _ change: (inout VideoJobStatus) -> Void) {
        guard var job = jobs[id], !job.status.state.finished else { return }
        change(&job.status)
        jobs[id] = job
    }

    private func finish(_ id: String, _ change: (inout VideoJobStatus) -> Void) {
        guard var job = jobs[id] else { return }
        change(&job.status)
        job.finishedAt = Date()
        job.task = nil
        jobs[id] = job
        running = nil
        onFinish?(job.status)
        runNext()
    }

    private func forgetOld() {
        let cutoff = Date().addingTimeInterval(-3600)
        for (id, job) in jobs where (job.finishedAt ?? .distantFuture) < cutoff {
            jobs[id] = nil
            order.removeAll { $0 == id }
        }
    }
}
