import Foundation

public struct CalendarDay: Codable, Equatable, Hashable, Sendable {
    public let year: Int
    public let month: Int
    public let day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    public init(date: Date, calendar: Calendar) {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        self.year = components.year ?? 0
        self.month = components.month ?? 0
        self.day = components.day ?? 0
    }
}

public struct UnlockWindow: Codable, Equatable, Sendable {
    public let startedAt: Date
    public let endTime: Date

    public init(startedAt: Date, endTime: Date) {
        self.startedAt = startedAt
        self.endTime = endTime
    }
}

public struct SessionState: Codable, Equatable, Sendable {
    public var day: CalendarDay
    public var completedHabits: Set<Habit>
    public var unlockUsedForDay: Bool
    public var activeUnlock: UnlockWindow?

    public init(
        day: CalendarDay,
        completedHabits: Set<Habit> = [],
        unlockUsedForDay: Bool = false,
        activeUnlock: UnlockWindow? = nil
    ) {
        self.day = day
        self.completedHabits = completedHabits
        self.unlockUsedForDay = unlockUsedForDay
        self.activeUnlock = activeUnlock
    }
}

public enum AccessStatus: Equatable, Sendable {
    case blocked
    case unlocked(endTime: Date, remaining: TimeInterval)
}

public struct HabitTollConfiguration: Equatable, Sendable {
    public static let defaultUnlockDuration: TimeInterval = 20 * 60
    public static let `default` = HabitTollConfiguration()

    public let unlockDuration: TimeInterval
    public let requiredHabits: Set<Habit>

    public init(
        unlockDuration: TimeInterval = defaultUnlockDuration,
        requiredHabits: Set<Habit> = Set(Habit.allCases)
    ) {
        precondition(unlockDuration.isFinite && unlockDuration > 0, "unlockDuration must be finite and greater than zero")
        precondition(!requiredHabits.isEmpty, "requiredHabits must not be empty")
        self.unlockDuration = unlockDuration
        self.requiredHabits = requiredHabits
    }
}
