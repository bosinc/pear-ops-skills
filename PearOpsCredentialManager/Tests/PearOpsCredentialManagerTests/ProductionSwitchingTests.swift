import XCTest
@testable import PearOpsCredentialManager

final class ProductionSwitchingTests: XCTestCase {
    func testProductionUsesFixedNonReleaseOrigins() {
        XCTAssertEqual(AppEnvironment.production.apiBaseURL.absoluteString, "https://katana-api.1m.app")
        XCTAssertEqual(AppEnvironment.production.adminBaseURL.absoluteString, "https://admin.katana-api.1m.app")
        XCTAssertEqual(AppEnvironment.production.webOrigin, "https://pear.us")
        XCTAssertFalse(AppEnvironment.production.apiBaseURL.absoluteString.contains("release."))
    }

    func testReleaseRemainsTheDefaultAndSupportsTheExistingActivity() {
        XCTAssertEqual(AppEnvironment.allCases.first, .release)
        XCTAssertEqual(AppEnvironment.release.apiBaseURL.absoluteString, "https://release.katana-api.1m.app")
        XCTAssertTrue(AppEnvironment.release.supportsAttendeeActivity)
        XCTAssertFalse(AppEnvironment.production.supportsAttendeeActivity)
    }

    func testProfileEnvironmentRoundTripsWithoutChangingTheSelectedProfileIdentity() throws {
        let profile = CredentialProfile(
            id: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
            displayName: "Production Ops",
            provider: .katanaWeb,
            environment: .production,
            email: "ops@example.com"
        )

        let data = try JSONEncoder().encode(profile)
        let decoded = try JSONDecoder().decode(CredentialProfile.self, from: data)

        XCTAssertEqual(decoded.id, profile.id)
        XCTAssertEqual(decoded.environment, .production)
        XCTAssertEqual(decoded.email, profile.email)
    }
}
