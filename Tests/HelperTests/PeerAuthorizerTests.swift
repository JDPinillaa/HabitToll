import Darwin
import XCTest
@testable import HelperCore

final class PeerAuthorizerTests: XCTestCase {
    func testAllowsConfiguredUIDAndRootAndRejectsOthers() {
        let authorizer = AllowedUIDPeerAuthorizer(allowedUID: 501, allowRoot: true)

        XCTAssertTrue(authorizer.isAuthorized(PeerCredentials(uid: 501, gid: 20)))
        XCTAssertTrue(authorizer.isAuthorized(PeerCredentials(uid: 0, gid: 0)))
        XCTAssertFalse(authorizer.isAuthorized(PeerCredentials(uid: 502, gid: 20)))
        XCTAssertFalse(authorizer.isAuthorized(PeerCredentials(uid: 99, gid: 99)))
    }

    func testCanDisallowRootExplicitly() {
        let authorizer = AllowedUIDPeerAuthorizer(allowedUID: 501, allowRoot: false)

        XCTAssertTrue(authorizer.isAuthorized(PeerCredentials(uid: 501, gid: 20)))
        XCTAssertFalse(authorizer.isAuthorized(PeerCredentials(uid: 0, gid: 0)))
    }
}
