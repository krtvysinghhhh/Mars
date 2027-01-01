import XCTest
@testable import MarsCompanionCore

final class MarsCompanionCoreTests: XCTestCase {
    func testClientInitializesWithBaseURLAndOptionalToken() {
        let url = URL(string: "http://127.0.0.1:18420")!
        let client = MarsCompanionClient(baseURL: url, token: "test-token-12345678")
        XCTAssertEqual(client.baseURL, url)
        XCTAssertEqual(client.token, "test-token-12345678")
    }
}
