import Foundation
import SwiftUI

public struct AgentInstallTarget: Identifiable, Equatable {
    public let id: String
    public let title: String
    public let root: URL

    public var exists: Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    public static func standard(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [AgentInstallTarget] {
        [
            AgentInstallTarget(id: "cursor", title: "Cursor", root: home.appendingPathComponent(".cursor/skills-cursor")),
            AgentInstallTarget(id: "grok", title: "Grok Build", root: home.appendingPathComponent(".grok/skills")),
            AgentInstallTarget(id: "claude", title: "Claude Code", root: home.appendingPathComponent(".claude/skills")),
            AgentInstallTarget(id: "codex", title: "Codex", root: home.appendingPathComponent(".codex/skills")),
            AgentInstallTarget(id: "gemini", title: "Gemini CLI", root: home.appendingPathComponent(".gemini/skills")),
            AgentInstallTarget(id: "opencode", title: "OpenCode", root: home.appendingPathComponent(".config/opencode/skills")),
            AgentInstallTarget(id: "pi", title: "Pi", root: home.appendingPathComponent(".pi/agent/skills"))
        ]
    }
}

public struct SkillTargetStatus: Identifiable {
    public let id: String
    public let target: AgentInstallTarget
    public let skillName: String
    public let status: SkillInstallStatus

    public var title: String { "\(target.title) · \(skillName)" }
}

public struct SkillReleaseNotice {
    public let version: String
    public let changelog: String
    public let publishedAt: Date?
}

public struct AppReleaseNotice {
    public let version: String
    public let changelog: String
    public let downloadURL: URL?
}

private final class RejectRepositoryRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

public final class SkillRepositoryClient {
    private let baseURL = URL(string: "https://raw.githubusercontent.com/bosinc/pear-ops-skills/main/")!
    private let session: URLSession

    public init(session: URLSession? = nil) {
        self.session = session ?? URLSession(configuration: .ephemeral, delegate: RejectRepositoryRedirects(), delegateQueue: nil)
    }

    public func downloadSkillRelease() async throws -> (SkillBundle, SkillReleaseNotice) {
        let manifestData = try await get(path: "skills-version.json")
        let manifest = try JSONDecoder().decode(SkillManifest.self, from: manifestData)
        var files: [String: Data] = [:]
        for skill in manifest.skills {
            for file in skill.files {
                files["\(skill.name)/\(file.path)"] = try await get(path: "\(skill.name)/\(file.path)")
            }
        }
        let bundle = try SkillBundle(manifest: manifest, files: files)
        let changelog = String(data: (try? await get(path: "SKILLS-CHANGELOG.md")) ?? Data(), encoding: .utf8) ?? ""
        return (bundle, SkillReleaseNotice(version: manifest.version, changelog: changelog, publishedAt: nil))
    }

    public func downloadAppRelease() async throws -> AppReleaseNotice {
        let data = try await get(path: "app-version.json")
        let metadata = try JSONDecoder().decode(RemoteAppVersion.self, from: data)
        let changelog = String(data: (try? await get(path: "APP-CHANGELOG.md")) ?? Data(), encoding: .utf8) ?? ""
        return AppReleaseNotice(version: metadata.version, changelog: changelog, downloadURL: metadata.downloadURL.flatMap(URL.init(string:)))
    }

    private func get(path: String) async throws -> Data {
        guard let url = URL(string: path, relativeTo: baseURL), url.host == baseURL.host,
              url.scheme == "https", url.path.hasPrefix(baseURL.path) else { throw SkillUpdateError.network }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw SkillUpdateError.network
        }
        return data
    }
}

private struct RemoteAppVersion: Codable {
    let version: String
    let downloadURL: String?
}

@MainActor
final class SkillsViewModel: ObservableObject {
    @Published var targets = AgentInstallTarget.standard()
    @Published var selectedSkill = "pear-ops-help"
    @Published private(set) var manifest: SkillManifest?
    @Published private(set) var skillNotice: SkillReleaseNotice?
    @Published private(set) var appNotice: AppReleaseNotice?
    @Published private(set) var remoteAppVersion: String?
    @Published private(set) var remoteSkillVersion: String?
    @Published private(set) var statuses: [SkillTargetStatus] = []
    @Published var isBusy = false
    @Published var errorMessage: String?

    private let repository: SkillRepositoryClient
    private let installer = SkillInstaller()
    private let managedRoot: URL
    private let stateURL: URL
    private var bundle: SkillBundle?

    var availableTargets: [AgentInstallTarget] {
        targets.filter(\.exists)
    }

    init(repository: SkillRepositoryClient = SkillRepositoryClient()) {
        self.repository = repository
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PearOpsCredentialManager", isDirectory: true)
        self.stateURL = support.appendingPathComponent("release-state.json")
        self.managedRoot = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".pear-ops-assitant/skills", isDirectory: true)
    }

    var currentAppVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.1.0"
    }

    func refresh() async {
        isBusy = true
        defer { isBusy = false }
        do {
            let downloaded = try await repository.downloadSkillRelease()
            bundle = downloaded.0
            manifest = downloaded.0.manifest
            remoteSkillVersion = downloaded.1.version
            let state = loadState()
            skillNotice = state.skillsVersion == downloaded.1.version ? nil : downloaded.1
            if let app = try? await repository.downloadAppRelease() {
                remoteAppVersion = app.version
                self.appNotice = isNewer(app.version, than: currentAppVersion) ? app : nil
            } else {
                remoteAppVersion = nil
                self.appNotice = nil
            }
            try reloadStatuses()
        } catch {
            errorMessage = "无法检查远程更新，请检查网络后重试。"
        }
    }

    func updateSelected() async {
        guard let bundle, let skill = bundle.manifest.skills.first(where: { $0.name == selectedSkill }) else { return }
        await update(bundle: bundle, skill: skill)
    }

    func updateAll() async {
        guard let bundle else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let selectedTargets = targets.filter(\.exists)
            guard !selectedTargets.isEmpty else {
                errorMessage = "没有找到可更新的 Agent Skill 目录。"
                return
            }
            for skill in bundle.manifest.skills {
                let skillBundle = try singleSkillBundle(skill, from: bundle)
                try installInManagedStore(skillBundle)
                for target in selectedTargets {
                    try installer.install(skillBundle, in: target.root)
                }
            }
            saveState(skillsVersion: bundle.manifest.version)
            skillNotice = nil
            try reloadStatuses()
        } catch {
            errorMessage = error.localizedDescription
            try? reloadStatuses()
        }
    }

    func update(target: AgentInstallTarget, skillName: String) async {
        guard let bundle, let skill = bundle.manifest.skills.first(where: { $0.name == skillName }) else { return }
        await update(bundle: bundle, skill: skill, only: target)
    }

    func addTarget(title: String, path: String) {
        let expanded = NSString(string: path).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded, isDirectory: true)
        let id = "custom-\(UUID().uuidString)"
        targets.append(AgentInstallTarget(id: id, title: title.isEmpty ? url.lastPathComponent : title, root: url))
    }

    private func update(bundle: SkillBundle, skill: PublishedSkill, only target: AgentInstallTarget? = nil) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let selectedTargets = target.map { [$0] } ?? targets.filter(\.exists)
            guard !selectedTargets.isEmpty else {
                errorMessage = "没有找到可更新的 Agent Skill 目录。"
                return
            }
            let skillBundle = try singleSkillBundle(skill, from: bundle)
            try installInManagedStore(skillBundle)
            for target in selectedTargets {
                try installer.install(skillBundle, in: target.root)
            }
            saveState(skillsVersion: bundle.manifest.version)
            skillNotice = nil
            try reloadStatuses()
        } catch {
            errorMessage = error.localizedDescription
            try? reloadStatuses()
        }
    }

    private func installInManagedStore(_ bundle: SkillBundle) throws {
        let privateRoot = managedRoot.deletingLastPathComponent()
        try rejectSymlink(privateRoot)
        try rejectSymlink(managedRoot)
        try FileManager.default.createDirectory(at: managedRoot, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: privateRoot.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: managedRoot.path)
        try installer.install(bundle, in: managedRoot)
    }

    private func rejectSymlink(_ url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path),
           (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            throw SkillUpdateError.symlinkDestination
        }
    }

    private func singleSkillBundle(_ skill: PublishedSkill, from bundle: SkillBundle) throws -> SkillBundle {
        let files = Dictionary(uniqueKeysWithValues: skill.files.map { ("\(skill.name)/\($0.path)", bundle.files["\(skill.name)/\($0.path)"]!) })
        return try SkillBundle(manifest: SkillManifest(version: bundle.manifest.version, skills: [skill]), files: files)
    }

    private func reloadStatuses() throws {
        guard let manifest else { return }
        var result: [SkillTargetStatus] = []
        for target in targets {
            for skill in manifest.skills {
                let latest = SkillManifest(version: manifest.version, skills: [skill])
                let status = (try? installer.status(in: target.root, latest: latest)) ?? .conflict(nil)
                result.append(SkillTargetStatus(id: "\(target.id)-\(skill.name)", target: target, skillName: skill.name, status: status))
            }
        }
        statuses = result
    }

    private struct ReleaseState: Codable {
        var skillsVersion: String?
        var appVersion: String?
    }

    private func loadState() -> ReleaseState {
        guard let data = try? Data(contentsOf: stateURL), let state = try? JSONDecoder().decode(ReleaseState.self, from: data) else {
            return ReleaseState(skillsVersion: nil, appVersion: nil)
        }
        return state
    }

    private func saveState(skillsVersion: String? = nil, appVersion: String? = nil) {
        var state = loadState()
        if let skillsVersion { state.skillsVersion = skillsVersion }
        if let appVersion { state.appVersion = appVersion }
        do {
            let directory = stateURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
        } catch {
            // A missing local notice receipt must not block a validated Skill update.
        }
    }

    private func isNewer(_ remote: String, than local: String) -> Bool {
        func parts(_ value: String) -> [Int]? {
            let numbers = value.split(separator: ".").prefix(3).compactMap { Int($0) }
            return numbers.count == 3 ? numbers : nil
        }
        guard let remote = parts(remote), let local = parts(local) else { return remote != local }
        return remote.lexicographicallyPrecedes(local) == false && remote != local
    }
}
