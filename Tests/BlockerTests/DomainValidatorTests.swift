import XCTest
@testable import Blocker

final class DomainValidatorTests: XCTestCase {
    private let validator = DomainValidator()

    func testAcceptsValidDomainsAndNormalizesToLowercase() throws {
        XCTAssertEqual(try validator.validate("instagram.com"), "instagram.com")
        XCTAssertEqual(try validator.validate("WWW.Instagram.COM"), "www.instagram.com")
        XCTAssertEqual(try validator.validate("edge-chat.instagram.com"), "edge-chat.instagram.com")
        XCTAssertEqual(try validator.validate("instagram.com.ar"), "instagram.com.ar")
    }

    func testRejectsWildcardsWhitespaceInjectionAndSystemHosts() {
        let invalidDomains = [
            "",
            "   ",
            "localhost",
            "myhost.local",
            "foo.localhost",
            "*.instagram.com",
            "instagram.com # comment",
            "instagram.com\n127.0.0.1 evil.com",
            "instagram.com; rm -rf /",
            "127.0.0.1",
            "0.0.0.0",
            "-instagram.com",
            "instagram-.com",
            "instagram..com",
            ".instagram.com",
            "instagram.com.",
            "https://instagram.com",
            "instagram.com/feed",
            String(repeating: "a", count: 64) + ".com",
            "singlelabel"
        ]

        for domain in invalidDomains {
            XCTAssertThrowsError(try validator.validate(domain), "Expected rejection for: \(domain)") { error in
                guard case BlockerError.invalidDomain = error else {
                    XCTFail("Expected invalidDomain for \(domain), got \(error)")
                    return
                }
            }
        }
    }

    func testValidateAllDeduplicatesSortsAndRejectsEmptyList() throws {
        XCTAssertThrowsError(try validator.validateAll([])) { error in
            guard case BlockerError.emptyDomainList = error else {
                XCTFail("Expected emptyDomainList, got \(error)")
                return
            }
        }

        let result = try validator.validateAll([
            "www.instagram.com",
            "INSTAGRAM.COM",
            "www.instagram.com",
            "m.instagram.com"
        ])
        XCTAssertEqual(result, ["instagram.com", "m.instagram.com", "www.instagram.com"])
    }
}
