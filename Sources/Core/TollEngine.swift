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
    private var lastAppliedHosts: Set<String>?

    private static let durationRoundingTolerance: TimeInterval = 0.001
    private static let maxTimedGrantDuration: TimeInterval = 24 * 60 * 60
    private static let historyRetentionDays: Int = 400
    private static let reservedTLDs: Set<String> = ["local", "localhost"]

    private enum StateLoadResult {
        case notFound
        case loaded(TollState)
        case migratedFromV1(TollState)
        case failed(Error)
    }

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

        switch loadPersistedState() {
        case .notFound:
            let fresh = TollState()
            let hosts = fallbackBlockedHosts
            if !hosts.isEmpty {
                try enforce(hosts)
            } else {
                lastAppliedHosts = nil
            }
            state = fresh
            hasReconciled = true
            return hosts

        case .failed(let loadError):
            hasReconciled = false
            let hostsToEnforce = fallbackBlockedHosts
                .union(Self.evaluateBlockedHosts(in: state, at: now, calendar: calendar))
                .union(lastAppliedHosts ?? [])
            if !hostsToEnforce.isEmpty {
                try enforce(hostsToEnforce)
            }
            throw TollError.corruptedOrUnreadableState(underlying: loadError)

        case .migratedFromV1(let migrated):
            let hosts = Self.evaluateBlockedHosts(in: migrated, at: now, calendar: calendar)
            try enforce(hosts)
            state = migrated
            hasReconciled = true
            try persistState(migrated)
            return hosts

        case .loaded(var resolved):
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

            if pruneHistory(in: &resolved, at: now) {
                stateChanged = true
            }

            let hosts = Self.evaluateBlockedHosts(in: resolved, at: now, calendar: calendar)
            try enforce(hosts)
            state = resolved
            hasReconciled = true

            if stateChanged {
                try persistState(resolved)
            }
            return hosts
        }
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
        try commitAndEnforce(candidate, at: clock.now())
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
        try commitAndEnforce(candidate, at: now)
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
        candidate.usedUnlockPeriodsByReward.removeValue(forKey: reward.id)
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

        // Ensure all referenced habits still exist and the condition remains satisfiable
        try validateCondition(existing.condition)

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
        try commitAndEnforce(candidate, at: clock.now())
    }

    public func completeOnboarding(habits: [HabitItem], rewards: [Reward]) throws {
        try ensureReconciled()
        let now = clock.now()
        if let activeReward = state.rewards.first(where: { $0.commitment.isActive(at: now) }) {
            throw TollError.commitmentActive(rewardID: activeReward.id)
        }
        guard !habits.isEmpty, !rewards.isEmpty else {
            throw TollError.onboardingIncomplete
        }

        var normalizedHabits: [HabitItem] = []
        normalizedHabits.reserveCapacity(habits.count)
        for habit in habits {
            let trimmedTitle = habit.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedTitle.isEmpty else {
                throw TollError.invalidHabitTitle
            }
            var normalized = habit
            normalized.title = trimmedTitle
            normalized.subtitle = habit.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
            normalizedHabits.append(normalized)
        }

        var normalizedRewards: [Reward] = []
        normalizedRewards.reserveCapacity(rewards.count)
        for reward in rewards {
            let validated = try Self.validateDraftReward(
                reward,
                against: normalizedHabits,
                existingRewards: normalizedRewards,
                at: now
            )
            normalizedRewards.append(validated)
        }

        let candidate = TollState(
            hasCompletedOnboarding: true,
            habits: normalizedHabits,
            rewards: normalizedRewards
        )
        try commitAndEnforce(candidate, at: now)
    }

    public static func validateDraftReward(
        _ reward: Reward,
        against habits: [HabitItem],
        existingRewards: [Reward],
        at now: Date
    ) throws -> Reward {
        let trimmedTitle = reward.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            throw TollError.invalidRewardTitle
        }

        let normalizedHosts = try Self.normalizeAndValidateHosts(
            reward.hosts,
            existingRewards: existingRewards,
            existingID: reward.id
        )

        try validateCondition(reward.condition, against: Set(habits.map(\.id)))

        switch reward.grant {
        case .timed(let duration):
            guard duration.isFinite, duration > 0, duration <= maxTimedGrantDuration else {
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
        normalized.hosts = normalizedHosts
        return normalized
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
            guard canUncheckHabit(habitID, on: today, at: now, in: candidate) else {
                throw TollError.habitLockedForCurrentPeriod(habitID: habitID)
            }
            candidate.completedDaysByHabit[habitID]?.remove(today)
        }

        _ = pruneHistory(in: &candidate, at: now)
        try commitAndEnforce(candidate, at: now)
        return Self.evaluateBlockedHosts(in: state, at: now, calendar: calendar)
    }

    @discardableResult
    public func unlockReward(id: UUID) throws -> Set<String> {
        try ensureReconciled()
        guard let reward = state.rewards.first(where: { $0.id == id }) else {
            throw TollError.rewardNotFound(id)
        }

        let now = clock.now()
        guard reward.commitment.isActive(at: now) else {
            throw TollError.rewardNotEligibleForUnlock(rewardID: id)
        }

        var candidate = state

        // Prune expired/invalid active unlocks before checking eligibility
        for (rewardID, unlock) in candidate.activeUnlocks {
            guard let existingReward = candidate.rewards.first(where: { $0.id == rewardID }),
                  Self.isValidUnlock(unlock, for: existingReward, in: candidate, at: now, calendar: calendar) else {
                candidate.activeUnlocks.removeValue(forKey: rewardID)
                continue
            }
        }

        let period = Self.currentPeriodKey(for: reward.condition, at: now, calendar: calendar)
        let alreadyUsed = candidate.usedUnlockPeriodsByReward[reward.id]?.contains(period) == true
        let alreadyUnlocked = candidate.activeUnlocks[reward.id] != nil
        guard !alreadyUsed && !alreadyUnlocked else {
            throw TollError.unlockAlreadyUsedForPeriod(rewardID: id)
        }

        guard Self.isConditionSatisfied(
            reward.condition,
            in: period,
            history: candidate.completedDaysByHabit,
            calendar: calendar
        ) else {
            throw TollError.rewardNotEligibleForUnlock(rewardID: id)
        }

        let endTime = Self.computeEndTime(for: reward.grant, startedAt: now, calendar: calendar)
        let unlock = RewardUnlock(
            rewardID: reward.id,
            periodKey: period,
            startedAt: now,
            endTime: endTime
        )
        candidate.usedUnlockPeriodsByReward[reward.id, default: []].insert(period)
        candidate.activeUnlocks[reward.id] = unlock

        _ = pruneHistory(in: &candidate, at: now)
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
                hosts.formUnion(reward.hosts)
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

        let eligible = status == .blocked
            && !used
            && isConditionSatisfied(
                reward.condition,
                in: period,
                history: state.completedDaysByHabit,
                calendar: calendar
            )

        return RewardProgress(
            rewardID: reward.id,
            status: status,
            unlockUsedInCurrentPeriod: used,
            isEligibleToUnlock: eligible,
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
        let previousAppliedHosts = lastAppliedHosts
        let targetHosts = Self.evaluateBlockedHosts(in: candidate, at: now, calendar: calendar)

        try persistState(candidate)

        if lastAppliedHosts != targetHosts {
            do {
                try hostBlocker.applyBlockedHosts(targetHosts)
                lastAppliedHosts = targetHosts
            } catch let enforcementError {
                lastAppliedHosts = nil
                hasReconciled = false

                var persistError: Error?
                do {
                    try persist(previousState)
                } catch {
                    persistError = error
                }

                let revertHosts = Self.evaluateBlockedHosts(in: previousState, at: now, calendar: calendar)
                var revertError: Error?
                if !(previousAppliedHosts == nil && revertHosts.isEmpty) {
                    do {
                        try hostBlocker.applyBlockedHosts(revertHosts)
                        lastAppliedHosts = revertHosts
                    } catch {
                        revertError = error
                    }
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

        let normalizedHosts = try Self.normalizeAndValidateHosts(
            reward.hosts,
            existingRewards: state.rewards,
            existingID: existingID
        )

        try validateCondition(reward.condition)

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
        normalized.hosts = normalizedHosts
        return normalized
    }

    private static func normalizeAndValidateHosts(
        _ rawHosts: [String],
        existingRewards: [Reward],
        existingID: UUID?
    ) throws -> [String] {
        guard !rawHosts.isEmpty else {
            throw TollError.invalidRewardHost("")
        }

        let policy = SystemDomainPolicy()
        var normalizedHosts: [String] = []
        normalizedHosts.reserveCapacity(rawHosts.count)
        var seen = Set<String>()

        for rawHost in rawHosts {
            let normalizedHost = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard isValidHost(normalizedHost) else {
                throw TollError.invalidRewardHost(rawHost)
            }
            guard !policy.isProtected(normalizedHost) else {
                throw TollError.protectedSystemDomain(rawHost)
            }
            guard seen.insert(normalizedHost).inserted else {
                throw TollError.duplicateRewardHost(normalizedHost)
            }
            let duplicateHost = existingRewards.contains { reward in
                reward.id != existingID && reward.hosts.contains { existingHost in
                    existingHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedHost
                }
            }
            guard !duplicateHost else {
                throw TollError.duplicateRewardHost(normalizedHost)
            }
            normalizedHosts.append(normalizedHost)
        }

        return normalizedHosts
    }

    private func validateCondition(_ condition: UnlockCondition) throws {
        try Self.validateCondition(condition, against: Set(state.habits.map(\.id)))
    }

    private static func validateCondition(
        _ condition: UnlockCondition,
        against existingHabitIDs: Set<UUID>
    ) throws {
        switch condition {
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
    }

    private func canUncheckHabit(
        _ habitID: UUID,
        on today: CalendarDay,
        at now: Date,
        in currentState: TollState
    ) -> Bool {
        var simulatedHistory = currentState.completedDaysByHabit
        simulatedHistory[habitID]?.remove(today)

        for reward in currentState.rewards where reward.condition.referencedHabitIDs.contains(habitID) {
            let period = Self.currentPeriodKey(for: reward.condition, at: now, calendar: calendar)
            let usedInPeriod = currentState.usedUnlockPeriodsByReward[reward.id]?.contains(period) == true
            if usedInPeriod,
               !Self.isConditionSatisfied(
                   reward.condition,
                   in: period,
                   history: simulatedHistory,
                   calendar: calendar
               ) {
                return false
            }
        }
        return true
    }

    private func pruneHistory(in tollState: inout TollState, at now: Date) -> Bool {
        var changed = false
        let cutoffDate = calendar.date(byAdding: .day, value: -Self.historyRetentionDays, to: now) ?? now
        let cutoffDay = CalendarDay(date: cutoffDate, calendar: calendar)

        for (habitID, days) in tollState.completedDaysByHabit {
            let filtered = days.filter { day in
                if day.year != cutoffDay.year { return day.year > cutoffDay.year }
                if day.month != cutoffDay.month { return day.month > cutoffDay.month }
                return day.day >= cutoffDay.day
            }
            if filtered.count != days.count {
                tollState.completedDaysByHabit[habitID] = filtered
                changed = true
            }
        }

        for reward in tollState.rewards {
            guard let usedPeriods = tollState.usedUnlockPeriodsByReward[reward.id] else { continue }
            let currentPeriod = Self.currentPeriodKey(for: reward.condition, at: now, calendar: calendar)
            let activePeriod = tollState.activeUnlocks[reward.id]?.periodKey
            let kept = usedPeriods.filter { $0 == currentPeriod || $0 == activePeriod }
            if kept.count != usedPeriods.count {
                tollState.usedUnlockPeriodsByReward[reward.id] = kept
                changed = true
            }
        }

        return changed
    }

    private func loadPersistedState() -> StateLoadResult {
        let data: Data?
        do {
            data = try store.load()
        } catch {
            return .failed(error)
        }

        guard let data else {
            return .notFound
        }

        do {
            return .loaded(try codec.decode(data))
        } catch let v2Error {
            if let v1State = try? SessionStateCodec().decode(data) {
                return .migratedFromV1(migrateV1SessionState(v1State, at: clock.now()))
            }
            return .failed(v2Error)
        }
    }

    private func migrateV1SessionState(_ v1State: SessionState, at now: Date) -> TollState {
        let coldShower = HabitItem(
            title: "Ducha fría",
            subtitle: "Completar una ducha con agua fría",
            symbolName: "snowflake"
        )
        let gym = HabitItem(
            title: "Ir al gimnasio",
            subtitle: "Completar una sesión de entrenamiento",
            symbolName: "dumbbell.fill"
        )
        let study = HabitItem(
            title: "Estudiar 1 hora",
            subtitle: "Completar 60 minutos de estudio",
            symbolName: "book.fill"
        )

        let idByHabit: [Habit: UUID] = [
            .coldShower: coldShower.id,
            .gym: gym.id,
            .studyOneHour: study.id
        ]

        var completedByHabit: [UUID: Set<CalendarDay>] = [:]
        for habit in v1State.completedHabits {
            if let id = idByHabit[habit] {
                completedByHabit[id] = [v1State.day]
            }
        }

        let instagram = Reward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [coldShower.id, gym.id, study.id]),
            grant: .timed(duration: HabitTollConfiguration.defaultUnlockDuration),
            commitment: Commitment(startedAt: now, endsAt: now.addingTimeInterval(24 * 3600))
        )

        let today = CalendarDay(date: now, calendar: calendar)
        var usedPeriods: [UUID: Set<PeriodKey>] = [:]
        var activeUnlocks: [UUID: RewardUnlock] = [:]

        if v1State.day == today && v1State.unlockUsedForDay {
            usedPeriods[instagram.id] = [.day(today)]
            let status = HabitTollEngine.evaluateStatus(
                for: v1State,
                at: now,
                calendar: calendar,
                configuration: .default
            )
            if case let .unlocked(endTime, _) = status, let window = v1State.activeUnlock {
                activeUnlocks[instagram.id] = RewardUnlock(
                    rewardID: instagram.id,
                    periodKey: .day(today),
                    startedAt: window.startedAt,
                    endTime: endTime
                )
            }
        }

        return TollState(
            hasCompletedOnboarding: true,
            habits: [coldShower, gym, study],
            rewards: [instagram],
            completedDaysByHabit: completedByHabit,
            usedUnlockPeriodsByReward: usedPeriods,
            activeUnlocks: activeUnlocks
        )
    }

    private func enforce(_ hosts: Set<String>) throws {
        do {
            try hostBlocker.applyBlockedHosts(hosts)
            lastAppliedHosts = hosts
        } catch {
            lastAppliedHosts = nil
            hasReconciled = false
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

    private static func isValidHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253 else {
            return false
        }
        for scalar in host.unicodeScalars {
            let v = scalar.value
            let valid = (97...122).contains(v) || (48...57).contains(v) || v == 45 || v == 46
            if !valid { return false }
        }
        guard !host.hasPrefix("."), !host.hasSuffix("."), !host.contains("..") else {
            return false
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else {
            return false
        }
        for label in labels {
            guard !label.isEmpty, label.count <= 63, !label.hasPrefix("-"), !label.hasSuffix("-") else {
                return false
            }
        }
        guard let tld = labels.last else {
            return false
        }
        let tldString = String(tld)
        if reservedTLDs.contains(tldString) || tld.allSatisfy(\.isNumber) {
            return false
        }
        return true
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

        let expectedPeriod = currentPeriodKey(for: reward.condition, at: unlock.startedAt, calendar: calendar)
        guard unlock.periodKey == expectedPeriod else {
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
