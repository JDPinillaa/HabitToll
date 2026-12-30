import Foundation

public final class HabitTollEngine {
    public private(set) var state: SessionState

    private let clock: Clock
    private let calendar: Calendar
    private let configuration: HabitTollConfiguration
    private let store: StateStore
    private let blocker: Blocker
    private let codec: SessionStateCodec

    public init(
        clock: Clock,
        calendar: Calendar = .current,
        configuration: HabitTollConfiguration = .default,
        store: StateStore,
        blocker: Blocker,
        codec: SessionStateCodec = SessionStateCodec()
    ) {
        self.clock = clock
        self.calendar = calendar
        self.configuration = configuration
        self.store = store
        self.blocker = blocker
        self.codec = codec
        self.state = SessionState(day: CalendarDay(date: clock.now(), calendar: calendar))
    }

    public var status: AccessStatus {
        let now = clock.now()
        guard let window = state.activeUnlock, isValid(window, at: now) else {
            return .blocked
        }
        return .unlocked(
            endTime: window.endTime,
            remaining: window.endTime.timeIntervalSince(now)
        )
    }

    public var isBlocked: Bool {
        status == .blocked
    }

    @discardableResult
    public func reconcile() throws -> AccessStatus {
        let now = clock.now()
        let today = CalendarDay(date: now, calendar: calendar)

        guard var resolved = loadPersistedState() else {
            let lockedState = SessionState(day: today)
            state = lockedState
            try blocker.block()
            try? persist(lockedState)
            return .blocked
        }

        var stateChanged = false
        if resolved.day != today {
            resolved.day = today
            resolved.completedHabits = []
            resolved.unlockUsedForDay = false
            stateChanged = true
        }

        if let window = resolved.activeUnlock, isValid(window, at: now) {
            state = resolved
            if stateChanged {
                try? persist(resolved)
            }
            return .unlocked(
                endTime: window.endTime,
                remaining: window.endTime.timeIntervalSince(now)
            )
        }

        if resolved.activeUnlock != nil {
            resolved.activeUnlock = nil
            stateChanged = true
        }

        state = resolved
        try blocker.block()
        if stateChanged {
            try? persist(resolved)
        }
        return .blocked
    }

    @discardableResult
    public func setHabit(_ habit: Habit, completed: Bool) throws -> AccessStatus {
        let now = clock.now()
        let today = CalendarDay(date: now, calendar: calendar)

        if state.day != today {
            state.day = today
            state.completedHabits = []
            state.unlockUsedForDay = false
        }

        if let window = state.activeUnlock {
            if isValid(window, at: now) {
                return .unlocked(
                    endTime: window.endTime,
                    remaining: window.endTime.timeIntervalSince(now)
                )
            }
            state.activeUnlock = nil
            try blocker.block()
            try? persist(state)
        }

        if state.unlockUsedForDay {
            return .blocked
        }

        var candidate = state
        if completed {
            candidate.completedHabits.insert(habit)
        } else {
            candidate.completedHabits.remove(habit)
        }

        if configuration.requiredHabits.isSubset(of: candidate.completedHabits) {
            let window = UnlockWindow(
                startedAt: now,
                endTime: now.addingTimeInterval(configuration.unlockDuration)
            )
            candidate.unlockUsedForDay = true
            candidate.activeUnlock = window

            try persist(candidate)

            do {
                try blocker.unblock()
            } catch {
                var rollback = state
                rollback.activeUnlock = nil
                rollback.unlockUsedForDay = false
                state = rollback
                try? persist(rollback)
                try? blocker.block()
                throw error
            }

            state = candidate
            return .unlocked(
                endTime: window.endTime,
                remaining: configuration.unlockDuration
            )
        }

        try persist(candidate)
        state = candidate
        return .blocked
    }

    private func loadPersistedState() -> SessionState? {
        do {
            guard let data = try store.load() else {
                return nil
            }
            return try codec.decode(data)
        } catch {
            return nil
        }
    }

    private func persist(_ sessionState: SessionState) throws {
        let data = try codec.encode(sessionState)
        try store.save(data)
    }

    private static let durationRoundingTolerance: TimeInterval = 0.001

    private func isValid(_ window: UnlockWindow, at now: Date) -> Bool {
        let duration = window.endTime.timeIntervalSince(window.startedAt)
        guard duration > 0, duration <= configuration.unlockDuration + Self.durationRoundingTolerance else {
            return false
        }
        return now >= window.startedAt && now < window.endTime
    }
}
