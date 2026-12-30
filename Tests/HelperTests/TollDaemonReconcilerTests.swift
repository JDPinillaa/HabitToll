import Blocker
import Core
import Darwin
import Foundation
import XCTest
@testable import HelperCore

final class TollDaemonReconcilerTests: XCTestCase {
    private var tempDir: URL!
    private var stateURL: URL!
    private var hostsURL: URL!
    private var backupDir: URL!
    private var clock: V2HelperClock!
    private var calendar: Calendar!
    private var flusher: V2HelperFlusher!

    private let initialHosts = "127.0.0.1\tlocalhost\n"

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ht-v2rec-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        stateURL = tempDir.appendingPathComponent("state.json")
        hostsURL = tempDir.appendingPathComponent("hosts")
        backupDir = tempDir.appendingPathComponent("backups", isDirectory: true)
        try initialHosts.write(to: hostsURL, atomically: true, encoding: .utf8)

        var iso = Calendar(identifier: .iso8601)
        iso.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar = iso
        clock = V2HelperClock(now: Date(timeIntervalSince1970: 1_767_600_000))
        flusher = V2HelperFlusher()
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    func testReconcilesV2TollStateMultiRewardBlockingUnlockAndExpiry() throws {
        let study = HabitItem(title: "Estudiar")
        let gym = HabitItem(title: "Gimnasio")
        let now = clock.now()
        let today = CalendarDay(date: now, calendar: calendar)
        let commitEnd = now.addingTimeInterval(30 * 24 * 3600)

        let igReward = Reward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: now, endsAt: commitEnd)
        )
        let ytReward = Reward(
            title: "YouTube",
            hosts: ["youtube.com"],
            condition: .daily(requiredHabitIDs: [gym.id]),
            grant: .restOfDay,
            commitment: Commitment(startedAt: now, endsAt: commitEnd)
        )

        let tollState = TollState(
            hasCompletedOnboarding: true,
            habits: [study, gym],
            rewards: [igReward, ytReward],
            completedDaysByHabit: [study.id: [today]],
            usedUnlockPeriodsByReward: [igReward.id: [.day(today)]],
            activeUnlocks: [
                igReward.id: RewardUnlock(
                    rewardID: igReward.id,
                    periodKey: .day(today),
                    startedAt: now,
                    endTime: now.addingTimeInterval(20 * 60)
                )
            ]
        )
        try TollStateCodec().encode(tollState).write(to: stateURL)

        let reconciler = makeReconciler()
        let coordinator = HelperCoordinator(
            executor: LocalHostsOperationExecutor(
                hostsStore: FileSystemHostsStore(hostsFileURL: hostsURL, backupDirectoryURL: backupDir),
                dnsFlusher: flusher
            ),
            tollReconciler: reconciler
        )
        let outcome = try coordinator.reconcileTollOnce()
        XCTAssertEqual(outcome, .reconciledV2(blockedHosts: ["youtube.com"]))

        let hostsContent = try String(contentsOf: hostsURL, encoding: .utf8)
        XCTAssertTrue(hostsContent.contains("0.0.0.0 youtube.com"))
        XCTAssertFalse(hostsContent.contains("instagram.com"))

        // Advance past Instagram unlock expiry -> both blocked automatically without mutating state.json!
        let bytesBefore = try Data(contentsOf: stateURL)
        clock.advance(by: 21 * 60)
        let afterExpiry = try coordinator.reconcileTollOnce()
        XCTAssertEqual(afterExpiry, .reconciledV2(blockedHosts: ["instagram.com", "youtube.com"]))

        let hostsAfter = try String(contentsOf: hostsURL, encoding: .utf8)
        XCTAssertTrue(hostsAfter.contains("0.0.0.0 instagram.com"))
        XCTAssertTrue(hostsAfter.contains("0.0.0.0 youtube.com"))
        XCTAssertEqual(try Data(contentsOf: stateURL), bytesBefore)
    }

    func testCorruptedOrFIFOStateFailsClosedWithoutClearingExistingBlock() throws {
        let blockedHosts = initialHosts + "# HABIT-TOLL START\n0.0.0.0 instagram.com\n:: instagram.com\n# HABIT-TOLL END\n"
        try blockedHosts.write(to: hostsURL, atomically: true, encoding: .utf8)
        try Data("{ corrupt".utf8).write(to: stateURL)

        let reconciler = makeReconciler()
        let outcome = try reconciler.reconcileOnce()

        XCTAssertEqual(outcome, .corruptedOrUnreadable)
        XCTAssertEqual(try String(contentsOf: hostsURL, encoding: .utf8), blockedHosts)
        XCTAssertEqual(flusher.count, 0)

        try FileManager.default.removeItem(at: stateURL)
        XCTAssertEqual(mkfifo(stateURL.path, 0o600), 0)
        XCTAssertEqual(try reconciler.reconcileOnce(), .corruptedOrUnreadable)
        XCTAssertEqual(try String(contentsOf: hostsURL, encoding: .utf8), blockedHosts)
    }

    func testDeletingOrCorruptingStateDuringActiveUnlockReblocksLastKnownCommittedHosts() throws {
        let study = HabitItem(title: "Estudiar")
        let now = clock.now()
        let today = CalendarDay(date: now, calendar: calendar)
        let reward = Reward(
            title: "YouTube",
            hosts: ["youtube.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: now, endsAt: now.addingTimeInterval(30 * 24 * 3600))
        )
        let unlockedState = TollState(
            hasCompletedOnboarding: true,
            habits: [study],
            rewards: [reward],
            completedDaysByHabit: [study.id: [today]],
            usedUnlockPeriodsByReward: [reward.id: [.day(today)]],
            activeUnlocks: [
                reward.id: RewardUnlock(
                    rewardID: reward.id,
                    periodKey: .day(today),
                    startedAt: now,
                    endTime: now.addingTimeInterval(20 * 60)
                )
            ]
        )
        try TollStateCodec().encode(unlockedState).write(to: stateURL)

        let reconciler = makeReconciler()
        XCTAssertEqual(try reconciler.reconcileOnce(), .reconciledV2(blockedHosts: []))
        XCTAssertEqual(try String(contentsOf: hostsURL, encoding: .utf8), initialHosts)

        // State gets corrupted during active unlock -> daemon remembers youtube.com and re-blocks immediately!
        try Data("{ corrupted".utf8).write(to: stateURL)
        XCTAssertEqual(try reconciler.reconcileOnce(), .corruptedOrUnreadable)
        XCTAssertTrue(try String(contentsOf: hostsURL, encoding: .utf8).contains("0.0.0.0 youtube.com"))

        // State gets deleted -> daemon STILL enforces youtube.com fail-closed!
        try FileManager.default.removeItem(at: stateURL)
        XCTAssertEqual(try reconciler.reconcileOnce(), .uninitialized(blockedHosts: ["youtube.com"]))
        XCTAssertTrue(try String(contentsOf: hostsURL, encoding: .utf8).contains("0.0.0.0 youtube.com"))
    }

    func testInvalidOrProtectedHostInStateDoesNotAbortBlockingValidRewards() throws {
        let study = HabitItem(title: "Estudiar")
        let now = clock.now()
        let end = now.addingTimeInterval(30 * 24 * 3600)
        let badReward = Reward(
            title: "Bad",
            hosts: ["apple.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: now, endsAt: end)
        )
        let goodReward = Reward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: now, endsAt: end)
        )
        let mixedState = TollState(
            hasCompletedOnboarding: true,
            habits: [study],
            rewards: [badReward, goodReward]
        )
        try TollStateCodec().encode(mixedState).write(to: stateURL)

        let reconciler = makeReconciler()
        let outcome = try reconciler.reconcileOnce()
        XCTAssertEqual(outcome, .reconciledV2(blockedHosts: ["instagram.com"]))

        let hostsContent = try String(contentsOf: hostsURL, encoding: .utf8)
        XCTAssertTrue(hostsContent.contains("0.0.0.0 instagram.com"))
        XCTAssertFalse(hostsContent.contains("apple.com"))

        // If ONLY a protected host is blocked, must NOT unblock existing hosts
        let onlyBadState = TollState(
            hasCompletedOnboarding: true,
            habits: [study],
            rewards: [badReward]
        )
        try TollStateCodec().encode(onlyBadState).write(to: stateURL)
        _ = try reconciler.reconcileOnce()
        XCTAssertTrue(try String(contentsOf: hostsURL, encoding: .utf8).contains("0.0.0.0 instagram.com"))
    }

    func testBackwardCompatibleWithV1SessionState() throws {
        let now = clock.now()
        let v1State = SessionState(
            day: CalendarDay(date: now, calendar: calendar),
            completedHabits: [],
            unlockUsedForDay: false,
            activeUnlock: nil
        )
        try SessionStateCodec().encode(v1State).write(to: stateURL)

        let reconciler = makeReconciler()
        let outcome = try reconciler.reconcileOnce()
        XCTAssertEqual(outcome, .reconciledV1(status: .blocked))
        XCTAssertTrue(try String(contentsOf: hostsURL, encoding: .utf8).contains("0.0.0.0 instagram.com"))
    }

    func testStateBackedDomainPolicyEnforcesFullRequiredSetAndBlocksUnauthorizedUnblock() throws {
        let study = HabitItem(title: "Estudiar")
        let now = clock.now()
        let today = CalendarDay(date: now, calendar: calendar)
        let reward = Reward(
            title: "YouTube",
            hosts: ["youtube.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .restOfDay,
            commitment: Commitment(startedAt: now, endsAt: now.addingTimeInterval(30 * 24 * 3600))
        )
        let blockedState = TollState(hasCompletedOnboarding: true, habits: [study], rewards: [reward])
        try TollStateCodec().encode(blockedState).write(to: stateURL)

        let spy = SpyOpExecutor()
        let policyExecutor = StateBackedDomainPolicyExecutor(
            stateStore: FileStateStore(fileURL: stateURL),
            wrapped: spy,
            clock: clock,
            calendar: calendar
        )

        // Full expanded domain set for YouTube succeeds
        let fullYouTube = try DomainExpander().expandRootHost("youtube.com")
        try policyExecutor.execute(.block(domains: fullYouTube))
        XCTAssertEqual(spy.operations.count, 1)

        // Partial subset that would omit youtube.com is REJECTED
        XCTAssertThrowsError(try policyExecutor.execute(.block(domains: ["youtu.be"])))

        // Unconfigured third-party domain rejected
        XCTAssertThrowsError(try policyExecutor.execute(.block(domains: ["reddit.com"])))

        // Protected system domain rejected
        XCTAssertThrowsError(try policyExecutor.execute(.block(domains: ["apple.com"]))) { error in
            guard case BlockerError.protectedSystemDomain = error else {
                XCTFail("Expected protectedSystemDomain, got \(error)")
                return
            }
        }

        // .unblock REJECTED while YouTube is actively blocked!
        XCTAssertThrowsError(try policyExecutor.execute(.unblock))
        XCTAssertEqual(spy.operations.count, 1)

        // Once state has a verified active unlock -> .unblock SUCCEEDS!
        let unlockedState = TollState(
            hasCompletedOnboarding: true,
            habits: [study],
            rewards: [reward],
            completedDaysByHabit: [study.id: [today]],
            usedUnlockPeriodsByReward: [reward.id: [.day(today)]],
            activeUnlocks: [
                reward.id: RewardUnlock(
                    rewardID: reward.id,
                    periodKey: .day(today),
                    startedAt: now,
                    endTime: now.addingTimeInterval(3600)
                )
            ]
        )
        try TollStateCodec().encode(unlockedState).write(to: stateURL)
        try policyExecutor.execute(.unblock)
        XCTAssertEqual(spy.operations.count, 2)

        // Corrupted state -> BOTH .unblock AND .block rejected!
        try Data("{ corrupt".utf8).write(to: stateURL)
        XCTAssertThrowsError(try policyExecutor.execute(.unblock))
        XCTAssertThrowsError(try policyExecutor.execute(.block(domains: ["instagr.am"])))
        XCTAssertEqual(spy.operations.count, 2)

        // Missing state -> .unblock rejected (fail closed)!
        try FileManager.default.removeItem(at: stateURL)
        XCTAssertThrowsError(try policyExecutor.execute(.unblock))
        XCTAssertEqual(spy.operations.count, 2)
    }

    func testFreshDaemonRestartWithMissingOrCorruptedStateReblocksV2RewardFromDurableLedger() throws {
        let ledgerURL = tempDir.appendingPathComponent("committed-hosts.json")
        let study = HabitItem(title: "Estudiar")
        let now = clock.now()
        let today = CalendarDay(date: now, calendar: calendar)
        let reward = Reward(
            title: "YouTube",
            hosts: ["youtube.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: now, endsAt: now.addingTimeInterval(30 * 24 * 3600))
        )
        let unlockedState = TollState(
            hasCompletedOnboarding: true,
            habits: [study],
            rewards: [reward],
            completedDaysByHabit: [study.id: [today]],
            usedUnlockPeriodsByReward: [reward.id: [.day(today)]],
            activeUnlocks: [
                reward.id: RewardUnlock(
                    rewardID: reward.id,
                    periodKey: .day(today),
                    startedAt: now,
                    endTime: now.addingTimeInterval(20 * 60)
                )
            ]
        )
        try TollStateCodec().encode(unlockedState).write(to: stateURL)

        // First daemon process observes unlocked v2 state and writes durable root ledger
        let firstDaemon = makeReconciler(
            fallbackBlockedHosts: ["instagram.com"],
            ledger: FileCommittedHostsLedger(fileURL: ledgerURL)
        )
        XCTAssertEqual(try firstDaemon.reconcileOnce(), .reconciledV2(blockedHosts: []))
        XCTAssertFalse(try String(contentsOf: hostsURL, encoding: .utf8).contains("youtube.com"))

        // Verify ledger file has strict 0600 permissions
        let attrs = try FileManager.default.attributesOfItem(atPath: ledgerURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o600)

        // Simulate daemon restart AFTER state.json is deleted -> fresh process has empty RAM, loads ledger!
        try FileManager.default.removeItem(at: stateURL)
        let restartedAfterDelete = makeReconciler(
            fallbackBlockedHosts: ["instagram.com"],
            ledger: FileCommittedHostsLedger(fileURL: ledgerURL)
        )
        let deleteOutcome = try restartedAfterDelete.reconcileOnce()
        XCTAssertEqual(deleteOutcome, .uninitialized(blockedHosts: ["youtube.com"]))
        let hostsAfterDelete = try String(contentsOf: hostsURL, encoding: .utf8)
        XCTAssertTrue(hostsAfterDelete.contains("0.0.0.0 youtube.com"))
        // Should NOT spuriously block unconfigured instagram.com when a valid v2 ledger exists!
        XCTAssertFalse(hostsAfterDelete.contains("instagram.com"))

        // Clear hosts and simulate another fresh restart with CORRUPTED state.json
        try initialHosts.write(to: hostsURL, atomically: true, encoding: .utf8)
        try Data("{ corrupt".utf8).write(to: stateURL)
        let restartedAfterCorrupt = makeReconciler(
            fallbackBlockedHosts: ["instagram.com"],
            ledger: FileCommittedHostsLedger(fileURL: ledgerURL)
        )
        XCTAssertEqual(try restartedAfterCorrupt.reconcileOnce(), .corruptedOrUnreadable)
        XCTAssertTrue(try String(contentsOf: hostsURL, encoding: .utf8).contains("0.0.0.0 youtube.com"))
    }

    func testImmediateSocketUnblockBeforeFirstTickPersistsLedgerForFreshRestartRecovery() throws {
        let ledgerURL = tempDir.appendingPathComponent("committed-hosts.json")
        let study = HabitItem(title: "Estudiar")
        let now = clock.now()
        let today = CalendarDay(date: now, calendar: calendar)
        let reward = Reward(
            title: "Reddit",
            hosts: ["reddit.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: now, endsAt: now.addingTimeInterval(30 * 24 * 3600))
        )
        let unlockedState = TollState(
            hasCompletedOnboarding: true,
            habits: [study],
            rewards: [reward],
            completedDaysByHabit: [study.id: [today]],
            usedUnlockPeriodsByReward: [reward.id: [.day(today)]],
            activeUnlocks: [
                reward.id: RewardUnlock(
                    rewardID: reward.id,
                    periodKey: .day(today),
                    startedAt: now,
                    endTime: now.addingTimeInterval(20 * 60)
                )
            ]
        )
        try TollStateCodec().encode(unlockedState).write(to: stateURL)

        // Socket client unblocks BEFORE any reconciler tick has ever run
        let hostsStore = FileSystemHostsStore(hostsFileURL: hostsURL, backupDirectoryURL: backupDir)
        let localExecutor = LocalHostsOperationExecutor(hostsStore: hostsStore, dnsFlusher: flusher)
        let policyExecutor = StateBackedDomainPolicyExecutor(
            stateStore: FileStateStore(fileURL: stateURL),
            wrapped: localExecutor,
            clock: clock,
            calendar: calendar,
            ledger: FileCommittedHostsLedger(fileURL: ledgerURL)
        )
        try policyExecutor.execute(.unblock)
        XCTAssertFalse(try String(contentsOf: hostsURL, encoding: .utf8).contains("reddit.com"))

        // State disappears and a brand-new daemon starts up -> MUST reblock reddit.com from ledger!
        try FileManager.default.removeItem(at: stateURL)
        let freshDaemon = makeReconciler(
            fallbackBlockedHosts: ["instagram.com"],
            ledger: FileCommittedHostsLedger(fileURL: ledgerURL)
        )
        XCTAssertEqual(try freshDaemon.reconcileOnce(), .uninitialized(blockedHosts: ["reddit.com"]))
        XCTAssertTrue(try String(contentsOf: hostsURL, encoding: .utf8).contains("0.0.0.0 reddit.com"))
    }

    func testFreshDaemonStartWithoutLedgerUsesFallbackBlockedHostsOnMissingOrCorruptedState() throws {
        let ledgerURL = tempDir.appendingPathComponent("missing-ledger.json")
        let freshDaemon = makeReconciler(
            fallbackBlockedHosts: ["instagram.com"],
            ledger: FileCommittedHostsLedger(fileURL: ledgerURL)
        )

        // Missing state.json + no ledger yet -> applies configured fallback (preserves v1 fail-closed)
        XCTAssertEqual(try freshDaemon.reconcileOnce(), .uninitialized(blockedHosts: ["instagram.com"]))
        XCTAssertTrue(try String(contentsOf: hostsURL, encoding: .utf8).contains("0.0.0.0 instagram.com"))

        // Corrupted state.json + no ledger yet -> applies configured fallback
        try initialHosts.write(to: hostsURL, atomically: true, encoding: .utf8)
        try Data("{ bad".utf8).write(to: stateURL)
        XCTAssertEqual(try freshDaemon.reconcileOnce(), .corruptedOrUnreadable)
        XCTAssertTrue(try String(contentsOf: hostsURL, encoding: .utf8).contains("0.0.0.0 instagram.com"))
    }

    func testTamperingStateToDeleteCommittedRewardStillEnforcesBlockUntilCommitmentExpiry() throws {
        let ledgerURL = tempDir.appendingPathComponent("committed-hosts.json")
        let study = HabitItem(title: "Estudiar")
        let now = clock.now()
        let commitEnd = now.addingTimeInterval(7 * 24 * 3600)
        let reward = Reward(
            title: "YouTube",
            hosts: ["youtube.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: now, endsAt: commitEnd)
        )
        let state = TollState(hasCompletedOnboarding: true, habits: [study], rewards: [reward])
        try TollStateCodec().encode(state).write(to: stateURL)

        let reconciler = makeReconciler(
            fallbackBlockedHosts: ["instagram.com"],
            ledger: FileCommittedHostsLedger(fileURL: ledgerURL)
        )
        XCTAssertEqual(try reconciler.reconcileOnce(), .reconciledV2(blockedHosts: ["youtube.com"]))

        // User tampers with state.json to remove YouTube while commitment is still active!
        let emptyState = TollState(hasCompletedOnboarding: true, habits: [study], rewards: [])
        try TollStateCodec().encode(emptyState).write(to: stateURL)

        let freshDaemon = makeReconciler(
            fallbackBlockedHosts: ["instagram.com"],
            ledger: FileCommittedHostsLedger(fileURL: ledgerURL)
        )
        XCTAssertEqual(try freshDaemon.reconcileOnce(), .reconciledV2(blockedHosts: ["youtube.com"]))
        XCTAssertTrue(try String(contentsOf: hostsURL, encoding: .utf8).contains("0.0.0.0 youtube.com"))

        // Socket .unblock MUST also be rejected while root ledger still holds active commitment
        let spy = SpyOpExecutor()
        let policyExecutor = StateBackedDomainPolicyExecutor(
            stateStore: FileStateStore(fileURL: stateURL),
            wrapped: spy,
            clock: clock,
            calendar: calendar,
            ledger: FileCommittedHostsLedger(fileURL: ledgerURL)
        )
        XCTAssertThrowsError(try policyExecutor.execute(.unblock))
        XCTAssertTrue(spy.operations.isEmpty)

        // After commitment expiry, the ledger record expires naturally and YouTube unblocks
        clock.advance(by: 7 * 24 * 3600 + 60)
        XCTAssertEqual(try freshDaemon.reconcileOnce(), .reconciledV2(blockedHosts: []))
        XCTAssertFalse(try String(contentsOf: hostsURL, encoding: .utf8).contains("youtube.com"))
    }

    func testCorruptedOrSymlinkLedgerFailsClosedWithoutClearingHosts() throws {
        let ledgerURL = tempDir.appendingPathComponent("committed-hosts.json")
        try Data("not-json".utf8).write(to: ledgerURL)
        try Data("{ bad-state".utf8).write(to: stateURL)

        let reconciler = makeReconciler(
            fallbackBlockedHosts: ["instagram.com"],
            ledger: FileCommittedHostsLedger(fileURL: ledgerURL)
        )
        XCTAssertEqual(try reconciler.reconcileOnce(), .corruptedOrUnreadable)
        XCTAssertTrue(try String(contentsOf: hostsURL, encoding: .utf8).contains("0.0.0.0 instagram.com"))

        // Replace ledger with a symlink -> FileCommittedHostsLedger rejects via O_NOFOLLOW and still fails closed
        let targetFile = tempDir.appendingPathComponent("elsewhere.json")
        try Data("{}".utf8).write(to: targetFile)
        try FileManager.default.removeItem(at: ledgerURL)
        try FileManager.default.createSymbolicLink(at: ledgerURL, withDestinationURL: targetFile)

        try initialHosts.write(to: hostsURL, atomically: true, encoding: .utf8)
        XCTAssertEqual(try reconciler.reconcileOnce(), .corruptedOrUnreadable)
        XCTAssertTrue(try String(contentsOf: hostsURL, encoding: .utf8).contains("0.0.0.0 instagram.com"))
    }

    func testDowngradingStateToV1CannotBypassActiveV2CommitmentInRootLedger() throws {
        let ledgerURL = tempDir.appendingPathComponent("committed-hosts.json")
        let study = HabitItem(title: "Estudiar")
        let now = clock.now()
        let reward = Reward(
            title: "YouTube",
            hosts: ["youtube.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: now, endsAt: now.addingTimeInterval(30 * 24 * 3600))
        )
        let v2State = TollState(hasCompletedOnboarding: true, habits: [study], rewards: [reward])
        try TollStateCodec().encode(v2State).write(to: stateURL)

        let firstDaemon = makeReconciler(
            fallbackBlockedHosts: ["instagram.com"],
            ledger: FileCommittedHostsLedger(fileURL: ledgerURL)
        )
        XCTAssertEqual(try firstDaemon.reconcileOnce(), .reconciledV2(blockedHosts: ["youtube.com"]))

        // Attacker replaces state.json with a forged unlocked v1 SessionState!
        let v1Unlocked = SessionState(
            day: CalendarDay(date: now, calendar: calendar),
            completedHabits: Set(Habit.allCases),
            unlockUsedForDay: true,
            activeUnlock: UnlockWindow(startedAt: now, endTime: now.addingTimeInterval(1200))
        )
        try SessionStateCodec().encode(v1Unlocked).write(to: stateURL)
        try initialHosts.write(to: hostsURL, atomically: true, encoding: .utf8)

        let freshDaemon = makeReconciler(
            fallbackBlockedHosts: ["instagram.com"],
            ledger: FileCommittedHostsLedger(fileURL: ledgerURL)
        )
        XCTAssertEqual(try freshDaemon.reconcileOnce(), .reconciledV2(blockedHosts: ["youtube.com"]))
        XCTAssertTrue(try String(contentsOf: hostsURL, encoding: .utf8).contains("0.0.0.0 youtube.com"))

        // Socket client trying .unblock against forged v1 state MUST also be rejected
        let spy = SpyOpExecutor()
        let policyExecutor = StateBackedDomainPolicyExecutor(
            stateStore: FileStateStore(fileURL: stateURL),
            wrapped: spy,
            clock: clock,
            calendar: calendar,
            ledger: FileCommittedHostsLedger(fileURL: ledgerURL)
        )
        XCTAssertThrowsError(try policyExecutor.execute(.unblock))
        XCTAssertTrue(spy.operations.isEmpty)
    }

    func testCorruptedOrSymlinkLedgerWithDecodableV2OrV1StateFailsClosedWithoutOverwritingLedger() throws {
        let ledgerURL = tempDir.appendingPathComponent("committed-hosts.json")
        let corruptLedgerBytes = Data("{ corrupt-ledger".utf8)
        try corruptLedgerBytes.write(to: ledgerURL)

        let study = HabitItem(title: "Estudiar")
        let now = clock.now()
        let today = CalendarDay(date: now, calendar: calendar)
        let reward = Reward(
            title: "YouTube",
            hosts: ["youtube.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: now, endsAt: now.addingTimeInterval(30 * 24 * 3600))
        )
        let unlockedV2State = TollState(
            hasCompletedOnboarding: true,
            habits: [study],
            rewards: [reward],
            completedDaysByHabit: [study.id: [today]],
            usedUnlockPeriodsByReward: [reward.id: [.day(today)]],
            activeUnlocks: [
                reward.id: RewardUnlock(
                    rewardID: reward.id,
                    periodKey: .day(today),
                    startedAt: now,
                    endTime: now.addingTimeInterval(20 * 60)
                )
            ]
        )
        try TollStateCodec().encode(unlockedV2State).write(to: stateURL)

        let reconciler = makeReconciler(
            fallbackBlockedHosts: ["instagram.com"],
            ledger: FileCommittedHostsLedger(fileURL: ledgerURL)
        )

        // Probe 1a: Corrupted ledger + unlocked v2 state -> fails closed, blocks youtube.com + fallback, leaves ledger untouched
        XCTAssertEqual(try reconciler.reconcileOnce(), .corruptedOrUnreadable)
        let hostsAfterV2 = try String(contentsOf: hostsURL, encoding: .utf8)
        XCTAssertTrue(hostsAfterV2.contains("0.0.0.0 youtube.com"))
        XCTAssertTrue(hostsAfterV2.contains("0.0.0.0 instagram.com"))
        XCTAssertEqual(try Data(contentsOf: ledgerURL), corruptLedgerBytes)

        // Probe 1b: Symlink ledger + empty v2 state -> fails closed, never unblocks existing hosts, never replaces symlink
        let targetFile = tempDir.appendingPathComponent("ledger-target.json")
        try Data("{}".utf8).write(to: targetFile)
        try FileManager.default.removeItem(at: ledgerURL)
        try FileManager.default.createSymbolicLink(at: ledgerURL, withDestinationURL: targetFile)

        let emptyV2State = TollState(hasCompletedOnboarding: true, habits: [study], rewards: [])
        try TollStateCodec().encode(emptyV2State).write(to: stateURL)
        XCTAssertEqual(try reconciler.reconcileOnce(), .corruptedOrUnreadable)
        XCTAssertTrue(try String(contentsOf: hostsURL, encoding: .utf8).contains("0.0.0.0 instagram.com"))
        let linkAttrs = try FileManager.default.attributesOfItem(atPath: ledgerURL.path)
        XCTAssertEqual(linkAttrs[.type] as? FileAttributeType, .typeSymbolicLink)

        // Probe 2: Symlink/corrupted ledger + forged unlocked v1 SessionState -> refuses downgrade unblock, preserves symlink
        let v1Unlocked = SessionState(
            day: CalendarDay(date: now, calendar: calendar),
            completedHabits: Set(Habit.allCases),
            unlockUsedForDay: true,
            activeUnlock: UnlockWindow(startedAt: now, endTime: now.addingTimeInterval(1200))
        )
        try SessionStateCodec().encode(v1Unlocked).write(to: stateURL)
        try initialHosts.write(to: hostsURL, atomically: true, encoding: .utf8)

        XCTAssertEqual(try reconciler.reconcileOnce(), .corruptedOrUnreadable)
        XCTAssertTrue(try String(contentsOf: hostsURL, encoding: .utf8).contains("0.0.0.0 instagram.com"))
        let linkAttrsAfterV1 = try FileManager.default.attributesOfItem(atPath: ledgerURL.path)
        XCTAssertEqual(linkAttrsAfterV1[.type] as? FileAttributeType, .typeSymbolicLink)
    }

    func testHelperPolicyRejectsPartialBlockAndUnblockForMultiHostReward() throws {
        let ledgerURL = tempDir.appendingPathComponent("committed-hosts.json")
        let study = HabitItem(title: "Estudiar")
        let now = clock.now()
        let reward = Reward(
            title: "Distractions",
            hosts: ["instagram.com", "youtube.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: now, endsAt: now.addingTimeInterval(30 * 24 * 3600))
        )
        let state = TollState(hasCompletedOnboarding: true, habits: [study], rewards: [reward])
        try TollStateCodec().encode(state).write(to: stateURL)

        let spy = SpyOpExecutor()
        let policyExecutor = StateBackedDomainPolicyExecutor(
            stateStore: FileStateStore(fileURL: stateURL),
            wrapped: spy,
            clock: clock,
            calendar: calendar,
            ledger: FileCommittedHostsLedger(fileURL: ledgerURL)
        )

        let expander = DomainExpander()
        let fullUnion = try expander.expandRootHosts(["instagram.com", "youtube.com"])
        try policyExecutor.execute(.block(domains: fullUnion))
        XCTAssertEqual(spy.operations.count, 1)
        guard case .block(let appliedDomains) = spy.operations.first else {
            XCTFail("Expected one block operation")
            return
        }
        XCTAssertEqual(Set(appliedDomains), Set(fullUnion))

        let instagramOnly = try expander.expandRootHost("instagram.com")
        XCTAssertThrowsError(try policyExecutor.execute(.block(domains: instagramOnly))) { error in
            guard case BlockerError.invalidDomain(let reason) = error,
                  reason == "missing-required-blocked-domains" else {
                XCTFail("Expected missing-required-blocked-domains, got \(error)")
                return
            }
        }

        let missingOneDomain = fullUnion.filter { $0 != "www.youtube.com" }
        XCTAssertThrowsError(try policyExecutor.execute(.block(domains: missingOneDomain))) { error in
            guard case BlockerError.invalidDomain(let reason) = error,
                  reason == "missing-required-blocked-domains" else {
                XCTFail("Expected missing-required-blocked-domains, got \(error)")
                return
            }
        }

        XCTAssertThrowsError(try policyExecutor.execute(.unblock)) { error in
            guard case BlockerError.invalidDomain(let reason) = error,
                  reason == "active-block-required" else {
                XCTFail("Expected active-block-required, got \(error)")
                return
            }
        }
        XCTAssertEqual(spy.operations.count, 1)
    }

    func testDeletingAnyOneHostFromMultiHostRewardStateIsTreatedAsLedgerTamper() throws {
        let ledgerURL = tempDir.appendingPathComponent("committed-hosts.json")
        let study = HabitItem(title: "Estudiar")
        let now = clock.now()
        let commitEnd = now.addingTimeInterval(7 * 24 * 3600)
        let reward = Reward(
            title: "Distractions",
            hosts: ["instagram.com", "youtube.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: now, endsAt: commitEnd)
        )
        let state = TollState(hasCompletedOnboarding: true, habits: [study], rewards: [reward])
        try TollStateCodec().encode(state).write(to: stateURL)

        let ledger = FileCommittedHostsLedger(fileURL: ledgerURL)
        let reconciler = makeReconciler(
            fallbackBlockedHosts: ["instagram.com"],
            ledger: ledger
        )
        XCTAssertEqual(
            try reconciler.reconcileOnce(),
            .reconciledV2(blockedHosts: ["instagram.com", "youtube.com"])
        )

        let ledgerSnapshot = try XCTUnwrap(ledger.load())
        XCTAssertEqual(
            Set(ledgerSnapshot.records.map(\.host)),
            ["instagram.com", "youtube.com"]
        )

        for removedHost in ["instagram.com", "youtube.com"] {
            let remainingHost = removedHost == "instagram.com" ? "youtube.com" : "instagram.com"
            var tamperedReward = reward
            tamperedReward.hosts = [remainingHost]
            let tamperedState = TollState(
                hasCompletedOnboarding: true,
                habits: [study],
                rewards: [tamperedReward]
            )
            try TollStateCodec().encode(tamperedState).write(to: stateURL)
            try initialHosts.write(to: hostsURL, atomically: true, encoding: .utf8)

            let freshDaemon = makeReconciler(
                fallbackBlockedHosts: ["instagram.com"],
                ledger: FileCommittedHostsLedger(fileURL: ledgerURL)
            )
            XCTAssertEqual(
                try freshDaemon.reconcileOnce(),
                .reconciledV2(blockedHosts: ["instagram.com", "youtube.com"]),
                "Deleting \(removedHost) from state must not unblock the committed host set"
            )
            let hostsContent = try String(contentsOf: hostsURL, encoding: .utf8)
            XCTAssertTrue(hostsContent.contains("0.0.0.0 instagram.com"))
            XCTAssertTrue(hostsContent.contains("0.0.0.0 youtube.com"))

            let spy = SpyOpExecutor()
            let policyExecutor = StateBackedDomainPolicyExecutor(
                stateStore: FileStateStore(fileURL: stateURL),
                wrapped: spy,
                clock: clock,
                calendar: calendar,
                ledger: FileCommittedHostsLedger(fileURL: ledgerURL)
            )
            XCTAssertThrowsError(try policyExecutor.execute(.unblock)) { error in
                guard case BlockerError.invalidDomain(let reason) = error,
                      reason == "active-block-required" else {
                    XCTFail("Expected active-block-required, got \(error)")
                    return
                }
            }
            XCTAssertTrue(spy.operations.isEmpty)
        }
    }

    func testMultiHostRewardSharesOneUnlockAndReblocksAllHostsAfterExpiry() throws {
        let ledgerURL = tempDir.appendingPathComponent("committed-hosts.json")
        let study = HabitItem(title: "Estudiar")
        let now = clock.now()
        let today = CalendarDay(date: now, calendar: calendar)
        let reward = Reward(
            title: "Distractions",
            hosts: ["instagram.com", "youtube.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: now, endsAt: now.addingTimeInterval(30 * 24 * 3600))
        )
        let unlockedState = TollState(
            hasCompletedOnboarding: true,
            habits: [study],
            rewards: [reward],
            completedDaysByHabit: [study.id: [today]],
            usedUnlockPeriodsByReward: [reward.id: [.day(today)]],
            activeUnlocks: [
                reward.id: RewardUnlock(
                    rewardID: reward.id,
                    periodKey: .day(today),
                    startedAt: now,
                    endTime: now.addingTimeInterval(20 * 60)
                )
            ]
        )
        try TollStateCodec().encode(unlockedState).write(to: stateURL)

        let expander = DomainExpander()
        let fullUnion = try expander.expandRootHosts(["instagram.com", "youtube.com"])
        let blockedHosts = try HostsFileEditor().applyingBlock(to: initialHosts, domains: fullUnion)
        try blockedHosts.write(to: hostsURL, atomically: true, encoding: .utf8)

        let reconciler = makeReconciler(
            fallbackBlockedHosts: ["instagram.com"],
            ledger: FileCommittedHostsLedger(fileURL: ledgerURL)
        )
        XCTAssertEqual(try reconciler.reconcileOnce(), .reconciledV2(blockedHosts: []))
        XCTAssertEqual(try String(contentsOf: hostsURL, encoding: .utf8), initialHosts)

        let bytesBeforeExpiry = try Data(contentsOf: stateURL)
        clock.advance(by: 21 * 60)
        XCTAssertEqual(
            try reconciler.reconcileOnce(),
            .reconciledV2(blockedHosts: ["instagram.com", "youtube.com"])
        )

        let hostsAfterExpiry = try String(contentsOf: hostsURL, encoding: .utf8)
        for domain in fullUnion {
            XCTAssertTrue(hostsAfterExpiry.contains("0.0.0.0 \(domain)"))
            XCTAssertTrue(hostsAfterExpiry.contains(":: \(domain)"))
        }
        XCTAssertTrue(hostsAfterExpiry.hasPrefix(initialHosts))
        XCTAssertEqual(try Data(contentsOf: stateURL), bytesBeforeExpiry)
    }

    func testPersistedRewardWithEmptyHostsArrayFailsClosedInDaemonAndPolicyExecutor() throws {
        let ledgerURL = tempDir.appendingPathComponent("missing-ledger.json")
        let now = clock.now()
        let study = HabitItem(title: "Estudiar")
        let emptyReward = Reward(
            title: "Tampered",
            hosts: [],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .restOfDay,
            commitment: Commitment(startedAt: now, endsAt: now.addingTimeInterval(30 * 24 * 3600))
        )
        let emptyState = TollState(hasCompletedOnboarding: true, habits: [study], rewards: [emptyReward])
        try TollStateCodec().encode(emptyState).write(to: stateURL)

        let reconciler = makeReconciler(
            fallbackBlockedHosts: ["instagram.com"],
            ledger: FileCommittedHostsLedger(fileURL: ledgerURL)
        )
        XCTAssertEqual(try reconciler.reconcileOnce(), .corruptedOrUnreadable)
        XCTAssertTrue(try String(contentsOf: hostsURL, encoding: .utf8).contains("0.0.0.0 instagram.com"))

        // Policy executor must also reject .unblock and .block as corrupted state
        let spy = SpyOpExecutor()
        let policyExecutor = StateBackedDomainPolicyExecutor(
            stateStore: FileStateStore(fileURL: stateURL),
            wrapped: spy,
            clock: clock,
            calendar: calendar,
            ledger: FileCommittedHostsLedger(fileURL: ledgerURL)
        )
        XCTAssertThrowsError(try policyExecutor.execute(.unblock))
        XCTAssertTrue(spy.operations.isEmpty)
    }

    private func makeReconciler(
        fallbackBlockedHosts: Set<String> = [],
        ledger: CommittedHostsLedger? = nil
    ) -> TollDaemonReconciler {
        let hostsStore = FileSystemHostsStore(hostsFileURL: hostsURL, backupDirectoryURL: backupDir)
        let localExecutor = LocalHostsOperationExecutor(hostsStore: hostsStore, dnsFlusher: flusher)
        let blocker = DynamicHostsBlocker(executor: localExecutor)
        return TollDaemonReconciler(
            stateStore: FileStateStore(fileURL: stateURL),
            hostBlocker: blocker,
            clock: clock,
            calendar: calendar,
            fallbackBlockedHosts: fallbackBlockedHosts,
            ledger: ledger
        )
    }
}

private final class V2HelperClock: Clock {
    private var current: Date
    init(now: Date) { self.current = now }
    func now() -> Date { current }
    func advance(by interval: TimeInterval) { current = current.addingTimeInterval(interval) }
}

private final class V2HelperFlusher: DNSFlushing {
    private(set) var count = 0
    func flushDNSCache() throws { count += 1 }
}

private final class SpyOpExecutor: HelperOperationExecuting {
    private(set) var operations: [HelperOperation] = []
    func execute(_ operation: HelperOperation) throws { operations.append(operation) }
}
