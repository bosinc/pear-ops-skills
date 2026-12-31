import SwiftUI

struct SkillsView: View {
    @StateObject private var viewModel = SkillsViewModel()
    @State private var showUpdateConfirmation = false
    @State private var showAddTarget = false
    @State private var pendingUpdate: (() async -> Void)?
    @State private var selectedAgentID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Skills").font(.title2.weight(.semibold))
                    Text("Check and update the Skills used by your agents.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Check for updates") {
                    Task { await viewModel.refresh() }
                }
                .disabled(viewModel.isBusy)
                Button("Update all") {
                    pendingUpdate = { await viewModel.updateAll() }
                    showUpdateConfirmation = true
                }
                .disabled(viewModel.isBusy || viewModel.manifest == nil)
            }

            if let remoteAppVersion = viewModel.remoteAppVersion,
               let remoteSkillVersion = viewModel.remoteSkillVersion {
                GroupBox {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Version status").fontWeight(.semibold)
                            Text("App \(viewModel.currentAppVersion) · Skills \(remoteSkillVersion) · Remote app \(remoteAppVersion)")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if viewModel.currentAppVersion == remoteAppVersion {
                            Label("In sync", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        } else {
                            Label("Version mismatch", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }

            if let notice = viewModel.appNotice {
                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("A new Pear Ops app version \(notice.version) is available").fontWeight(.semibold)
                        Text(notice.changelog).font(.callout).lineLimit(4)
                        if let url = notice.downloadURL {
                            Link("Open update page", destination: url)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            if let notice = viewModel.skillNotice {
                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Skill release \(notice.version) is available").fontWeight(.semibold)
                        if !notice.changelog.isEmpty {
                            Text(notice.changelog).font(.callout).lineLimit(5)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            if viewModel.availableTargets.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "person.2.slash")
                        .font(.system(size: 30))
                        .foregroundStyle(.secondary)
                    Text("No agents found")
                        .font(.headline)
                    Text("Only agents with a local Skills folder are shown here.")
                        .foregroundStyle(.secondary)
                    Button("Add agent location") { showAddTarget = true }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TabView(selection: $selectedAgentID) {
                    ForEach(viewModel.availableTargets) { target in
                        List {
                            AgentTargetRow(
                                target: target,
                                statuses: viewModel.statuses.filter { $0.target.id == target.id }
                            ) { skill in
                                pendingUpdate = { await viewModel.update(target: target, skillName: skill) }
                                showUpdateConfirmation = true
                            }
                        }
                        .listStyle(.inset)
                        .tabItem { Label(target.title, systemImage: "person.crop.circle") }
                        .tag(Optional(target.id))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            HStack {
                Text("Runtime files and local cache files are preserved. Local edits are never overwritten automatically.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Add location") { showAddTarget = true }
            }
        }
        .padding(20)
        .task {
            await viewModel.refresh()
            selectFirstAvailableAgentIfNeeded()
        }
        .onChange(of: viewModel.availableTargets.map(\.id)) { _ in
            selectFirstAvailableAgentIfNeeded()
        }
        .alert("Confirm Skill update", isPresented: $showUpdateConfirmation) {
            Button("Cancel", role: .cancel) { pendingUpdate = nil }
            Button("Update") {
                let operation = pendingUpdate
                pendingUpdate = nil
                if let operation { Task { await operation() } }
            }
        } message: {
            Text("This writes Skill files to the selected agent folders. Continue only if this is the account and computer you intend to update.")
        }
        .sheet(isPresented: $showAddTarget) {
            AddTargetView { title, path in
                viewModel.addTarget(title: title, path: path)
                showAddTarget = false
            }
        }
        .alert("Skills", isPresented: Binding(get: { viewModel.errorMessage != nil }, set: { if !$0 { viewModel.errorMessage = nil } })) {
            Button("OK") { viewModel.errorMessage = nil }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
    }

    private func selectFirstAvailableAgentIfNeeded() {
        guard let firstID = viewModel.availableTargets.first?.id else {
            selectedAgentID = nil
            return
        }
        if selectedAgentID == nil || !viewModel.availableTargets.contains(where: { $0.id == selectedAgentID }) {
            selectedAgentID = firstID
        }
    }
}

private struct AgentTargetRow: View {
    let target: AgentInstallTarget
    let statuses: [SkillTargetStatus]
    let update: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(target.title).fontWeight(.medium)
                Spacer()
                Text(target.exists ? "Available" : "Not found")
                    .font(.caption)
                    .foregroundStyle(target.exists ? .green : .secondary)
            }
            Text(target.root.path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            ForEach(statuses) { item in
                HStack {
                    Text(item.skillName)
                    Spacer()
                    Text(statusText(item.status))
                        .font(.caption)
                        .foregroundStyle(statusColor(item.status))
                    if target.exists && !isCurrent(item.status) {
                        Button("Update") { update(item.skillName) }
                    }
                }
            }
        }
        .padding(.vertical, 5)
    }

    private func statusText(_ status: SkillInstallStatus) -> String {
        switch status {
        case .notInstalled: return "Not installed"
        case .current(let version): return "Current · \(version)"
        case .updateAvailable(let version): return "Update available · \(version)"
        case .conflict: return "Local changes — review"
        case .downgrade(let version): return "Newer local version · \(version)"
        }
    }

    private func statusColor(_ status: SkillInstallStatus) -> Color {
        switch status {
        case .current: return .green
        case .updateAvailable, .notInstalled: return .orange
        case .conflict, .downgrade: return .red
        }
    }

    private func isCurrent(_ status: SkillInstallStatus) -> Bool {
        if case .current = status { return true }
        return false
    }
}

private struct AddTargetView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var path = ""
    let save: (String, String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add agent Skill location").font(.title3.weight(.semibold))
            Text("Enter an absolute folder path. The app will only write inside this folder.")
                .foregroundStyle(.secondary)
            TextField("Agent name", text: $title)
            TextField("Folder path", text: $path)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Add") { save(title, path) }
                    .disabled(path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !path.hasPrefix("/"))
            }
        }
        .padding(24)
        .frame(width: 430)
    }
}
