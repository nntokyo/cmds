import CmdsCore
import Foundation

/// The MCP tool `track_issue` (#545): GitHub issues of the repository the agent works in, through the user's own `gh`
/// (cmds keeps no token). Creating puts the issue on the GitHub Project linked to the repository with Status in
/// progress and start/target dates; closing sets Done. Only while the `issue-tracking` skill is on (the server checks).
struct IssueTool {
    struct Output {
        var status: Int32
        var out: String
        var err: String
    }

    /// Runs a program with arguments (no shell), in `directory`, with `input` on stdin.
    typealias Run = (_ executable: String, _ arguments: [String], _ directory: String, _ input: String?) throws -> Output

    struct Failure: Error {
        let message: String
        /// The program did not answer in time: what it was asked to do may still have happened.
        var timedOut = false
    }

    var directory: String
    let gh: String?
    let git: String
    let run: Run
    var now = Date()

    /// `gh` from PATH, else Homebrew's places (an agent's PATH may lack them).
    static func findGH(environment: [String: String]) -> String? {
        let path = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        // Absolute folders only: a relative PATH entry would find a gh in the (untrusted) repository.
        for folder in path.filter({ $0.hasPrefix("/") }) + ["/opt/homebrew/bin", "/usr/local/bin"] {
            let candidate = (folder as NSString).appendingPathComponent("gh")
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    /// How long gh may take (network); git gets `gitTimeout`.
    static let ghTimeout: TimeInterval = 30
    static let gitTimeout: TimeInterval = 5

    static func runProcess(_ executable: String, _ arguments: [String], _ directory: String, _ input: String?) throws -> Output {
        try runProcess(executable, arguments, directory, input,
                       timeout: executable.hasSuffix("/git") ? gitTimeout : ghTimeout)
    }

    /// Runs it and waits at most `timeout`; then it is stopped (SIGTERM, then SIGKILL) and this throws. `started` gets the
    /// running process, for a caller that may stop it earlier.
    static func runProcess(_ executable: String, _ arguments: [String], _ directory: String, _ input: String?,
                           timeout: TimeInterval, started: (Process) -> Void = { _ in }) throws -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: directory)
        // No prompts: gh must fail rather than wait for the terminal.
        var environment = ProcessInfo.processInfo.environment
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["GH_NO_UPDATE_NOTIFIER"] = "1"
        environment["NO_COLOR"] = "1"
        process.environment = environment
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        let group = DispatchGroup()
        let lock = NSLock()
        var out = Data(), err = Data()
        DispatchQueue.global().async(group: group) {
            if let input { try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8)) }
            try? stdin.fileHandleForWriting.close()
        }
        DispatchQueue.global().async(group: group) {
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            lock.lock(); out = data; lock.unlock()
        }
        DispatchQueue.global().async(group: group) {
            let data = stderr.fileHandleForReading.readDataToEndOfFile()
            lock.lock(); err = data; lock.unlock()
        }
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        started(process)
        if process.isRunning, exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + 1) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            throw Failure(message: "\((executable as NSString).lastPathComponent) did not answer within \(Int(timeout)) s; try again later.",
                          timedOut: true)
        }
        process.waitUntilExit()
        group.wait()
        return Output(status: process.terminationStatus, out: String(decoding: out, as: UTF8.self),
                      err: String(decoding: err, as: UTF8.self))
    }

    // MARK: - The tool

    func perform(_ arguments: [String: JSONValue]) throws -> String {
        guard let raw = arguments["action"]?.stringValue, let action = IssueTracking.Action(rawValue: raw) else {
            throw Failure(message: "action must be one of \(IssueTracking.Action.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        // The agent may name the project folder (its own working folder can differ from the terminal's).
        if let folder = arguments["directory"]?.stringValue {
            var isFolder: ObjCBool = false
            guard folder.hasPrefix("/"), FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue else {
                throw Failure(message: "directory must be the absolute path of an existing folder")
            }
            var copy = self
            copy.directory = (folder as NSString).standardizingPath
            var rest = arguments
            rest["directory"] = nil
            return try copy.perform(rest)
        }
        guard let gh else {
            throw Failure(message: "gh (GitHub CLI) was not found. Tell the user: install it (brew install gh) and sign in with gh auth login.")
        }
        let target = try arguments["target"]?.stringValue.map { text -> String in
            guard let day = IssueTracking.validDay(text) else { throw Failure(message: "target must be a date YYYY-MM-DD") }
            return day
        }
        let status = try arguments["status"]?.stringValue.map { text -> IssueTracking.Status in
            guard let status = IssueTracking.Status(rawValue: text) else { throw Failure(message: "status must be todo, in_progress or done") }
            return status
        }
        let comment = arguments["comment"]?.stringValue.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        if let comment, let problem = IssueTracking.bodyProblem(comment) { throw Failure(message: "comment: \(problem)") }
        var number: Int?
        if action == .update || action == .close {
            guard let given = IssueTracking.issueNumber(arguments["number"]) else {
                throw Failure(message: "\(raw) needs the issue number (a whole number such as 12)")
            }
            if action == .update, comment == nil, status == nil, target == nil {
                throw Failure(message: "update needs a comment, a status or a target date")
            }
            number = given
        }
        let (owner, name) = try repository()
        let repo = "\(owner)/\(name)"

        switch action {
        case .list:
            let result = try runGH(gh, ["issue", "list", "-R", repo, "--state", "open", "--limit", "50", "--json", "number,title",
                                     "--template", "{{range .}}#{{.number}} {{.title}}\n{{end}}"])
            let text = result.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? "No open issues in \(repo)." : "Open issues in \(repo):\n\(text)"
        case .create:
            guard let title = arguments["title"]?.stringValue else { throw Failure(message: "create needs a title") }
            if let problem = IssueTracking.titleProblem(title) { throw Failure(message: problem) }
            let body = arguments["body"]?.stringValue ?? ""
            if let problem = IssueTracking.bodyProblem(body) { throw Failure(message: "body: \(problem)") }
            try requirePrivateOrConfirmed(gh, repo: repo, arguments)
            let output: String
            do {
                output = try runGH(gh, ["issue", "create", "-R", repo, "--title", title.trimmingCharacters(in: .whitespacesAndNewlines),
                                     "--body-file", "-"], input: body)
            } catch let failure as Failure where failure.timedOut {
                throw Failure(message: "gh did not answer in time: the issue may have been created anyway. Call list before trying again, so it is not made twice.")
            }
            guard let number = IssueTracking.createdNumber(output, owner: owner, name: name) else {
                throw Failure(message: "gh made no issue: \(output.prefix(200))")
            }
            let start = IssueTracking.day(now)
            let project = projectNote(gh, owner: owner, name: name, number: number, status: status ?? .inProgress,
                                      start: start, target: target ?? IssueTracking.day(now, plus: IssueTracking.defaultDays))
            return "Created #\(number) in \(repo): https://github.com/\(repo)/issues/\(number)\(project)"
        case .update, .close:
            guard let number else { throw Failure(message: "\(raw) needs the issue number") }
            // A pull request shares the numbers: never comment on or close one by mistake.
            try requireIssue(gh, owner: owner, name: name, number: number)
            if let comment {
                try requirePrivateOrConfirmed(gh, repo: repo, arguments)
                do {
                    _ = try runGH(gh, ["issue", "comment", String(number), "-R", repo, "--body-file", "-"], input: comment)
                } catch let failure as Failure where failure.timedOut {
                    throw Failure(message: "gh did not answer in time: the comment may have been posted anyway. Check the issue before trying again, so it is not posted twice.")
                }
            }
            if action == .close {
                _ = try runGH(gh, ["issue", "close", String(number), "-R", repo])
            }
            let newStatus: IssueTracking.Status? = action == .close ? .done : status
            let project = (newStatus != nil || target != nil)
                ? projectNote(gh, owner: owner, name: name, number: number, status: newStatus, start: nil, target: target) : ""
            let done = action == .close ? "Closed" : "Updated"
            return "\(done) #\(number) in \(repo)\(comment == nil ? "" : " (commented)")\(project)"
        }
    }

    /// The GitHub repository of the working folder: `origin` first, then the other remotes.
    func repository() throws -> (String, String) {
        let remotes = (try? run(git, ["remote"], directory, nil))?.out.split(whereSeparator: \.isNewline).map(String.init) ?? []
        guard !remotes.isEmpty else {
            throw Failure(message: "\(directory) is not a git repository with a remote: issue tracking needs a GitHub repository (pass directory to name the project folder).")
        }
        for remote in remotes.filter({ $0 == "origin" }) + remotes.filter({ $0 != "origin" }) {
            let url = (try? run(git, ["remote", "get-url", remote], directory, nil))?.out ?? ""
            if let repo = IssueTracking.repository(fromRemote: url) { return repo }
        }
        throw Failure(message: "the repository in \(directory) has no GitHub remote: issue tracking works with GitHub only.")
    }

    /// Fails unless `number` is an issue (not a pull request) of the repository.
    private func requireIssue(_ gh: String, owner: String, name: String, number: Int) throws {
        let query = "query($owner: String!, $name: String!, $number: Int!) { repository(owner: $owner, name: $name) { issueOrPullRequest(number: $number) { __typename } } }"
        let raw = try runGH(gh, ["api", "graphql", "-f", "query=\(query)", "-f", "owner=\(owner)", "-f", "name=\(name)",
                                 "-F", "number=\(number)"])
        let kind = (try? JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8)))?["data"]?["repository"]?["issueOrPullRequest"]?["__typename"]?.stringValue
        switch kind {
        case "Issue": return
        case "PullRequest": throw Failure(message: "#\(number) in \(owner)/\(name) is a pull request, not an issue: nothing was changed.")
        default: throw Failure(message: "#\(number) is not an issue of \(owner)/\(name): nothing was changed.")
        }
    }

    /// Posting to a public repository's issues publishes the text: the agent must have asked the user (`public: true`).
    /// Also fails when the repository's issues are turned off (gh would otherwise post nowhere, or to another repository).
    private func requirePrivateOrConfirmed(_ gh: String, repo: String, _ arguments: [String: JSONValue]) throws {
        let answer = (try? self.runGH(gh, ["repo", "view", "--json", "visibility,hasIssuesEnabled",
                                           "--template", "{{.visibility}} {{.hasIssuesEnabled}}", "--", repo]))?
            .trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ").map { $0.uppercased() } ?? []
        if answer.count == 2, answer[1] == "FALSE" {
            throw Failure(message: "issues are turned off in \(repo): tell the user (they can turn them on in the repository's settings). Nothing was posted.")
        }
        guard arguments["public"]?.boolValue != true else { return }
        // Fails closed: only a repository GitHub says is private or internal goes without the user's yes.
        let visibility = answer.first
        if visibility == "PRIVATE" || visibility == "INTERNAL" { return }
        guard visibility == "PUBLIC" else {
            throw Failure(message: "cmds could not tell whether \(repo) is public (gh repo view failed); try again later, or ask the user and call again with public: true.")
        }
        throw Failure(message: "\(repo) is public: its issues are visible to everyone. Ask the user once whether requests may be posted there (summaries only, nothing private); if yes, call again with public: true.")
    }

    private func runGH(_ gh: String, _ arguments: [String], input: String? = nil) throws -> String {
        let result = try run(gh, arguments, directory, input)
        guard result.status == 0 else {
            let message = result.err.trimmingCharacters(in: .whitespacesAndNewlines)
            if message.contains("auth login") || message.contains("not logged") {
                throw Failure(message: "gh is not signed in. Tell the user to run gh auth login.")
            }
            throw Failure(message: "gh failed: \(message.prefix(300))")
        }
        return result.out
    }

    // MARK: - GitHub Project

    /// Puts the issue on the repository's linked GitHub Project and sets its fields; a note of what was done (or why
    /// not) for the agent. Never throws: the issue itself is made.
    private func projectNote(_ gh: String, owner: String, name: String, number: Int, status: IssueTracking.Status?,
                             start: String?, target: String?) -> String {
        do {
            let query = """
                query($owner: String!, $name: String!, $number: Int!) { repository(owner: $owner, name: $name) {
                  issue(number: $number) { id }
                  projectsV2(first: 5, query: "is:open", minPermissionLevel: WRITE, orderBy: {field: NUMBER, direction: ASC}) { nodes { id title closed fields(first: 50) { nodes {
                    ... on ProjectV2Field { id name dataType }
                    ... on ProjectV2SingleSelectField { id name dataType options { id name } } } } } } } }
                """
            let raw = try self.runGH(gh, ["api", "graphql", "-f", "query=\(query)", "-f", "owner=\(owner)", "-f", "name=\(name)",
                                       "-F", "number=\(number)"])
            guard let data = raw.data(using: .utf8), let json = try? JSONDecoder().decode(JSONValue.self, from: data),
                  let repository = json["data"]?["repository"],
                  let issueID = repository["issue"]?["id"]?.stringValue else { return "" }
            let projects = (repository["projectsV2"]?["nodes"]?.arrayValue ?? []).filter { $0["closed"]?.boolValue != true }
            guard let project = projects.first, let projectID = project["id"]?.stringValue else {
                return ". No GitHub Project is linked to the repository, so no status or dates were set."
            }
            let fields = IssueTracking.ProjectFields((project["fields"]?["nodes"]?.arrayValue ?? []).compactMap { node in
                guard let id = node["id"]?.stringValue, let name = node["name"]?.stringValue,
                      let type = node["dataType"]?.stringValue else { return nil }
                let options = (node["options"]?.arrayValue ?? []).compactMap { option -> (id: String, name: String)? in
                    guard let id = option["id"]?.stringValue, let name = option["name"]?.stringValue else { return nil }
                    return (id, name)
                }
                return IssueTracking.Field(id: id, name: name, dataType: type, options: options)
            })
            let add = "mutation($project: ID!, $content: ID!) { addProjectV2ItemById(input: {projectId: $project, contentId: $content}) { item { id } } }"
            let added = try self.runGH(gh, ["api", "graphql", "-f", "query=\(add)", "-f", "project=\(projectID)", "-f", "content=\(issueID)"])
            guard let itemID = (try? JSONDecoder().decode(JSONValue.self, from: Data(added.utf8)))?["data"]?["addProjectV2ItemById"]?["item"]?["id"]?.stringValue else {
                return ". It could not be put on the project."
            }
            var set: [String] = []
            func setField(_ field: IssueTracking.Field?, _ value: String, single: Bool, label: String) {
                guard let field else { return }
                let kind = single ? "singleSelectOptionId: $value" : "date: $value"
                let type = single ? "String!" : "Date!"
                let mutation = "mutation($project: ID!, $item: ID!, $field: ID!, $value: \(type)) { updateProjectV2ItemFieldValue(input: {projectId: $project, itemId: $item, fieldId: $field, value: {\(kind)}}) { projectV2Item { id } } }"
                if (try? self.runGH(gh, ["api", "graphql", "-f", "query=\(mutation)", "-f", "project=\(projectID)", "-f", "item=\(itemID)",
                                      "-f", "field=\(field.id)", "-f", "value=\(value)"])) != nil {
                    set.append(label)
                }
            }
            if let status, let option = fields.option(status) { setField(fields.status, option, single: true, label: "status \(status.rawValue)") }
            if let start { setField(fields.start, start, single: false, label: "start \(start)") }
            if let target { setField(fields.target, target, single: false, label: "target \(target)") }
            let title = project["title"]?.stringValue ?? "the project"
            return set.isEmpty ? ". On \(title) (it has no Status or date fields the tool knows)." : ". On \(title): \(set.joined(separator: ", "))."
        } catch let failure as Failure {
            if failure.message.contains("scope") || failure.message.contains("INSUFFICIENT_SCOPES") {
                return ". Project fields not set: gh needs the project scope (the user can run gh auth refresh -s project)."
            }
            return ". Project fields not set (\(failure.message.prefix(160)))."
        } catch {
            return ". Project fields not set."
        }
    }
}
