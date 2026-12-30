import Foundation

public enum RecurrencePeriod: String, Codable, Equatable, Hashable, Sendable {
    case weekly
    case monthly

    public var maxRequiredDays: Int {
        switch self {
        case .weekly:
            return 7
        case .monthly:
            return 28
        }
    }
}

public struct HabitTarget: Codable, Equatable, Hashable, Sendable {
    public let habitID: UUID
    public let requiredDays: Int

    public init(habitID: UUID, requiredDays: Int) {
        self.habitID = habitID
        self.requiredDays = requiredDays
    }
}

public enum UnlockCondition: Codable, Equatable, Hashable, Sendable {
    case daily(requiredHabitIDs: Set<UUID>)
    case periodic(period: RecurrencePeriod, targets: [HabitTarget])

    public var referencedHabitIDs: Set<UUID> {
        switch self {
        case .daily(let ids):
            return ids
        case .periodic(_, let targets):
            return Set(targets.map(\.habitID))
        }
    }
}

public enum UnlockGrant: Codable, Equatable, Hashable, Sendable {
    case timed(duration: TimeInterval)
    case restOfDay
}

public struct Commitment: Codable, Equatable, Hashable, Sendable {
    public let startedAt: Date
    public let endsAt: Date

    public init(startedAt: Date, endsAt: Date) {
        self.startedAt = startedAt
        self.endsAt = endsAt
    }

    public func isActive(at now: Date) -> Bool {
        now < endsAt
    }
}

public struct Reward: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var title: String
    public var hosts: [String]
    public var condition: UnlockCondition
    public var grant: UnlockGrant
    public var commitment: Commitment

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case hosts
        case host
        case condition
        case grant
        case commitment
    }

    public init(
        id: UUID = UUID(),
        title: String,
        hosts: [String],
        condition: UnlockCondition,
        grant: UnlockGrant,
        commitment: Commitment
    ) {
        self.id = id
        self.title = title
        self.hosts = hosts
        self.condition = condition
        self.grant = grant
        self.commitment = commitment
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        if let decodedHosts = try container.decodeIfPresent([String].self, forKey: .hosts) {
            guard !decodedHosts.isEmpty,
                  decodedHosts.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .hosts,
                    in: container,
                    debugDescription: "Reward hosts must contain at least one non-empty host."
                )
            }
            hosts = decodedHosts
        } else {
            let legacyHost = try container.decode(String.self, forKey: .host)
            guard !legacyHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw DecodingError.dataCorruptedError(
                    forKey: .host,
                    in: container,
                    debugDescription: "Legacy reward host must not be empty."
                )
            }
            hosts = [legacyHost]
        }
        condition = try container.decode(UnlockCondition.self, forKey: .condition)
        grant = try container.decode(UnlockGrant.self, forKey: .grant)
        commitment = try container.decode(Commitment.self, forKey: .commitment)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(hosts, forKey: .hosts)
        try container.encode(condition, forKey: .condition)
        try container.encode(grant, forKey: .grant)
        try container.encode(commitment, forKey: .commitment)
    }
}
