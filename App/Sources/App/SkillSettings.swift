import Foundation
import CmdsCore

/// Settings › Skills: which skills of the catalog (`SkillCatalog`) cmds' MCP server gives agents. Only the user's
/// changes are stored (`SkillCatalog.choicesKey` in `AppSettings.defaults`, so an isolated instance keeps its own),
/// so recommended skills are on from the start and a skill whose recommendation changes in a later version follows it
/// until the user touches it. cmds has no API or MCP tool to change this: agents read the list (`skills.list`) only.
@MainActor
enum SkillSettings {
    private static var defaults: UserDefaults { AppSettings.shared.defaults }

    static var choices: [String: Bool] {
        defaults.dictionary(forKey: SkillCatalog.choicesKey)?.compactMapValues { $0 as? Bool } ?? [:]
    }

    static func isEnabled(_ skill: AgentSkill) -> Bool { SkillCatalog.isEnabled(skill, choices: choices) }

    static func set(_ name: String, enabled: Bool) {
        let updated = SkillCatalog.choices(choices, setting: name, enabled: enabled)
        defaults.set(updated.isEmpty ? nil : updated, forKey: SkillCatalog.choicesKey)
    }

    /// `skills.list`: the names that are on (what `cmds mcp` offers) and every skill with its state.
    static func list() -> JSONValue {
        let choices = choices
        return .object([
            "enabled": .array(SkillCatalog.enabled(choices: choices).map { .string($0.name) }),
            "skills": .array(SkillCatalog.all.map { skill in
                .object(["name": .string(skill.name), "enabled": .bool(SkillCatalog.isEnabled(skill, choices: choices)),
                         "recommended": .bool(skill.recommended)])
            }),
        ])
    }

    /// The checkbox title in Settings.
    static func title(_ skill: AgentSkill) -> String {
        switch skill.name {
        case "web-check": return String(localized: "Check web pages", comment: "Settings › Skills")
        case "dev-server": return String(localized: "Run dev servers", comment: "Settings › Skills")
        case "test-run": return String(localized: "Run builds and tests", comment: "Settings › Skills")
        case "show-results": return String(localized: "Show results", comment: "Settings › Skills")
        case "sign-in-safely": return String(localized: "Sign in safely", comment: "Settings › Skills")
        case "seo-check": return String(localized: "SEO check", comment: "Settings › Skills")
        case "accessibility-check": return String(localized: "Accessibility check", comment: "Settings › Skills")
        case "point-and-fix": return String(localized: "Fix what the user points at", comment: "Settings › Skills")
        case "port-cleanup": return String(localized: "Free ports and memory", comment: "Settings › Skills")
        case "issue-tracking": return String(localized: "Manage GitHub issues", comment: "Settings › Skills (#545)")
        case "basic-design": return String(localized: "Basic design", comment: "Settings › Skills (#558)")
        case "detailed-design": return String(localized: "Detailed design", comment: "Settings › Skills (#558)")
        case "video-edit": return String(localized: "Edit videos", comment: "Settings › Skills (#562)")
        case "device-check": return String(localized: "Check apps on devices", comment: "Settings › Skills (#861)")
        case "orchestrate": return String(localized: "Manage other agents", comment: "Settings › Skills (#838)")
        default: return skill.name
        }
    }

    /// The note under the checkbox: what the agent does with it.
    static func summary(_ skill: AgentSkill) -> String {
        switch skill.name {
        case "web-check":
            return String(localized: "Before calling a page done, the agent opens it in a browser pane and checks console errors, failing requests, phone and desktop sizes, light and dark.", comment: "Settings › Skills")
        case "dev-server":
            return String(localized: "Starts the project’s dev server in a pane beside the agent’s terminal (or uses the one running), finds its port and stops it when done.", comment: "Settings › Skills")
        case "test-run":
            return String(localized: "Checks memory before builds and tests, runs one heavy job at a time, long ones in a pane beside the terminal, and reports failures as they are.", comment: "Settings › Skills")
        case "show-results":
            return String(localized: "Shows the screenshots, reports, PDFs and diffs it made in a preview pane instead of only describing them.", comment: "Settings › Skills")
        case "sign-in-safely":
            return String(localized: "Signs in with your saved passwords only through your approval and Touch ID, keeps sessions apart with login profiles, and never asks for passwords or codes in the chat.", comment: "Settings › Skills")
        case "seo-check":
            return String(localized: "Checks pages for search engines and link previews, fixes what the project controls and reports the score before and after.", comment: "Settings › Skills")
        case "accessibility-check":
            return String(localized: "Checks labels, headings, keyboard use, focus, contrast, dark mode and narrow screens, and fixes what it can.", comment: "Settings › Skills")
        case "point-and-fix":
            return String(localized: "When you say “this button”, the agent lets you click it in the page, changes the right source and shows the result.", comment: "Settings › Skills")
        case "port-cleanup":
            return String(localized: "Finds what holds a port or leftover servers using memory; stops only its own and tells you about the rest.", comment: "Settings › Skills")
        case "issue-tracking":
            return String(localized: "In any GitHub repository, the agent turns each request into an issue (or a comment on the open one), keeps its status and dates on the linked GitHub Project and closes it when done, with your gh sign-in. Public repositories: it asks you first.", comment: "Settings › Skills (#545)")
        case "basic-design":
            return String(localized: "Writes the basic design (external design) as Markdown in the project: structure, functions, screens, interfaces, data and non-functional policy, traced to the requirements. From your requirements or from the existing code, marking what it inferred; it runs the app only when you agree.", comment: "Settings › Skills (#558)")
        case "detailed-design":
            return String(localized: "Writes the detailed design (internal design): modules, function specs, processing flows, tables, errors, logging and test points, following the basic design.", comment: "Settings › Skills (#558)")
        case "video-edit":
            return String(localized: "Cuts, joins, adds text and subtitles, changes size and format, adjusts sound and removes silences with cmds’ video tools, writing a new file and showing it in a preview pane.", comment: "Settings › Skills (#562)")
        case "device-check":
            return String(localized: "Before calling a mobile app done, the agent installs it on an iOS simulator or Android emulator, launches it, looks at the screen, uses it (Android) and reads its log, then stops the devices it started.", comment: "Settings › Skills (#861)")
        case "orchestrate":
            return String(localized: "An agent you make the manager keeps the other agent panes moving: it reads the team board, hands out work with a check time and follows up on notices. Permission prompts in other panes stay yours to answer.", comment: "Settings › Skills (#838)")
        default:
            return skill.description
        }
    }
}
