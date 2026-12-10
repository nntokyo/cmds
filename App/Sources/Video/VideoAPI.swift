import CmdsCore
import Foundation

/// The socket API's `video.*` methods (#562), local socket only (not in `RemoteAPIPolicy.allowedMethods`: an SSH
/// pane's forwarded socket gets 403, since the files are on this Mac).
///
/// - `video.info {path}`: length, size, frame rate, codecs, sound.
/// - `video.frames {path, count?, times?}`: a contact sheet JPEG of `count` frames (default 9, at most 24, #572), or of
///   frames at `times` (seconds, at most 24, #579).
/// - `video.render {edit, wait?}`: checks the edit and its files, queues it and waits up to `wait` seconds (default 0,
///   at most 300) for the end; answers with the job's status.
/// - `video.status {job, wait?}`, `video.list`, `video.cancel {job}`.
@MainActor
enum VideoAPI {
    static let methods: Set<String> = ["video.info", "video.frames", "video.render", "video.status", "video.list", "video.cancel"]

    static func perform(_ method: String, _ params: Params) async throws -> JSONValue {
        do {
            switch method {
            case "video.info":
                let path = try params.required("path")
                guard path.hasPrefix("/") else { throw RPCError.invalidParams("path must be absolute") }
                return try .from(try await VideoRenderer.info(path: path))
            case "video.frames":
                let path = try params.required("path")
                guard path.hasPrefix("/") else { throw RPCError.invalidParams("path must be absolute") }
                let times = try params.numbers("times")
                let asked = try params.int("count")
                if times != nil, asked != nil { throw RPCError.invalidParams("count or times, not both") }
                let count = asked ?? VideoFrames.defaultCount
                guard (1...VideoFrames.maxCount).contains(count) else {
                    throw RPCError.invalidParams("count 1 to \(VideoFrames.maxCount)")
                }
                return try .from(try await VideoRenderer.contactSheet(path: path, count: count, at: times))
            case "video.render":
                let edit: VideoEdit
                do {
                    edit = try params.json("edit").decode(VideoEdit.self)
                } catch let error as RPCError {
                    throw error
                } catch {
                    throw RPCError.invalidParams("edit is not a video edit: \(Self.decodingMessage(error))")
                }
                let started = try await VideoJobs.shared.start(edit)
                let waited = await VideoJobs.shared.wait(started.id, seconds: try params.double("wait") ?? 0)
                return try .from(waited ?? started)
            case "video.status":
                let id = try params.required("job")
                guard let status = await VideoJobs.shared.wait(id, seconds: try params.double("wait") ?? 0) else {
                    throw RPCError.invalidParams("no render \(id) (renders are kept for an hour after they end)")
                }
                return try .from(status)
            case "video.list":
                return try .from(VideoJobs.shared.all)
            case "video.cancel":
                let id = try params.required("job")
                guard let status = VideoJobs.shared.cancel(id) else { throw RPCError.invalidParams("no render \(id)") }
                return try .from(status)
            default:
                throw RPCError.invalidParams("unknown method \(method)")
            }
        } catch let error as VideoEditError {
            throw RPCError.invalidParams(error.message)
        }
    }

    /// "clips[0].source is missing" rather than Swift's DecodingError dump.
    static func decodingMessage(_ error: Error) -> String {
        guard let error = error as? DecodingError else { return "\(error)" }
        func path(_ codingPath: [CodingKey]) -> String {
            codingPath.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined()
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        }
        switch error {
        case .keyNotFound(let key, let context): return "\(path(context.codingPath + [key])) is missing"
        case .typeMismatch(_, let context), .valueNotFound(_, let context):
            return "\(path(context.codingPath)) has the wrong type"
        case .dataCorrupted(let context): return "\(path(context.codingPath)): \(context.debugDescription)"
        @unknown default: return "\(error)"
        }
    }
}
