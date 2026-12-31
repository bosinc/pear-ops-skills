import CryptoKit
import Foundation

public struct SkillFile: Codable, Equatable, Hashable {
    public let path: String
    public let sha256: String

    public init(path: String, sha256: String) {
        self.path = path
        self.sha256 = sha256.lowercased()
    }

    public static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

public struct PublishedSkill: Codable, Equatable {
    public let name: String
    public let files: [SkillFile]

    public init(name: String, files: [SkillFile]) {
        self.name = name
        self.files = files
    }
}

public struct SkillManifest: Codable, Equatable {
    public let version: String
    public let skills: [PublishedSkill]

    public init(version: String, skills: [PublishedSkill]) {
        self.version = version
        self.skills = skills
    }
}

public enum SkillInstallStatus: Equatable {
    case notInstalled
    case current(String)
    case updateAvailable(String)
    case conflict(String?)
    case downgrade(String)
}

public struct SkillBundle {
    public let manifest: SkillManifest
    public let files: [String: Data]

    public init(manifest: SkillManifest, files: [String: Data]) throws {
        guard Semver(manifest.version) != nil else { throw SkillUpdateError.invalidVersion }
        var seen = Set<String>()
        for skill in manifest.skills {
            guard skill.name.range(of: "^[a-z0-9][a-z0-9-]{0,63}$", options: .regularExpression) != nil,
                  !skill.files.isEmpty else { throw SkillUpdateError.invalidManifest }
            for file in skill.files {
                guard SkillPath.isSafe(file.path), seen.insert("\(skill.name)/\(file.path)").inserted,
                      let data = files["\(skill.name)/\(file.path)"],
                      SkillFile.digest(data) == file.sha256 else {
                    throw SkillUpdateError.digestMismatch
                }
            }
        }
        self.manifest = manifest
        self.files = files
    }

    public var managedFiles: [String: SkillFile] {
        Dictionary(uniqueKeysWithValues: manifest.skills.flatMap { skill in
            skill.files.map { ("\(skill.name)/\($0.path)", $0) }
        })
    }
}

public enum SkillUpdateError: LocalizedError, Equatable {
    case invalidManifest
    case invalidVersion
    case invalidPath
    case digestMismatch
    case unmanagedFiles
    case localChanges(String)
    case downgrade
    case symlinkDestination
    case network

    public var errorDescription: String? {
        switch self {
        case .invalidManifest: return "The skill release manifest is invalid."
        case .invalidVersion: return "The skill release version is invalid."
        case .invalidPath: return "The skill release contains an unsafe path."
        case .digestMismatch: return "A skill file does not match its published digest."
        case .unmanagedFiles: return "The destination contains an unmanaged skill installation."
        case .localChanges(let path): return "The managed skill file has local changes: \(path)"
        case .downgrade: return "Skill downgrades require an explicit rollback operation."
        case .symlinkDestination: return "Refusing to install into a symbolic-link destination."
        case .network: return "The skill release could not be downloaded."
        }
    }
}

public final class SkillInstaller {
    private let fileManager = FileManager.default
    private let receiptName = ".pear-ops-managed.json"

    public init() {}

    public func status(in root: URL, latest manifest: SkillManifest) throws -> SkillInstallStatus {
        guard root.isFileURL, root.path.hasPrefix("/") else { throw SkillUpdateError.invalidPath }
        if fileManager.fileExists(atPath: root.path) { try rejectSymlink(root) }
        guard let skillName = manifest.skills.first?.name, manifest.skills.count == 1 else {
            throw SkillUpdateError.invalidManifest
        }
        let destination = root.appendingPathComponent(skillName, isDirectory: true)
        guard fileManager.fileExists(atPath: destination.path) else { return .notInstalled }
        try rejectSymlink(destination)
        let receiptURL = destination.appendingPathComponent(receiptName)
        guard fileManager.fileExists(atPath: receiptURL.path) else { return .conflict(nil) }
        let receipt = try loadReceipt(receiptURL)
        let latestVersion = try requireSemver(manifest.version)
        let installedVersion = try requireSemver(receipt.version)
        guard try matchesReceipt(receipt, at: root) else { return .conflict(receipt.version) }
        if installedVersion > latestVersion { return .downgrade(receipt.version) }
        if installedVersion < latestVersion { return .updateAvailable(receipt.version) }
        return .current(receipt.version)
    }

    public func install(_ bundle: SkillBundle, in root: URL, adoptUnmanaged: Bool = false) throws {
        guard bundle.manifest.skills.count == 1, let skill = bundle.manifest.skills.first else {
            throw SkillUpdateError.invalidManifest
        }
        guard root.isFileURL, root.path.hasPrefix("/") else { throw SkillUpdateError.invalidPath }
        if fileManager.fileExists(atPath: root.path) { try rejectSymlink(root) }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let destination = root.appendingPathComponent(skill.name, isDirectory: true)
        if fileManager.fileExists(atPath: destination.path) || isSymlink(destination) {
            try rejectSymlink(destination)
        }
        let receiptURL = destination.appendingPathComponent(receiptName)
        let existingReceipt: SkillReceipt?
        if fileManager.fileExists(atPath: receiptURL.path) {
            existingReceipt = try loadReceipt(receiptURL)
            guard try matchesReceipt(existingReceipt!, at: root) else {
                throw SkillUpdateError.localChanges(skill.name)
            }
            if try requireSemver(existingReceipt!.version) > requireSemver(bundle.manifest.version) {
                throw SkillUpdateError.downgrade
            }
        } else if fileManager.fileExists(atPath: destination.path) {
            guard adoptUnmanaged else { throw SkillUpdateError.unmanagedFiles }
            existingReceipt = nil
        } else {
            existingReceipt = nil
        }

        let oldFiles = existingReceipt?.files ?? [:]
        for (relative, oldDigest) in oldFiles where bundle.managedFiles[relative] == nil {
            let url = root.appendingPathComponent(relative)
            if fileManager.fileExists(atPath: url.path) {
                guard try digest(at: url) == oldDigest else { throw SkillUpdateError.localChanges(relative) }
                try fileManager.removeItem(at: url)
            }
        }
        for (relative, file) in bundle.managedFiles {
            let url = root.appendingPathComponent(relative)
            if fileManager.fileExists(atPath: url.path) {
                if existingReceipt != nil {
                    guard try digest(at: url) == (oldFiles[relative] ?? file.sha256) else {
                        throw SkillUpdateError.localChanges(relative)
                    }
                }
            }
            try write(bundle.files[relative]!, to: url)
        }
        let receipt = SkillReceipt(version: bundle.manifest.version, files: bundle.managedFiles.mapValues(\.sha256))
        try write(JSONEncoder.pretty.encode(receipt), to: receiptURL)
    }

    private func matchesReceipt(_ receipt: SkillReceipt, at root: URL) throws -> Bool {
        for (relative, digest) in receipt.files {
            let url = root.appendingPathComponent(relative)
            guard fileManager.fileExists(atPath: url.path), !isSymlink(url), try self.digest(at: url) == digest else { return false }
        }
        return true
    }

    private func loadReceipt(_ url: URL) throws -> SkillReceipt {
        do { return try JSONDecoder().decode(SkillReceipt.self, from: Data(contentsOf: url)) }
        catch { throw SkillUpdateError.invalidManifest }
    }

    private func write(_ data: Data, to url: URL) throws {
        guard SkillPath.isSafe(url.lastPathComponent) || url.lastPathComponent == receiptName else { throw SkillUpdateError.invalidPath }
        if fileManager.fileExists(atPath: url.path) { try rejectSymlink(url) }
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        try data.write(to: temporary, options: .atomic)
        if fileManager.fileExists(atPath: url.path) { _ = try fileManager.replaceItemAt(url, withItemAt: temporary) }
        else { try fileManager.moveItem(at: temporary, to: url) }
    }

    private func digest(at url: URL) throws -> String { SkillFile.digest(try Data(contentsOf: url)) }
    private func isSymlink(_ url: URL) -> Bool { (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true }
    private func rejectSymlink(_ url: URL) throws { if isSymlink(url) { throw SkillUpdateError.symlinkDestination } }
    private func requireSemver(_ value: String) throws -> Semver { guard let version = Semver(value) else { throw SkillUpdateError.invalidVersion }; return version }
}

private struct SkillReceipt: Codable {
    let version: String
    let files: [String: String]
}

private struct Semver: Comparable {
    let major: Int
    let minor: Int
    let patch: Int

    init?(_ value: String) {
        let parts = value.split(separator: ".").map(String.init)
        guard parts.count == 3, let major = Int(parts[0]), let minor = Int(parts[1]), let patchPart = Int(parts[2].split(separator: "-").first ?? "") else { return nil }
        self.major = major; self.minor = minor; self.patch = patchPart
    }

    static func < (lhs: Semver, rhs: Semver) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

private enum SkillPath {
    static func isSafe(_ path: String) -> Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        return !path.isEmpty && !path.hasPrefix("/") && !path.contains("\\") && !components.contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }
}

private extension JSONEncoder {
    static var pretty: JSONEncoder { let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; return encoder }
}
