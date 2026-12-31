import Foundation

public enum CredentialProvider: String, Codable, CaseIterable, Identifiable {
    case katanaWeb = "katana-web"
    case katanaAdmin = "katana-admin"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .katanaWeb: return "Katana Web"
        case .katanaAdmin: return "Katana Admin"
        }
    }
}

public enum AppEnvironment: String, Codable, CaseIterable, Identifiable {
    case release
    case production

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .release: return "Release"
        case .production: return "Production"
        }
    }

    /// These are fixed HTTPS origins, not user-editable endpoints.
    public var apiBaseURL: URL {
        switch self {
        case .release: return URL(string: "https://release.katana-api.1m.app")!
        case .production: return URL(string: "https://katana-api.1m.app")!
        }
    }

    public var adminBaseURL: URL {
        switch self {
        case .release: return URL(string: "https://release.admin.katana-api.1m.app")!
        case .production: return URL(string: "https://admin.katana-api.1m.app")!
        }
    }

    public var webOrigin: String {
        switch self {
        case .release: return "https://release.pear.us"
        case .production: return "https://pear.us"
        }
    }

    public var supportsAttendeeActivity: Bool {
        self == .release
    }
}

public struct SessionTokens: Codable, Equatable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date

    public init(accessToken: String, refreshToken: String?, expiresAt: Date) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }

    public var isUsable: Bool {
        expiresAt.timeIntervalSinceNow > 30
    }
}

public struct CredentialProfile: Codable, Identifiable, Equatable {
    public let id: UUID
    public var displayName: String
    public let provider: CredentialProvider
    public let environment: AppEnvironment
    public let email: String
    public let createdAt: Date
    public var updatedAt: Date
    public var lastValidatedAt: Date?
    public var session: SessionTokens?

    public init(
        id: UUID = UUID(),
        displayName: String,
        provider: CredentialProvider,
        environment: AppEnvironment,
        email: String,
        createdAt: Date = .now,
        updatedAt: Date = .now,
        lastValidatedAt: Date? = nil,
        session: SessionTokens? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.provider = provider
        self.environment = environment
        self.email = email
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastValidatedAt = lastValidatedAt
        self.session = session
    }

    public var sessionState: String {
        guard let session else { return "Not signed in" }
        return session.isUsable ? "Signed in" : "Sign-in required"
    }
}

struct StoredCredential: Codable {
    var profile: CredentialProfile
    var passwordKeychainAccount: String
}

struct CredentialDatabase: Codable {
    var credentials: [StoredCredential]
}

struct ActiveCredentialMarker: Codable {
    var credentialID: UUID?
    var changedAt: Date
}

struct RuntimeRequest: Codable {
    var method: String
    var path: String
    var body: JSONValue?
    var confirmWrite: String?
}

public enum JSONValue: Codable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([String: JSONValue].self) { self = .object(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else { throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value") }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}

extension JSONValue {
    var objectValue: [String: JSONValue]? {
        guard case .object(let value) = self else { return nil }
        return value
    }

    var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }
}

struct RuntimeResponse: Codable {
    var ok: Bool
    var status: Int
    var data: JSONValue?
    var error: String?
}
