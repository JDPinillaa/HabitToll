import Blocker
import XCTest
@testable import HelperCore

final class AllowedDomainsExecutorTests: XCTestCase {
    func testAllowsConfiguredDomainsAndUnblockAndRejectsArbitraryDomains() throws {
        let spy = RecordingExecutor()
        let allowed = try DomainExpander().expand(.instagram)
        let guardExecutor = try AllowedDomainsExecutor(allowedDomains: allowed, wrapped: spy)

        try guardExecutor.execute(.block(domains: ["instagram.com", "www.instagram.com"]))
        try guardExecutor.execute(.unblock)
        XCTAssertEqual(spy.operations, [
            .block(domains: ["instagram.com", "www.instagram.com"]),
            .unblock
        ])

        XCTAssertThrowsError(try guardExecutor.execute(.block(domains: ["apple.com"]))) { error in
            guard case BlockerError.protectedSystemDomain(let domain) = error else {
                XCTFail("Expected protectedSystemDomain for apple.com, got \(error)")
                return
            }
            XCTAssertEqual(domain, "apple.com")
        }

        XCTAssertThrowsError(
            try guardExecutor.execute(.block(domains: ["instagram.com", "github.com"]))
        ) { error in
            guard case BlockerError.invalidDomain(let domain) = error else {
                XCTFail("Expected invalidDomain for mixed list, got \(error)")
                return
            }
            XCTAssertEqual(domain, "github.com")
        }
        XCTAssertEqual(spy.operations.count, 2)
    }
}

private final class RecordingExecutor: HelperOperationExecuting {
    private(set) var operations: [HelperOperation] = []

    func execute(_ operation: HelperOperation) throws {
        operations.append(operation)
    }
}
