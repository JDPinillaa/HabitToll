import Foundation

public struct SystemDomainPolicy: Sendable {
    private static let protectedRootDomains: Set<String> = [
        // Apple / macOS OS updates, iCloud, App Store, push & auth
        "apple.com",
        "apple-dns.net",
        "apple-cloudkit.com",
        "icloud.com",
        "icloud-content.com",
        "mzstatic.com",
        "cdn-apple.com",
        "aaplimg.com",
        "me.com",
        "mac.com",
        // PKI / OCSP / Certificate authorities & NTP
        "digicert.com",
        "letsencrypt.org",
        "lencr.org",
        "pki.goog",
        "globalsign.com",
        "sectigo.com",
        "verisign.com",
        "entrust.net",
        "ntp.org",
        // Reserved local / private / special-use suffixes (RFC 6761 / 8375 / ICANN)
        "local",
        "localhost",
        "localdomain",
        "arpa",
        "home.arpa",
        "internal"
    ]

    public init() {}

    public func isProtected(_ rawDomain: String) -> Bool {
        var normalized = rawDomain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while normalized.hasSuffix(".") {
            normalized.removeLast()
        }
        guard !normalized.isEmpty else {
            return true
        }
        if Self.protectedRootDomains.contains(normalized) {
            return true
        }
        for root in Self.protectedRootDomains {
            if normalized.hasSuffix(".\(root)") {
                return true
            }
        }
        return false
    }
}
