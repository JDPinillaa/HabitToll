import Foundation
import XCTest
@testable import Core

final class TollEngineTests: XCTestCase {
    private var clock: V2FakeClock!
    private var calendar: Calendar!
    private var store: V2MemoryStore!
    private var blocker: V2SpyHostBlocker!

    override func setUp() {
        super.setUp()
        var iso = Calendar(identifier: .iso8601)
        iso.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar = iso
        // 2026-01-05 is a Monday in ISO 8601
        clock = V2FakeClock(now: makeDate(year: 2026, month: 1, day: 5, hour: 9, minute: 0))
        store = V2MemoryStore()
        blocker = V2SpyHostBlocker()
    }

    func testOnboardingAndValidationRejectInvalidInputs() throws {
        let engine = makeEngine()
        try engine.reconcile()

        XCTAssertThrowsError(try engine.completeOnboarding()) { error in
            guard case TollError.onboardingIncomplete = error else {
                XCTFail("Expected onboardingIncomplete, got \(error)")
                return
            }
        }

        XCTAssertThrowsError(try engine.addHabit(HabitItem(title: "   "))) { error in
            guard case TollError.invalidHabitTitle = error else {
                XCTFail("Expected invalidHabitTitle, got \(error)")
                return
            }
        }

        let study = HabitItem(title: "Estudiar 1 hora")
        try engine.addHabit(study)

        let threeMonthsLater = clock.now().addingTimeInterval(90 * 24 * 3600)
        // Weekly > 7 days rejected
        let impossibleWeekly = Reward(
            title: "YouTube",
            hosts: ["youtube.com"],
            condition: .periodic(period: .weekly, targets: [HabitTarget(habitID: study.id, requiredDays: 8)]),
            grant: .restOfDay,
            commitment: Commitment(startedAt: clock.now(), endsAt: threeMonthsLater)
        )
        XCTAssertThrowsError(try engine.addReward(impossibleWeekly)) { error in
            guard case TollError.invalidCondition = error else {
                XCTFail("Expected invalidCondition, got \(error)")
                return
            }
        }

        // Monthly > 28 days rejected
        let impossibleMonthly = Reward(
            title: "YouTube",
            hosts: ["youtube.com"],
            condition: .periodic(period: .monthly, targets: [HabitTarget(habitID: study.id, requiredDays: 29)]),
            grant: .restOfDay,
            commitment: Commitment(startedAt: clock.now(), endsAt: threeMonthsLater)
        )
        XCTAssertThrowsError(try engine.addReward(impossibleMonthly))

        // Valid reward added & immediately blocks host
        let instagram = Reward(
            title: "Instagram",
            hosts: ["Instagram.COM"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: clock.now(), endsAt: threeMonthsLater)
        )
        try engine.addReward(instagram)
        XCTAssertEqual(blocker.appliedHostSets.last, ["instagram.com"])

        // Duplicate host rejected
        let duplicate = Reward(
            title: "IG 2",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .restOfDay,
            commitment: Commitment(startedAt: clock.now(), endsAt: threeMonthsLater)
        )
        XCTAssertThrowsError(try engine.addReward(duplicate)) { error in
            guard case TollError.duplicateRewardHost = error else {
                XCTFail("Expected duplicateRewardHost, got \(error)")
                return
            }
        }

        try engine.completeOnboarding()
        XCTAssertTrue(engine.state.hasCompletedOnboarding)
    }

    func testDailyTimedRewardUnlocksForConfiguredDurationAndRelocksAtEndTime() throws {
        let engine = makeEngine()
        let study = HabitItem(title: "Estudiar")
        let gym = HabitItem(title: "Gimnasio")
        try engine.addHabit(study)
        try engine.addHabit(gym)

        let reward = Reward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [study.id, gym.id]),
            grant: .timed(duration: 15 * 60),
            commitment: Commitment(startedAt: clock.now(), endsAt: clock.now().addingTimeInterval(30 * 24 * 3600))
        )
        try engine.addReward(reward)
        blocker.reset()

        let afterFirst = try engine.setHabitCompleted(study.id, completed: true)
        XCTAssertEqual(afterFirst, ["instagram.com"])
        XCTAssertEqual(engine.progress(for: reward.id)?.status, .blocked)

        let afterSecond = try engine.setHabitCompleted(gym.id, completed: true)
        XCTAssertEqual(afterSecond, ["instagram.com"])
        XCTAssertEqual(engine.progress(for: reward.id)?.isEligibleToUnlock, true)

        let unlockStart = clock.now()
        let afterClaim = try engine.unlockReward(id: reward.id)
        XCTAssertEqual(afterClaim, [])
        XCTAssertEqual(blocker.appliedHostSets, [[]])
        XCTAssertEqual(
            engine.progress(for: reward.id)?.status,
            .unlocked(endTime: unlockStart.addingTimeInterval(15 * 60), remaining: 15 * 60)
        )

        clock.advance(by: 15 * 60)
        let afterExpiry = try engine.reconcile()
        XCTAssertEqual(afterExpiry, ["instagram.com"])
        XCTAssertEqual(engine.progress(for: reward.id)?.status, .blocked)
        XCTAssertEqual(engine.progress(for: reward.id)?.unlockUsedInCurrentPeriod, true)
    }

    func testDailyRestOfDayRewardUnlocksUntilMidnightAndRelocksNextDay() throws {
        clock.set(makeDate(year: 2026, month: 1, day: 5, hour: 14, minute: 30))
        let engine = makeEngine()
        let shower = HabitItem(title: "Ducha fría")
        try engine.addHabit(shower)

        let reward = Reward(
            title: "YouTube",
            hosts: ["youtube.com"],
            condition: .daily(requiredHabitIDs: [shower.id]),
            grant: .restOfDay,
            commitment: Commitment(startedAt: clock.now(), endsAt: clock.now().addingTimeInterval(30 * 24 * 3600))
        )
        try engine.addReward(reward)
        blocker.reset()

        let blockedAfterHabit = try engine.setHabitCompleted(shower.id, completed: true)
        XCTAssertEqual(blockedAfterHabit, ["youtube.com"])
        XCTAssertEqual(engine.progress(for: reward.id)?.isEligibleToUnlock, true)

        let blockedAfterClaim = try engine.unlockReward(id: reward.id)
        XCTAssertEqual(blockedAfterClaim, [])

        let expectedMidnight = makeDate(year: 2026, month: 1, day: 6, hour: 0, minute: 0)
        let expectedRemaining = expectedMidnight.timeIntervalSince(clock.now())
        XCTAssertEqual(
            engine.progress(for: reward.id)?.status,
            .unlocked(endTime: expectedMidnight, remaining: expectedRemaining)
        )

        // 23:59 still unlocked
        clock.set(makeDate(year: 2026, month: 1, day: 5, hour: 23, minute: 59))
        XCTAssertEqual(try engine.reconcile(), [])

        // 00:00 next day re-blocks automatically
        clock.set(expectedMidnight)
        XCTAssertEqual(try engine.reconcile(), ["youtube.com"])
        XCTAssertEqual(engine.progress(for: reward.id)?.status, .blocked)
        XCTAssertFalse(engine.isHabitCompletedToday(shower.id))
    }

    func testDailyRestOfDayRewardAddedAfterHabitsCompletedIsEligibleUntilClaimed() throws {
        clock.set(makeDate(year: 2026, month: 1, day: 5, hour: 14, minute: 30))
        let engine = makeEngine()
        let habits = [
            HabitItem(title: "Ducha fría"),
            HabitItem(title: "Gimnasio"),
            HabitItem(title: "Estudiar 1 hora")
        ]
        for habit in habits {
            try engine.addHabit(habit)
            _ = try engine.setHabitCompleted(habit.id, completed: true)
        }

        let reward = Reward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: Set(habits.map(\.id))),
            grant: .restOfDay,
            commitment: Commitment(
                startedAt: clock.now(),
                endsAt: clock.now().addingTimeInterval(30 * 24 * 3600)
            )
        )
        blocker.reset()
        try engine.addReward(reward)

        // Stays blocked until user explicitly claims, but is immediately eligible
        XCTAssertEqual(engine.blockedHosts, ["instagram.com"])
        XCTAssertEqual(blocker.appliedHostSets, [["instagram.com"]])
        XCTAssertNil(engine.state.activeUnlocks[reward.id])
        XCTAssertEqual(engine.progress(for: reward.id)?.status, .blocked)
        XCTAssertEqual(engine.progress(for: reward.id)?.isEligibleToUnlock, true)

        let expectedMidnight = makeDate(year: 2026, month: 1, day: 6, hour: 0, minute: 0)
        let today = CalendarDay(date: clock.now(), calendar: calendar)
        XCTAssertEqual(try engine.unlockReward(id: reward.id), [])
        XCTAssertEqual(engine.state.activeUnlocks[reward.id]?.startedAt, clock.now())
        XCTAssertEqual(engine.state.activeUnlocks[reward.id]?.endTime, expectedMidnight)
        XCTAssertEqual(engine.state.usedUnlockPeriodsByReward[reward.id], [.day(today)])
        XCTAssertEqual(
            engine.progress(for: reward.id)?.status,
            .unlocked(endTime: expectedMidnight, remaining: expectedMidnight.timeIntervalSince(clock.now()))
        )
    }

    func testAddRewardDoesNotUnlockUnrelatedRewardsOrGrantUnsatisfiedCondition() throws {
        let study = HabitItem(title: "Estudiar")
        let gym = HabitItem(title: "Gimnasio")
        let today = CalendarDay(date: clock.now(), calendar: calendar)
        let existing = Reward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .restOfDay,
            commitment: Commitment(
                startedAt: clock.now(),
                endsAt: clock.now().addingTimeInterval(30 * 24 * 3600)
            )
        )
        store.data = try TollStateCodec().encode(TollState(
            hasCompletedOnboarding: true,
            habits: [study, gym],
            rewards: [existing],
            completedDaysByHabit: [study.id: [today]],
            usedUnlockPeriodsByReward: [:],
            activeUnlocks: [:]
        ))
        let engine = makeEngine()
        XCTAssertEqual(try engine.reconcile(), ["instagram.com"])
        blocker.reset()

        let newReward = Reward(
            title: "YouTube",
            hosts: ["youtube.com"],
            condition: .daily(requiredHabitIDs: [gym.id]),
            grant: .restOfDay,
            commitment: Commitment(
                startedAt: clock.now(),
                endsAt: clock.now().addingTimeInterval(30 * 24 * 3600)
            )
        )
        try engine.addReward(newReward)

        XCTAssertEqual(engine.blockedHosts, ["instagram.com", "youtube.com"])
        XCTAssertNil(engine.state.activeUnlocks[existing.id])
        XCTAssertNil(engine.state.activeUnlocks[newReward.id])
        XCTAssertTrue(engine.state.usedUnlockPeriodsByReward.isEmpty)
        XCTAssertEqual(blocker.appliedHostSets, [["instagram.com", "youtube.com"]])
    }

    func testMonthlyPeriodicRewardCountsDaysAcrossWeeksAndUnlocksRestOfDay() throws {
        let engine = makeEngine()
        let study = HabitItem(title: "Estudiar")
        let shower = HabitItem(title: "Ducha fría")
        try engine.addHabit(study)
        try engine.addHabit(shower)

        let reward = Reward(
            title: "Gaming",
            hosts: ["twitch.tv"],
            condition: .periodic(
                period: .monthly,
                targets: [
                    HabitTarget(habitID: study.id, requiredDays: 7),
                    HabitTarget(habitID: shower.id, requiredDays: 4)
                ]
            ),
            grant: .restOfDay,
            commitment: Commitment(startedAt: clock.now(), endsAt: makeDate(year: 2026, month: 6, day: 1, hour: 0, minute: 0))
        )
        try engine.addReward(reward)

        // Days 1..6: study 6 days, shower 4 days -> still blocked
        for day in 1...6 {
            clock.set(makeDate(year: 2026, month: 1, day: day, hour: 10, minute: 0))
            _ = try engine.setHabitCompleted(study.id, completed: true)
            if day <= 4 {
                _ = try engine.setHabitCompleted(shower.id, completed: true)
            }
            XCTAssertEqual(engine.progress(for: reward.id)?.status, .blocked)
        }

        let midProgress = try XCTUnwrap(engine.progress(for: reward.id))
        XCTAssertEqual(midProgress.habitCounts[study.id], 6)
        XCTAssertEqual(midProgress.habitCounts[shower.id], 4)

        // Day 7: 7th study day makes Twitch eligible; user claims unlock for rest of Jan 7!
        clock.set(makeDate(year: 2026, month: 1, day: 7, hour: 18, minute: 0))
        XCTAssertEqual(try engine.setHabitCompleted(study.id, completed: true), ["twitch.tv"])
        XCTAssertEqual(engine.progress(for: reward.id)?.isEligibleToUnlock, true)
        let blockedOnDay7 = try engine.unlockReward(id: reward.id)
        XCTAssertEqual(blockedOnDay7, [])
        let endOfJan7 = makeDate(year: 2026, month: 1, day: 8, hour: 0, minute: 0)
        XCTAssertEqual(
            engine.progress(for: reward.id)?.status,
            .unlocked(endTime: endOfJan7, remaining: 6 * 3600)
        )

        // Jan 8: expired and already used for January -> stays blocked even if completing more days in Jan
        clock.set(makeDate(year: 2026, month: 1, day: 8, hour: 9, minute: 0))
        XCTAssertEqual(try engine.reconcile(), ["twitch.tv"])
        XCTAssertEqual(try engine.setHabitCompleted(study.id, completed: true), ["twitch.tv"])

        // Feb 1: new month resets period counts to 0
        clock.set(makeDate(year: 2026, month: 2, day: 1, hour: 9, minute: 0))
        _ = try engine.reconcile()
        let febProgress = try XCTUnwrap(engine.progress(for: reward.id))
        XCTAssertEqual(febProgress.habitCounts[study.id], 0)
        XCTAssertEqual(febProgress.habitCounts[shower.id], 0)
        XCTAssertFalse(febProgress.unlockUsedInCurrentPeriod)
    }

    func testWeeklyPeriodicRewardResetsOnNextCalendarWeek() throws {
        let engine = makeEngine()
        let gym = HabitItem(title: "Gimnasio")
        try engine.addHabit(gym)

        let reward = Reward(
            title: "Reddit",
            hosts: ["reddit.com"],
            condition: .periodic(period: .weekly, targets: [HabitTarget(habitID: gym.id, requiredDays: 2)]),
            grant: .restOfDay,
            commitment: Commitment(startedAt: clock.now(), endsAt: makeDate(year: 2026, month: 4, day: 1, hour: 0, minute: 0))
        )
        try engine.addReward(reward)

        // Mon Jan 5 + Tue Jan 6 -> eligible, then user claims rest of Tue Jan 6
        clock.set(makeDate(year: 2026, month: 1, day: 5, hour: 10, minute: 0))
        XCTAssertEqual(try engine.setHabitCompleted(gym.id, completed: true), ["reddit.com"])
        clock.set(makeDate(year: 2026, month: 1, day: 6, hour: 10, minute: 0))
        XCTAssertEqual(try engine.setHabitCompleted(gym.id, completed: true), ["reddit.com"])
        XCTAssertEqual(engine.progress(for: reward.id)?.isEligibleToUnlock, true)
        XCTAssertEqual(try engine.unlockReward(id: reward.id), [])

        // Wed Jan 7 -> same week, blocked
        clock.set(makeDate(year: 2026, month: 1, day: 7, hour: 10, minute: 0))
        XCTAssertEqual(try engine.reconcile(), ["reddit.com"])

        // Next week Mon Jan 12 + Tue Jan 13 -> earns eligibility again and can claim!
        clock.set(makeDate(year: 2026, month: 1, day: 12, hour: 10, minute: 0))
        XCTAssertEqual(try engine.setHabitCompleted(gym.id, completed: true), ["reddit.com"])
        clock.set(makeDate(year: 2026, month: 1, day: 13, hour: 10, minute: 0))
        XCTAssertEqual(try engine.setHabitCompleted(gym.id, completed: true), ["reddit.com"])
        XCTAssertEqual(try engine.unlockReward(id: reward.id), [])
    }

    func testMultipleSimultaneousRewardsIndependentlyBlockAndUnlockHosts() throws {
        let engine = makeEngine()
        let shower = HabitItem(title: "Ducha fría")
        let study = HabitItem(title: "Estudiar")
        try engine.addHabit(shower)
        try engine.addHabit(study)

        let endCommitment = clock.now().addingTimeInterval(90 * 24 * 3600)
        let igReward = Reward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [shower.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: clock.now(), endsAt: endCommitment)
        )
        let ytReward = Reward(
            title: "YouTube",
            hosts: ["youtube.com"],
            condition: .daily(requiredHabitIDs: [shower.id, study.id]),
            grant: .restOfDay,
            commitment: Commitment(startedAt: clock.now(), endsAt: endCommitment)
        )
        try engine.addReward(igReward)
        try engine.addReward(ytReward)

        XCTAssertEqual(engine.blockedHosts, ["instagram.com", "youtube.com"])

        // Completing shower makes ONLY Instagram eligible; claiming unlocks ONLY Instagram while YouTube stays blocked!
        _ = try engine.setHabitCompleted(shower.id, completed: true)
        XCTAssertEqual(engine.progress(for: igReward.id)?.isEligibleToUnlock, true)
        XCTAssertEqual(engine.progress(for: ytReward.id)?.isEligibleToUnlock, false)
        let afterShower = try engine.unlockReward(id: igReward.id)
        XCTAssertEqual(afterShower, ["youtube.com"])

        // Completing study makes YouTube eligible; claiming unlocks YouTube too -> neither blocked
        _ = try engine.setHabitCompleted(study.id, completed: true)
        let afterStudy = try engine.unlockReward(id: ytReward.id)
        XCTAssertEqual(afterStudy, [])

        // After 20 minutes, Instagram re-blocks while YouTube stays unlocked for the rest of the day!
        clock.advance(by: 20 * 60)
        XCTAssertEqual(try engine.reconcile(), ["instagram.com"])
    }

    func testCommitmentContractBlocksWeakeningAndDeletionUntilExpiryAndSupportsRenewal() throws {
        let engine = makeEngine()
        let study = HabitItem(title: "Estudiar")
        let unused = HabitItem(title: "Leer")
        try engine.addHabit(study)
        try engine.addHabit(unused)

        let initialEnd = clock.now().addingTimeInterval(30 * 24 * 3600)
        let reward = Reward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: clock.now(), endsAt: initialEnd)
        )
        try engine.addReward(reward)

        // Cannot delete referenced habit, delete reward, or edit reward while commitment active
        XCTAssertThrowsError(try engine.removeHabit(id: study.id)) { error in
            guard case TollError.commitmentActive(let rid) = error else {
                XCTFail("Expected commitmentActive, got \(error)")
                return
            }
            XCTAssertEqual(rid, reward.id)
        }
        XCTAssertThrowsError(try engine.removeReward(id: reward.id)) { error in
            guard case TollError.commitmentActive = error else {
                XCTFail("Expected commitmentActive, got \(error)")
                return
            }
        }
        var edited = reward
        edited.grant = .restOfDay
        XCTAssertThrowsError(try engine.updateReward(edited)) { error in
            guard case TollError.commitmentActive = error else {
                XCTFail("Expected commitmentActive, got \(error)")
                return
            }
        }

        // Unreferenced habit CAN be removed
        try engine.removeHabit(id: unused.id)

        // Cannot shorten commitment via renewReward
        XCTAssertThrowsError(
            try engine.renewReward(id: reward.id, until: initialEnd.addingTimeInterval(-3600))
        ) { error in
            guard case TollError.invalidCommitmentRenewal = error else {
                XCTFail("Expected invalidCommitmentRenewal, got \(error)")
                return
            }
        }

        // Extending commitment succeeds
        let extendedEnd = initialEnd.addingTimeInterval(60 * 24 * 3600)
        try engine.renewReward(id: reward.id, until: extendedEnd)
        XCTAssertEqual(engine.state.rewards.first?.commitment.endsAt, extendedEnd)

        // After commitment expires -> host unblocked, reward editable/removable or renewable!
        clock.set(extendedEnd)
        XCTAssertEqual(try engine.reconcile(), [])
        XCTAssertEqual(engine.progress(for: reward.id)?.status, .commitmentExpired)

        // Renewing expired reward re-engages blocking immediately
        let renewedEnd = extendedEnd.addingTimeInterval(30 * 24 * 3600)
        try engine.renewReward(id: reward.id, until: renewedEnd)
        XCTAssertEqual(engine.blockedHosts, ["instagram.com"])
        XCTAssertEqual(engine.progress(for: reward.id)?.status, .blocked)

        // Expire again and delete cleanly
        clock.set(renewedEnd)
        _ = try engine.reconcile()
        try engine.removeReward(id: reward.id)
        try engine.removeHabit(id: study.id)
        XCTAssertTrue(engine.state.rewards.isEmpty)
        XCTAssertTrue(engine.state.habits.isEmpty)
    }

    func testTamperedStateAndClockRollbackFailClosed() throws {
        let engine = makeEngine()
        let study = HabitItem(title: "Estudiar")
        try engine.addHabit(study)

        let reward = Reward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: clock.now(), endsAt: clock.now().addingTimeInterval(30 * 24 * 3600))
        )
        try engine.addReward(reward)

        // Tamper JSON with active unlock without completing study habit
        let today = CalendarDay(date: clock.now(), calendar: calendar)
        var tampered = engine.state
        tampered.usedUnlockPeriodsByReward[reward.id] = [.day(today)]
        tampered.activeUnlocks[reward.id] = RewardUnlock(
            rewardID: reward.id,
            periodKey: .day(today),
            startedAt: clock.now(),
            endTime: clock.now().addingTimeInterval(20 * 60)
        )
        store.data = try TollStateCodec().encode(tampered)

        let restarted = makeEngine()
        XCTAssertEqual(try restarted.reconcile(), ["instagram.com"])
        XCTAssertEqual(restarted.progress(for: reward.id)?.status, .blocked)

        // Next day: legitimate unlock followed by clock rollback fails closed
        clock.advance(by: 24 * 3600)
        _ = try restarted.setHabitCompleted(study.id, completed: true)
        XCTAssertEqual(try restarted.unlockReward(id: reward.id), [])
        clock.advance(by: -120)
        XCTAssertEqual(restarted.blockedHosts, ["instagram.com"])
        XCTAssertEqual(try restarted.reconcile(), ["instagram.com"])
    }

    func testBlockerFailureDuringUnlockRollsBackStateAndPersistedStore() throws {
        let engine = makeEngine()
        let study = HabitItem(title: "Estudiar")
        try engine.addHabit(study)
        let reward = Reward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: clock.now(), endsAt: clock.now().addingTimeInterval(30 * 24 * 3600))
        )
        try engine.addReward(reward)
        _ = try engine.setHabitCompleted(study.id, completed: true)
        blocker.reset()

        blocker.failNextCallWith = V2TestError.helperDown

        XCTAssertThrowsError(try engine.unlockReward(id: reward.id)) { error in
            guard case TollError.enforcementFailed = error else {
                XCTFail("Expected enforcementFailed, got \(error)")
                return
            }
        }

        XCTAssertEqual(engine.blockedHosts, ["instagram.com"])
        XCTAssertNil(engine.state.activeUnlocks[reward.id])
        XCTAssertEqual(blocker.appliedHostSets, [[], ["instagram.com"]])

        let persisted = try TollStateCodec().decode(try XCTUnwrap(store.data))
        XCTAssertNil(persisted.activeUnlocks[reward.id])
    }

    func testCorruptedPersistedStateFailsClosedWithoutOverwritingAndPreservesFallback() throws {
        let corruptBytes = Data("{ corrupt".utf8)
        store.data = corruptBytes
        let engine = TollEngine(
            clock: clock,
            calendar: calendar,
            store: store,
            hostBlocker: blocker,
            fallbackBlockedHosts: ["instagram.com"]
        )

        // First reconcile: enforces fallback, preserves corrupt file on disk, throws error
        XCTAssertThrowsError(try engine.reconcile()) { error in
            guard case TollError.corruptedOrUnreadableState = error else {
                XCTFail("Expected corruptedOrUnreadableState, got \(error)")
                return
            }
        }
        XCTAssertEqual(blocker.appliedHostSets, [["instagram.com"]])
        XCTAssertEqual(store.data, corruptBytes)

        // Second reconcile: fallback is STILL preserved (not lost by empty overwrite!)
        XCTAssertThrowsError(try engine.reconcile()) { error in
            guard case TollError.corruptedOrUnreadableState = error else {
                XCTFail("Expected corruptedOrUnreadableState, got \(error)")
                return
            }
        }
        XCTAssertEqual(blocker.appliedHostSets, [["instagram.com"], ["instagram.com"]])
        XCTAssertEqual(store.data, corruptBytes)
    }

    func testTransientReadErrorDoesNotClearExistingBlocksOrDestroyHistory() throws {
        let engine = makeEngine()
        let study = HabitItem(title: "Estudiar")
        try engine.addHabit(study)
        let reward = Reward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: clock.now(), endsAt: clock.now().addingTimeInterval(30 * 24 * 3600))
        )
        try engine.addReward(reward)
        let savedBytes = try XCTUnwrap(store.data)
        blocker.reset()

        // Fresh engine hits transient read failure with empty fallback: must NOT call applyBlockedHosts([]) or wipe store
        store.loadError = V2TestError.diskUnavailable
        let restarted = makeEngine()
        XCTAssertThrowsError(try restarted.reconcile()) { error in
            guard case TollError.corruptedOrUnreadableState = error else {
                XCTFail("Expected corruptedOrUnreadableState, got \(error)")
                return
            }
        }
        XCTAssertEqual(blocker.appliedHostSets, [])
        XCTAssertEqual(store.data, savedBytes)

        // Transient error resolves -> original commitments and rewards recover intact!
        store.loadError = nil
        XCTAssertEqual(try restarted.reconcile(), ["instagram.com"])
        XCTAssertEqual(restarted.state.rewards.count, 1)
        XCTAssertEqual(blocker.appliedHostSets, [["instagram.com"]])
    }

    func testHabitMutationAfterUnlockExpiryReappliesBlockImmediately() throws {
        let engine = makeEngine()
        let study = HabitItem(title: "Estudiar")
        let read = HabitItem(title: "Leer")
        try engine.addHabit(study)
        try engine.addHabit(read)
        let reward = Reward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: clock.now(), endsAt: clock.now().addingTimeInterval(30 * 24 * 3600))
        )
        try engine.addReward(reward)

        // Unlock Instagram -> blocker receives []
        _ = try engine.setHabitCompleted(study.id, completed: true)
        XCTAssertEqual(try engine.unlockReward(id: reward.id), [])
        blocker.reset()

        // Advance past expiry WITHOUT calling reconcile(), then complete an unrelated habit
        clock.advance(by: 25 * 60)
        let blocked = try engine.setHabitCompleted(read.id, completed: true)

        XCTAssertEqual(blocked, ["instagram.com"])
        XCTAssertEqual(blocker.appliedHostSets, [["instagram.com"]])
    }

    func testRemovingRewardAfterCommitmentExpiryUnblocksHostEvenWithoutPriorReconcile() throws {
        let engine = makeEngine()
        let study = HabitItem(title: "Estudiar")
        try engine.addHabit(study)
        let commitmentEnd = clock.now().addingTimeInterval(7 * 24 * 3600)
        let reward = Reward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: clock.now(), endsAt: commitmentEnd)
        )
        try engine.addReward(reward)
        XCTAssertEqual(blocker.appliedHostSets.last, ["instagram.com"])
        blocker.reset()

        // Commitment expires without calling reconcile(), then user removes the reward
        clock.set(commitmentEnd.addingTimeInterval(60))
        try engine.removeReward(id: reward.id)

        XCTAssertEqual(blocker.appliedHostSets, [[]])
    }

    func testFailedReconcileEnforcementRetriesReblockOnSubsequentMutation() throws {
        let engine = makeEngine()
        let study = HabitItem(title: "Estudiar")
        let read = HabitItem(title: "Leer")
        try engine.addHabit(study)
        try engine.addHabit(read)
        let reward = Reward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: clock.now(), endsAt: clock.now().addingTimeInterval(30 * 24 * 3600))
        )
        try engine.addReward(reward)
        _ = try engine.setHabitCompleted(study.id, completed: true)
        XCTAssertEqual(try engine.unlockReward(id: reward.id), [])
        blocker.reset()

        // Unlock expires; reconcile fails to call blocker
        clock.advance(by: 25 * 60)
        blocker.failNextCallWith = V2TestError.helperDown
        XCTAssertThrowsError(try engine.reconcile()) { error in
            guard case TollError.enforcementFailed = error else {
                XCTFail("Expected enforcementFailed, got \(error)")
                return
            }
        }
        blocker.reset()

        // Subsequent mutation MUST retry enforcing ["instagram.com"]!
        let blocked = try engine.setHabitCompleted(read.id, completed: true)
        XCTAssertEqual(blocked, ["instagram.com"])
        XCTAssertEqual(blocker.appliedHostSets.last, ["instagram.com"])
    }

    func testUncheckingHabitAfterUnlockUsedThrowsHabitLockedError() throws {
        let engine = makeEngine()
        let study = HabitItem(title: "Estudiar")
        try engine.addHabit(study)
        let reward = Reward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: clock.now(), endsAt: clock.now().addingTimeInterval(30 * 24 * 3600))
        )
        try engine.addReward(reward)
        _ = try engine.setHabitCompleted(study.id, completed: true)
        XCTAssertEqual(try engine.unlockReward(id: reward.id), [])

        XCTAssertThrowsError(try engine.setHabitCompleted(study.id, completed: false)) { error in
            guard case TollError.habitLockedForCurrentPeriod(let id) = error else {
                XCTFail("Expected habitLockedForCurrentPeriod, got \(error)")
                return
            }
            XCTAssertEqual(id, study.id)
        }
        XCTAssertTrue(engine.isHabitCompletedToday(study.id))
    }

    func testRenewRewardRejectsRewardWhoseReferencedHabitWasDeletedAfterExpiry() throws {
        let engine = makeEngine()
        let study = HabitItem(title: "Estudiar")
        try engine.addHabit(study)
        let initialEnd = clock.now().addingTimeInterval(7 * 24 * 3600)
        let reward = Reward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: clock.now(), endsAt: initialEnd)
        )
        try engine.addReward(reward)

        clock.set(initialEnd.addingTimeInterval(60))
        _ = try engine.reconcile()
        try engine.removeHabit(id: study.id)

        XCTAssertThrowsError(
            try engine.renewReward(id: reward.id, until: initialEnd.addingTimeInterval(30 * 24 * 3600))
        ) { error in
            guard case TollError.habitNotFound(let id) = error else {
                XCTFail("Expected habitNotFound, got \(error)")
                return
            }
            XCTAssertEqual(id, study.id)
        }
    }

    func testTamperedUnlockWithMismatchedPeriodKeyAndInvalidHostsAreRejected() throws {
        let engine = makeEngine()
        let study = HabitItem(title: "Estudiar")
        try engine.addHabit(study)

        // Reject IPv4, .local, leading hyphen
        let end = clock.now().addingTimeInterval(30 * 24 * 3600)
        for badHost in ["127.0.0.1", "mybox.local", "-bad.com", "bad-.com", "foo.localhost"] {
            let badReward = Reward(
                title: "Bad",
                hosts: [badHost],
                condition: .daily(requiredHabitIDs: [study.id]),
                grant: .timed(duration: 20 * 60),
                commitment: Commitment(startedAt: clock.now(), endsAt: end)
            )
            XCTAssertThrowsError(try engine.addReward(badReward), "Expected rejection for \(badHost)")
        }

        // Complete study on Jan 5, then tamper JSON on Jan 6 pairing Jan 6 startedAt with Jan 5 periodKey
        let reward = Reward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: clock.now(), endsAt: end)
        )
        try engine.addReward(reward)
        _ = try engine.setHabitCompleted(study.id, completed: true)
        XCTAssertEqual(try engine.unlockReward(id: reward.id), [])

        let jan5 = CalendarDay(date: clock.now(), calendar: calendar)
        clock.advance(by: 24 * 3600) // Jan 6
        var tampered = engine.state
        tampered.activeUnlocks[reward.id] = RewardUnlock(
            rewardID: reward.id,
            periodKey: .day(jan5),
            startedAt: clock.now(),
            endTime: clock.now().addingTimeInterval(20 * 60)
        )
        store.data = try TollStateCodec().encode(tampered)

        let restarted = makeEngine()
        XCTAssertEqual(try restarted.reconcile(), ["instagram.com"])
        XCTAssertEqual(restarted.progress(for: reward.id)?.status, .blocked)
    }

    func testRewardDecodesLegacyHostAndReencodesOnlyHosts() throws {
        let rewardID = UUID()
        let legacy = LegacyRewardPayload(
            id: rewardID,
            title: "Instagram",
            host: "instagram.com",
            condition: .daily(requiredHabitIDs: [UUID()]),
            grant: .timed(duration: 1200),
            commitment: Commitment(
                startedAt: clock.now(),
                endsAt: clock.now().addingTimeInterval(3600)
            )
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let legacyData = try encoder.encode(legacy)
        let legacyJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: legacyData) as? [String: Any]
        )
        XCTAssertEqual(legacyJSON["host"] as? String, "instagram.com")
        XCTAssertNil(legacyJSON["hosts"])

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let decoded = try decoder.decode(Reward.self, from: legacyData)
        XCTAssertEqual(decoded.id, rewardID)
        XCTAssertEqual(decoded.hosts, ["instagram.com"])

        let reencodedData = try encoder.encode(decoded)
        let reencodedJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: reencodedData) as? [String: Any]
        )
        XCTAssertEqual(reencodedJSON["hosts"] as? [String], ["instagram.com"])
        XCTAssertNil(reencodedJSON["host"])
    }

    func testMultiHostRewardSharesConditionUnlockAndRelockAcrossAllHosts() throws {
        let engine = makeEngine()
        let study = HabitItem(title: "Estudiar")
        let gym = HabitItem(title: "Gimnasio")
        try engine.addHabit(study)
        try engine.addHabit(gym)

        let reward = Reward(
            title: "Distracciones",
            hosts: [" Instagram.COM ", "YouTube.com"],
            condition: .daily(requiredHabitIDs: [study.id, gym.id]),
            grant: .timed(duration: 15 * 60),
            commitment: Commitment(
                startedAt: clock.now(),
                endsAt: clock.now().addingTimeInterval(30 * 24 * 3600)
            )
        )
        try engine.addReward(reward)

        XCTAssertEqual(engine.state.rewards.first?.hosts, ["instagram.com", "youtube.com"])
        XCTAssertEqual(engine.blockedHosts, ["instagram.com", "youtube.com"])
        XCTAssertEqual(blocker.appliedHostSets.last, ["instagram.com", "youtube.com"])
        blocker.reset()

        let afterFirstHabit = try engine.setHabitCompleted(study.id, completed: true)
        XCTAssertEqual(afterFirstHabit, ["instagram.com", "youtube.com"])
        XCTAssertEqual(engine.progress(for: reward.id)?.status, .blocked)
        XCTAssertEqual(blocker.appliedHostSets, [])

        let afterSecondHabit = try engine.setHabitCompleted(gym.id, completed: true)
        XCTAssertEqual(afterSecondHabit, ["instagram.com", "youtube.com"])
        XCTAssertEqual(engine.progress(for: reward.id)?.isEligibleToUnlock, true)

        let unlockStart = clock.now()
        let afterClaim = try engine.unlockReward(id: reward.id)
        XCTAssertEqual(afterClaim, [])
        XCTAssertEqual(blocker.appliedHostSets, [[]])
        XCTAssertEqual(
            engine.progress(for: reward.id)?.status,
            .unlocked(endTime: unlockStart.addingTimeInterval(15 * 60), remaining: 15 * 60)
        )
        XCTAssertEqual(engine.state.usedUnlockPeriodsByReward[reward.id]?.count, 1)

        clock.advance(by: 15 * 60)
        let afterExpiry = try engine.reconcile()
        XCTAssertEqual(afterExpiry, ["instagram.com", "youtube.com"])
        XCTAssertEqual(engine.progress(for: reward.id)?.status, .blocked)
        XCTAssertEqual(engine.progress(for: reward.id)?.unlockUsedInCurrentPeriod, true)
    }

    func testInvalidDuplicateProtectedAndEmptyHostsRejectAtomically() throws {
        let engine = makeEngine()
        let study = HabitItem(title: "Estudiar")
        try engine.addHabit(study)

        let commitEnd = clock.now().addingTimeInterval(30 * 24 * 3600)
        let existing = Reward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: clock.now(), endsAt: commitEnd)
        )
        try engine.addReward(existing)
        let stateBefore = engine.state
        let dataBefore = store.data
        blocker.reset()

        func makeReward(_ hosts: [String], id: UUID = UUID(), title: String = "Nueva") -> Reward {
            Reward(
                id: id,
                title: title,
                hosts: hosts,
                condition: .daily(requiredHabitIDs: [study.id]),
                grant: .timed(duration: 20 * 60),
                commitment: Commitment(startedAt: clock.now(), endsAt: commitEnd)
            )
        }

        let cases: [(hosts: [String], check: (TollError) -> Bool, label: String)] = [
            ([], { if case .invalidRewardHost = $0 { return true }; return false }, "empty array"),
            (["youtube.com", "   "], { if case .invalidRewardHost = $0 { return true }; return false }, "empty host"),
            (["youtube.com", "bad_host.com"], { if case .invalidRewardHost = $0 { return true }; return false }, "invalid host"),
            (["youtube.com", "apple.com"], { if case .protectedSystemDomain = $0 { return true }; return false }, "protected host"),
            (["youtube.com", " YouTube.com "], { if case .duplicateRewardHost = $0 { return true }; return false }, "intra duplicate"),
            (["youtube.com", "Instagram.com"], { if case .duplicateRewardHost = $0 { return true }; return false }, "cross duplicate")
        ]

        for testCase in cases {
            XCTAssertThrowsError(try engine.addReward(makeReward(testCase.hosts)), testCase.label) { error in
                guard let tollError = error as? TollError else {
                    XCTFail("Expected TollError for \(testCase.label), got \(error)")
                    return
                }
                XCTAssertTrue(testCase.check(tollError), "Unexpected error for \(testCase.label): \(tollError)")
            }
            XCTAssertEqual(engine.state, stateBefore, "State mutated after \(testCase.label)")
            XCTAssertEqual(store.data, dataBefore, "Store mutated after \(testCase.label)")
            XCTAssertEqual(blocker.appliedHostSets, [], "Blocker touched after \(testCase.label)")
        }

        // Update path must also reject atomically once commitment expires.
        clock.set(commitEnd.addingTimeInterval(60))
        _ = try engine.reconcile()
        let expiredStateBefore = engine.state
        let expiredDataBefore = store.data
        blocker.reset()

        var invalidUpdate = existing
        invalidUpdate.hosts = ["youtube.com", "apple.com"]
        invalidUpdate.commitment = Commitment(
            startedAt: clock.now(),
            endsAt: clock.now().addingTimeInterval(30 * 24 * 3600)
        )
        XCTAssertThrowsError(try engine.updateReward(invalidUpdate)) { error in
            guard case TollError.protectedSystemDomain = error else {
                XCTFail("Expected protectedSystemDomain, got \(error)")
                return
            }
        }
        XCTAssertEqual(engine.state, expiredStateBefore)
        XCTAssertEqual(store.data, expiredDataBefore)
        XCTAssertEqual(engine.state.rewards.first?.hosts, ["instagram.com"])
        XCTAssertEqual(blocker.appliedHostSets, [])
    }

    // MARK: - Helpers

    private func makeEngine() -> TollEngine {
        TollEngine(
            clock: clock,
            calendar: calendar,
            store: store,
            hostBlocker: blocker
        )
    }

    private func makeDate(year: Int, month: Int, day: Int, hour: Int, minute: Int) -> Date {
        DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        ).date!
    }

    func testAddRewardRejectsProtectedSystemDomains() throws {
        let engine = makeEngine()
        let study = HabitItem(title: "Estudiar")
        try engine.addHabit(study)

        let protectedHosts = [
            "apple.com",
            "swscan.apple.com",
            "icloud.com",
            "digicert.com",
            "router.home.arpa",
            "localhost.localdomain",
            "app.internal"
        ]

        for host in protectedHosts {
            let reward = Reward(
                title: "Protected",
                hosts: [host],
                condition: .daily(requiredHabitIDs: [study.id]),
                grant: .timed(duration: 20 * 60),
                commitment: Commitment(startedAt: clock.now(), endsAt: clock.now().addingTimeInterval(7 * 24 * 3600))
            )
            XCTAssertThrowsError(try engine.addReward(reward), "Expected rejection for \(host)") { error in
                guard case TollError.protectedSystemDomain = error else {
                    XCTFail("Expected protectedSystemDomain for \(host), got \(error)")
                    return
                }
            }
        }
    }

    func testUpdateRewardRejectsProtectedSystemDomains() throws {
        let engine = makeEngine()
        let study = HabitItem(title: "Estudiar")
        try engine.addHabit(study)
        let commitEnd = clock.now().addingTimeInterval(7 * 24 * 3600)
        let reward = Reward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: clock.now(), endsAt: commitEnd)
        )
        try engine.addReward(reward)

        clock.set(commitEnd.addingTimeInterval(60))
        var updated = reward
        updated.hosts = ["apple.com"]
        updated.commitment = Commitment(startedAt: clock.now(), endsAt: clock.now().addingTimeInterval(7 * 24 * 3600))

        XCTAssertThrowsError(try engine.updateReward(updated)) { error in
            guard case TollError.protectedSystemDomain = error else {
                XCTFail("Expected protectedSystemDomain, got \(error)")
                return
            }
        }
    }

    func testFreshReconcileWithEmptyFallbackDoesNotIssueBlindUnblock() throws {
        let engine = makeEngine()
        let blocked = try engine.reconcile()
        XCTAssertEqual(blocked, [])
        XCTAssertEqual(blocker.appliedHostSets, [])
    }

    func testMigratesLegacyV1BlockedSessionStateFailClosed() throws {
        let now = clock.now()
        let v1State = SessionState(
            day: CalendarDay(date: now, calendar: calendar),
            completedHabits: [.coldShower],
            unlockUsedForDay: false,
            activeUnlock: nil
        )
        store.data = try SessionStateCodec().encode(v1State)

        let engine = makeEngine()
        let blocked = try engine.reconcile()

        XCTAssertEqual(blocked, ["instagram.com"])
        XCTAssertEqual(blocker.appliedHostSets, [["instagram.com"]])
        XCTAssertTrue(engine.state.hasCompletedOnboarding)
        XCTAssertEqual(engine.state.habits.count, 3)
        XCTAssertEqual(engine.state.rewards.map(\.hosts), [["instagram.com"]])

        // Persisted state is now valid v2 TollState
        let decoded = try TollStateCodec().decode(try XCTUnwrap(store.data))
        XCTAssertEqual(decoded.rewards.map(\.hosts), [["instagram.com"]])
    }

    func testMigratesLegacyV1ActiveUnlockPreservingRemainingWindow() throws {
        let now = clock.now()
        let endTime = now.addingTimeInterval(15 * 60)
        let v1State = SessionState(
            day: CalendarDay(date: now, calendar: calendar),
            completedHabits: Set(Habit.allCases),
            unlockUsedForDay: true,
            activeUnlock: UnlockWindow(startedAt: now.addingTimeInterval(-5 * 60), endTime: endTime)
        )
        store.data = try SessionStateCodec().encode(v1State)

        let engine = makeEngine()
        let blocked = try engine.reconcile()

        XCTAssertEqual(blocked, [])
        XCTAssertEqual(engine.state.activeUnlocks.count, 1)
        let progress = try XCTUnwrap(engine.allRewardProgress().first)
        if case let .unlocked(actualEnd, _) = progress.status {
            XCTAssertEqual(actualEnd.timeIntervalSince1970, endTime.timeIntervalSince1970, accuracy: 1.0)
        } else {
            XCTFail("Expected unlocked status after v1 migration, got \(progress.status)")
        }
    }

    func testCompleteOnboardingAtomicallyValidatesAndEnforcesAllRewardsOnce() throws {
        let engine = makeEngine()
        try engine.reconcile()

        let study = HabitItem(title: "Estudiar 1 hora")
        let reward = Reward(
            title: "YouTube",
            hosts: ["youtube.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .restOfDay,
            commitment: Commitment(startedAt: clock.now(), endsAt: clock.now().addingTimeInterval(30 * 24 * 3600))
        )

        // Protected domain in batch must fail without persisting or touching blocker
        let badReward = Reward(
            title: "Apple",
            hosts: ["apple.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .restOfDay,
            commitment: Commitment(startedAt: clock.now(), endsAt: clock.now().addingTimeInterval(30 * 24 * 3600))
        )
        XCTAssertThrowsError(try engine.completeOnboarding(habits: [study], rewards: [reward, badReward])) { error in
            guard case TollError.protectedSystemDomain = error else {
                XCTFail("Expected protectedSystemDomain, got \(error)")
                return
            }
        }
        XCTAssertFalse(engine.state.hasCompletedOnboarding)
        XCTAssertNil(store.data)
        XCTAssertEqual(blocker.appliedHostSets, [])

        // Valid batch commits once and enforces immediately
        try engine.completeOnboarding(habits: [study], rewards: [reward])
        XCTAssertTrue(engine.state.hasCompletedOnboarding)
        XCTAssertEqual(engine.state.habits.count, 1)
        XCTAssertEqual(engine.state.rewards.map(\.hosts), [["youtube.com"]])
        XCTAssertEqual(blocker.appliedHostSets, [["youtube.com"]])
    }

    func testUpdateRewardAfterExpiryMakesRewardEligibleWhenConditionIsAlreadySatisfied() throws {
        let engine = makeEngine()
        let study = HabitItem(title: "Estudiar")
        try engine.addHabit(study)

        let shortCommitEnd = clock.now().addingTimeInterval(60 * 60)
        let reward = Reward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: clock.now(), endsAt: shortCommitEnd)
        )
        try engine.addReward(reward)
        _ = try engine.setHabitCompleted(study.id, completed: true)
        _ = try engine.unlockReward(id: reward.id)

        // Advance past unlock AND commitment expiry, while today's completion remains valid.
        clock.set(shortCommitEnd.addingTimeInterval(60))
        var updated = reward
        updated.grant = .timed(duration: 30 * 60)
        updated.commitment = Commitment(
            startedAt: clock.now(),
            endsAt: clock.now().addingTimeInterval(30 * 24 * 3600)
        )
        try engine.updateReward(updated)

        // Stays blocked until user claims, with usedUnlockPeriods cleared so it is eligible right away
        XCTAssertEqual(engine.blockedHosts, ["instagram.com"])
        XCTAssertEqual(engine.progress(for: reward.id)?.status, .blocked)
        XCTAssertEqual(engine.progress(for: reward.id)?.isEligibleToUnlock, true)

        let today = CalendarDay(date: clock.now(), calendar: calendar)
        let expectedEnd = clock.now().addingTimeInterval(30 * 60)
        XCTAssertEqual(try engine.unlockReward(id: reward.id), [])
        XCTAssertEqual(engine.state.usedUnlockPeriodsByReward[reward.id], [.day(today)])
        XCTAssertEqual(engine.state.activeUnlocks[reward.id]?.startedAt, clock.now())
        XCTAssertEqual(engine.state.activeUnlocks[reward.id]?.endTime, expectedEnd)
        XCTAssertEqual(
            engine.progress(for: reward.id)?.status,
            .unlocked(endTime: expectedEnd, remaining: 30 * 60)
        )
    }

    func testUpdateRewardWithUnsatisfiedConditionStaysBlockedAndUnused() throws {
        let engine = makeEngine()
        let study = HabitItem(title: "Estudiar")
        try engine.addHabit(study)
        let reward = Reward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(
                startedAt: clock.now(),
                endsAt: clock.now().addingTimeInterval(60 * 60)
            )
        )
        try engine.addReward(reward)

        clock.advance(by: 61 * 60)
        var updated = reward
        updated.commitment = Commitment(
            startedAt: clock.now(),
            endsAt: clock.now().addingTimeInterval(30 * 24 * 3600)
        )
        try engine.updateReward(updated)

        XCTAssertEqual(engine.blockedHosts, ["instagram.com"])
        XCTAssertNil(engine.state.activeUnlocks[reward.id])
        XCTAssertTrue(engine.state.usedUnlockPeriodsByReward.isEmpty)
        XCTAssertEqual(engine.progress(for: reward.id)?.status, .blocked)
    }

    func testCompleteOnboardingRejectsOverwritingExistingActiveCommitment() throws {
        let engine = makeEngine()
        let study = HabitItem(title: "Estudiar")
        try engine.addHabit(study)
        let ig = Reward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: clock.now(), endsAt: clock.now().addingTimeInterval(30 * 24 * 3600))
        )
        try engine.addReward(ig)
        let stateBefore = engine.state
        let dataBefore = store.data
        blocker.reset()

        let otherHabit = HabitItem(title: "Leer")
        let otherReward = Reward(
            title: "YouTube",
            hosts: ["youtube.com"],
            condition: .daily(requiredHabitIDs: [otherHabit.id]),
            grant: .restOfDay,
            commitment: Commitment(startedAt: clock.now(), endsAt: clock.now().addingTimeInterval(7 * 24 * 3600))
        )

        XCTAssertThrowsError(try engine.completeOnboarding(habits: [otherHabit], rewards: [otherReward])) { error in
            guard case TollError.commitmentActive(let rewardID) = error else {
                XCTFail("Expected commitmentActive, got \(error)")
                return
            }
            XCTAssertEqual(rewardID, ig.id)
        }
        XCTAssertEqual(engine.state, stateBefore)
        XCTAssertEqual(store.data, dataBefore)
        XCTAssertEqual(blocker.appliedHostSets, [])
    }

    func testV1MigrationRejectsTamperedUnlockAndPreservesDiskOnEnforcementFailure() throws {
        let now = clock.now()
        // Tampered v1 state: unlockUsedForDay == false with non-nil activeUnlock
        let tamperedV1 = SessionState(
            day: CalendarDay(date: now, calendar: calendar),
            completedHabits: Set(Habit.allCases),
            unlockUsedForDay: false,
            activeUnlock: UnlockWindow(startedAt: now, endTime: now.addingTimeInterval(15 * 60))
        )
        let originalV1Bytes = try SessionStateCodec().encode(tamperedV1)
        store.data = originalV1Bytes

        // Probe 1: enforcement failure leaves original v1 JSON untouched on disk
        blocker.failNextCallWith = V2TestError.helperDown
        let failingEngine = makeEngine()
        XCTAssertThrowsError(try failingEngine.reconcile()) { error in
            guard case TollError.enforcementFailed = error else {
                XCTFail("Expected enforcementFailed, got \(error)")
                return
            }
        }
        XCTAssertEqual(store.data, originalV1Bytes)

        // Probe 2: once helper succeeds, tampered v1 migrates fail-closed as blocked
        let engine = makeEngine()
        let blocked = try engine.reconcile()
        XCTAssertEqual(blocked, ["instagram.com"])
        XCTAssertTrue(engine.state.activeUnlocks.isEmpty)
    }

    func testDecodingPersistedRewardRejectsEmptyOrBlankHostsFailClosed() throws {
        let now = clock.now()
        let study = HabitItem(title: "Estudiar")
        let commit = Commitment(startedAt: now, endsAt: now.addingTimeInterval(7 * 24 * 3600))

        // Case 1: Persisted v2 TollState with empty hosts: []
        let emptyReward = Reward(
            title: "Empty",
            hosts: [],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .restOfDay,
            commitment: commit
        )
        let emptyStateData = try TollStateCodec().encode(
            TollState(hasCompletedOnboarding: true, habits: [study], rewards: [emptyReward])
        )
        XCTAssertThrowsError(try TollStateCodec().decode(emptyStateData))

        // TollEngine.reconcile() treats it as corruptedOrUnreadableState (fail-closed, disk untouched)
        store.data = emptyStateData
        let engine = TollEngine(
            clock: clock,
            calendar: calendar,
            store: store,
            hostBlocker: blocker,
            fallbackBlockedHosts: ["instagram.com"]
        )
        XCTAssertThrowsError(try engine.reconcile()) { error in
            guard case TollError.corruptedOrUnreadableState = error else {
                XCTFail("Expected corruptedOrUnreadableState, got \(error)")
                return
            }
        }
        XCTAssertEqual(blocker.appliedHostSets, [["instagram.com"]])
        XCTAssertEqual(store.data, emptyStateData)

        // Case 2: hosts containing only whitespace
        let blankReward = Reward(
            title: "Blank",
            hosts: ["   "],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .restOfDay,
            commitment: commit
        )
        let blankStateData = try TollStateCodec().encode(
            TollState(hasCompletedOnboarding: true, habits: [study], rewards: [blankReward])
        )
        XCTAssertThrowsError(try TollStateCodec().decode(blankStateData))

        // Case 3: legacy single-host payload with blank host
        let legacyBlank = LegacyRewardPayload(
            id: UUID(),
            title: "Legacy Blank",
            host: "  ",
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .restOfDay,
            commitment: commit
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let legacyBlankData = try encoder.encode(legacyBlank)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        XCTAssertThrowsError(try decoder.decode(Reward.self, from: legacyBlankData))
    }

    func testCompletingHabitsMarksRewardEligibleWithoutAutoUnlockingUntilUserClaims() throws {
        let engine = makeEngine()
        let study = HabitItem(title: "Estudiar")
        try engine.addHabit(study)
        let reward = Reward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: clock.now(), endsAt: clock.now().addingTimeInterval(30 * 24 * 3600))
        )
        try engine.addReward(reward)
        blocker.reset()

        // Completing required habit does NOT auto-unlock; reward stays blocked and becomes eligible
        let blockedAfterHabit = try engine.setHabitCompleted(study.id, completed: true)
        XCTAssertEqual(blockedAfterHabit, ["instagram.com"])
        XCTAssertEqual(blocker.appliedHostSets, [])
        let readyProgress = try XCTUnwrap(engine.progress(for: reward.id))
        XCTAssertEqual(readyProgress.status, .blocked)
        XCTAssertTrue(readyProgress.isEligibleToUnlock)
        XCTAssertFalse(readyProgress.unlockUsedInCurrentPeriod)

        // Before claiming, user can still uncheck the habit and eligibility turns back off
        _ = try engine.setHabitCompleted(study.id, completed: false)
        XCTAssertEqual(engine.progress(for: reward.id)?.isEligibleToUnlock, false)

        // Re-complete habit, wait 3 hours, then explicitly claim unlock -> timer starts at claim time!
        _ = try engine.setHabitCompleted(study.id, completed: true)
        clock.advance(by: 3 * 3600)
        let claimTime = clock.now()
        let blockedAfterClaim = try engine.unlockReward(id: reward.id)
        XCTAssertEqual(blockedAfterClaim, [])
        XCTAssertEqual(blocker.appliedHostSets, [[]])

        let unlockedProgress = try XCTUnwrap(engine.progress(for: reward.id))
        XCTAssertEqual(
            unlockedProgress.status,
            .unlocked(endTime: claimTime.addingTimeInterval(20 * 60), remaining: 20 * 60)
        )
        XCTAssertFalse(unlockedProgress.isEligibleToUnlock)
        XCTAssertTrue(unlockedProgress.unlockUsedInCurrentPeriod)

        // Claiming again in the same period is rejected
        XCTAssertThrowsError(try engine.unlockReward(id: reward.id)) { error in
            guard case TollError.unlockAlreadyUsedForPeriod(let id) = error else {
                XCTFail("Expected unlockAlreadyUsedForPeriod, got \(error)")
                return
            }
            XCTAssertEqual(id, reward.id)
        }

        // Unchecking habit after claim is rejected
        XCTAssertThrowsError(try engine.setHabitCompleted(study.id, completed: false)) { error in
            guard case TollError.habitLockedForCurrentPeriod = error else {
                XCTFail("Expected habitLockedForCurrentPeriod, got \(error)")
                return
            }
        }
    }

    func testUnlockRewardRejectsUnsatisfiedExpiredOrUnknownReward() throws {
        let engine = makeEngine()
        let study = HabitItem(title: "Estudiar")
        try engine.addHabit(study)
        let commitEnd = clock.now().addingTimeInterval(7 * 24 * 3600)
        let reward = Reward(
            title: "YouTube",
            hosts: ["youtube.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .restOfDay,
            commitment: Commitment(startedAt: clock.now(), endsAt: commitEnd)
        )
        try engine.addReward(reward)

        // Unknown reward
        XCTAssertThrowsError(try engine.unlockReward(id: UUID())) { error in
            guard case TollError.rewardNotFound = error else {
                XCTFail("Expected rewardNotFound, got \(error)")
                return
            }
        }

        // Condition not satisfied
        XCTAssertThrowsError(try engine.unlockReward(id: reward.id)) { error in
            guard case TollError.rewardNotEligibleForUnlock(let id) = error else {
                XCTFail("Expected rewardNotEligibleForUnlock, got \(error)")
                return
            }
            XCTAssertEqual(id, reward.id)
        }

        // Expired commitment
        _ = try engine.setHabitCompleted(study.id, completed: true)
        clock.set(commitEnd.addingTimeInterval(60))
        XCTAssertThrowsError(try engine.unlockReward(id: reward.id)) { error in
            guard case TollError.rewardNotEligibleForUnlock(let id) = error else {
                XCTFail("Expected rewardNotEligibleForUnlock, got \(error)")
                return
            }
            XCTAssertEqual(id, reward.id)
        }
    }
}

private struct LegacyRewardPayload: Codable {
    let id: UUID
    let title: String
    let host: String
    let condition: UnlockCondition
    let grant: UnlockGrant
    let commitment: Commitment
}

private enum V2TestError: Error {
    case helperDown
    case diskUnavailable
}

private final class V2FakeClock: Clock {
    private var current: Date
    init(now: Date) { self.current = now }
    func now() -> Date { current }
    func set(_ date: Date) { current = date }
    func advance(by interval: TimeInterval) { current = current.addingTimeInterval(interval) }
}

private final class V2MemoryStore: StateStore {
    var data: Data?
    var loadError: Error?
    func load() throws -> Data? {
        if let loadError { throw loadError }
        return data
    }
    func save(_ data: Data) throws { self.data = data }
}

private final class V2SpyHostBlocker: HostBlocking {
    private(set) var appliedHostSets: [Set<String>] = []
    var failNextCallWith: Error?

    func applyBlockedHosts(_ hosts: Set<String>) throws {
        appliedHostSets.append(hosts)
        if let err = failNextCallWith {
            failNextCallWith = nil
            throw err
        }
    }

    func reset() { appliedHostSets.removeAll() }
}
