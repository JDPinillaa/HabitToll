import Blocker
import Core
import Darwin
import Foundation
import HelperCore
import XCTest
@testable import HabitTollApp

@MainActor
final class HabitTollViewModelTests: XCTestCase {
    private var clock: FakeAppClock!
    private var calendar: Calendar!
    private var store: FakeAppStateStore!
    private var blocker: FakeAppBlocker!
    private var service: HabitTollEngineService!
    private var viewModel: HabitTollViewModel!

    override func setUp() async throws {
        try await super.setUp()
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar = utc
        clock = FakeAppClock(now: makeDate(year: 2026, month: 12, day: 30, hour: 9, minute: 0))
        store = FakeAppStateStore()
        blocker = FakeAppBlocker()
        let engine = HabitTollEngine(
            clock: clock,
            calendar: calendar,
            configuration: .default,
            store: store,
            blocker: blocker
        )
        service = HabitTollEngineService(engine: engine)
        viewModel = HabitTollViewModel(
            service: service,
            clock: clock,
            calendar: calendar,
            configuration: .default
        )
    }

    func testStartsUnverifiedUntilReconcileConfirmsBlockOffMainThread() async {
        XCTAssertEqual(viewModel.enforcementState, .unverified)
        XCTAssertFalse(viewModel.canToggleHabits)
        XCTAssertEqual(viewModel.statusHeadline, "Estado de bloqueo no verificado")

        await viewModel.reconcile()

        XCTAssertEqual(viewModel.enforcementState, .blockedConfirmed)
        XCTAssertTrue(viewModel.isBlocked)
        XCTAssertTrue(viewModel.canToggleHabits)
        XCTAssertEqual(viewModel.completedCount, 0)
        XCTAssertEqual(viewModel.statusHeadline, "Instagram bloqueado")
        XCTAssertNil(viewModel.formattedRemainingTime)
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertEqual(blocker.events, [.block])
        XCTAssertEqual(blocker.calledOnMainThread, [false])
    }

    func testCompletingAllThreeHabitsUnlocksOffMainThreadAndShowsCountdown() async {
        await viewModel.reconcile()
        blocker.reset()

        await viewModel.toggleHabit(.coldShower)
        XCTAssertTrue(viewModel.isBlocked)
        XCTAssertEqual(viewModel.completedCount, 1)

        await viewModel.toggleHabit(.gym)
        XCTAssertTrue(viewModel.isBlocked)
        XCTAssertEqual(viewModel.completedCount, 2)

        await viewModel.toggleHabit(.studyOneHour)
        XCTAssertFalse(viewModel.isBlocked)
        XCTAssertFalse(viewModel.canToggleHabits)
        XCTAssertEqual(viewModel.completedCount, 3)
        XCTAssertEqual(viewModel.statusHeadline, "Instagram desbloqueado")
        XCTAssertEqual(viewModel.formattedRemainingTime, "20:00")
        XCTAssertEqual(viewModel.remainingProgress, 1.0, accuracy: 0.001)
        XCTAssertEqual(blocker.events, [.unblock])
        XCTAssertEqual(blocker.calledOnMainThread, [false])
    }

    func testTickUpdatesCountdownAndAutomaticallyRelocksAtEndTime() async {
        await viewModel.reconcile()
        await viewModel.toggleHabit(.coldShower)
        await viewModel.toggleHabit(.gym)
        await viewModel.toggleHabit(.studyOneHour)
        blocker.reset()

        clock.advance(by: 5 * 60 + 15)
        await viewModel.tick()

        XCTAssertFalse(viewModel.isBlocked)
        XCTAssertEqual(viewModel.formattedRemainingTime, "14:45")
        XCTAssertEqual(blocker.events, [])

        clock.advance(by: 14 * 60 + 45)
        await viewModel.tick()

        XCTAssertEqual(viewModel.enforcementState, .blockedConfirmed)
        XCTAssertTrue(viewModel.isBlocked)
        XCTAssertTrue(viewModel.unlockUsedForDay)
        XCTAssertFalse(viewModel.canToggleHabits)
        XCTAssertNil(viewModel.formattedRemainingTime)
        XCTAssertEqual(blocker.events, [.block])
    }

    func testTickOnNewCalendarDayResetsHabitsAutomatically() async {
        await viewModel.reconcile()
        await viewModel.toggleHabit(.coldShower)
        await viewModel.toggleHabit(.gym)
        await viewModel.toggleHabit(.studyOneHour)

        clock.advance(by: 20 * 60)
        await viewModel.tick()
        XCTAssertTrue(viewModel.unlockUsedForDay)

        clock.set(makeDate(year: 2026, month: 12, day: 31, hour: 0, minute: 0))
        await viewModel.tick()

        XCTAssertEqual(viewModel.enforcementState, .blockedConfirmed)
        XCTAssertFalse(viewModel.unlockUsedForDay)
        XCTAssertEqual(viewModel.completedHabits, [])
        XCTAssertTrue(viewModel.canToggleHabits)
    }

    func testHelperConnectionFailureShowsUnverifiedStateAndDisablesHabits() async {
        blocker.blockError = HelperTransportError.socketFailed(operation: "connect", code: ENOENT)

        await viewModel.reconcile()

        XCTAssertEqual(viewModel.enforcementState, .unverified)
        XCTAssertTrue(viewModel.isBlocked)
        XCTAssertTrue(viewModel.isHelperUnavailable)
        XCTAssertFalse(viewModel.canToggleHabits)
        XCTAssertEqual(viewModel.statusHeadline, "Estado de bloqueo no verificado")
        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertTrue(viewModel.errorMessage?.contains("helper") == true)
        XCTAssertTrue(viewModel.errorMessage?.contains("carpeta del repositorio") == true)
    }

    func testRecoveryMessagesSeparateFailClosedRollbackFromRestoreBackup() {
        let rollbackMsg = AppErrorPresenter.message(
            for: HabitTollError.rollbackFailed(
                unblockError: HelperTransportError.truncatedFrame,
                persistError: nil,
                reblockError: HelperTransportError.truncatedFrame
            )
        )
        XCTAssertFalse(
            rollbackMsg.contains("restore-hosts.sh"),
            "rollbackFailed must never recommend restore-hosts.sh (which removes the block)"
        )

        let malformedMsg = AppErrorPresenter.message(
            for: HelperTransportError.serverError(code: .malformedHosts, message: "Malformed")
        )
        XCTAssertTrue(
            malformedMsg.contains("--from-backup"),
            "malformedHosts guidance must specify --from-backup since bare restore-hosts.sh rejects malformed markers"
        )
    }

    func testSpanishPresentationMetadataAndTimeFormatter() {
        XCTAssertEqual(HabitPresentation.title(for: .coldShower), "Ducha fría")
        XCTAssertEqual(HabitPresentation.title(for: .gym), "Ir al gimnasio")
        XCTAssertEqual(HabitPresentation.title(for: .studyOneHour), "Estudiar 1 hora")
        XCTAssertFalse(HabitPresentation.symbolName(for: .coldShower).isEmpty)

        XCTAssertEqual(TimeRemainingFormatter.format(1200), "20:00")
        XCTAssertEqual(TimeRemainingFormatter.format(65), "01:05")
        XCTAssertEqual(TimeRemainingFormatter.format(0.4), "00:01")
        XCTAssertEqual(TimeRemainingFormatter.format(0), "00:00")
        XCTAssertEqual(TimeRemainingFormatter.format(-5), "00:00")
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

private final class FakeAppClock: Clock, @unchecked Sendable {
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

private final class FakeAppStateStore: StateStore {
    private var data: Data?
    func load() throws -> Data? { data }
    func save(_ data: Data) throws { self.data = data }
}

private final class FakeAppBlocker: Blocker {
    enum Event: Equatable {
        case block
        case unblock
    }

    private let lock = NSLock()
    private var _events: [Event] = []
    private var _calledOnMainThread: [Bool] = []
    var blockError: Error?
    var unblockError: Error?

    var events: [Event] {
        lock.lock()
        defer { lock.unlock() }
        return _events
    }

    var calledOnMainThread: [Bool] {
        lock.lock()
        defer { lock.unlock() }
        return _calledOnMainThread
    }

    func block() throws {
        lock.lock()
        _events.append(.block)
        _calledOnMainThread.append(Thread.isMainThread)
        let err = blockError
        lock.unlock()
        if let err { throw err }
    }

    func unblock() throws {
        lock.lock()
        _events.append(.unblock)
        _calledOnMainThread.append(Thread.isMainThread)
        let err = unblockError
        lock.unlock()
        if let err { throw err }
    }

    func reset() {
        lock.lock()
        _events.removeAll()
        _calledOnMainThread.removeAll()
        lock.unlock()
    }
}
