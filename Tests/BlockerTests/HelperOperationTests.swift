import Foundation
import XCTest
@testable import Blocker

final class HelperOperationTests: XCTestCase {
    func testRoundTripBlockAndUnblockOperations() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        let blockOp = HelperOperation.block(domains: ["instagram.com", "www.instagram.com"])
        let blockData = try encoder.encode(blockOp)
        XCTAssertEqual(try decoder.decode(HelperOperation.self, from: blockData), blockOp)

        let unblockOp = HelperOperation.unblock
        let unblockData = try encoder.encode(unblockOp)
        XCTAssertEqual(try decoder.decode(HelperOperation.self, from: unblockData), unblockOp)
    }

    func testDecodeRejectsUnknownActionArbitraryCommandAndInvalidDomains() {
        let decoder = JSONDecoder()
        let payloads = [
            #"{"action":"exec","command":"rm -rf /"}"#,
            #"{"action":"block","domains":[]}"#,
            #"{"action":"block","domains":["instagram.com\n127.0.0.1 evil.com"]}"#,
            #"{"action":"block","domains":["*.instagram.com"]}"#,
            #"{"action":"block"}"#
        ]

        for json in payloads {
            let data = Data(json.utf8)
            XCTAssertThrowsError(try decoder.decode(HelperOperation.self, from: data), "Should reject: \(json)")
        }
    }
}
