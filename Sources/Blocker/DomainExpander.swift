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

    public static let youtube = BlockedSite(
        rootDomain: "youtube.com",
        extraSubdomains: [
            "music.youtube.com",
            "tv.youtube.com",
            "studio.youtube.com",
            "youtube-nocookie.com",
            "www.youtube-nocookie.com"
        ],
        regionalDomains: [
            "youtu.be",
            "youtube.es",
            "youtube.com.ar",
            "youtube.com.mx",
            "youtube.com.br",
            "youtube.co.uk"
        ]
    )

    public static let x = BlockedSite(
        rootDomain: "x.com",
        extraSubdomains: [
            "mobile.x.com",
            "api.x.com",
            "mobile.twitter.com",
            "api.twitter.com",
            "t.co"
        ],
        regionalDomains: [
            "twitter.com"
        ]
    )

    public static let reddit = BlockedSite(
        rootDomain: "reddit.com",
        extraSubdomains: [
            "old.reddit.com",
            "new.reddit.com",
            "i.redd.it",
            "v.redd.it"
        ],
        regionalDomains: [
            "redd.it"
        ]
    )

    public static let tiktok = BlockedSite(
        rootDomain: "tiktok.com",
        extraSubdomains: [
            "vm.tiktok.com",
            "vt.tiktok.com"
        ],
        regionalDomains: []
    )

    public static let twitch = BlockedSite(
        rootDomain: "twitch.tv",
        extraSubdomains: [
            "clips.twitch.tv",
            "gql.twitch.tv",
            "static.twitchcdn.net"
        ],
        regionalDomains: []
    )

    public static let facebook = BlockedSite(
        rootDomain: "facebook.com",
        extraSubdomains: [
            "mobile.facebook.com",
            "touch.facebook.com",
            "mbasic.facebook.com"
        ],
        regionalDomains: [
            "fb.com"
        ]
    )

    public static let knownPresets: [BlockedSite] = [
        .instagram,
        .youtube,
        .x,
        .reddit,
        .tiktok,
        .twitch,
        .facebook
    ]

    public static func preset(forRootHost normalizedHost: String) -> BlockedSite? {
        let host = normalizedHost.lowercased()
        if host == "twitter.com" {
            return .x
        }
        return knownPresets.first { $0.rootDomain == host }
    }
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

    public func expandRootHost(_ rawHost: String) throws -> [String] {
        let normalized = try validator.validate(rawHost)
        if let preset = BlockedSite.preset(forRootHost: normalized) {
            return try expand(preset)
        }
        return try expand(BlockedSite(rootDomain: normalized))
    }

    public func expandRootHosts(_ rawHosts: Set<String>) throws -> [String] {
        guard !rawHosts.isEmpty else {
            throw BlockerError.emptyDomainList
        }
        var expanded: [String] = []
        for host in rawHosts.sorted() {
            expanded.append(contentsOf: try expandRootHost(host))
        }
        return try validator.validateAll(expanded)
    }
}
