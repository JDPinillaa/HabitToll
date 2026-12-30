import Core
import Foundation

public enum EnforcementState: Equatable, Sendable {
    case unverified
    case blockedConfirmed
    case unlockedConfirmed(endTime: Date, remaining: TimeInterval)
}

@MainActor
public final class HabitTollViewModel: ObservableObject {
    @Published public private(set) var enforcementState: EnforcementState = .unverified
    @Published public private(set) var completedHabits: Set<Habit> = []
    @Published public private(set) var unlockUsedForDay: Bool = false
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var isHelperUnavailable: Bool = false
    @Published public private(set) var isBusy: Bool = false

    public let orderedHabits: [Habit] = [.coldShower, .gym, .studyOneHour]
    public let targetSiteName: String = "Instagram"

    private let service: HabitTollServiceProtocol
    private let clock: Clock
    private let calendar: Calendar
    private let configuration: HabitTollConfiguration
    private var lastObservedDay: CalendarDay
    private var pendingReconcileAfterBusy: Bool = false

    public init(
        service: HabitTollServiceProtocol,
        clock: Clock = SystemClock(),
        calendar: Calendar = .current,
        configuration: HabitTollConfiguration = .default
    ) {
        self.service = service
        self.clock = clock
        self.calendar = calendar
        self.configuration = configuration
        self.lastObservedDay = CalendarDay(date: clock.now(), calendar: calendar)
    }

    public var isVerified: Bool {
        enforcementState != .unverified
    }

    public var isBlocked: Bool {
        if case .unlockedConfirmed = enforcementState {
            return false
        }
        return true
    }

    public var canToggleHabits: Bool {
        enforcementState == .blockedConfirmed && !unlockUsedForDay && !isBusy
    }

    public var completedCount: Int {
        orderedHabits.filter { completedHabits.contains($0) }.count
    }

    public var totalHabitsCount: Int {
        orderedHabits.count
    }

    public var formattedRemainingTime: String? {
        guard case .unlockedConfirmed(_, let remaining) = enforcementState else {
            return nil
        }
        return TimeRemainingFormatter.format(remaining)
    }

    public var remainingProgress: Double {
        guard case .unlockedConfirmed(_, let remaining) = enforcementState,
              configuration.unlockDuration > 0 else {
            return 0
        }
        return min(max(remaining / configuration.unlockDuration, 0), 1)
    }

    public var statusHeadline: String {
        switch enforcementState {
        case .unverified:
            return "Estado de bloqueo no verificado"
        case .blockedConfirmed:
            return "\(targetSiteName) bloqueado"
        case .unlockedConfirmed:
            return "\(targetSiteName) desbloqueado"
        }
    }

    public var statusSubtitle: String {
        switch enforcementState {
        case .unverified:
            if isHelperUnavailable {
                return "El helper privilegiado no está disponible; no se puede confirmar el estado en /etc/hosts."
            }
            return "Sincroniza con el helper privilegiado para confirmar el estado de \(targetSiteName)."
        case .unlockedConfirmed:
            return "Se volverá a bloquear automáticamente cuando termine el tiempo."
        case .blockedConfirmed:
            if unlockUsedForDay {
                return "Ya utilizaste tu desbloqueo de hoy. Vuelve mañana para desbloquearlo de nuevo."
            }
            let minutes = Int(configuration.unlockDuration / 60)
            return "Completa los \(totalHabitsCount) hábitos de hoy para desbloquear \(minutes) minutos."
        }
    }

    public func triggerReconcile(forceSync: Bool = false) {
        Task { [weak self] in
            await self?.reconcile(forceSync: forceSync)
        }
    }

    public func triggerToggleHabit(_ habit: Habit) {
        Task { [weak self] in
            await self?.toggleHabit(habit)
        }
    }

    public func reconcile(forceSync: Bool = false) async {
        guard !isBusy else {
            pendingReconcileAfterBusy = true
            return
        }

        isBusy = true
        do {
            let snapshot = try await service.reconcile(forceSync: forceSync)
            applyConfirmedSnapshot(snapshot)
            errorMessage = nil
            isHelperUnavailable = false
        } catch {
            let snapshot = await service.currentSnapshot()
            applyError(error, fallbackSnapshot: snapshot, fromReconcile: true)
        }
        isBusy = false

        if pendingReconcileAfterBusy {
            pendingReconcileAfterBusy = false
            await reconcile(forceSync: false)
        }
    }

    public func toggleHabit(_ habit: Habit) async {
        guard canToggleHabits else { return }
        let nextCompleted = !completedHabits.contains(habit)

        isBusy = true
        do {
            let snapshot = try await service.setHabit(habit, completed: nextCompleted)
            applyConfirmedSnapshot(snapshot)
            errorMessage = nil
            isHelperUnavailable = false
        } catch {
            let snapshot = await service.currentSnapshot()
            applyError(error, fallbackSnapshot: snapshot, fromReconcile: false)
        }
        isBusy = false

        if pendingReconcileAfterBusy {
            pendingReconcileAfterBusy = false
            await reconcile(forceSync: false)
        }
    }

    public func tick() async {
        let now = clock.now()
        let currentDay = CalendarDay(date: now, calendar: calendar)

        if case .unlockedConfirmed(let endTime, _) = enforcementState {
            let remaining = endTime.timeIntervalSince(now)
            if remaining <= 0 {
                await reconcile(forceSync: false)
                return
            }
            enforcementState = .unlockedConfirmed(endTime: endTime, remaining: remaining)
        }

        if currentDay != lastObservedDay {
            await reconcile(forceSync: false)
        }
    }

    private func applyConfirmedSnapshot(_ snapshot: EngineSnapshot) {
        switch snapshot.status {
        case .blocked:
            enforcementState = .blockedConfirmed
        case let .unlocked(endTime, remaining):
            enforcementState = .unlockedConfirmed(endTime: endTime, remaining: remaining)
        }
        completedHabits = snapshot.completedHabits
        unlockUsedForDay = snapshot.unlockUsedForDay
        lastObservedDay = CalendarDay(date: clock.now(), calendar: calendar)
    }

    private func applyError(
        _ error: Error,
        fallbackSnapshot: EngineSnapshot,
        fromReconcile: Bool
    ) {
        completedHabits = fallbackSnapshot.completedHabits
        unlockUsedForDay = fallbackSnapshot.unlockUsedForDay
        lastObservedDay = CalendarDay(date: clock.now(), calendar: calendar)

        let helperUnavailable = AppErrorPresenter.isHelperUnavailable(error)
        isHelperUnavailable = helperUnavailable
        errorMessage = AppErrorPresenter.message(for: error)

        if helperUnavailable {
            enforcementState = .unverified
            return
        }

        if let coreError = error as? HabitTollError {
            switch coreError {
            case .blockEnforcementFailed, .rollbackFailed:
                enforcementState = .unverified
            case .persistenceFailed:
                enforcementState = fromReconcile ? .blockedConfirmed : enforcementState
            case .unblockFailed:
                enforcementState = .blockedConfirmed
            }
            return
        }

        enforcementState = .unverified
    }
}
