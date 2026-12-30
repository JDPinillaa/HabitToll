public struct BlockedSite: Equatable, Sendable {
    public let rootDomain: String
    public let extraSubdomains: [String]
    public let regionalDomains: [String]

    public init(
        rootDomain: String,
        extraSubdomains: [String] = [],
        regionalDomains: [String] = []
    ) {
        self.rootDomain = rootDomain
        self.extraSubdomains = extraSubdomains
        self.regionalDomains = regionalDomains
    }

    public static let instagram = BlockedSite(
        rootDomain: "instagram.com",
        extraSubdomains: [
            "i.instagram.com",
            "l.instagram.com",
            "api.instagram.com",
            "graph.instagram.com",
            "edge-chat.instagram.com",
            "cdninstagram.com",
            "static.cdninstagram.com",
            "scontent.cdninstagram.com"
        ],
        regionalDomains: [
            "instagr.am",
            "instagram.es",
            "instagram.co",
            "instagram.com.ar",
            "instagram.com.mx",
            "instagram.com.br",
            "instagram.co.uk",
            "instagram.fr",
            "instagram.de",
            "instagram.it"
        ]
    )
}

public struct DomainExpander: Sendable {
    private let validator: DomainValidator

    public init(validator: DomainValidator = DomainValidator()) {
        self.validator = validator
    }

    public func expand(_ site: BlockedSite) throws -> [String] {
        let root = try validator.validate(site.rootDomain)
        var candidates: [String] = [
            root,
            "www.\(root)",
            "m.\(root)"
        ]

        for regional in site.regionalDomains {
            let normalizedRegional = try validator.validate(regional)
            candidates.append(normalizedRegional)
            candidates.append("www.\(normalizedRegional)")
            candidates.append("m.\(normalizedRegional)")
        }

        for subdomain in site.extraSubdomains {
            candidates.append(try validator.validate(subdomain))
        }

        return try validator.validateAll(candidates)
    }
}
