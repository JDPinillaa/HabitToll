import XCTest
@testable import Blocker

final class DomainExpanderTests: XCTestCase {
    private let expander = DomainExpander()

    func testInstagramPresetExpandsRootSubdomainsAndRegionalDomains() throws {
        let domains = try expander.expand(.instagram)

        XCTAssertTrue(domains.contains("instagram.com"))
        XCTAssertTrue(domains.contains("www.instagram.com"))
        XCTAssertTrue(domains.contains("m.instagram.com"))
        XCTAssertTrue(domains.contains("i.instagram.com"))
        XCTAssertTrue(domains.contains("api.instagram.com"))
        XCTAssertTrue(domains.contains("cdninstagram.com"))
        XCTAssertTrue(domains.contains("instagr.am"))
        XCTAssertTrue(domains.contains("www.instagr.am"))
        XCTAssertTrue(domains.contains("m.instagr.am"))
        XCTAssertTrue(domains.contains("instagram.es"))
        XCTAssertTrue(domains.contains("www.instagram.es"))
        XCTAssertTrue(domains.contains("instagram.com.ar"))
        XCTAssertEqual(domains, Array(Set(domains)).sorted())
    }

    func testCustomSiteExpandsRootWithWwwAndMobileVariants() throws {
        let site = BlockedSite(
            rootDomain: "Example.COM",
            extraSubdomains: ["api.example.com"],
            regionalDomains: ["example.es"]
        )

        let domains = try expander.expand(site)

        XCTAssertEqual(domains, [
            "api.example.com",
            "example.com",
            "example.es",
            "m.example.com",
            "m.example.es",
            "www.example.com",
            "www.example.es"
        ])
    }

    func testRejectsSiteWithInvalidDomain() {
        let site = BlockedSite(rootDomain: "*.instagram.com")

        XCTAssertThrowsError(try expander.expand(site)) { error in
            guard case BlockerError.invalidDomain = error else {
                XCTFail("Expected invalidDomain, got \(error)")
                return
            }
        }
    }
}
