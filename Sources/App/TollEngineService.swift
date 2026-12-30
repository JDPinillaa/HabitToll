import Core
import Foundation

public struct TollSnapshot: Equatable, Sendable {
    public let hasCompletedOnboarding: Bool
    public let habits: [HabitItem]
    public let rewards: [Reward]
    public let rewardProgress: [UUID: RewardProgress]
    public let completedHabitIDsToday: Set<UUID>
    public let blockedHosts: Set<String>
    public let day: CalendarDay

    public init(
        hasCompletedOnboarding: Bool,
        habits: [HabitItem],
        rewards: [Reward],
        rewardProgress: [UUID: RewardProgress],
        completedHabitIDsToday: Set<UUID>,
        blockedHosts: Set<String>,
        day: CalendarDay
    ) {
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.habits = habits
        self.rewards = rewards
        self.rewardProgress = rewardProgress
        self.completedHabitIDsToday = completedHabitIDsToday
        self.blockedHosts = blockedHosts
        self.day = day
    }
}

public protocol TollServiceProtocol: Sendable {
    func currentSnapshot() async -> TollSnapshot
    func reconcile() async throws -> TollSnapshot
    func addHabit(_ habit: HabitItem) async throws -> TollSnapshot
    func removeHabit(id: UUID) async throws -> TollSnapshot
    func addReward(_ reward: Reward) async throws -> TollSnapshot
    func updateReward(_ reward: Reward) async throws -> TollSnapshot
    func removeReward(id: UUID) async throws -> TollSnapshot
    func renewReward(id: UUID, until newEndsAt: Date) async throws -> TollSnapshot
    func completeOnboarding() async throws -> TollSnapshot
    func completeOnboarding(habits: [HabitItem], rewards: [Reward]) async throws -> TollSnapshot
    func setHabitCompleted(_ habitID: UUID, completed: Bool) async throws -> TollSnapshot
    func unlockReward(id: UUID) async throws -> TollSnapshot
}

public final class TollEngineService: TollServiceProtocol, @unchecked Sendable {
    private let queue: DispatchQueue
    private let engine: TollEngine
    private let clock: Clock
    private let calendar: Calendar

    public init(
        engine: TollEngine,
        clock: Clock = SystemClock(),
        calendar: Calendar = .current,
        label: String = "com.habittoll.app.engine"
    ) {
        self.queue = DispatchQueue(label: label, qos: .userInitiated)
        self.engine = engine
        self.clock = clock
        self.calendar = calendar
    }

    public func currentSnapshot() async -> TollSnapshot {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.makeSnapshot())
            }
        }
    }

    public func reconcile() async throws -> TollSnapshot {
        try await run {
            _ = try self.engine.reconcile()
        }
    }

    public func addHabit(_ habit: HabitItem) async throws -> TollSnapshot {
        try await run {
            try self.engine.addHabit(habit)
        }
    }

    public func removeHabit(id: UUID) async throws -> TollSnapshot {
        try await run {
            try self.engine.removeHabit(id: id)
        }
    }

    public func addReward(_ reward: Reward) async throws -> TollSnapshot {
        try await run {
            try self.engine.addReward(reward)
        }
    }

    public func updateReward(_ reward: Reward) async throws -> TollSnapshot {
        try await run {
            try self.engine.updateReward(reward)
        }
    }

    public func removeReward(id: UUID) async throws -> TollSnapshot {
        try await run {
            try self.engine.removeReward(id: id)
        }
    }

    public func renewReward(id: UUID, until newEndsAt: Date) async throws -> TollSnapshot {
        try await run {
            try self.engine.renewReward(id: id, until: newEndsAt)
        }
    }

    public func completeOnboarding() async throws -> TollSnapshot {
        try await run {
            try self.engine.completeOnboarding()
        }
    }

    public func completeOnboarding(habits: [HabitItem], rewards: [Reward]) async throws -> TollSnapshot {
        try await run {
            try self.engine.completeOnboarding(habits: habits, rewards: rewards)
        }
    }

    public func setHabitCompleted(_ habitID: UUID, completed: Bool) async throws -> TollSnapshot {
        try await run {
            _ = try self.engine.setHabitCompleted(habitID, completed: completed)
        }
    }

    public func unlockReward(id: UUID) async throws -> TollSnapshot {
        try await run {
            _ = try self.engine.unlockReward(id: id)
        }
    }

    private func run(_ operation: @escaping @Sendable () throws -> Void) async throws -> TollSnapshot {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    try operation()
                    continuation.resume(returning: self.makeSnapshot())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func makeSnapshot() -> TollSnapshot {
        let now = clock.now()
        let today = CalendarDay(date: now, calendar: calendar)
        let progressArray = engine.allRewardProgress()
        let progressMap = Dictionary(uniqueKeysWithValues: progressArray.map { ($0.rewardID, $0) })
        let completedToday = Set(
            engine.state.habits
                .filter { engine.isHabitCompletedToday($0.id) }
                .map(\.id)
        )
        return TollSnapshot(
            hasCompletedOnboarding: engine.state.hasCompletedOnboarding,
            habits: engine.state.habits,
            rewards: engine.state.rewards,
            rewardProgress: progressMap,
            completedHabitIDsToday: completedToday,
            blockedHosts: engine.blockedHosts,
            day: today
        )
    }
}
