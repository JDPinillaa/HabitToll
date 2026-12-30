import Blocker
import Core
import Darwin
import Foundation
import HelperCore
import XCTest
@testable import HabitTollApp

@MainActor
final class TollViewModelTests: XCTestCase {
    private var clock: FakeV2AppClock!
    private var calendar: Calendar!
    private var store: FakeV2AppStateStore!
    private var blocker: FakeV2AppHostBlocker!
    private var service: TollEngineService!
    private var viewModel: TollViewModel!

    override func setUp() async throws {
        try await super.setUp()
        var iso = Calendar(identifier: .iso8601)
        iso.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar = iso
        // 2026-01-05 is a Monday in ISO-8601
        clock = FakeV2AppClock(now: makeDate(year: 2026, month: 1, day: 5, hour: 9, minute: 0))
        store = FakeV2AppStateStore()
        blocker = FakeV2AppHostBlocker()
        let engine = TollEngine(
            clock: clock,
            calendar: calendar,
            store: store,
            hostBlocker: blocker
        )
        service = TollEngineService(engine: engine, clock: clock, calendar: calendar)
        viewModel = TollViewModel(
            service: service,
            clock: clock,
            calendar: calendar
        )
    }

    func testStartsUnverifiedAndEntersOnboardingOnFreshInstall() async {
        XCTAssertEqual(viewModel.enforcementState, .unverified)
        XCTAssertTrue(viewModel.shouldShowOnboarding)
        XCTAssertFalse(viewModel.canMutate)
        XCTAssertEqual(viewModel.statusHeadline, "Estado de bloqueo no verificado")

        await viewModel.reconcile()

        XCTAssertEqual(viewModel.enforcementState, .confirmed)
        XCTAssertTrue(viewModel.shouldShowOnboarding)
        XCTAssertTrue(viewModel.canMutate)
        XCTAssertTrue(viewModel.habits.isEmpty)
        XCTAssertTrue(viewModel.rewards.isEmpty)
        XCTAssertNil(viewModel.errorMessage)
    }

    func testOnboardingCustomHabitsMultipleRewardsAndEnforcementOffMainThread() async {
        await viewModel.reconcile()

        let addedStudy = await viewModel.addHabit(
            title: "Estudiar 1 hora",
            subtitle: "Enfoque profundo",
            symbolName: "book.fill"
        )
        let addedCold = await viewModel.addHabit(
            title: "Ducha fría",
            subtitle: "",
            symbolName: "snowflake"
        )
        XCTAssertTrue(addedStudy)
        XCTAssertTrue(addedCold)
        XCTAssertEqual(viewModel.habits.count, 2)

        let studyID = viewModel.habits[0].id
        let coldID = viewModel.habits[1].id

        // Reward 1: Daily timed (20 min) for Instagram
        let addedIG = await viewModel.addReward(
            title: "Instagram",
            host: "instagram.com",
            condition: .daily(requiredHabitIDs: [studyID]),
            grant: .timed(duration: 20 * 60),
            commitmentDays: 30
        )
        // Reward 2: Daily rest-of-day for YouTube
        let addedYT = await viewModel.addReward(
            title: "YouTube",
            host: "youtube.com",
            condition: .daily(requiredHabitIDs: [studyID, coldID]),
            grant: .restOfDay,
            commitmentDays: 90
        )
        XCTAssertTrue(addedIG)
        XCTAssertTrue(addedYT)

        let finished = await viewModel.completeOnboarding()
        XCTAssertTrue(finished)
        XCTAssertFalse(viewModel.shouldShowOnboarding)
        XCTAssertEqual(viewModel.blockedHosts, ["instagram.com", "youtube.com"])
        XCTAssertTrue(blocker.calledOnMainThread.allSatisfy { !$0 })

        // Complete study -> unlocks Instagram (20 min) while YouTube remains blocked
        await viewModel.toggleHabit(studyID)
        XCTAssertEqual(viewModel.blockedHosts, ["youtube.com"])

        let igReward = viewModel.rewards[0]
        let ytReward = viewModel.rewards[1]
        XCTAssertEqual(viewModel.formattedRemainingTime(for: igReward.id), "20:00")
        XCTAssertNil(viewModel.formattedRemainingTime(for: ytReward.id))
        XCTAssertFalse(viewModel.canDeleteHabit(studyID))
        XCTAssertFalse(viewModel.canModifyReward(igReward))

        // Tick 5 min 15 s -> Instagram countdown updates live without calling blocker
        blocker.reset()
        clock.advance(by: 5 * 60 + 15)
        await viewModel.tick()
        XCTAssertEqual(viewModel.formattedRemainingTime(for: igReward.id), "14:45")
        XCTAssertTrue(blocker.appliedHostSets.isEmpty)

        // Tick past 20 min -> Instagram auto-relocks
        clock.advance(by: 14 * 60 + 45)
        await viewModel.tick()
        XCTAssertEqual(viewModel.blockedHosts, ["instagram.com", "youtube.com"])
        XCTAssertNil(viewModel.formattedRemainingTime(for: igReward.id))
        XCTAssertEqual(blocker.appliedHostSets.last, ["instagram.com", "youtube.com"])
    }

    func testPeriodicWeeklyRewardTracksCountsAndUnlocksRestOfDay() async {
        await viewModel.reconcile()
        _ = await viewModel.addHabit(title: "Estudiar", subtitle: "", symbolName: "book.fill")
        _ = await viewModel.addHabit(title: "Ducha fría", subtitle: "", symbolName: "snowflake")
        let studyID = viewModel.habits[0].id
        let coldID = viewModel.habits[1].id

        let added = await viewModel.addReward(
            title: "Twitch",
            host: "twitch.tv",
            condition: .periodic(
                period: .weekly,
                targets: [
                    HabitTarget(habitID: studyID, requiredDays: 2),
                    HabitTarget(habitID: coldID, requiredDays: 1)
                ]
            ),
            grant: .restOfDay,
            commitmentDays: 30
        )
        XCTAssertTrue(added)
        _ = await viewModel.completeOnboarding()
        let twitchID = viewModel.rewards[0].id

        // Day 1 (Monday): complete both -> study 1/2, cold 1/1 -> still blocked
        await viewModel.toggleHabit(studyID)
        await viewModel.toggleHabit(coldID)
        XCTAssertEqual(viewModel.blockedHosts, ["twitch.tv"])
        XCTAssertEqual(viewModel.rewardProgress[twitchID]?.habitCounts[studyID], 1)
        XCTAssertEqual(viewModel.rewardProgress[twitchID]?.habitCounts[coldID], 1)

        // Day 2 (Tuesday): complete study -> study 2/2, cold 1/1 -> unlocked for rest of day!
        clock.set(makeDate(year: 2026, month: 1, day: 6, hour: 10, minute: 0))
        await viewModel.tick()
        await viewModel.toggleHabit(studyID)

        XCTAssertEqual(viewModel.blockedHosts, [])
        // 14 hours remaining until midnight -> formatted as HH:MM:SS
        XCTAssertEqual(viewModel.formattedRemainingTime(for: twitchID), "14:00:00")
    }

    func testCommitmentLockPreventsDeletionAndRenewalExtendsAfterExpiry() async {
        await viewModel.reconcile()
        _ = await viewModel.addHabit(title: "Leer", subtitle: "", symbolName: "book.fill")
        let readID = viewModel.habits[0].id
        _ = await viewModel.addReward(
            title: "Reddit",
            host: "reddit.com",
            condition: .daily(requiredHabitIDs: [readID]),
            grant: .timed(duration: 15 * 60),
            commitmentDays: 7
        )
        _ = await viewModel.completeOnboarding()
        let reward = viewModel.rewards[0]

        // Active commitment -> cannot delete or edit
        XCTAssertFalse(viewModel.canModifyReward(reward))
        await viewModel.removeReward(id: reward.id)
        XCTAssertEqual(viewModel.rewards.count, 1)
        XCTAssertNotNil(viewModel.errorMessage)

        // Advance past 7-day commitment expiry -> commitmentExpired, can renew or delete
        clock.advance(by: 7 * 24 * 3600 + 60)
        await viewModel.tick()
        XCTAssertEqual(viewModel.rewardProgress[reward.id]?.status, .commitmentExpired)
        XCTAssertTrue(viewModel.canModifyReward(reward))
        XCTAssertEqual(viewModel.blockedHosts, [])

        // Renew for 30 more days -> active & blocked again
        let renewed = await viewModel.renewReward(id: reward.id, extensionDays: 30)
        XCTAssertTrue(renewed)
        XCTAssertEqual(viewModel.blockedHosts, ["reddit.com"])
        XCTAssertFalse(viewModel.canModifyReward(viewModel.rewards[0]))
    }

    func testHelperUnavailableMarksUnverifiedAndPresentsRecoveryGuidance() async {
        await viewModel.reconcile()
        blocker.nextError = HelperTransportError.socketFailed(operation: "connect", code: ENOENT)

        let added = await viewModel.addHabit(title: "Estudiar", subtitle: "", symbolName: "book.fill")
        XCTAssertFalse(added)
        XCTAssertEqual(viewModel.enforcementState, .unverified)
        XCTAssertTrue(viewModel.isHelperUnavailable)
        XCTAssertFalse(viewModel.canMutate)
        XCTAssertEqual(viewModel.statusHeadline, "Estado de bloqueo no verificado")
        XCTAssertTrue(viewModel.errorMessage?.contains("install-helper.sh") == true)
    }

    func testProtectedSystemDomainRejectedWithClearSpanishMessage() async {
        await viewModel.reconcile()
        _ = await viewModel.addHabit(title: "Estudiar", subtitle: "", symbolName: "book.fill")
        let studyID = viewModel.habits[0].id

        let added = await viewModel.addReward(
            title: "Apple",
            host: "apple.com",
            condition: .daily(requiredHabitIDs: [studyID]),
            grant: .timed(duration: 20 * 60),
            commitmentDays: 30
        )
        XCTAssertFalse(added)
        XCTAssertTrue(viewModel.rewards.isEmpty)
        XCTAssertTrue(viewModel.errorMessage?.contains("sistema") == true)
    }

    func testRecoveryMessagesSeparateFailClosedRollbackFromRestoreBackupAndFormatTimes() {
        let rollbackMsg = AppErrorPresenter.message(
            for: TollError.rollbackFailed(
                enforcementError: HelperTransportError.truncatedFrame,
                persistError: nil,
                revertEnforcementError: HelperTransportError.truncatedFrame
            )
        )
        XCTAssertFalse(rollbackMsg.contains("restore-hosts.sh"))

        let malformedMsg = AppErrorPresenter.message(
            for: HelperTransportError.serverError(code: .malformedHosts, message: "Malformed")
        )
        XCTAssertTrue(malformedMsg.contains("--from-backup"))

        XCTAssertEqual(TimeRemainingFormatter.format(1200), "20:00")
        XCTAssertEqual(TimeRemainingFormatter.format(65), "01:05")
        XCTAssertEqual(TimeRemainingFormatter.format(3661), "01:01:01")
        XCTAssertEqual(TimeRemainingFormatter.format(0), "00:00")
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
}

private final class FakeV2AppClock: Clock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(now: Date) {
        self.current = now
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func set(_ date: Date) {
        lock.lock()
        current = date
        lock.unlock()
    }

    func advance(by interval: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(interval)
        lock.unlock()
    }
}

private final class FakeV2AppStateStore: StateStore {
    private var data: Data?
    func load() throws -> Data? { data }
    func save(_ data: Data) throws { self.data = data }
}

private final class FakeV2AppHostBlocker: HostBlocking, @unchecked Sendable {
    private let lock = NSLock()
    private var _appliedHostSets: [Set<String>] = []
    private var _calledOnMainThread: [Bool] = []
    var nextError: Error?

    var appliedHostSets: [Set<String>] {
        lock.lock()
        defer { lock.unlock() }
        return _appliedHostSets
    }

    var calledOnMainThread: [Bool] {
        lock.lock()
        defer { lock.unlock() }
        return _calledOnMainThread
    }

    func applyBlockedHosts(_ hosts: Set<String>) throws {
        lock.lock()
        _appliedHostSets.append(hosts)
        _calledOnMainThread.append(Thread.isMainThread)
        let err = nextError
        nextError = nil
        lock.unlock()
        if let err { throw err }
    }

    func reset() {
        lock.lock()
        _appliedHostSets.removeAll()
        _calledOnMainThread.removeAll()
        lock.unlock()
    }
}
