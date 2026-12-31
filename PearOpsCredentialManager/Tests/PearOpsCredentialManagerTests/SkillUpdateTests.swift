import CryptoKit
import XCTest
@testable import PearOpsCredentialManager

final class SkillUpdateTests: XCTestCase {
    private let skillName = "pear-ops-help"
    private let entry = "pear-ops-help/SKILL.md"

    private func bundle(_ version: String, _ text: String, extra: [String: Data] = [:]) throws -> SkillBundle {
        let content = extra.merging([entry: Data(text.utf8)]) { _, entry in entry }
        let files = content.map { path, data in
            SkillFile(path: String(path.dropFirst(skillName.count + 1)), sha256: SkillFile.digest(data))
        }.sorted { $0.path < $1.path }
        return try SkillBundle(manifest: SkillManifest(version: version, skills: [PublishedSkill(name: skillName, files: files)]), files: content)
    }

    private func root() -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testUpdatePreservesGeneratedFilesAndRemovesRetiredManagedFiles() throws {
        let root = root()
        let installer = SkillInstaller()
        let original = try bundle("1.0.0", "original", extra: ["pear-ops-help/retired.txt": Data("retired".utf8)])
        let next = try bundle("1.1.0", "new")
        try installer.install(original, in: root)
        let generated = root.appendingPathComponent("pear-ops-help/local-cache.json")
        try Data("cache".utf8).write(to: generated)

        XCTAssertEqual(try installer.status(in: root, latest: original.manifest), .current("1.0.0"))
        XCTAssertEqual(try installer.status(in: root, latest: next.manifest), .updateAvailable("1.0.0"))
        try installer.install(next, in: root)
        XCTAssertEqual(try Data(contentsOf: generated), Data("cache".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("pear-ops-help/retired.txt").path))
        XCTAssertEqual(try installer.status(in: root, latest: next.manifest), .current("1.1.0"))
    }

    func testConflictDoesNotOverwriteOrAdvanceReceipt() throws {
        let root = root()
        let installer = SkillInstaller()
        let original = try bundle("1.0.0", "old")
        let next = try bundle("1.1.0", "new")
        try installer.install(original, in: root)
        let path = root.appendingPathComponent(entry)
        let edit = Data("local edits".utf8)
        try edit.write(to: path)

        XCTAssertThrowsError(try installer.install(next, in: root))
        XCTAssertEqual(try Data(contentsOf: path), edit)
        XCTAssertEqual(try installer.status(in: root, latest: next.manifest), .conflict("1.0.0"))
    }

    func testUnmanagedOlderInstallationRequiresExplicitAdoption() throws {
        let root = root()
        let path = root.appendingPathComponent(entry)
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("previous version".utf8).write(to: path)
        let installer = SkillInstaller()
        let next = try bundle("1.1.0", "new")
        XCTAssertEqual(try installer.status(in: root, latest: next.manifest), .conflict(nil))
        XCTAssertThrowsError(try installer.install(next, in: root))
        try installer.install(next, in: root, adoptUnmanaged: true)
        XCTAssertEqual(try installer.status(in: root, latest: next.manifest), .current("1.1.0"))
    }

    func testRejectsDigestMismatchAndTraversal() throws {
        let valid = try bundle("1.0.0", "original")
        XCTAssertThrowsError(try SkillBundle(manifest: valid.manifest, files: [entry: Data("changed".utf8)]))
        let invalid = SkillManifest(version: "1.0.0", skills: [PublishedSkill(name: skillName, files: [
            SkillFile(path: "../SKILL.md", sha256: SkillFile.digest(Data()))
        ])])
        XCTAssertThrowsError(try SkillBundle(manifest: invalid, files: [:]))
    }

    func testRefusesSymlinkedDestinationAndDowngrade() throws {
        let root = root()
        let outside = root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: outside) }
        let target = root.appendingPathComponent(skillName)
        try FileManager.default.createSymbolicLink(at: target, withDestinationURL: outside)
        let installer = SkillInstaller()
        let current = try bundle("1.10.0", "current")
        XCTAssertThrowsError(try installer.install(current, in: root, adoptUnmanaged: true))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [])
        try FileManager.default.removeItem(at: target)
        try installer.install(current, in: root)
        XCTAssertThrowsError(try installer.install(bundle("1.9.0", "old"), in: root))
    }

    func testRefusesSymlinkedManagedFileDuringAdoption() throws {
        let root = root()
        let outside = root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        let target = root.appendingPathComponent(skillName, isDirectory: true)
        let managed = target.appendingPathComponent("SKILL.md")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: managed, withDestinationURL: outside)
        addTeardownBlock { try? FileManager.default.removeItem(at: outside) }

        XCTAssertThrowsError(try SkillInstaller().install(bundle("1.0.0", "new"), in: root, adoptUnmanaged: true))
        XCTAssertTrue(FileManager.default.fileExists(atPath: managed.path))
    }
}
