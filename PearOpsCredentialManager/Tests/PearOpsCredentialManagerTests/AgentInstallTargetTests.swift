import XCTest
@testable import PearOpsCredentialManager

final class AgentInstallTargetTests: XCTestCase {
    func testStandardTargetsUseIndependentAgentSkillRoots() {
        let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)
        let targets = AgentInstallTarget.standard(home: home)
        let roots = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, $0.root.path) })

        XCTAssertEqual(roots["cursor"], "/Users/tester/.cursor/skills-cursor")
        XCTAssertEqual(roots["grok"], "/Users/tester/.grok/skills")
        XCTAssertEqual(roots["claude"], "/Users/tester/.claude/skills")
        XCTAssertEqual(roots["codex"], "/Users/tester/.codex/skills")
        XCTAssertEqual(roots["gemini"], "/Users/tester/.gemini/skills")
        XCTAssertEqual(roots["opencode"], "/Users/tester/.config/opencode/skills")
        XCTAssertEqual(roots["pi"], "/Users/tester/.pi/agent/skills")
    }
}
