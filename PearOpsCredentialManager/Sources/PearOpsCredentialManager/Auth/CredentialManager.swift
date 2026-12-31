import Foundation

final class CredentialManager {
    private let store: SecureStore
    private let passwordStore = CredentialPasswordStore()

    init(store: SecureStore = SecureStore()) {
        self.store = store
    }

    func profiles() throws -> [CredentialProfile] {
        try store.loadDatabase().credentials.map(\.profile).sorted { $0.createdAt < $1.createdAt }
    }

    func activeProfileID() throws -> UUID? {
        try store.loadActiveMarker().credentialID
    }

    func syncActiveProfile() throws {
        guard let id = try activeProfileID() else {
            store.removeLegacyRuntimeFiles()
            return
        }
        let database = try store.loadDatabase()
        guard let active = database.credentials.first(where: { $0.profile.id == id }) else {
            throw AuthenticationError.noActiveCredential
        }
        let password = try passwordStore.load(account: active.passwordKeychainAccount)
        try store.syncLegacyRuntime(
            active: active,
            wirePassword: active.profile.provider == .katanaWeb
                ? KatanaWebAuthClient.mixedCaseMD5(password)
                : nil
        )
    }

    func createProfile(
        displayName: String,
        provider: CredentialProvider,
        environment: AppEnvironment,
        email: String,
        password: String
    ) async throws -> CredentialProfile {
        let normalizedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let session: SessionTokens
        switch provider {
        case .katanaWeb:
            session = try await KatanaWebAuthClient(
                baseURL: environment.apiBaseURL,
                webOrigin: environment.webOrigin
            ).login(email: normalizedEmail, password: password)
        case .katanaAdmin:
            session = try await KatanaAdminAuthClient(baseURL: environment.adminBaseURL).login(email: normalizedEmail, password: password)
        }
        var profile = CredentialProfile(
            displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? normalizedEmail : displayName,
            provider: provider,
            environment: environment,
            email: normalizedEmail,
            lastValidatedAt: .now,
            session: session
        )
        let passwordAccount = "profile.\(profile.id.uuidString)"
        try passwordStore.save(password, for: passwordAccount)
        var database = try store.loadDatabase()
        let replaced = database.credentials.filter {
            $0.profile.email == normalizedEmail && $0.profile.provider == provider && $0.profile.environment == environment
        }
        for old in replaced { try? passwordStore.remove(account: old.passwordKeychainAccount) }
        database.credentials.removeAll {
            $0.profile.email == normalizedEmail && $0.profile.provider == provider && $0.profile.environment == environment
        }
        database.credentials.append(StoredCredential(profile: profile, passwordKeychainAccount: passwordAccount))
        do {
            try store.saveDatabase(database)
        } catch {
            try? passwordStore.remove(account: passwordAccount)
            throw error
        }
        try setActiveProfile(id: profile.id)
        profile.updatedAt = .now
        return profile
    }

    func deleteProfile(id: UUID) throws {
        var database = try store.loadDatabase()
        if let removed = database.credentials.first(where: { $0.profile.id == id }) {
            try? passwordStore.remove(account: removed.passwordKeychainAccount)
        }
        database.credentials.removeAll { $0.profile.id == id }
        try store.saveDatabase(database)
        if try activeProfileID() == id {
            try setActiveProfile(id: database.credentials.first?.profile.id)
        }
    }

    func setActiveProfile(id: UUID?) throws {
        let database = try store.loadDatabase()
        if let id, !database.credentials.contains(where: { $0.profile.id == id }) {
            throw AuthenticationError.noActiveCredential
        }
        if let id, let active = database.credentials.first(where: { $0.profile.id == id }) {
            let wirePassword: String?
            if active.profile.provider == .katanaWeb {
                let password = try passwordStore.load(account: active.passwordKeychainAccount)
                wirePassword = KatanaWebAuthClient.mixedCaseMD5(password)
            } else {
                wirePassword = nil
            }
            try store.syncLegacyRuntime(active: active, wirePassword: wirePassword)
        } else {
            store.removeLegacyRuntimeFiles()
        }
        // The marker is committed last so the selected profile and runtime environment
        // cannot diverge if secure-store synchronization fails.
        try store.saveActiveMarker(ActiveCredentialMarker(credentialID: id, changedAt: .now))
    }

    func request(_ request: RuntimeRequest) async throws -> APIResponse {
        guard request.path.hasPrefix("/"), !request.path.hasPrefix("//"), !request.path.contains("://") else {
            throw AuthenticationError.unsupportedRoute
        }
        let allowed = request.path == "/user/self"
            || request.path == "/product-event/attendees/list"
            || (request.path.hasPrefix("/product-event/") && request.path.hasSuffix("/attendees/note"))
        guard allowed else { throw AuthenticationError.unsupportedRoute }
        let method = request.method.uppercased()
        let isAttendeeRead = request.path == "/product-event/attendees/list" && method == "POST"
        let isUserRead = request.path == "/user/self" && method == "GET"
        let isNoteWrite = request.path.hasPrefix("/product-event/")
            && request.path.hasSuffix("/attendees/note")
            && method == "PUT"
        guard isAttendeeRead || isUserRead || isNoteWrite else {
            throw AuthenticationError.unsupportedRoute
        }
        if isNoteWrite {
            guard request.confirmWrite == "确认写入",
                  let body = request.body?.objectValue,
                  body["note"]?.stringValue != nil,
                  body["orderIds"] != nil || body["guestId"]?.stringValue != nil else {
                throw AuthenticationError.confirmationRequired
            }
        }
        var database = try store.loadDatabase()
        guard let activeID = try store.loadActiveMarker().credentialID,
              let index = database.credentials.firstIndex(where: { $0.profile.id == activeID }) else {
            throw AuthenticationError.noActiveCredential
        }
        var stored = database.credentials[index]
        if (isAttendeeRead || isNoteWrite) && !stored.profile.environment.supportsAttendeeActivity {
            throw AuthenticationError.productionActivityUnsupported
        }
        var session = stored.profile.session
        guard var validSession = session else { throw AuthenticationError.sessionExpired }
        if !validSession.isUsable {
            let password = try passwordStore.load(account: stored.passwordKeychainAccount)
            switch stored.profile.provider {
            case .katanaWeb:
                if let refreshToken = validSession.refreshToken {
                    do {
                        validSession = try await KatanaWebAuthClient(
                            baseURL: stored.profile.environment.apiBaseURL,
                            webOrigin: stored.profile.environment.webOrigin
                        ).refresh(
                            SessionTokens(accessToken: validSession.accessToken, refreshToken: refreshToken, expiresAt: validSession.expiresAt)
                        )
                    } catch {
                        validSession = try await KatanaWebAuthClient(
                            baseURL: stored.profile.environment.apiBaseURL,
                            webOrigin: stored.profile.environment.webOrigin
                        ).login(
                            email: stored.profile.email, password: password
                        )
                    }
                } else {
                    validSession = try await KatanaWebAuthClient(
                        baseURL: stored.profile.environment.apiBaseURL,
                        webOrigin: stored.profile.environment.webOrigin
                    ).login(
                        email: stored.profile.email, password: password
                    )
                }
            case .katanaAdmin:
                validSession = try await KatanaAdminAuthClient(baseURL: stored.profile.environment.adminBaseURL).login(
                    email: stored.profile.email, password: password
                )
            }
            stored.profile.session = validSession
            stored.profile.updatedAt = .now
            stored.profile.lastValidatedAt = .now
            database.credentials[index] = stored
            try store.saveDatabase(database)
            let currentPassword = try passwordStore.load(account: stored.passwordKeychainAccount)
            try store.syncLegacyRuntime(active: stored, wirePassword: KatanaWebAuthClient.mixedCaseMD5(currentPassword))
        }
        session = validSession
        let response: APIResponse
        switch stored.profile.provider {
        case .katanaWeb:
            response = try await KatanaWebAuthClient(
                baseURL: stored.profile.environment.apiBaseURL,
                webOrigin: stored.profile.environment.webOrigin
            ).request(
                method: method, path: request.path, token: session!.accessToken, body: request.body
            )
        case .katanaAdmin:
            response = try await KatanaAdminAuthClient(baseURL: stored.profile.environment.adminBaseURL).request(
                method: method, path: request.path, token: session!.accessToken, body: request.body
            )
        }
        if response.status == 401 {
            stored.profile.session = nil
            database.credentials[index] = stored
            try store.saveDatabase(database)
            store.removeLegacyRuntimeFiles()
            throw AuthenticationError.sessionExpired
        }
        return response
    }
}
