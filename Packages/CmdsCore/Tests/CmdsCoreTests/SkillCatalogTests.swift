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
