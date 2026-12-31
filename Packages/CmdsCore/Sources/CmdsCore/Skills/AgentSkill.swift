import Foundation

/// A working guide for agents that ships with cmds (the skill catalog): step by step how to do one kind of task with
/// cmds' MCP tools. The user turns skills on and off in Settings › Skills; recommended ones are on until turned off.
/// `cmds mcp` lists the skills that are on in its instructions, gives their text with the `skill` tool and offers
/// them as prompts (slash commands).
///
/// Safety: the text is part of the app (no downloads, no scripts, no tool permissions or hooks); agents can read the
/// skills that are on but cannot turn any on or change them.
public struct AgentSkill: Sendable, Hashable {
    /// Lowercase letters, digits and hyphens: the `skill` tool's argument and the prompt's name.
    public let name: String
    /// On until the user turns it off.
    public let recommended: Bool
    /// What it is for and when to use it (the head of the guide, the prompt's description, Settings).
    public let description: String
    /// The task it is for, in a few words: its line in the MCP instructions, which are in every agent's context and
    /// have a limit (`MCPServer.instructionsLimit`).
    public let when: String
    /// The guide (Markdown).
    public let body: String

    /// What the `skill` tool and the prompt give.
    public var text: String { "# Skill: \(name)\n\n\(description)\n\n\(body)" }
}

public enum SkillCatalog {
    /// Defaults key (the app's domain): skill name → on or off, for the skills the user changed in Settings.
    public static let choicesKey = "SkillChoices"

    /// Every skill, in the order Settings and the instructions show them (recommended first).
    public static let all: [AgentSkill] = [webCheck, devServer, testRun, showResults, signInSafely,
                                           seoCheck, accessibilityCheck, pointAndFix, portCleanup, issueTracking,
                                           basicDesign, detailedDesign, videoEdit, deviceCheck, orchestrate]

    public static func skill(named name: String) -> AgentSkill? { all.first { $0.name == name } }

    /// Whether a skill is on: the user's choice, else its recommendation.
    public static func isEnabled(_ skill: AgentSkill, choices: [String: Bool]) -> Bool {
        choices[skill.name] ?? skill.recommended
    }

    /// The skills that are on, in catalog order.
    public static func enabled(choices: [String: Bool]) -> [AgentSkill] {
        all.filter { isEnabled($0, choices: choices) }
    }

    /// The skills named, in catalog order; unknown names are ignored.
    public static func skills(named names: [String]) -> [AgentSkill] {
        let wanted = Set(names)
        return all.filter { wanted.contains($0.name) }
    }

    /// The choices to store after turning a skill on or off: only what differs from its recommendation, so a
    /// recommendation changed in a later version still applies to skills the user never touched.
    public static func choices(_ choices: [String: Bool], setting name: String, enabled: Bool) -> [String: Bool] {
        guard let skill = skill(named: name) else { return choices }
        var result = choices.filter { key, _ in self.skill(named: key) != nil }
        result[name] = enabled == skill.recommended ? nil : enabled
        return result
    }

    /// The paragraph of the MCP instructions that lists the skills that are on (nil when none).
    public static func instructions(for skills: [AgentSkill]) -> String? {
        guard !skills.isEmpty else { return nil }
        let lines = skills.map { "- \($0.name): \($0.when)" }
        return """
            Skills: before one of these tasks, read its guide with the skill tool (name) and follow it:
            """ + "\n" + lines.joined(separator: "\n")
    }
}
