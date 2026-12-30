import Core
import Foundation

@MainActor
public final class HabitTollViewModel: ObservableObject {
    @Published public private(set) var status: AccessStatus = .blocked
    @Published public private(set) var completedHabits: Set<Habit> = []
    @Published public private(set) var unlockUsedForDay: Bool = false
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var isHelperUnavailable: Bool = false

    public let orderedHabits: [Habit] = [.coldShower, .gym, .studyOneHour]
    public let targetSiteName: String = "Instagram"

    private let engine: HabitTollEngine
    private let clock: Clock
    private let calendar: Calendar
    private let configuration: HabitTollConfiguration
    private var lastObservedDay: CalendarDay

    public init(
        engine: HabitTollEngine,
        clock: Clock = SystemClock(),
        calendar: Calendar = .current,
        configuration: HabitTollConfiguration = .default
    ) {
        self.engine = engine
        self.clock = clock
        self.calendar = calendar
        self.configuration = configuration
        self.lastObservedDay = CalendarDay(date: clock.now(), calendar: calendar)
        syncSnapshotFromEngine()
    }

    public var isBlocked: Bool {
        status == .blocked
    }

    public var canToggleHabits: Bool {
        isBlocked && !unlockUsedForDay
    }

    public var completedCount: Int {
        orderedHabits.filter { completedHabits.contains($0) }.count
    }

    public var totalHabitsCount: Int {
        orderedHabits.count
    }

    public var formattedRemainingTime: String? {
        guard case .unlocked(_, let remaining) = status else {
            return nil
        }
        return TimeRemainingFormatter.format(remaining)
    }

    public var remainingProgress: Double {
        guard case .unlocked(_, let remaining) = status, configuration.unlockDuration > 0 else {
            return 0
        }
        return min(max(remaining / configuration.unlockDuration, 0), 1)
    }

    public var statusHeadline: String {
        isBlocked ? "\(targetSiteName) bloqueado" : "\(targetSiteName) desbloqueado"
    }

    public var statusSubtitle: String {
        if !isBlocked {
            return "Se volverá a bloquear automáticamente cuando termine el tiempo."
        }
        if unlockUsedForDay {
            return "Ya utilizaste tu desbloqueo de hoy. Vuelve mañana para desbloquearlo de nuevo."
        }
        let minutes = Int(configuration.unlockDuration / 60)
        return "Completa los \(totalHabitsCount) hábitos de hoy para desbloquear \(minutes) minutos."
    }

    public func reconcile(forceSync: Bool = false) {
        do {
            _ = try engine.reconcile(forceSync: forceSync)
            syncSnapshotFromEngine()
            errorMessage = nil
            isHelperUnavailable = false
        } catch {
            syncSnapshotFromEngine()
            errorMessage = AppErrorPresenter.message(for: error)
            isHelperUnavailable = AppErrorPresenter.isHelperUnavailable(error)
        }
    }

    public func toggleHabit(_ habit: Habit) {
        guard canToggleHabits else { return }
        let nextCompleted = !completedHabits.contains(habit)
        do {
            _ = try engine.setHabit(habit, completed: nextCompleted)
            syncSnapshotFromEngine()
            errorMessage = nil
            isHelperUnavailable = false
        } catch {
            syncSnapshotFromEngine()
            errorMessage = AppErrorPresenter.message(for: error)
            isHelperUnavailable = AppErrorPresenter.isHelperUnavailable(error)
        }
    }

    public func tick() {
        let now = clock.now()
        let currentDay = CalendarDay(date: now, calendar: calendar)
        let wasUnlocked = !isBlocked
        let nextStatus = engine.status

        if (wasUnlocked && nextStatus == .blocked) || currentDay != lastObservedDay {
            reconcile()
            return
        }

        status = nextStatus
    }

    private func syncSnapshotFromEngine() {
        status = engine.status
        completedHabits = engine.state.completedHabits
        unlockUsedForDay = engine.state.unlockUsedForDay
        lastObservedDay = CalendarDay(date: clock.now(), calendar: calendar)
    }
}
