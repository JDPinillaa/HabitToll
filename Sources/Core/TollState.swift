import Foundation

public enum PeriodKey: Codable, Equatable, Hashable, Sendable {
    case day(CalendarDay)
    case week(yearForWeekOfYear: Int, weekOfYear: Int)
    case month(year: Int, month: Int)

    public static func week(for date: Date, calendar: Calendar) -> PeriodKey {
        let components = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        return .week(
            yearForWeekOfYear: components.yearForWeekOfYear ?? 0,
            weekOfYear: components.weekOfYear ?? 0
        )
    }

    public static func month(for date: Date, calendar: Calendar) -> PeriodKey {
        let components = calendar.dateComponents([.year, .month], from: date)
        return .month(
            year: components.year ?? 0,
            month: components.month ?? 0
        )
    }
}

public struct RewardUnlock: Codable, Equatable, Sendable {
    public let rewardID: UUID
    public let periodKey: PeriodKey
    public let startedAt: Date
    public let endTime: Date

    public init(
        rewardID: UUID,
        periodKey: PeriodKey,
        startedAt: Date,
        endTime: Date
    ) {
        self.rewardID = rewardID
        self.periodKey = periodKey
        self.startedAt = startedAt
        self.endTime = endTime
    }
}

public enum RewardStatus: Equatable, Sendable {
    case blocked
    case unlocked(endTime: Date, remaining: TimeInterval)
    case commitmentExpired
}

public struct RewardProgress: Equatable, Sendable {
    public let rewardID: UUID
    public let status: RewardStatus
    public let unlockUsedInCurrentPeriod: Bool
    public let isEligibleToUnlock: Bool
    public let commitmentActive: Bool
    public let habitCounts: [UUID: Int]
    public let habitTargets: [UUID: Int]

    public init(
        rewardID: UUID,
        status: RewardStatus,
        unlockUsedInCurrentPeriod: Bool,
        isEligibleToUnlock: Bool = false,
        commitmentActive: Bool,
        habitCounts: [UUID: Int],
        habitTargets: [UUID: Int]
    ) {
        self.rewardID = rewardID
        self.status = status
        self.unlockUsedInCurrentPeriod = unlockUsedInCurrentPeriod
        self.isEligibleToUnlock = isEligibleToUnlock
        self.commitmentActive = commitmentActive
        self.habitCounts = habitCounts
        self.habitTargets = habitTargets
    }
}

public struct TollState: Codable, Equatable, Sendable {
    public var hasCompletedOnboarding: Bool
    public var habits: [HabitItem]
    public var rewards: [Reward]
    public var completedDaysByHabit: [UUID: Set<CalendarDay>]
    public var usedUnlockPeriodsByReward: [UUID: Set<PeriodKey>]
    public var activeUnlocks: [UUID: RewardUnlock]

    public init(
        hasCompletedOnboarding: Bool = false,
        habits: [HabitItem] = [],
        rewards: [Reward] = [],
        completedDaysByHabit: [UUID: Set<CalendarDay>] = [:],
        usedUnlockPeriodsByReward: [UUID: Set<PeriodKey>] = [:],
        activeUnlocks: [UUID: RewardUnlock] = [:]
    ) {
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.habits = habits
        self.rewards = rewards
        self.completedDaysByHabit = completedDaysByHabit
        self.usedUnlockPeriodsByReward = usedUnlockPeriodsByReward
        self.activeUnlocks = activeUnlocks
    }
}

public struct TollStateCodec: Sendable {
    public init() {}

    public func encode(_ state: TollState) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(state)
    }

    public func decode(_ data: Data) throws -> TollState {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(TollState.self, from: data)
    }
}
