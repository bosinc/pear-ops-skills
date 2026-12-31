import Combine
import Foundation
import OSLog

private let appLogger = Logger(subsystem: "com.pear.ops.credential-manager", category: "app")

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var profiles: [CredentialProfile] = []
    @Published private(set) var activeProfileID: UUID?
    @Published var errorMessage: String?
    @Published var isBusy = false
    @Published var showingNewCredential = false

    private let manager = CredentialManager()
    private let runtime = RuntimeServer()

    init() {
        reload()
        do {
            try runtime.start { [manager] request in
                do {
                    let response = try await manager.request(request)
                    return RuntimeResponse(
                        ok: response.status >= 200 && response.status < 300,
                        status: response.status,
                        data: Self.redact(response.data),
                        error: response.status >= 200 && response.status < 300 ? nil : Self.safeAPIError(response)
                    )
                } catch {
                    return RuntimeResponse(ok: false, status: 401, data: nil, error: Self.safeError(error))
                }
            }
        } catch {
            errorMessage = "本地安全服务无法启动：\(error.localizedDescription)"
        }
    }

    deinit { runtime.stop() }

    func reload() {
        do {
            profiles = try manager.profiles()
            activeProfileID = try manager.activeProfileID()
        } catch {
            errorMessage = "无法读取加密凭据：\(error.localizedDescription)"
        }
    }

    func createCredential(
        displayName: String,
        provider: CredentialProvider,
        environment: AppEnvironment,
        email: String,
        password: String
    ) async {
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            _ = try await manager.createProfile(
                displayName: displayName,
                provider: provider,
                environment: environment,
                email: email,
                password: password
            )
            reload()
            showingNewCredential = false
        } catch {
            appLogger.error("Credential save failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = Self.safeError(error)
        }
    }

    func activate(_ id: UUID) {
        do {
            try manager.setActiveProfile(id: id)
            reload()
        } catch { errorMessage = Self.safeError(error) }
    }

    func delete(_ id: UUID) {
        do {
            try manager.deleteProfile(id: id)
            reload()
        } catch { errorMessage = Self.safeError(error) }
    }

    static func safeError(_ error: Error) -> String {
        if let auth = error as? AuthenticationError, let message = auth.errorDescription { return message }
        if let localized = error as? LocalizedError, let message = localized.errorDescription, !message.isEmpty {
            return "保存失败：\(message)"
        }
        return "操作未完成，请检查网络、账号密码或重新登录。"
    }

    static func safeAPIError(_ response: APIResponse) -> String {
        if response.status == 401 { return "LOGIN_REQUIRED" }
        if response.status == 403 { return "PERMISSION_DENIED" }
        return "API_REQUEST_FAILED"
    }

    static func redact(_ value: JSONValue?) -> JSONValue? {
        guard let value else { return nil }
        switch value {
        case .object(let object):
            let hidden = Set([
                "token", "accesstoken", "refreshtoken", "password", "authorization", "ciphertext",
                "secret", "apikey", "privatekey", "cookie", "setcookie", "jwt", "session"
            ])
            var safe: [String: JSONValue] = [:]
            for (key, value) in object {
                let normalizedKey = key.lowercased().filter { $0.isLetter || $0.isNumber }
                guard !hidden.contains(normalizedKey), !normalizedKey.contains("token"),
                      !normalizedKey.contains("password"), !normalizedKey.contains("secret"),
                      !normalizedKey.contains("cookie"), !normalizedKey.contains("authorization"),
                      !normalizedKey.contains("apikey"), !normalizedKey.contains("privatekey") else { continue }
                if let value = redact(value) { safe[key] = value }
            }
            return .object(safe)
        case .array(let values): return .array(values.compactMap(redact))
        default: return value
        }
    }
}
