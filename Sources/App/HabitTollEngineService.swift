import Core
import Foundation

public struct EngineSnapshot: Equatable, Sendable {
    public let status: AccessStatus
    public let completedHabits: Set<Habit>
    public let unlockUsedForDay: Bool
    public let day: CalendarDay

    public init(
        status: AccessStatus,
        completedHabits: Set<Habit>,
        unlockUsedForDay: Bool,
        day: CalendarDay
    ) {
        self.status = status
        self.completedHabits = completedHabits
        self.unlockUsedForDay = unlockUsedForDay
        self.day = day
    }
}

public protocol HabitTollServiceProtocol: Sendable {
    func currentSnapshot() async -> EngineSnapshot
    func reconcile(forceSync: Bool) async throws -> EngineSnapshot
    func setHabit(_ habit: Habit, completed: Bool) async throws -> EngineSnapshot
}

public final class HabitTollEngineService: HabitTollServiceProtocol, @unchecked Sendable {
    private let queue: DispatchQueue
    private let engine: HabitTollEngine

    public init(
        engine: HabitTollEngine,
        label: String = "com.habittoll.app.engine"
    ) {
        self.queue = DispatchQueue(label: label, qos: .userInitiated)
        self.engine = engine
    }

    public func currentSnapshot() async -> EngineSnapshot {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: Self.makeSnapshot(from: self.engine))
            }
        }
    }

    public func reconcile(forceSync: Bool) async throws -> EngineSnapshot {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    _ = try self.engine.reconcile(forceSync: forceSync)
                    continuation.resume(returning: Self.makeSnapshot(from: self.engine))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func setHabit(_ habit: Habit, completed: Bool) async throws -> EngineSnapshot {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    _ = try self.engine.setHabit(habit, completed: completed)
                    continuation.resume(returning: Self.makeSnapshot(from: self.engine))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func makeSnapshot(from engine: HabitTollEngine) -> EngineSnapshot {
        EngineSnapshot(
            status: engine.status,
            completedHabits: engine.state.completedHabits,
            unlockUsedForDay: engine.state.unlockUsedForDay,
            day: engine.state.day
        )
    }
}
