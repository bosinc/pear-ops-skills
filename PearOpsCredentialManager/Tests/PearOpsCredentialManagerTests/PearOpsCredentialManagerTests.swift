import XCTest
@testable import PearOpsCredentialManager

final class PearOpsCredentialManagerTests: XCTestCase {
    func testTokenExpiryRejectsMalformedToken() {
        XCTAssertNil(TokenExpiry.expiry(of: "not-a-token"))
    }

    @MainActor
    func testRuntimeRedactionRemovesSecretsRecursively() {
        let value: JSONValue = .object([
            "email": .string("ops@example.com"),
            "access_token": .string("do-not-return"),
            "x-api-key": .string("do-not-return"),
            "nested": .object(["refresh-token": .string("do-not-return"), "ok": .bool(true)])
        ])
        let redacted = AppModel.redact(value)
        XCTAssertEqual(redacted?.objectValue?["email"]?.stringValue, "ops@example.com")
        XCTAssertNil(redacted?.objectValue?["token"])
        XCTAssertNil(redacted?.objectValue?["access_token"])
        XCTAssertNil(redacted?.objectValue?["x-api-key"])
        XCTAssertNil(redacted?.objectValue?["nested"]?.objectValue?["refresh-token"])
        XCTAssertEqual(redacted?.objectValue?["nested"]?.objectValue?["ok"], .bool(true))
    }
}
