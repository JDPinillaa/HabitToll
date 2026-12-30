import Core
import Foundation

public struct DomainValidator: Sendable {
    private static let maxDomainLength = 253
    private static let maxLabelLength = 63
    private static let reservedTLDs: Set<String> = ["local", "localhost"]

    private let systemPolicy: SystemDomainPolicy

    public init(systemPolicy: SystemDomainPolicy = SystemDomainPolicy()) {
        self.systemPolicy = systemPolicy
    }

    public func validate(_ rawDomain: String) throws -> String {
        guard !rawDomain.isEmpty, rawDomain.count <= Self.maxDomainLength else {
            throw BlockerError.invalidDomain(rawDomain)
        }

        for scalar in rawDomain.unicodeScalars {
            let value = scalar.value
            let isLower = (97...122).contains(value)
            let isUpper = (65...90).contains(value)
            let isDigit = (48...57).contains(value)
            let isHyphen = value == 45
            let isDot = value == 46
            guard isLower || isUpper || isDigit || isHyphen || isDot else {
                throw BlockerError.invalidDomain(rawDomain)
            }
        }

        let normalized = rawDomain.lowercased()
        guard !normalized.hasPrefix("."), !normalized.hasSuffix("."), !normalized.contains("..") else {
            throw BlockerError.invalidDomain(rawDomain)
        }

        let labels = normalized.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else {
            throw BlockerError.invalidDomain(rawDomain)
        }

        for label in labels {
            guard
                !label.isEmpty,
                label.count <= Self.maxLabelLength,
                !label.hasPrefix("-"),
                !label.hasSuffix("-")
            else {
                throw BlockerError.invalidDomain(rawDomain)
            }
        }

        guard let tld = labels.last else {
            throw BlockerError.invalidDomain(rawDomain)
        }

        let tldString = String(tld)
        if Self.reservedTLDs.contains(tldString) || tld.allSatisfy(\.isNumber) {
            throw BlockerError.invalidDomain(rawDomain)
        }

        if systemPolicy.isProtected(normalized) {
            throw BlockerError.protectedSystemDomain(rawDomain)
        }

        return normalized
    }

    public func validateAll(_ rawDomains: [String]) throws -> [String] {
        guard !rawDomains.isEmpty else {
            throw BlockerError.emptyDomainList
        }

        var validated = Set<String>()
        validated.reserveCapacity(rawDomains.count)
        for rawDomain in rawDomains {
            validated.insert(try validate(rawDomain))
        }
        return validated.sorted()
    }
}
