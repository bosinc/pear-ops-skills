import Foundation
import Security
import CommonCrypto
import OSLog

private let authLogger = Logger(subsystem: "com.pear.ops.credential-manager", category: "auth")

struct APIResponse {
    let status: Int
    let data: JSONValue?
}

private let noRedirectSession: URLSession = {
    URLSession(configuration: .ephemeral, delegate: RejectRedirects(), delegateQueue: nil)
}()

private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // Never forward credentials or bearer tokens to a redirected origin.
        completionHandler(nil)
    }
}

enum AuthenticationError: LocalizedError {
    case invalidEmail
    case invalidResponse
    case rejected(String)
    case sessionExpired
    case unsupportedRoute
    case confirmationRequired
    case noActiveCredential
    case productionActivityUnsupported

    var errorDescription: String? {
        switch self {
        case .invalidEmail: return "A valid work email is required."
        case .invalidResponse: return "The authentication response was invalid."
        case .rejected(let message): return message
        case .sessionExpired: return "LOGIN_REQUIRED"
        case .unsupportedRoute: return "This local runtime route is not allowed."
        case .confirmationRequired: return "CONFIRMATION_REQUIRED"
        case .noActiveCredential: return "No active credential is configured."
        case .productionActivityUnsupported:
            return "Production attendee activity is not configured; no activity request was sent."
        }
    }
}

final class KatanaWebAuthClient {
    private let baseURL: URL
    private let webOrigin: String
    private let publicKeyBase64 = "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAzsI6G8+T++RJ+4sg7L3Vo0V6xED4UfK9QgaqwYJQXCFcmcn/Gpp0EcsTq3VX9JQmxz2fFnSzkfslDIz8BK23CzALIa7TW+n/7BSvpIyCjRc4NnpTz2UIe5AhNxLyE7d7rvzC8t8ttBcgMSMPLPW7xTImWq8XDTabar4KqLh75nmR+LZU9fmUZZq9+x9He8pqUJpfxOQxstmksPPm1+BlH7LTm6mHcvsk57VZ2KheLIRF/bsQb6iancRWt88NDRAnQY9wi67ZYj0aC+W0C8Z2O5frBO8BpIM0gcoGaiFRa7+6uoV6XlG8sTml4KL/6N1NfjI+6l2i3bHewUlP4i6niQIDAQAB"

    init(baseURL: URL, webOrigin: String? = nil) {
        self.baseURL = baseURL
        self.webOrigin = webOrigin ?? (baseURL.host == "katana-api.1m.app" ? "https://pear.us" : "https://release.pear.us")
    }

    func login(email: String, password: String) async throws -> SessionTokens {
        let account = normalizedEmail(email)
        guard account.contains("@") else { throw AuthenticationError.invalidEmail }
        authLogger.info("Web sign-in started for account domain \(account.split(separator: "@").last.map(String.init) ?? "unknown", privacy: .public)")
        let nonceResponse = try await request(method: "POST", path: "/auth/password-nonce")
        authLogger.info("Password nonce response status: \(nonceResponse.status, privacy: .public)")
        let nonceValue = nonceResponse.data?.objectValue?["data"]?.objectValue?["nonce"]
            ?? nonceResponse.data?.objectValue?["nonce"]
        guard nonceResponse.status >= 200, nonceResponse.status < 300,
              let nonce = nonceValue?.stringValue,
              nonce.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil else {
            throw AuthenticationError.invalidResponse
        }
        let encryptedPassword = try encryptWirePassword(Self.mixedCaseMD5(password) + nonce)
        let response = try await request(
            method: "POST",
            path: "/auth/sign-in",
            body: .object([
                "email": .string(account),
                "password": .string(encryptedPassword),
                "subdomainVanityUrl": .string("")
            ])
        )
        let responseObject = response.data?.objectValue
        let responseCode = responseObject?["code"]?.stringValue ?? responseObject?["code"].flatMap { value -> String? in
            if case .number(let number) = value { return String(Int(number)) }
            return nil
        } ?? "unknown"
        let responseMessage = responseObject?["message"]?.stringValue ?? "unknown"
        authLogger.info("Web sign-in response status: \(response.status, privacy: .public), code: \(responseCode, privacy: .public), message: \(responseMessage, privacy: .public)")
        return try parseWebSession(response)
    }

    func refresh(_ session: SessionTokens) async throws -> SessionTokens {
        guard let refreshToken = session.refreshToken else { throw AuthenticationError.sessionExpired }
        let response = try await request(
            method: "GET",
            path: "/auth/refreshToken",
            token: refreshToken
        )
        guard response.status >= 200, response.status < 300 else {
            throw AuthenticationError.sessionExpired
        }
        let value = response.data?.stringValue
            ?? response.data?.objectValue?["token"]?.stringValue
            ?? response.data?.objectValue?["accessToken"]?.stringValue
        guard let value, let expiry = TokenExpiry.expiry(of: value) else {
            throw AuthenticationError.sessionExpired
        }
        return SessionTokens(accessToken: value, refreshToken: refreshToken, expiresAt: expiry)
    }

    func request(method: String, path: String, token: String? = nil, body: JSONValue? = nil) async throws -> APIResponse {
        guard let url = URL(string: path, relativeTo: baseURL),
              url.scheme == baseURL.scheme,
              url.host == baseURL.host,
              url.port == baseURL.port,
              url.user == nil,
              url.password == nil else {
            throw AuthenticationError.unsupportedRoute
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("client", forHTTPHeaderField: "From")
        request.setValue("Asia/Shanghai", forHTTPHeaderField: "Timezone")
        request.setValue(webOrigin, forHTTPHeaderField: "Origin")
        request.setValue("\(webOrigin)/", forHTTPHeaderField: "Referer")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let (data, response) = try await noRedirectSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AuthenticationError.invalidResponse }
        let decoded = try? JSONDecoder().decode(JSONValue.self, from: data)
        return APIResponse(status: http.statusCode, data: decoded)
    }

    private func parseWebSession(_ response: APIResponse) throws -> SessionTokens {
        let serverMessage = response.data?.objectValue?["message"]?.stringValue
            ?? response.data?.objectValue?["error"]?.stringValue
        guard response.status >= 200, response.status < 300,
              let envelope = response.data?.objectValue else {
            if response.status == 401 { throw AuthenticationError.rejected("登录状态无效，请重新登录。") }
            if response.status == 403 { throw AuthenticationError.rejected("账号或密码错误，请确认使用的是 Katana Web 账号。") }
            throw AuthenticationError.rejected(serverMessage ?? "Sign-in failed; no session was saved.")
        }
        let data = envelope["data"]?.objectValue ?? envelope
        guard let token = (data["token"] ?? data["accessToken"])?.stringValue,
              !token.isEmpty else {
            throw AuthenticationError.rejected(serverMessage ?? "Sign-in failed; no session was saved.")
        }
        let expiry = TokenExpiry.expiry(of: token) ?? .distantFuture
        return SessionTokens(
            accessToken: token,
            refreshToken: (data["refreshToken"] ?? data["refresh_token"])?.stringValue,
            expiresAt: expiry
        )
    }

    static func mixedCaseMD5(_ password: String) -> String {
        let input = Data(password.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        input.withUnsafeBytes { bytes in
            _ = CC_MD5(bytes.baseAddress, CC_LONG(input.count), &digest)
        }
        return digest.enumerated().map { index, byte in
            let character = String(format: "%02x", byte)
            return index % 2 == 0 ? character : character.uppercased()
        }.joined()
    }

    private func encryptWirePassword(_ value: String) throws -> String {
        guard let keyData = Data(base64Encoded: publicKeyBase64),
              let key = SecKeyCreateWithData(
                keyData as CFData,
                [kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                 kSecAttrKeyClass as String: kSecAttrKeyClassPublic] as CFDictionary,
                nil
              ) else { throw AuthenticationError.invalidResponse }
        var error: Unmanaged<CFError>?
        guard let encrypted = SecKeyCreateEncryptedData(
            key,
            .rsaEncryptionOAEPSHA256,
            Data(value.utf8) as CFData,
            &error
        ) as Data? else { throw AuthenticationError.invalidResponse }
        return encrypted.base64EncodedString()
    }

    private func normalizedEmail(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

final class KatanaAdminAuthClient {
    private let baseURL: URL

    init(baseURL: URL) { self.baseURL = baseURL }

    func login(email: String, password: String) async throws -> SessionTokens {
        let account = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard account.contains("@"), !password.isEmpty else { throw AuthenticationError.invalidEmail }
        var request = URLRequest(url: baseURL.appendingPathComponent("auth/login"))
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(JSONValue.object([
            "email": .string(account),
            "password": .string(password)
        ]))
        let (data, response) = try await noRedirectSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AuthenticationError.invalidResponse }
        let decoded = try? JSONDecoder().decode(JSONValue.self, from: data)
        let serverMessage = decoded?.objectValue?["message"]?.stringValue
            ?? decoded?.objectValue?["error"]?.stringValue
        guard http.statusCode >= 200, http.statusCode < 300,
              let json = decoded,
              let envelope = json.objectValue,
              let token = (envelope["data"]?.objectValue?["token"]
                ?? envelope["data"]?.objectValue?["accessToken"]
                ?? envelope["token"]
                ?? envelope["accessToken"])?.stringValue,
              !token.isEmpty else {
            throw AuthenticationError.rejected(serverMessage ?? "Admin sign-in failed; no session was saved.")
        }
        let expiry = TokenExpiry.expiry(of: token) ?? .distantFuture
        return SessionTokens(accessToken: token, refreshToken: nil, expiresAt: expiry)
    }

    func request(method: String, path: String, token: String, body: JSONValue? = nil) async throws -> APIResponse {
        guard let url = URL(string: path, relativeTo: baseURL),
              url.scheme == baseURL.scheme,
              url.host == baseURL.host,
              url.port == baseURL.port,
              url.user == nil,
              url.password == nil else {
            throw AuthenticationError.unsupportedRoute
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let (data, response) = try await noRedirectSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AuthenticationError.invalidResponse }
        return APIResponse(status: http.statusCode, data: try? JSONDecoder().decode(JSONValue.self, from: data))
    }
}

enum TokenExpiry {
    static func expiry(of token: String) -> Date? {
        let pieces = token.split(separator: ".")
        guard pieces.count == 3 else { return nil }
        var encoded = String(pieces[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while encoded.count % 4 != 0 { encoded.append("=") }
        guard let data = Data(base64Encoded: encoded),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = object["exp"] as? NSNumber else { return nil }
        return Date(timeIntervalSince1970: exp.doubleValue)
    }
}
