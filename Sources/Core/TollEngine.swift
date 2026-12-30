import Foundation

public final class TollEngine {
    public private(set) var state: TollState

    private let clock: Clock
    private let calendar: Calendar
    private let store: StateStore
    private let hostBlocker: HostBlocking
    private let codec: TollStateCodec
    private let fallbackBlockedHosts: Set<String>
    private var hasReconciled = false

    private static let durationRoundingTolerance: TimeInterval = 0.001
    private static let maxTimedGrantDuration: TimeInterval = 24 * 60 * 60

    public init(
        clock: Clock,
        calendar: Calendar = .current,
        store: StateStore,
        hostBlocker: HostBlocking,
        codec: TollStateCodec = TollStateCodec(),
        fallbackBlockedHosts: Set<String> = []
    ) {
        self.clock = clock
        self.calendar = calendar
        self.store = store
        self.hostBlocker = hostBlocker
        self.codec = codec
        self.fallbackBlockedHosts = fallbackBlockedHosts
        self.state = TollState()
    }

    public var blockedHosts: Set<String> {
        Self.evaluateBlockedHosts(in: state, at: clock.now(), calendar: calendar)
    }

    public func progress(for rewardID: UUID) -> RewardProgress? {
        guard let reward = state.rewards.first(where: { $0.id == rewardID }) else {
            return nil
        }
        return Self.evaluateRewardProgress(for: reward, in: state, at: clock.now(), calendar: calendar)
    }

    public func allRewardProgress() -> [RewardProgress] {
        let now = clock.now()
        return state.rewards.map {
            Self.evaluateRewardProgress(for: $0, in: state, at: now, calendar: calendar)
        }
    }

    public func isHabitCompletedToday(_ habitID: UUID) -> Bool {
        let today = CalendarDay(date: clock.now(), calendar: calendar)
        return state.completedDaysByHabit[habitID]?.contains(today) == true
    }

    @discardableResult
    public func reconcile() throws -> Set<String> {
        let now = clock.now()

        guard var resolved = loadPersistedState() else {
            let fresh = TollState()
            state = fresh
            try enforce(fallbackBlockedHosts)
            hasReconciled = true
            try persistState(fresh)
            return fallbackBlockedHosts
        }

        var stateChanged = false
        for (rewardID, unlock) in resolved.activeUnlocks {
            guard let reward = resolved.rewards.first(where: { $0.id == rewardID }) else {
                resolved.activeUnlocks.removeValue(forKey: rewardID)
                stateChanged = true
                continue
            }
            if !Self.isValidUnlock(unlock, for: reward, in: resolved, at: now, calendar: calendar) {
                resolved.activeUnlocks.removeValue(forKey: rewardID)
                stateChanged = true
            }
        }

        let hosts = Self.evaluateBlockedHosts(in: resolved, at: now, calendar: calendar)
        state = resolved
        try enforce(hosts)
        hasReconciled = true

        if stateChanged {
            try persistState(resolved)
        }
        return hosts
    }

    public func addHabit(_ habit: HabitItem) throws {
        try ensureReconciled()
        let trimmedTitle = habit.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            throw TollError.invalidHabitTitle
        }

        var normalized = habit
        normalized.title = trimmedTitle
        normalized.subtitle = habit.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)

        var candidate = state
        candidate.habits.append(normalized)
        try persistState(candidate)
        state = candidate
    }

    public func removeHabit(id: UUID) throws {
        try ensureReconciled()
        guard let index = state.habits.firstIndex(where: { $0.id == id }) else {
            throw TollError.habitNotFound(id)
        }

        let now = clock.now()
        if let blockingReward = state.rewards.first(where: {
            $0.commitment.isActive(at: now) && $0.condition.referencedHabitIDs.contains(id)
        }) {
            throw TollError.commitmentActive(rewardID: blockingReward.id)
        }

        var candidate = state
        candidate.habits.remove(at: index)
        candidate.completedDaysByHabit.removeValue(forKey: id)
        try persistState(candidate)
        state = candidate
    }

    public func addReward(_ reward: Reward) throws {
        try ensureReconciled()
        let now = clock.now()
        let normalized = try validateReward(reward, existingID: nil, at: now)

        var candidate = state
        candidate.rewards.append(normalized)
        try commitAndEnforce(candidate, at: now)
    }

    public func updateReward(_ reward: Reward) throws {
        try ensureReconciled()
        guard let index = state.rewards.firstIndex(where: { $0.id == reward.id }) else {
            throw TollError.rewardNotFound(reward.id)
        }

        let now = clock.now()
        let existing = state.rewards[index]
        if existing.commitment.isActive(at: now) {
            throw TollError.commitmentActive(rewardID: existing.id)
        }

        let normalized = try validateReward(reward, existingID: reward.id, at: now)
        var candidate = state
        candidate.rewards[index] = normalized
        candidate.activeUnlocks.removeValue(forKey: reward.id)
        try commitAndEnforce(candidate, at: now)
    }

    public func removeReward(id: UUID) throws {
        try ensureReconciled()
        guard let index = state.rewards.firstIndex(where: { $0.id == id }) else {
            throw TollError.rewardNotFound(id)
        }

        let now = clock.now()
        if state.rewards[index].commitment.isActive(at: now) {
            throw TollError.commitmentActive(rewardID: id)
        }

        var candidate = state
        candidate.rewards.remove(at: index)
        candidate.activeUnlocks.removeValue(forKey: id)
        candidate.usedUnlockPeriodsByReward.removeValue(forKey: id)
        try commitAndEnforce(candidate, at: now)
    }

    public func renewReward(id: UUID, until newEndsAt: Date) throws {
        try ensureReconciled()
        guard let index = state.rewards.firstIndex(where: { $0.id == id }) else {
            throw TollError.rewardNotFound(id)
        }

        let now = clock.now()
        let existing = state.rewards[index]
        guard newEndsAt > now, newEndsAt > existing.commitment.endsAt else {
            throw TollError.invalidCommitmentRenewal
        }

        var candidate = state
        candidate.rewards[index].commitment = Commitment(
            startedAt: existing.commitment.startedAt,
            endsAt: newEndsAt
        )
        try commitAndEnforce(candidate, at: now)
    }

    public func completeOnboarding() throws {
        try ensureReconciled()
        guard !state.habits.isEmpty, !state.rewards.isEmpty else {
            throw TollError.onboardingIncomplete
        }

        var candidate = state
        candidate.hasCompletedOnboarding = true
        try persistState(candidate)
        state = candidate
    }

    @discardableResult
    public func setHabitCompleted(_ habitID: UUID, completed: Bool) throws -> Set<String> {
        try ensureReconciled()
        guard state.habits.contains(where: { $0.id == habitID }) else {
            throw TollError.habitNotFound(habitID)
        }

        let now = clock.now()
        let today = CalendarDay(date: now, calendar: calendar)
        var candidate = state

        // Prune expired/invalid active unlocks before evaluating new ones
        for (rewardID, unlock) in candidate.activeUnlocks {
            guard let reward = candidate.rewards.first(where: { $0.id == rewardID }),
                  Self.isValidUnlock(unlock, for: reward, in: candidate, at: now, calendar: calendar) else {
                candidate.activeUnlocks.removeValue(forKey: rewardID)
                continue
            }
        }

        if completed {
            candidate.completedDaysByHabit[habitID, default: []].insert(today)
        } else {
            // Do not allow unchecking today's habit if a reward already earned an unlock depending on today
            if !canUncheckHabit(habitID, on: today, at: now, in: candidate) {
                return Self.evaluateBlockedHosts(in: state, at: now, calendar: calendar)
            }
            candidate.completedDaysByHabit[habitID]?.remove(today)
        }

        for reward in candidate.rewards where reward.commitment.isActive(at: now) {
            let period = Self.currentPeriodKey(for: reward.condition, at: now, calendar: calendar)
            let alreadyUsed = candidate.usedUnlockPeriodsByReward[reward.id]?.contains(period) == true
            let alreadyUnlocked = candidate.activeUnlocks[reward.id] != nil

            if !alreadyUsed && !alreadyUnlocked,
               Self.isConditionSatisfied(
                   reward.condition,
                   in: period,
                   history: candidate.completedDaysByHabit,
                   calendar: calendar
               ) {
                let endTime = Self.computeEndTime(for: reward.grant, startedAt: now, calendar: calendar)
                let unlock = RewardUnlock(
                    rewardID: reward.id,
                    periodKey: period,
                    startedAt: now,
                    endTime: endTime
                )
                candidate.usedUnlockPeriodsByReward[reward.id, default: []].insert(period)
                candidate.activeUnlocks[reward.id] = unlock
            }
        }

        try commitAndEnforce(candidate, at: now)
        return Self.evaluateBlockedHosts(in: state, at: now, calendar: calendar)
    }

    // MARK: - Pure Static Evaluators

    public static func evaluateBlockedHosts(
        in state: TollState,
        at now: Date,
        calendar: Calendar
    ) -> Set<String> {
        var hosts = Set<String>()
        for reward in state.rewards {
            if evaluateRewardStatus(for: reward, in: state, at: now, calendar: calendar) == .blocked {
                hosts.insert(reward.host)
            }
        }
        return hosts
    }

    public static func evaluateRewardStatus(
        for reward: Reward,
        in state: TollState,
        at now: Date,
        calendar: Calendar
    ) -> RewardStatus {
        guard reward.commitment.isActive(at: now) else {
            return .commitmentExpired
        }

        if let unlock = state.activeUnlocks[reward.id],
           isValidUnlock(unlock, for: reward, in: state, at: now, calendar: calendar) {
            return .unlocked(
                endTime: unlock.endTime,
                remaining: unlock.endTime.timeIntervalSince(now)
            )
        }

        return .blocked
    }

    public static func evaluateRewardProgress(
        for reward: Reward,
        in state: TollState,
        at now: Date,
        calendar: Calendar
    ) -> RewardProgress {
        let status = evaluateRewardStatus(for: reward, in: state, at: now, calendar: calendar)
        let period = currentPeriodKey(for: reward.condition, at: now, calendar: calendar)
        let used = state.usedUnlockPeriodsByReward[reward.id]?.contains(period) == true

        var counts: [UUID: Int] = [:]
        var targets: [UUID: Int] = [:]

        switch reward.condition {
        case .daily(let requiredHabitIDs):
            let today = CalendarDay(date: now, calendar: calendar)
            for habitID in requiredHabitIDs {
                counts[habitID] = state.completedDaysByHabit[habitID]?.contains(today) == true ? 1 : 0
                targets[habitID] = 1
            }

        case .periodic(_, let habitTargets):
            for target in habitTargets {
                let completedDays = state.completedDaysByHabit[target.habitID] ?? []
                counts[target.habitID] = countDays(completedDays, in: period, calendar: calendar)
                targets[target.habitID] = target.requiredDays
            }
        }

        return RewardProgress(
            rewardID: reward.id,
            status: status,
            unlockUsedInCurrentPeriod: used,
            commitmentActive: reward.commitment.isActive(at: now),
            habitCounts: counts,
            habitTargets: targets
        )
    }

    // MARK: - Internal Helpers

    private func ensureReconciled() throws {
        if !hasReconciled {
            _ = try reconcile()
        }
    }

    private func commitAndEnforce(_ candidate: TollState, at now: Date) throws {
        let previousState = state
        let previousHosts = Self.evaluateBlockedHosts(in: previousState, at: now, calendar: calendar)
        let targetHosts = Self.evaluateBlockedHosts(in: candidate, at: now, calendar: calendar)

        try persistState(candidate)

        if targetHosts != previousHosts {
            do {
                try hostBlocker.applyBlockedHosts(targetHosts)
            } catch let enforcementError {
                var persistError: Error?
                do {
                    try persist(previousState)
                } catch {
                    persistError = error
                    hasReconciled = false
                }

                var revertError: Error?
                do {
                    try hostBlocker.applyBlockedHosts(previousHosts)
                } catch {
                    revertError = error
                    hasReconciled = false
                }

                if persistError != nil || revertError != nil {
                    throw TollError.rollbackFailed(
                        enforcementError: enforcementError,
                        persistError: persistError,
                        revertEnforcementError: revertError
                    )
                }
                throw TollError.enforcementFailed(underlying: enforcementError)
            }
        }

        state = candidate
    }

    private func validateReward(_ reward: Reward, existingID: UUID?, at now: Date) throws -> Reward {
        let trimmedTitle = reward.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            throw TollError.invalidRewardTitle
        }

        let normalizedHost = reward.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.isBasicValidHost(normalizedHost) else {
            throw TollError.invalidRewardHost(reward.host)
        }

        let duplicateHost = state.rewards.contains {
            $0.id != existingID && $0.host == normalizedHost
        }
        guard !duplicateHost else {
            throw TollError.duplicateRewardHost(normalizedHost)
        }

        let existingHabitIDs = Set(state.habits.map(\.id))
        switch reward.condition {
        case .daily(let requiredIDs):
            guard !requiredIDs.isEmpty else {
                throw TollError.invalidCondition("Daily reward requires at least one habit")
            }
            for id in requiredIDs where !existingHabitIDs.contains(id) {
                throw TollError.habitNotFound(id)
            }

        case .periodic(let period, let targets):
            guard !targets.isEmpty else {
                throw TollError.invalidCondition("Periodic reward requires at least one habit target")
            }
            var seen = Set<UUID>()
            for target in targets {
                guard existingHabitIDs.contains(target.habitID) else {
                    throw TollError.habitNotFound(target.habitID)
                }
                guard seen.insert(target.habitID).inserted else {
                    throw TollError.invalidCondition("Duplicate habit target in periodic reward")
                }
                guard target.requiredDays >= 1 && target.requiredDays <= period.maxRequiredDays else {
                    throw TollError.invalidCondition(
                        "Required days must be between 1 and \(period.maxRequiredDays) for \(period.rawValue)"
                    )
                }
            }
        }

        switch reward.grant {
        case .timed(let duration):
            guard duration.isFinite, duration > 0, duration <= Self.maxTimedGrantDuration else {
                throw TollError.invalidGrant
            }
        case .restOfDay:
            break
        }

        guard reward.commitment.endsAt > reward.commitment.startedAt,
              reward.commitment.endsAt > now else {
            throw TollError.invalidCommitment
        }

        var normalized = reward
        normalized.title = trimmedTitle
        normalized.host = normalizedHost
        return normalized
    }

    private func canUncheckHabit(
        _ habitID: UUID,
        on today: CalendarDay,
        at now: Date,
        in currentState: TollState
    ) -> Bool {
        for reward in currentState.rewards where reward.condition.referencedHabitIDs.contains(habitID) {
            let period = Self.currentPeriodKey(for: reward.condition, at: now, calendar: calendar)
            if currentState.usedUnlockPeriodsByReward[reward.id]?.contains(period) == true {
                return false
            }
        }
        return true
    }

    private func loadPersistedState() -> TollState? {
        do {
            guard let data = try store.load() else {
                return nil
            }
            return try codec.decode(data)
        } catch {
            return nil
        }
    }

    private func enforce(_ hosts: Set<String>) throws {
        do {
            try hostBlocker.applyBlockedHosts(hosts)
        } catch {
            throw TollError.enforcementFailed(underlying: error)
        }
    }

    private func persistState(_ tollState: TollState) throws {
        do {
            try persist(tollState)
        } catch {
            throw TollError.persistenceFailed(underlying: error)
        }
    }

    private func persist(_ tollState: TollState) throws {
        let data = try codec.encode(tollState)
        try store.save(data)
    }

    private static func isBasicValidHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253, host.contains(".") else {
            return false
        }
        for scalar in host.unicodeScalars {
            let v = scalar.value
            let valid = (97...122).contains(v) || (48...57).contains(v) || v == 45 || v == 46
            if !valid { return false }
        }
        return !host.hasPrefix(".") && !host.hasSuffix(".") && !host.contains("..")
    }

    private static func currentPeriodKey(
        for condition: UnlockCondition,
        at now: Date,
        calendar: Calendar
    ) -> PeriodKey {
        switch condition {
        case .daily:
            return .day(CalendarDay(date: now, calendar: calendar))
        case .periodic(.weekly, _):
            return .week(for: now, calendar: calendar)
        case .periodic(.monthly, _):
            return .month(for: now, calendar: calendar)
        }
    }

    private static func computeEndTime(
        for grant: UnlockGrant,
        startedAt: Date,
        calendar: Calendar
    ) -> Date {
        switch grant {
        case .timed(let duration):
            return startedAt.addingTimeInterval(duration)
        case .restOfDay:
            let startOfDay = calendar.startOfDay(for: startedAt)
            return calendar.date(byAdding: .day, value: 1, to: startOfDay)
                ?? startedAt.addingTimeInterval(maxTimedGrantDuration)
        }
    }

    private static func maxAllowedDuration(
        for grant: UnlockGrant,
        startedAt: Date,
        calendar: Calendar
    ) -> TimeInterval {
        switch grant {
        case .timed(let duration):
            return duration
        case .restOfDay:
            let nextMidnight = computeEndTime(for: .restOfDay, startedAt: startedAt, calendar: calendar)
            return nextMidnight.timeIntervalSince(startedAt)
        }
    }

    private static func isValidUnlock(
        _ unlock: RewardUnlock,
        for reward: Reward,
        in state: TollState,
        at now: Date,
        calendar: Calendar
    ) -> Bool {
        guard unlock.rewardID == reward.id else {
            return false
        }

        let duration = unlock.endTime.timeIntervalSince(unlock.startedAt)
        let maxDuration = maxAllowedDuration(for: reward.grant, startedAt: unlock.startedAt, calendar: calendar)
        guard
            duration.isFinite,
            duration > 0,
            duration <= maxDuration + durationRoundingTolerance,
            now >= unlock.startedAt,
            now < unlock.endTime
        else {
            return false
        }

        guard state.usedUnlockPeriodsByReward[reward.id]?.contains(unlock.periodKey) == true else {
            return false
        }

        return isConditionSatisfied(
            reward.condition,
            in: unlock.periodKey,
            history: state.completedDaysByHabit,
            calendar: calendar
        )
    }

    private static func isConditionSatisfied(
        _ condition: UnlockCondition,
        in period: PeriodKey,
        history: [UUID: Set<CalendarDay>],
        calendar: Calendar
    ) -> Bool {
        switch condition {
        case .daily(let requiredHabitIDs):
            guard case .day(let targetDay) = period, !requiredHabitIDs.isEmpty else {
                return false
            }
            return requiredHabitIDs.allSatisfy { habitID in
                history[habitID]?.contains(targetDay) == true
            }

        case .periodic(let recurrence, let targets):
            switch (recurrence, period) {
            case (.weekly, .week), (.monthly, .month):
                break
            default:
                return false
            }
            guard !targets.isEmpty else { return false }
            return targets.allSatisfy { target in
                let days = history[target.habitID] ?? []
                return countDays(days, in: period, calendar: calendar) >= target.requiredDays
            }
        }
    }

    private static func countDays(
        _ days: Set<CalendarDay>,
        in period: PeriodKey,
        calendar: Calendar
    ) -> Int {
        switch period {
        case .day(let targetDay):
            return days.contains(targetDay) ? 1 : 0

        case .month(let year, let month):
            return days.reduce(0) { count, day in
                count + ((day.year == year && day.month == month) ? 1 : 0)
            }

        case .week:
            var count = 0
            for day in days {
                let components = DateComponents(
                    calendar: calendar,
                    timeZone: calendar.timeZone,
                    year: day.year,
                    month: day.month,
                    day: day.day,
                    hour: 12
                )
                if let noon = components.date,
                   PeriodKey.week(for: noon, calendar: calendar) == period {
                    count += 1
                }
            }
            return count
        }
    }
}
