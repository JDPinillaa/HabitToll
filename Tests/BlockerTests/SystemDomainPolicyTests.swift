import Core
import XCTest
@testable import Blocker

final class SystemDomainPolicyTests: XCTestCase {
    private let policy = SystemDomainPolicy()
    private let validator = DomainValidator()

    func testBlocksCriticalApplePKIAndLocalDomainsAndSubdomains() {
        let protectedDomains = [
            "apple.com",
            "swscan.apple.com",
            "time.apple.com",
            "icloud.com",
            "p123-caldav.icloud.com",
            "mzstatic.com",
            "cdn-apple.com",
            "digicert.com",
            "ocsp.digicert.com",
            "letsencrypt.org",
            "lencr.org",
            "pki.goog",
            "pool.ntp.org",
            "myprinter.local",
            "foo.localhost",
            "localhost.localdomain",
            "router.home.arpa",
            "apple-dns.net",
            "apple-cloudkit.com"
        ]

        for domain in protectedDomains {
            XCTAssertTrue(policy.isProtected(domain), "Expected protected: \(domain)")
            XCTAssertTrue(policy.isProtected(domain + "."), "Expected protected with trailing dot: \(domain).")
            XCTAssertThrowsError(try validator.validate(domain), "Expected validator rejection: \(domain)") { error in
                switch error {
                case BlockerError.protectedSystemDomain, BlockerError.invalidDomain:
                    break
                default:
                    XCTFail("Unexpected error for \(domain): \(error)")
                }
            }
        }
    }

    func testAllowsRegularDistractionDomains() throws {
        let allowed = [
            "instagram.com",
            "youtube.com",
            "x.com",
            "reddit.com",
            "twitch.tv",
            "tiktok.com",
            "netflix.com"
        ]

        for domain in allowed {
            XCTAssertFalse(policy.isProtected(domain), "Should not be protected: \(domain)")
            XCTAssertEqual(try validator.validate(domain), domain)
        }
    }
}
