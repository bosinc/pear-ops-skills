import CryptoKit
import Foundation
import Security

final class SecureStore {
    enum StoreError: LocalizedError {
        case keychainUnavailable
        case malformedEnvelope
        case authenticationFailed
        case invalidData

        var errorDescription: String? {
            switch self {
            case .keychainUnavailable: return "Secure Keychain storage is unavailable."
            case .malformedEnvelope: return "Encrypted Pear Ops data is malformed."
            case .authenticationFailed: return "Encrypted Pear Ops data could not be authenticated."
            case .invalidData: return "Encrypted Pear Ops data is invalid."
            }
        }
    }

    private let fileManager = FileManager.default
    private let service = "pear-ops-assitant.release.encryption-key"
    private let account = NSUserName()
    private var cachedEncryptionKey: SymmetricKey?

    var directory: URL {
        fileManager.homeDirectoryForCurrentUser.appendingPathComponent(".pear-ops-assitant", isDirectory: true)
    }

    private var databaseURL: URL { directory.appendingPathComponent("profiles.enc") }
    private var activeURL: URL { directory.appendingPathComponent("active.enc") }
    private var legacyCredentialsURL: URL { directory.appendingPathComponent("credentials.enc") }
    private var legacySessionURL: URL { directory.appendingPathComponent("session.enc") }
    private var legacyAccessCheckURL: URL { directory.appendingPathComponent("access-check.enc") }
    private var legacyAuthorizationURL: URL { directory.appendingPathComponent("write-authorization.enc") }
    private var legacyPendingURL: URL { directory.appendingPathComponent("pending-plan.enc") }

    func loadDatabase() throws -> CredentialDatabase {
        try load(CredentialDatabase.self, from: databaseURL) ?? CredentialDatabase(credentials: [])
    }

    func saveDatabase(_ database: CredentialDatabase) throws {
        try save(database, to: databaseURL)
    }

    func loadActiveMarker() throws -> ActiveCredentialMarker {
        try load(ActiveCredentialMarker.self, from: activeURL)
            ?? ActiveCredentialMarker(credentialID: nil, changedAt: .now)
    }

    func saveActiveMarker(_ marker: ActiveCredentialMarker) throws {
        try save(marker, to: activeURL)
    }

    func syncLegacyRuntime(active: StoredCredential?, wirePassword: String?) throws {
        invalidateLegacyWorkflowState()
        guard let active, let session = active.profile.session else {
            try? fileManager.removeItem(at: legacyCredentialsURL)
            try? fileManager.removeItem(at: legacySessionURL)
            return
        }
        var credentialValue: [String: JSONValue] = [
            "environment": .string(active.profile.environment.rawValue),
            "account": .string(active.profile.email),
            "provider": .string(active.profile.provider.rawValue)
        ]
        if active.profile.provider == .katanaWeb, let wirePassword {
            credentialValue["wirePassword"] = .string(wirePassword)
        }
        try saveLegacy(.object(credentialValue), to: legacyCredentialsURL)
        var sessionValue: [String: JSONValue] = [
            "environment": .string(active.profile.environment.rawValue),
            "account": .string(active.profile.email),
            "provider": .string(active.profile.provider.rawValue),
            "accessToken": .string(session.accessToken),
            "accessTokenExpiresAt": .number(session.expiresAt.timeIntervalSince1970 * 1000)
        ]
        if let refreshToken = session.refreshToken { sessionValue["refreshToken"] = .string(refreshToken) }
        try saveLegacy(.object(sessionValue), to: legacySessionURL)
    }

    func invalidateLegacyWorkflowState() {
        for url in [legacyAccessCheckURL, legacyAuthorizationURL, legacyPendingURL] {
            try? fileManager.removeItem(at: url)
            try? fileManager.removeItem(atPath: "\(url.path).lock")
        }
    }

    func removeLegacyRuntimeFiles() {
        invalidateLegacyWorkflowState()
        try? fileManager.removeItem(at: legacyCredentialsURL)
        try? fileManager.removeItem(at: legacySessionURL)
    }


    private func saveLegacy(_ value: JSONValue, to url: URL) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let clear = try JSONEncoder().encode(value)
        let box = try AES.GCM.seal(clear, using: try encryptionKey())
        let envelope = EncryptedEnvelope(
            version: 1,
            algorithm: "aes-256-gcm",
            nonce: box.nonce.withUnsafeBytes { Data($0) }.base64EncodedString(),
            ciphertext: box.ciphertext.base64EncodedString(),
            tag: box.tag.base64EncodedString()
        )
        let data = try JSONEncoder().encode(envelope)
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        try data.write(to: temporary, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        if fileManager.fileExists(atPath: url.path) {
            _ = try fileManager.replaceItemAt(url, withItemAt: temporary)
        } else {
            try fileManager.moveItem(at: temporary, to: url)
        }
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func load<T: Decodable>(_ type: T.Type, from url: URL) throws -> T? {
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        do {
            return try JSONDecoder().decode(type, from: Data(contentsOf: url))
        } catch {
            throw StoreError.invalidData
        }
    }

    private func save<T: Encodable>(_ value: T, to url: URL) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let data = try JSONEncoder().encode(value)
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        try data.write(to: temporary, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
            try fileManager.moveItem(at: temporary, to: url)
        } else {
            try fileManager.moveItem(at: temporary, to: url)
        }
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func encryptionKey() throws -> SymmetricKey {
        if let cachedEncryptionKey { return cachedEncryptionKey }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data,
           let keyData = Data(base64Encoded: data) ?? (data.count == 32 ? data : nil) {
            let key = SymmetricKey(data: keyData)
            cachedEncryptionKey = key
            return key
        }
        guard status == errSecItemNotFound else { throw StoreError.keychainUnavailable }
        let key = SymmetricKey(size: .bits256)
        let keyData = key.withUnsafeBytes { Data($0) }.base64EncodedData()
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: keyData,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        guard SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess else {
            throw StoreError.keychainUnavailable
        }
        cachedEncryptionKey = key
        return key
    }
}

private struct EncryptedEnvelope: Codable {
    let version: Int
    let algorithm: String
    let nonce: String
    let ciphertext: String
    let tag: String
}

struct CredentialPasswordStore {
    private let service = "pear-ops-assitant.profile-password"

    func save(_ password: String, for account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(password.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let lookup: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account
            ]
            let updateStatus = SecItemUpdate(lookup as CFDictionary, [kSecValueData as String: Data(password.utf8)] as CFDictionary)
            guard updateStatus == errSecSuccess else { throw SecureStore.StoreError.keychainUnavailable }
        } else if status != errSecSuccess {
            throw SecureStore.StoreError.keychainUnavailable
        }
    }

    func load(account: String) throws -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let password = String(data: data, encoding: .utf8),
              !password.isEmpty else {
            throw SecureStore.StoreError.keychainUnavailable
        }
        return password
    }

    func remove(account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecureStore.StoreError.keychainUnavailable
        }
    }
}
