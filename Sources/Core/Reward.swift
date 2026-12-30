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
    public var host: String
    public var condition: UnlockCondition
    public var grant: UnlockGrant
    public var commitment: Commitment

    public init(
        id: UUID = UUID(),
        title: String,
        host: String,
        condition: UnlockCondition,
        grant: UnlockGrant,
        commitment: Commitment
    ) {
        self.id = id
        self.title = title
        self.host = host
        self.condition = condition
        self.grant = grant
        self.commitment = commitment
    }
}
