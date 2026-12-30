import Foundation

public final class HabitTollEngine {
    public private(set) var state: SessionState

    private let clock: Clock
    private let calendar: Calendar
    private let configuration: HabitTollConfiguration
    private let store: StateStore
    private let blocker: Blocker
    private let codec: SessionStateCodec
    private var hasReconciled = false

    private static let durationRoundingTolerance: TimeInterval = 0.001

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
        guard let window = validUnlockWindow(in: state, at: now) else {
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
    public func reconcile(forceSync: Bool = false) throws -> AccessStatus {
        let now = clock.now()
        let today = CalendarDay(date: now, calendar: calendar)

        guard var resolved = loadPersistedState() else {
            let lockedState = SessionState(day: today)
            state = lockedState
            try enforceBlock()
            hasReconciled = true
            try persistState(lockedState)
            return .blocked
        }

        let validWindow = validUnlockWindow(in: resolved, at: now)
        var stateChanged = false

        if resolved.day != today {
            resolved.day = today
            resolved.completedHabits = []
            resolved.unlockUsedForDay = false
            stateChanged = true
        }

        if let window = validWindow {
            if !hasReconciled || forceSync {
                do {
                    try blocker.unblock()
                } catch {
                    throw HabitTollError.unblockFailed(underlying: error)
                }
            }

            state = resolved
            hasReconciled = true
            if stateChanged {
                try persistState(resolved)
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
        try enforceBlock()
        hasReconciled = true
        if stateChanged {
            try persistState(resolved)
        }
        return .blocked
    }

    @discardableResult
    public func setHabit(_ habit: Habit, completed: Bool) throws -> AccessStatus {
        if !hasReconciled {
            try reconcile()
        }

        let now = clock.now()
        let today = CalendarDay(date: now, calendar: calendar)
        let validWindow = validUnlockWindow(in: state, at: now)
        var rolledOver = false

        if state.day != today {
            state.day = today
            state.completedHabits = []
            state.unlockUsedForDay = false
            rolledOver = true
        }

        if let window = validWindow {
            if rolledOver {
                try persistState(state)
            }
            return .unlocked(
                endTime: window.endTime,
                remaining: window.endTime.timeIntervalSince(now)
            )
        }

        if state.activeUnlock != nil {
            state.activeUnlock = nil
            try enforceBlock()
            try persistState(state)
        }

        if state.unlockUsedForDay {
            if rolledOver {
                try persistState(state)
            }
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

            try persistState(candidate)

            do {
                try blocker.unblock()
            } catch let unblockError {
                var rollback = state
                rollback.activeUnlock = nil
                rollback.unlockUsedForDay = false
                state = rollback

                var persistError: Error?
                do {
                    try persist(rollback)
                } catch {
                    persistError = error
                    hasReconciled = false
                }

                var reblockError: Error?
                do {
                    try blocker.block()
                } catch {
                    reblockError = error
                    hasReconciled = false
                }

                if persistError != nil || reblockError != nil {
                    throw HabitTollError.rollbackFailed(
                        unblockError: unblockError,
                        persistError: persistError,
                        reblockError: reblockError
                    )
                }

                throw HabitTollError.unblockFailed(underlying: unblockError)
            }

            state = candidate
            return .unlocked(
                endTime: window.endTime,
                remaining: configuration.unlockDuration
            )
        }

        try persistState(candidate)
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

    private func enforceBlock() throws {
        do {
            try blocker.block()
        } catch {
            throw HabitTollError.blockEnforcementFailed(underlying: error)
        }
    }

    private func persistState(_ sessionState: SessionState) throws {
        do {
            try persist(sessionState)
        } catch {
            throw HabitTollError.persistenceFailed(underlying: error)
        }
    }

    private func persist(_ sessionState: SessionState) throws {
        let data = try codec.encode(sessionState)
        try store.save(data)
    }

    private func validUnlockWindow(in sessionState: SessionState, at now: Date) -> UnlockWindow? {
        Self.validUnlockWindow(
            in: sessionState,
            at: now,
            calendar: calendar,
            configuration: configuration
        )
    }

    public static func evaluateStatus(
        for sessionState: SessionState,
        at now: Date,
        calendar: Calendar,
        configuration: HabitTollConfiguration = .default
    ) -> AccessStatus {
        guard let window = validUnlockWindow(
            in: sessionState,
            at: now,
            calendar: calendar,
            configuration: configuration
        ) else {
            return .blocked
        }
        return .unlocked(
            endTime: window.endTime,
            remaining: window.endTime.timeIntervalSince(now)
        )
    }

    private static func validUnlockWindow(
        in sessionState: SessionState,
        at now: Date,
        calendar: Calendar,
        configuration: HabitTollConfiguration
    ) -> UnlockWindow? {
        guard let window = sessionState.activeUnlock else {
            return nil
        }

        let duration = window.endTime.timeIntervalSince(window.startedAt)
        guard
            duration.isFinite,
            duration > 0,
            duration <= configuration.unlockDuration + Self.durationRoundingTolerance,
            now >= window.startedAt,
            now < window.endTime
        else {
            return nil
        }

        let today = CalendarDay(date: now, calendar: calendar)
        let startedDay = CalendarDay(date: window.startedAt, calendar: calendar)

        if sessionState.day == startedDay {
            guard
                sessionState.unlockUsedForDay,
                configuration.requiredHabits.isSubset(of: sessionState.completedHabits)
            else {
                return nil
            }
            return window
        }

        if startedDay != today, sessionState.day == today {
            return window
        }

        return nil
    }
}
