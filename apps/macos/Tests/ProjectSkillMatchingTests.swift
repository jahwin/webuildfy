import SQLite3
import XCTest
@testable import WebuildfyMac

final class ProjectSkillMatchingTests: XCTestCase {
    func testStoredNameCollapsesWhitespaceAndCapsLength() {
        XCTAssertEqual(ProjectSkillMatching.storedName("  react   components  "), "react components")
        let long = String(repeating: "a", count: 80)
        XCTAssertEqual(ProjectSkillMatching.storedName(long).count, 64)
    }

    func testMatchKeyTreatsSpacesAndHyphensAsTheSameSkill() {
        XCTAssertEqual(ProjectSkillMatching.matchKey("React Components"), ProjectSkillMatching.matchKey("react-components"))
        XCTAssertEqual(ProjectSkillMatching.matchKey("fix_layout"), ProjectSkillMatching.matchKey("fix layout"))
    }

    func testMatchFindsExactPartialAndMissingNames() {
        let skills = [
            ProjectSkill(id: 1, projectId: 4, name: "React components", description: "", content: "Use components.", createdAt: "", updatedAt: ""),
            ProjectSkill(id: 2, projectId: 4, name: "API style", description: "Keep responses small", content: "Prefer JSON.", createdAt: "", updatedAt: ""),
        ]
        let result = ProjectSkillMatching.match(skills, names: ["react-components", "style", "missing skill"])
        XCTAssertEqual(result.matched.map(\.id), [1, 2])
        XCTAssertEqual(result.missing, ["missing skill"])
    }

    func testSavedSkillsCanBeCreatedEditedAndDeleted() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("webuildfy-skills-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        try SQLiteDatabaseBootstrap.bootstrap(at: url)

        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &database), SQLITE_OK)
        defer { sqlite3_close(database) }
        XCTAssertEqual(
            sqlite3_exec(database, "INSERT INTO projects (name, path) VALUES ('Demo', '/tmp/demo-skills');", nil, nil, nil),
            SQLITE_OK
        )
        let projectId = Int(sqlite3_last_insert_rowid(database))

        let created = try ProjectSkillStore.create(
            databaseURL: url,
            projectId: projectId,
            name: "  React   components ",
            description: "Keep UI small",
            content: "Prefer existing components."
        )
        XCTAssertThrowsError(
            try ProjectSkillStore.create(
                databaseURL: url,
                projectId: projectId,
                name: "react-components",
                description: "",
                content: "Duplicate"
            )
        )

        var skills = try ProjectSkillStore.fetch(databaseURL: url, projectId: projectId)
        XCTAssertEqual(skills.map(\.id), [created])
        XCTAssertEqual(skills.first?.name, "React components")
        XCTAssertEqual(skills.first?.description, "Keep UI small")

        try ProjectSkillStore.update(
            databaseURL: url,
            projectId: projectId,
            id: created,
            name: "API style",
            description: "",
            content: "Return JSON."
        )
        skills = try ProjectSkillStore.fetch(databaseURL: url, projectId: projectId)
        XCTAssertEqual(skills.first?.name, "API style")
        XCTAssertEqual(skills.first?.content, "Return JSON.")

        try ProjectSkillStore.delete(databaseURL: url, projectId: projectId, id: created)
        skills = try ProjectSkillStore.fetch(databaseURL: url, projectId: projectId)
        XCTAssertTrue(skills.isEmpty)
    }
}
