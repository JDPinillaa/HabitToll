import Core
import Foundation

public enum AppEnforcementState: Equatable, Sendable {
    case unverified
    case confirmed
}

@MainActor
public final class TollViewModel: ObservableObject {
    @Published public private(set) var enforcementState: AppEnforcementState = .unverified
    @Published public private(set) var hasCompletedOnboarding: Bool = false
    @Published public private(set) var habits: [HabitItem] = []
    @Published public private(set) var rewards: [Reward] = []
    @Published public private(set) var rewardProgress: [UUID: RewardProgress] = [:]
    @Published public private(set) var completedHabitIDsToday: Set<UUID> = []
    @Published public private(set) var blockedHosts: Set<String> = []
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var isHelperUnavailable: Bool = false
    @Published public private(set) var isBusy: Bool = false

    private let service: TollServiceProtocol
    private let clock: Clock
    private let calendar: Calendar
    private var lastObservedDay: CalendarDay
    private var pendingReconcileAfterBusy: Bool = false

    public init(
        service: TollServiceProtocol,
        clock: Clock = SystemClock(),
        calendar: Calendar = .current
    ) {
        self.service = service
        self.clock = clock
        self.calendar = calendar
        self.lastObservedDay = CalendarDay(date: clock.now(), calendar: calendar)
    }

    public var currentDate: Date {
        clock.now()
    }

    public var isVerified: Bool {
        enforcementState == .confirmed
    }

    public var shouldShowOnboarding: Bool {
        !hasCompletedOnboarding
    }

    public var canMutate: Bool {
        enforcementState == .confirmed && !isBusy
    }

    public var blockedRewardsCount: Int {
        rewards.filter { rewardProgress[$0.id]?.status == .blocked }.count
    }

    public var unlockedRewardsCount: Int {
        rewards.filter {
            if case .unlocked = rewardProgress[$0.id]?.status { return true }
            return false
        }.count
    }

    public var readyToUnlockRewardsCount: Int {
        rewards.filter { rewardProgress[$0.id]?.isEligibleToUnlock == true }.count
    }

    public var statusHeadline: String {
        guard enforcementState == .confirmed else {
            return "Estado de bloqueo no verificado"
        }
        if rewards.isEmpty {
            return "Sin recompensas configuradas"
        }
        if unlockedRewardsCount > 0 && blockedRewardsCount > 0 {
            return "\(blockedRewardsCount) bloqueadas · \(unlockedRewardsCount) desbloqueadas"
        }
        if unlockedRewardsCount > 0 {
            return unlockedRewardsCount == 1 ? "1 recompensa desbloqueada" : "\(unlockedRewardsCount) recompensas desbloqueadas"
        }
        if blockedRewardsCount > 0 {
            let count = blockedHosts.count
            return count == 1 ? "1 sitio bloqueado" : "\(count) sitios bloqueados"
        }
        return "Todos los compromisos vencidos"
    }

    public var statusSubtitle: String {
        guard enforcementState == .confirmed else {
            if isHelperUnavailable {
                return "El helper privilegiado no está disponible; no se puede confirmar el estado en /etc/hosts."
            }
            return "Sincroniza con el helper privilegiado para confirmar el estado de tus bloqueos."
        }
        if rewards.isEmpty {
            return "Agrega una recompensa para activar el bloqueo basado en tus hábitos."
        }
        if unlockedRewardsCount > 0 {
            return "Cada recompensa se volverá a bloquear automáticamente cuando termine su ventana."
        }
        if readyToUnlockRewardsCount > 0 {
            return readyToUnlockRewardsCount == 1
                ? "Tienes 1 recompensa lista; elige cuándo desbloquearla."
                : "Tienes \(readyToUnlockRewardsCount) recompensas listas; elige cuándo desbloquear cada una."
        }
        if blockedRewardsCount > 0 {
            return "Completa tus hábitos diarios o metas periódicas para ganar acceso temporal."
        }
        return "Renueva un compromiso para volver a activar su bloqueo."
    }

    public func formattedRemainingTime(for rewardID: UUID) -> String? {
        guard case let .unlocked(_, remaining) = rewardProgress[rewardID]?.status else {
            return nil
        }
        return TimeRemainingFormatter.format(remaining)
    }

    public func unlockProgressRatio(for reward: Reward) -> Double {
        guard case let .unlocked(endTime, remaining) = rewardProgress[reward.id]?.status else {
            return 0
        }
        switch reward.grant {
        case .timed(let duration) where duration > 0:
            return min(max(remaining / duration, 0), 1)
        case .restOfDay:
            let dayTotal = 24.0 * 3600.0
            let remainingClamped = min(max(endTime.timeIntervalSince(clock.now()), 0), dayTotal)
            return min(max(remainingClamped / dayTotal, 0), 1)
        default:
            return 0
        }
    }

    public func canDeleteHabit(_ habitID: UUID) -> Bool {
        let now = clock.now()
        return !rewards.contains { reward in
            reward.commitment.isActive(at: now) && reward.condition.referencedHabitIDs.contains(habitID)
        }
    }

    public func canModifyReward(_ reward: Reward) -> Bool {
        !reward.commitment.isActive(at: clock.now())
    }

    public func canUnlockReward(_ rewardID: UUID) -> Bool {
        canMutate && rewardProgress[rewardID]?.isEligibleToUnlock == true
    }

    public func dismissError() {
        errorMessage = nil
    }

    // MARK: - Trigger Helpers for SwiftUI Actions

    public func triggerReconcile() {
        Task { [weak self] in
            await self?.reconcile()
        }
    }

    public func triggerToggleHabit(_ habitID: UUID) {
        Task { [weak self] in
            await self?.toggleHabit(habitID)
        }
    }

    public func triggerRemoveHabit(id: UUID) {
        Task { [weak self] in
            await self?.removeHabit(id: id)
        }
    }

    public func triggerRemoveReward(id: UUID) {
        Task { [weak self] in
            await self?.removeReward(id: id)
        }
    }

    public func triggerUnlockReward(id: UUID) {
        Task { [weak self] in
            await self?.unlockReward(id: id)
        }
    }

    // MARK: - Async Operations

    public func reconcile() async {
        guard !isBusy else {
            pendingReconcileAfterBusy = true
            return
        }

        isBusy = true
        do {
            let snapshot = try await service.reconcile()
            applyConfirmedSnapshot(snapshot)
            errorMessage = nil
            isHelperUnavailable = false
        } catch {
            let fallback = await service.currentSnapshot()
            applyError(error, fallbackSnapshot: fallback, fromReconcile: true)
        }
        isBusy = false

        await drainPendingReconcile()
    }

    @discardableResult
    public func addHabit(title: String, subtitle: String, symbolName: String) async -> Bool {
        let item = HabitItem(title: title, subtitle: subtitle, symbolName: symbolName)
        return await runMutation {
            try await self.service.addHabit(item)
        }
    }

    @discardableResult
    public func removeHabit(id: UUID) async -> Bool {
        await runMutation {
            try await self.service.removeHabit(id: id)
        }
    }

    @discardableResult
    public func addReward(
        title: String,
        hosts: [String],
        condition: UnlockCondition,
        grant: UnlockGrant,
        commitmentDays: Int
    ) async -> Bool {
        let now = clock.now()
        let endsAt = now.addingTimeInterval(TimeInterval(commitmentDays) * 24 * 3600)
        let reward = Reward(
            title: title,
            hosts: hosts,
            condition: condition,
            grant: grant,
            commitment: Commitment(startedAt: now, endsAt: endsAt)
        )
        return await runMutation {
            try await self.service.addReward(reward)
        }
    }

    @discardableResult
    public func updateReward(_ reward: Reward) async -> Bool {
        await runMutation {
            try await self.service.updateReward(reward)
        }
    }

    @discardableResult
    public func removeReward(id: UUID) async -> Bool {
        await runMutation {
            try await self.service.removeReward(id: id)
        }
    }

    @discardableResult
    public func renewReward(id: UUID, extensionDays: Int) async -> Bool {
        guard let existing = rewards.first(where: { $0.id == id }) else {
            errorMessage = AppErrorPresenter.message(for: TollError.rewardNotFound(id))
            return false
        }
        let baseDate = max(clock.now(), existing.commitment.endsAt)
        let newEndsAt = baseDate.addingTimeInterval(TimeInterval(extensionDays) * 24 * 3600)
        return await runMutation {
            try await self.service.renewReward(id: id, until: newEndsAt)
        }
    }

    @discardableResult
    public func completeOnboarding() async -> Bool {
        await runMutation {
            try await self.service.completeOnboarding()
        }
    }

    @discardableResult
    public func activateOnboarding(habits: [HabitItem], rewards: [Reward]) async -> Bool {
        await runMutation {
            try await self.service.completeOnboarding(habits: habits, rewards: rewards)
        }
    }

    public func toggleHabit(_ habitID: UUID) async {
        guard canMutate else { return }
        let nextCompleted = !completedHabitIDsToday.contains(habitID)
        _ = await runMutation {
            try await self.service.setHabitCompleted(habitID, completed: nextCompleted)
        }
    }

    @discardableResult
    public func unlockReward(id: UUID) async -> Bool {
        await runMutation {
            try await self.service.unlockReward(id: id)
        }
    }

    public func tick() async {
        guard enforcementState == .confirmed, !isBusy else { return }
        let now = clock.now()
        let currentDay = CalendarDay(date: now, calendar: calendar)

        var needsReconcile = currentDay != lastObservedDay
        var updatedProgress = rewardProgress

        for reward in rewards {
            guard let progress = updatedProgress[reward.id] else { continue }

            if progress.commitmentActive && !reward.commitment.isActive(at: now) {
                needsReconcile = true
                break
            }

            if case let .unlocked(endTime, _) = progress.status {
                let remaining = endTime.timeIntervalSince(now)
                if remaining <= 0 {
                    needsReconcile = true
                    break
                }
                updatedProgress[reward.id] = RewardProgress(
                    rewardID: progress.rewardID,
                    status: .unlocked(endTime: endTime, remaining: remaining),
                    unlockUsedInCurrentPeriod: progress.unlockUsedInCurrentPeriod,
                    isEligibleToUnlock: progress.isEligibleToUnlock,
                    commitmentActive: progress.commitmentActive,
                    habitCounts: progress.habitCounts,
                    habitTargets: progress.habitTargets
                )
            }
        }

        if needsReconcile {
            await reconcile()
        } else if updatedProgress != rewardProgress {
            rewardProgress = updatedProgress
        }
    }

    // MARK: - Internal Helpers

    private func runMutation(_ operation: () async throws -> TollSnapshot) async -> Bool {
        guard canMutate else { return false }

        isBusy = true
        let succeeded: Bool
        do {
            let snapshot = try await operation()
            applyConfirmedSnapshot(snapshot)
            errorMessage = nil
            isHelperUnavailable = false
            succeeded = true
        } catch {
            let fallback = await service.currentSnapshot()
            applyError(error, fallbackSnapshot: fallback, fromReconcile: false)
            succeeded = false
        }
        isBusy = false

        await drainPendingReconcile()
        return succeeded
    }

    private func drainPendingReconcile() async {
        if pendingReconcileAfterBusy {
            pendingReconcileAfterBusy = false
            await reconcile()
        }
    }

    private func applyConfirmedSnapshot(_ snapshot: TollSnapshot) {
        enforcementState = .confirmed
        hasCompletedOnboarding = snapshot.hasCompletedOnboarding
        habits = snapshot.habits
        rewards = snapshot.rewards
        rewardProgress = snapshot.rewardProgress
        completedHabitIDsToday = snapshot.completedHabitIDsToday
        blockedHosts = snapshot.blockedHosts
        lastObservedDay = CalendarDay(date: clock.now(), calendar: calendar)
    }

    private func applyError(
        _ error: Error,
        fallbackSnapshot: TollSnapshot,
        fromReconcile: Bool
    ) {
        hasCompletedOnboarding = fallbackSnapshot.hasCompletedOnboarding
        habits = fallbackSnapshot.habits
        rewards = fallbackSnapshot.rewards
        rewardProgress = fallbackSnapshot.rewardProgress
        completedHabitIDsToday = fallbackSnapshot.completedHabitIDsToday
        blockedHosts = fallbackSnapshot.blockedHosts
        lastObservedDay = CalendarDay(date: clock.now(), calendar: calendar)

        let helperUnavailable = AppErrorPresenter.isHelperUnavailable(error)
        isHelperUnavailable = helperUnavailable
        errorMessage = AppErrorPresenter.message(for: error)

        if helperUnavailable {
            enforcementState = .unverified
            return
        }

        if let tollError = error as? TollError {
            switch tollError {
            case .enforcementFailed, .rollbackFailed, .corruptedOrUnreadableState:
                enforcementState = .unverified
            case .persistenceFailed:
                enforcementState = fromReconcile ? .unverified : enforcementState
            default:
                // Validation or business-rule error (e.g. protectedSystemDomain, commitmentActive, habitLocked)
                // leaves the previously confirmed enforcement state intact.
                break
            }
            return
        }

        enforcementState = .unverified
    }
}
