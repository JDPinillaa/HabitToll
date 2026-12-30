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
    private var engine: HabitTollEngine!
    private var viewModel: HabitTollViewModel!

    override func setUp() async throws {
        try await super.setUp()
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar = utc
        clock = FakeAppClock(now: makeDate(year: 2026, month: 12, day: 30, hour: 9, minute: 0))
        store = FakeAppStateStore()
        blocker = FakeAppBlocker()
        engine = HabitTollEngine(
            clock: clock,
            calendar: calendar,
            configuration: .default,
            store: store,
            blocker: blocker
        )
        viewModel = HabitTollViewModel(
            engine: engine,
            clock: clock,
            calendar: calendar,
            configuration: .default
        )
    }

    func testInitialReconcileStartsBlockedWithSpanishCopyAndAllowsTogglingHabits() {
        viewModel.reconcile()

        XCTAssertTrue(viewModel.isBlocked)
        XCTAssertTrue(viewModel.canToggleHabits)
        XCTAssertEqual(viewModel.completedCount, 0)
        XCTAssertEqual(viewModel.statusHeadline, "Instagram bloqueado")
        XCTAssertNil(viewModel.formattedRemainingTime)
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertEqual(blocker.events, [.block])
    }

    func testCompletingAllThreeHabitsUnlocksAndShowsCountdown() {
        viewModel.reconcile()
        blocker.reset()

        viewModel.toggleHabit(.coldShower)
        XCTAssertTrue(viewModel.isBlocked)
        XCTAssertEqual(viewModel.completedCount, 1)

        viewModel.toggleHabit(.gym)
        XCTAssertTrue(viewModel.isBlocked)
        XCTAssertEqual(viewModel.completedCount, 2)

        viewModel.toggleHabit(.studyOneHour)
        XCTAssertFalse(viewModel.isBlocked)
        XCTAssertFalse(viewModel.canToggleHabits)
        XCTAssertEqual(viewModel.completedCount, 3)
        XCTAssertEqual(viewModel.statusHeadline, "Instagram desbloqueado")
        XCTAssertEqual(viewModel.formattedRemainingTime, "20:00")
        XCTAssertEqual(viewModel.remainingProgress, 1.0, accuracy: 0.001)
        XCTAssertEqual(blocker.events, [.unblock])
    }

    func testTickUpdatesCountdownAndAutomaticallyRelocksAtEndTime() {
        viewModel.reconcile()
        viewModel.toggleHabit(.coldShower)
        viewModel.toggleHabit(.gym)
        viewModel.toggleHabit(.studyOneHour)
        blocker.reset()

        clock.advance(by: 5 * 60 + 15)
        viewModel.tick()

        XCTAssertFalse(viewModel.isBlocked)
        XCTAssertEqual(viewModel.formattedRemainingTime, "14:45")
        XCTAssertEqual(blocker.events, [])

        clock.advance(by: 14 * 60 + 45)
        viewModel.tick()

        XCTAssertTrue(viewModel.isBlocked)
        XCTAssertTrue(viewModel.unlockUsedForDay)
        XCTAssertFalse(viewModel.canToggleHabits)
        XCTAssertNil(viewModel.formattedRemainingTime)
        XCTAssertEqual(blocker.events, [.block])
    }

    func testTickOnNewCalendarDayResetsHabitsAutomatically() {
        viewModel.reconcile()
        viewModel.toggleHabit(.coldShower)
        viewModel.toggleHabit(.gym)
        viewModel.toggleHabit(.studyOneHour)

        clock.advance(by: 20 * 60)
        viewModel.tick()
        XCTAssertTrue(viewModel.unlockUsedForDay)

        clock.set(makeDate(year: 2026, month: 12, day: 31, hour: 0, minute: 0))
        viewModel.tick()

        XCTAssertTrue(viewModel.isBlocked)
        XCTAssertFalse(viewModel.unlockUsedForDay)
        XCTAssertEqual(viewModel.completedHabits, [])
        XCTAssertTrue(viewModel.canToggleHabits)
    }

    func testHelperConnectionFailureShowsSpanishErrorAndStaysFailClosed() {
        blocker.blockError = HelperTransportError.socketFailed(operation: "connect", code: ENOENT)

        viewModel.reconcile()

        XCTAssertTrue(viewModel.isBlocked)
        XCTAssertTrue(viewModel.isHelperUnavailable)
        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertTrue(viewModel.errorMessage?.contains("helper") == true)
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

private final class FakeAppClock: Clock {
    private var current: Date

    init(now: Date) {
        self.current = now
    }

    func now() -> Date { current }
    func set(_ date: Date) { current = date }
    func advance(by interval: TimeInterval) { current = current.addingTimeInterval(interval) }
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

    private(set) var events: [Event] = []
    var blockError: Error?
    var unblockError: Error?

    func block() throws {
        events.append(.block)
        if let blockError { throw blockError }
    }

    func unblock() throws {
        events.append(.unblock)
        if let unblockError { throw unblockError }
    }

    func reset() { events.removeAll() }
}
