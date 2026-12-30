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
            host: "instagram.com",
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: now, endsAt: commitEnd)
        )
        let ytReward = Reward(
            title: "YouTube",
            host: "youtube.com",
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
            host: "youtube.com",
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
            host: "apple.com",
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: now, endsAt: end)
        )
        let goodReward = Reward(
            title: "Instagram",
            host: "instagram.com",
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
            host: "youtube.com",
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

    private func makeReconciler() -> TollDaemonReconciler {
        let hostsStore = FileSystemHostsStore(hostsFileURL: hostsURL, backupDirectoryURL: backupDir)
        let localExecutor = LocalHostsOperationExecutor(hostsStore: hostsStore, dnsFlusher: flusher)
        let blocker = DynamicHostsBlocker(executor: localExecutor)
        return TollDaemonReconciler(
            stateStore: FileStateStore(fileURL: stateURL),
            hostBlocker: blocker,
            clock: clock,
            calendar: calendar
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
