import AppKit
import CmdsCore
import Foundation

/// The local model server as the dashboard and the console show it (#1121): Ollama's version, the models in memory and
/// the installed ones. Read in the background when they read, at most every `interval`, so nothing is asked while
/// neither shows. Only these reads go to the server, and an unload when the person asks for one (`unload`).
@MainActor
final class LocalModelsMonitor {
    static let shared = LocalModelsMonitor()

    /// What the server answered.
    struct Status: Equatable, Sendable {
        /// The server that answered (an unload goes to it, not to one set since).
        var endpoint: OllamaEndpoint
        /// "this Mac", or the host (and port) it is on.
        var place: String
        var version: String
        /// In memory now, the latest used first as the server lists them.
        var loaded: [OllamaLoadedModel]
        /// By name.
        var installed: [OllamaModel]

        /// The same as the dashboard shows it: when a model is freed counts to the minute (Ollama gives a new time on
        /// every read while a model loads), so the dashboard and console are not drawn again for it every read.
        static func == (lhs: Status, rhs: Status) -> Bool {
            func minute(_ date: Date?) -> Int? { date.map { Int($0.timeIntervalSinceReferenceDate / 60) } }
            func same(_ a: [OllamaLoadedModel], _ b: [OllamaLoadedModel]) -> Bool {
                a.count == b.count && zip(a, b).allSatisfy { x, y in
                    var x = x, y = y
                    let (ex, ey) = (minute(x.expires), minute(y.expires))
                    x.expires = nil
                    y.expires = nil
                    return x == y && ex == ey
                }
            }
            return lhs.endpoint == rhs.endpoint && lhs.place == rhs.place && lhs.version == rhs.version
                && lhs.installed == rhs.installed && same(lhs.loaded, rhs.loaded)
        }
    }

    /// The last answer; nil before the first, after two reads in a row without one, or when not read for a while.
    private(set) var status: Status?
    /// Why the last read got no answer, as the dashboard says it. Said only when the server was chosen (Settings or
    /// `OLLAMA_HOST`) or answered before in this run, so a Mac without Ollama shows nothing.
    private(set) var problem: String?

    nonisolated static let interval: TimeInterval = 5
    /// A read gives up after this (a server on the network that does not answer).
    nonisolated static let readLimit: TimeInterval = 4

    private var lastRead: Date?
    /// Reads in a row that got no answer: the last answer stays through one (a busy server missing the limit once),
    /// so the section does not flicker.
    private var failures = 0
    private var reading = false
    /// A read is under way (the console's chat keeps the models it listed until it ends).
    var isReading: Bool { reading }
    private var answered = false
    private var endpoint: OllamaEndpoint?

    /// The server cmds reads: Settings › Agents › Local models, else `OLLAMA_HOST`, else this Mac.
    static func currentEndpoint() -> OllamaEndpoint {
        OllamaEndpoint.resolve(setting: AppSettings.shared.localModelServer, environment: ProcessInfo.processInfo.environment)
    }

    /// The server was chosen, not taken by default (an address that cannot be read counts as not chosen: this Mac is
    /// read then).
    /// `OLLAMA_HOST` on this Mac (`0.0.0.0`, as Ollama's FAQ has it set for every app) is not a choice made for cmds.
    private static var isChosen: Bool {
        OllamaEndpoint.parse(AppSettings.shared.localModelServer) != nil
            || OllamaEndpoint.parse(ProcessInfo.processInfo.environment["OLLAMA_HOST"]).map { !$0.isLocal } == true
    }

    /// Sizes as Ollama and `cmds llm` give them: decimal gigabytes with one decimal ("5.6 GB"), megabytes below one.
    nonisolated static func gigabytes(_ bytes: Int64) -> String {
        if bytes < 999_500_000 {
            // "0.0 GB" would read as nothing.
            return max(1, (Double(bytes) / 1_000_000).rounded()).formatted(.number.precision(.fractionLength(0))) + " MB"
        }
        return (Double(bytes) / 1_000_000_000).formatted(.number.precision(.fractionLength(1))) + " GB"
    }

    /// The installed models' list starts open: tests draw it (`CMDS_DEBUG_EXPAND_MODELS=1`, DEBUG builds only).
    nonisolated static var listsExpanded: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["CMDS_DEBUG_EXPAND_MODELS"] == "1"
        #else
        false
        #endif
    }

    static func place(of endpoint: OllamaEndpoint) -> String {
        if endpoint.isLocal { return String(localized: "this Mac", comment: "dashboard › Local models (#1121): where the model server runs") }
        guard let host = endpoint.url.host else { return endpoint.url.absoluteString }
        return endpoint.url.port.map { "\(host):\($0)" } ?? host
    }

    /// Called when the dashboard or the console reads: the server read again in the background when the last read is
    /// `interval` old (when the server setting changed: as soon as no read is under way). Its answer shows at their
    /// next read. Ollama's own cloud service is not read: it is not a model server of yours.
    func touch(now: Date = Date()) {
        let endpoint = Self.currentEndpoint()
        if endpoint != self.endpoint {
            self.endpoint = endpoint
            status = nil
            problem = nil
            answered = false
            failures = 0
            lastRead = nil
        } else if let lastRead, now.timeIntervalSince(lastRead) > Self.interval * 6 {
            // Not read for a while (neither showed): what it said then is not shown as now, Unload buttons included.
            status = nil
            problem = nil
            failures = 0
        }
        if endpoint.isOllamaCloud {
            status = nil
            problem = String(localized: "Ollama's cloud service is not a local model server: set your own in Settings › Agents",
                             comment: "dashboard › Local models (#1121): the server set is ollama.com")
            return
        }
        guard !reading, lastRead.map({ now.timeIntervalSince($0) >= Self.interval }) ?? true else { return }
        reading = true
        lastRead = now
        let place = Self.place(of: endpoint)
        Task.detached(priority: .utility) { [weak self] in
            let client = OllamaClient(endpoint: endpoint)
            let result: Result<Status, any Error>
            do {
                result = .success(try await OllamaClient.within(Self.readLimit, address: place) {
                    async let version = client.version()
                    async let loaded = client.loaded()
                    async let installed = client.models()
                    return Status(endpoint: endpoint, place: place, version: try await version, loaded: try await loaded,
                                  installed: try await installed.sorted { $0.name < $1.name })
                })
            } catch {
                result = .failure(error)
            }
            await self?.finish(result, endpoint: endpoint)
        }
    }

    private func finish(_ result: Result<Status, any Error>, endpoint: OllamaEndpoint) {
        reading = false
        // The setting changed while it read: that answer is not this server's.
        guard endpoint == self.endpoint else { return }
        switch result {
        case .success(let status):
            self.status = status
            answered = true
            failures = 0
            problem = nil
        case .failure(let error):
            failures += 1
            // One miss keeps the last answer (a busy server); a refused address never had one.
            if failures == 1, status != nil { return }
            status = nil
            problem = Self.problem(error, place: Self.place(of: endpoint), worthSaying: answered || Self.isChosen)
        }
    }

    /// What the dashboard says about a read that failed (nil: nothing).
    static func problem(_ error: any Error, place: String, worthSaying: Bool) -> String? {
        switch error as? OllamaError {
        case .insecureHTTP?:
            // Only a chosen address can be one: always said, or the section would be missing without a reason.
            return String(localized: "macOS does not let cmds read \(place) over plain HTTP: use https:// or its IP address",
                          comment: "dashboard › Local models (#1121): App Transport Security refused a server by host name over http")
        case .http?, .malformed?, .server?:
            return worthSaying ? String(localized: "\(place) does not answer as an Ollama server",
                                        comment: "dashboard › Local models (#1121): something else answers at the address") : nil
        default:
            return worthSaying ? String(localized: "The model server on \(place) does not answer",
                                        comment: "dashboard › Local models (#1121): Ollama not running or not reachable") : nil
        }
    }

    struct UnloadRefused: Error {}

    /// A model that runs in Ollama's cloud service: by its name, or installed from one (`remote_host`).
    func isCloud(_ model: String) -> Bool {
        OllamaAPI.namesCloudModel(model) || status?.installed.contains { $0.name == model && $0.isCloud } == true
    }

    /// Frees the memory `model` takes on `endpoint`, the server whose list showed it (Ollama loads it again when it is
    /// used); the server read again after. Refused when the setting has moved to another server since, and for a cloud
    /// model (its request would go to the internet).
    func unload(_ model: String, on endpoint: OllamaEndpoint) async throws {
        guard endpoint == Self.currentEndpoint(), !isCloud(model) else { throw UnloadRefused() }
        try await OllamaClient(endpoint: endpoint).unload(model)
        // Gone from the list at once (a read under way may still have it; the next one has not).
        status?.loaded.removeAll { $0.name == model }
        lastRead = nil
        touch()
    }
}
