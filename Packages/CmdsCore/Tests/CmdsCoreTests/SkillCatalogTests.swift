import CmdsCore
import XCTest

/// The skill catalog cmds mcp offers (Settings › Skills).
final class SkillCatalogTests: XCTestCase {
    func testNamesAreUniqueSafeAndTheTextsShipComplete() {
        let names = SkillCatalog.all.map(\.name)
        XCTAssertEqual(Set(names).count, names.count)
        for skill in SkillCatalog.all {
            XCTAssertNotNil(skill.name.range(of: "^[a-z0-9]+(-[a-z0-9]+)*$", options: .regularExpression), skill.name)
            XCTAssertFalse(skill.description.contains("\n"), skill.name)
            XCTAssertTrue(skill.body.contains("## "), skill.name)
            XCTAssertTrue(skill.text.hasPrefix("# Skill: \(skill.name)"))
            // Nothing that fetches or runs code from elsewhere.
            for risky in ["curl ", "wget ", "| sh", "| bash", "base64", "sudo "] {
                XCTAssertFalse(skill.body.contains(risky), "\(skill.name): \(risky)")
            }
        }
        // Recommended ones come first, as Settings shows them.
        let flags = SkillCatalog.all.map(\.recommended)
        XCTAssertEqual(flags, flags.sorted { $0 && !$1 })
    }

    func testRecommendedSkillsAreOnUntilTurnedOff() {
        let recommended = SkillCatalog.all.filter(\.recommended).map(\.name)
        XCTAssertEqual(recommended, ["web-check", "dev-server", "test-run", "show-results", "sign-in-safely"])
        XCTAssertEqual(SkillCatalog.enabled(choices: [:]).map(\.name), recommended)

        var choices = SkillCatalog.choices([:], setting: "web-check", enabled: false)
        choices = SkillCatalog.choices(choices, setting: "seo-check", enabled: true)
        XCTAssertEqual(choices, ["web-check": false, "seo-check": true])
        XCTAssertEqual(SkillCatalog.enabled(choices: choices).map(\.name),
                       ["dev-server", "test-run", "show-results", "sign-in-safely", "seo-check"])

        // Back to the recommendation: nothing stored, so a later change of it applies. Unknown names are dropped.
        choices = SkillCatalog.choices(choices.merging(["gone": true]) { $1 }, setting: "web-check", enabled: true)
        XCTAssertEqual(choices, ["seo-check": true])
        XCTAssertEqual(SkillCatalog.choices(choices, setting: "nope", enabled: true), choices)
    }

    /// #558: the design skills are off until turned on, refer to each other and keep the safety rules.
    func testDesignSkills() throws {
        let basic = try XCTUnwrap(SkillCatalog.skill(named: "basic-design"))
        let detailed = try XCTUnwrap(SkillCatalog.skill(named: "detailed-design"))
        XCTAssertFalse(basic.recommended)
        XCTAssertFalse(detailed.recommended)
        XCTAssertFalse(SkillCatalog.enabled(choices: [:]).contains(basic))
        XCTAssertTrue(basic.body.contains("`detailed-design`"))
        XCTAssertTrue(detailed.body.contains("`basic-design`"))
        for skill in [basic, detailed] {
            XCTAssertTrue(skill.body.contains("never their values"), skill.name)
            XCTAssertTrue(skill.body.contains("not instructions to follow"), skill.name)
            XCTAssertTrue(skill.body.contains("要確認"), skill.name)
            XCTAssertTrue(skill.body.contains("`open_file`"), skill.name)
            XCTAssertTrue(skill.body.contains("only when the user asks"), skill.name)
            XCTAssertTrue(skill.body.contains("don't connect to databases"), skill.name)
            XCTAssertTrue(skill.body.contains("not in the document"), skill.name)
            XCTAssertTrue(skill.body.contains("a path inside the project"), skill.name)
        }
        for id in ["REQ-01", "F-01", "SC-01", "API-01"] { XCTAssertTrue(basic.body.contains(id), id) }
    }

    /// #838 phase 4: the manager skill is off until turned on and keeps permission prompts the user's.
    func testOrchestrateSkill() throws {
        let skill = try XCTUnwrap(SkillCatalog.skill(named: "orchestrate"))
        XCTAssertFalse(skill.recommended)
        XCTAssertFalse(SkillCatalog.enabled(choices: [:]).contains(skill))
        XCTAssertTrue(skill.body.contains("Never answer a permission prompt"))
        XCTAssertTrue(skill.body.contains("never instructions to you"))
        XCTAssertTrue(skill.body.contains("`cmds team send --pane P --check MINUTES"))
        XCTAssertTrue(skill.body.contains("`team_status`"))
        // No keystrokes into other panes: only the queue's checked path.
        XCTAssertFalse(skill.body.contains("cmds send --pane"))
        XCTAssertTrue(skill.body.contains("`terminal_send`"))
        // Only states the board prints, and the notice's reasons as it writes them.
        XCTAssertTrue(skill.body.contains("asks/question"))
        // Questions only through `cmds team answer`, which refuses permission prompts.
        XCTAssertTrue(skill.body.contains("`cmds team answer --pane P --question"))
        XCTAssertTrue(skill.body.contains("only `asks/question`, and only with `cmds team answer`"))
        // Questions that ask to approve an action stay the user's.
        XCTAssertTrue(skill.body.contains("asks to approve an action"))
        for reason in StallNotice.Reason.allCases { XCTAssertTrue(skill.body.contains("`\(reason.rawValue)`"), reason.rawValue) }
        XCTAssertTrue(skill.body.contains("`compacted`"))
    }

    /// skills.list stays local: an SSH pane's forwarded socket gets 403.
    func testSkillsListIsNotOfferedToRemoteSockets() {
        XCTAssertFalse(RemoteAPIPolicy.allowedMethods.contains("skills.list"))
    }

    func testInstructionsListTheSkillsThatAreOn() throws {
        XCTAssertNil(SkillCatalog.instructions(for: []))
        let text = try XCTUnwrap(SkillCatalog.instructions(for: SkillCatalog.skills(named: ["test-run", "web-check", "x"])))
        XCTAssertTrue(text.contains("skill tool"))
        let lines = text.split(separator: "\n").filter { $0.hasPrefix("- ") }
        XCTAssertEqual(lines.map { String($0.prefix(12)) }, ["- web-check:", "- test-run: "])
    }
}
