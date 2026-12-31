import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { model.activeProfileID }, set: { value in
                if let value { model.activate(value) }
            })) {
                Section("Credentials") {
                    ForEach(model.profiles) { profile in
                        CredentialRow(profile: profile)
                            .tag(profile.id)
                            .contextMenu {
                                Button("Delete") { model.delete(profile.id) }
                            }
                    }
                    .onDelete { offsets in
                        for offset in offsets where model.profiles.indices.contains(offset) {
                            model.delete(model.profiles[offset].id)
                        }
                    }
                }
            }
            .navigationTitle("Pear Ops")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        model.showingNewCredential = true
                    } label: {
                        Label("Add credential", systemImage: "plus")
                    }
                }
            }
        } detail: {
            if let active = model.profiles.first(where: { $0.id == model.activeProfileID }) {
                CredentialDetailView(profile: active)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "person.crop.circle.badge.questionmark")
                        .font(.system(size: 42))
                        .foregroundStyle(.secondary)
                    Text("No active credential").font(.headline)
                    Text("Add a credential to enable Pear Ops Skills.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .sheet(isPresented: $model.showingNewCredential) {
            CredentialEditorView()
                .environmentObject(model)
        }
        .alert("Pear Ops", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

private struct CredentialRow: View {
    let profile: CredentialProfile

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(profile.displayName).fontWeight(.medium)
                Spacer()
                Text(profile.environment.title)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(profile.environment == .production ? .orange.opacity(0.18) : .blue.opacity(0.16))
                    .clipShape(Capsule())
                if profile.session?.isUsable == true {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
            Text("\(profile.provider.title) · \(profile.email)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(profile.sessionState)
                .font(.caption2)
                .foregroundStyle(profile.session?.isUsable == true ? .green : .orange)
        }
        .padding(.vertical, 3)
    }
}

private struct CredentialDetailView: View {
    let profile: CredentialProfile

    var body: some View {
        Form {
            Section("Selected credential") {
                LabeledContent("Name", value: profile.displayName)
                LabeledContent("Type", value: profile.provider.title)
                LabeledContent("Account", value: profile.email)
                LabeledContent("Environment", value: profile.environment.title)
                if profile.environment == .production {
                    Text("Production activity operations are disabled until a separately validated activity configuration is available.")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                LabeledContent("Session", value: profile.sessionState)
                if let expiry = profile.session?.expiresAt {
                    LabeledContent("Token expiry", value: expiry.formatted(date: .abbreviated, time: .shortened))
                }
            }
            Section {
                Text("Passwords, tokens and encrypted data are never shown here. They are stored only in the encrypted Pear Ops folder and the macOS Keychain protects the encryption key.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding()
        .navigationTitle(profile.displayName)
    }
}

struct CredentialEditorView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var displayName = ""
    @State private var provider: CredentialProvider = .katanaWeb
    @State private var environment: AppEnvironment = .release
    @State private var email = ""
    @State private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Add a credential").font(.title2).fontWeight(.semibold)
            Text("The password is used only to sign in over HTTPS. It is not printed, copied to the Skills, or shown after this window closes.")
                .foregroundStyle(.secondary)
            Form {
                TextField("Name (for example: Release Ops)", text: $displayName)
                Picker("Account type", selection: $provider) {
                    ForEach(CredentialProvider.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                Picker("Environment", selection: $environment) {
                    ForEach(AppEnvironment.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                if environment == .production {
                    Text("Production uses fixed HTTPS origins. Attendee activity checks and note changes remain disabled until Production activity configuration is validated.")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                TextField("Work email", text: $email)
                    .textContentType(.username)
                SecureField("Password", text: $password)
                    .textContentType(.password)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(model.isBusy ? "Signing in…" : "Sign in and save") {
                    let submittedPassword = password
                    password = ""
                    Task {
                        await model.createCredential(
                            displayName: displayName,
                            provider: provider,
                            environment: environment,
                            email: email,
                            password: submittedPassword
                        )
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.isBusy || email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
            }
        }
        .padding(28)
        .frame(width: 500)
        .alert("Pear Ops", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}
