import Foundation
import XCTest
@testable import Core

final class HabitTollEngineTests: XCTestCase {
    private var clock: FakeClock!
    private var calendar: Calendar!
    private var store: InMemoryStateStore!
    private var blocker: SpyBlocker!

    override func setUp() {
        super.setUp()
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar = utcCalendar
        clock = FakeClock(now: makeDate(year: 2026, month: 12, day: 30, hour: 9, minute: 0))
        store = InMemoryStateStore()
        blocker = SpyBlocker()
    }

    func testFreshStartIsFailClosedAndEnforcesBlock() throws {
        let engine = makeEngine()

        XCTAssertTrue(engine.isBlocked)
        XCTAssertEqual(engine.status, .blocked)

        let status = try engine.reconcile()

        XCTAssertEqual(status, .blocked)
        XCTAssertTrue(engine.isBlocked)
        XCTAssertEqual(blocker.events, [.block])
    }

    func testCompletingFewerThanAllThreeHabitsKeepsSiteBlocked() throws {
        let engine = makeEngine()
        try engine.reconcile()
        blocker.resetEvents()

        let afterFirst = try engine.setHabit(.coldShower, completed: true)
        let afterSecond = try engine.setHabit(.gym, completed: true)

        XCTAssertEqual(afterFirst, .blocked)
        XCTAssertEqual(afterSecond, .blocked)
        XCTAssertTrue(engine.isBlocked)
        XCTAssertEqual(engine.state.completedHabits, [.coldShower, .gym])
        XCTAssertEqual(blocker.events, [])
    }

    func testUncheckingHabitWhileLockedRemovesIt() throws {
        let engine = makeEngine()
        try engine.reconcile()

        try engine.setHabit(.coldShower, completed: true)
        try engine.setHabit(.coldShower, completed: false)

        XCTAssertEqual(engine.state.completedHabits, [])
        XCTAssertTrue(engine.isBlocked)
    }

    func testCompletingAllThreeHabitsUnlocksForDefaultTwentyMinutesAndPersistsEndTime() throws {
        let start = clock.now()
        let expectedEnd = start.addingTimeInterval(20 * 60)
        let engine = makeEngine()
        try engine.reconcile()
        blocker.resetEvents()

        try engine.setHabit(.coldShower, completed: true)
        try engine.setHabit(.gym, completed: true)
        let status = try engine.setHabit(.studyOneHour, completed: true)

        XCTAssertEqual(status, .unlocked(endTime: expectedEnd, remaining: 20 * 60))
        XCTAssertFalse(engine.isBlocked)
        XCTAssertEqual(engine.state.activeUnlock, UnlockWindow(startedAt: start, endTime: expectedEnd))
        XCTAssertTrue(engine.state.unlockUsedForDay)
        XCTAssertEqual(blocker.events, [.unblock])

        let savedData = try XCTUnwrap(store.storedData)
        let persisted = try SessionStateCodec().decode(savedData)
        XCTAssertEqual(persisted.activeUnlock, UnlockWindow(startedAt: start, endTime: expectedEnd))
    }

    func testRemainsUnlockedBeforeEndTimeAndRelocksAutomaticallyAtEndTime() throws {
        let start = clock.now()
        let expectedEnd = start.addingTimeInterval(20 * 60)
        let engine = makeEngine()
        try engine.reconcile()
        try completeAllHabits(on: engine)
        blocker.resetEvents()

        clock.advance(by: 19 * 60 + 59)
        let midStatus = try engine.reconcile()
        XCTAssertEqual(midStatus, .unlocked(endTime: expectedEnd, remaining: 1))
        XCTAssertFalse(engine.isBlocked)
        XCTAssertEqual(blocker.events, [])

        clock.advance(by: 1)
        XCTAssertTrue(engine.isBlocked)
        XCTAssertEqual(engine.status, .blocked)

        let expiredStatus = try engine.reconcile()
        XCTAssertEqual(expiredStatus, .blocked)
        XCTAssertNil(engine.state.activeUnlock)
        XCTAssertEqual(blocker.events, [.block])
    }

    func testCannotReUnlockSameDayAfterUnlockWindowExpires() throws {
        let engine = makeEngine()
        try engine.reconcile()
        try completeAllHabits(on: engine)

        clock.advance(by: 20 * 60)
        try engine.reconcile()
        blocker.resetEvents()

        try engine.setHabit(.gym, completed: false)
        let status = try engine.setHabit(.gym, completed: true)

        XCTAssertEqual(status, .blocked)
        XCTAssertTrue(engine.isBlocked)
        XCTAssertEqual(blocker.events, [])
    }

    func testNewCalendarDayResetsHabitsAndAllowsNewUnlock() throws {
        let engine = makeEngine()
        try engine.reconcile()
        try completeAllHabits(on: engine)

        clock.advance(by: 20 * 60)
        try engine.reconcile()

        clock.set(makeDate(year: 2026, month: 12, day: 31, hour: 8, minute: 0))
        blocker.resetEvents()

        let morningStatus = try engine.reconcile()
        XCTAssertEqual(morningStatus, .blocked)
        XCTAssertEqual(engine.state.completedHabits, [])
        XCTAssertFalse(engine.state.unlockUsedForDay)
        XCTAssertEqual(blocker.events, [.block])

        blocker.resetEvents()
        let unlockedStatus = try completeAllHabits(on: engine)
        let expectedEnd = clock.now().addingTimeInterval(20 * 60)
        XCTAssertEqual(unlockedStatus, .unlocked(endTime: expectedEnd, remaining: 20 * 60))
        XCTAssertEqual(blocker.events, [.unblock])
    }

    func testRestartDuringActiveUnlockWindowPreservesRemainingUnlock() throws {
        let firstEngine = makeEngine()
        try firstEngine.reconcile()
        try completeAllHabits(on: firstEngine)
        let expectedEnd = clock.now().addingTimeInterval(20 * 60)

        clock.advance(by: 5 * 60)
        blocker.resetEvents()

        let restartedEngine = makeEngine()
        let status = try restartedEngine.reconcile()

        XCTAssertEqual(status, .unlocked(endTime: expectedEnd, remaining: 15 * 60))
        XCTAssertFalse(restartedEngine.isBlocked)
        XCTAssertEqual(blocker.events, [.unblock])
    }

    func testRestartDuringActiveUnlockWithFractionalTimestampPreservesUnlock() throws {
        clock.set(Date(timeIntervalSince1970: 1_767_100_000.1234567))
        let firstEngine = makeEngine()
        try firstEngine.reconcile()
        try completeAllHabits(on: firstEngine)

        clock.advance(by: 60)
        blocker.resetEvents()

        let restartedEngine = makeEngine()
        let status = try restartedEngine.reconcile()

        XCTAssertFalse(restartedEngine.isBlocked)
        if case .unlocked(_, let remaining) = status {
            XCTAssertEqual(remaining, 19 * 60, accuracy: 0.001)
        } else {
            XCTFail("Expected unlocked status after JSON round-trip with fractional timestamp")
        }
        XCTAssertEqual(blocker.events, [.unblock])
    }

    func testRestartAfterUnlockExpiredRelocksImmediately() throws {
        let firstEngine = makeEngine()
        try firstEngine.reconcile()
        try completeAllHabits(on: firstEngine)

        clock.advance(by: 25 * 60)
        blocker.resetEvents()

        let restartedEngine = makeEngine()
        let status = try restartedEngine.reconcile()

        XCTAssertEqual(status, .blocked)
        XCTAssertTrue(restartedEngine.isBlocked)
        XCTAssertNil(restartedEngine.state.activeUnlock)
        XCTAssertEqual(blocker.events, [.block])
    }

    func testCorruptedPersistedStateFailsClosedAndEnforcesBlock() throws {
        store.storedData = Data("not-valid-json".utf8)
        let engine = makeEngine()

        let status = try engine.reconcile()

        XCTAssertEqual(status, .blocked)
        XCTAssertTrue(engine.isBlocked)
        XCTAssertNil(engine.state.activeUnlock)
        XCTAssertEqual(blocker.events, [.block])
    }

    func testStoreLoadFailureFailsClosedAndEnforcesBlock() throws {
        store.loadError = TestError.diskFailure
        let engine = makeEngine()

        let status = try engine.reconcile()

        XCTAssertEqual(status, .blocked)
        XCTAssertTrue(engine.isBlocked)
        XCTAssertEqual(blocker.events, [.block])
    }

    func testClockRollbackDuringUnlockFailsClosed() throws {
        let engine = makeEngine()
        try engine.reconcile()
        try completeAllHabits(on: engine)
        blocker.resetEvents()

        clock.advance(by: -60)

        XCTAssertTrue(engine.isBlocked)
        XCTAssertEqual(engine.status, .blocked)

        let status = try engine.reconcile()
        XCTAssertEqual(status, .blocked)
        XCTAssertNil(engine.state.activeUnlock)
        XCTAssertEqual(blocker.events, [.block])
    }

    func testTamperedUnlockDurationExceedingLimitFailsClosed() throws {
        let start = clock.now()
        let tamperedState = SessionState(
            day: CalendarDay(date: start, calendar: calendar),
            completedHabits: Set(Habit.allCases),
            unlockUsedForDay: true,
            activeUnlock: UnlockWindow(startedAt: start, endTime: start.addingTimeInterval(60 * 60))
        )
        store.storedData = try SessionStateCodec().encode(tamperedState)

        let engine = makeEngine()
        let status = try engine.reconcile()

        XCTAssertEqual(status, .blocked)
        XCTAssertTrue(engine.isBlocked)
        XCTAssertNil(engine.state.activeUnlock)
        XCTAssertEqual(blocker.events, [.block])
    }

    func testSaveFailureDuringUnlockNeverCallsUnblock() throws {
        let engine = makeEngine()
        try engine.reconcile()
        try engine.setHabit(.coldShower, completed: true)
        try engine.setHabit(.gym, completed: true)
        blocker.resetEvents()

        store.saveError = TestError.diskFailure

        XCTAssertThrowsError(try engine.setHabit(.studyOneHour, completed: true))
        XCTAssertTrue(engine.isBlocked)
        XCTAssertNil(engine.state.activeUnlock)
        XCTAssertEqual(blocker.events, [])
    }

    func testBlockerUnblockFailureRollsBackToBlockedState() throws {
        let engine = makeEngine()
        try engine.reconcile()
        try engine.setHabit(.coldShower, completed: true)
        try engine.setHabit(.gym, completed: true)
        blocker.resetEvents()

        blocker.unblockError = TestError.helperFailure

        XCTAssertThrowsError(try engine.setHabit(.studyOneHour, completed: true))
        XCTAssertTrue(engine.isBlocked)
        XCTAssertNil(engine.state.activeUnlock)
        XCTAssertFalse(engine.state.unlockUsedForDay)
        XCTAssertEqual(blocker.events, [.unblock, .block])

        let savedData = try XCTUnwrap(store.storedData)
        let persisted = try SessionStateCodec().decode(savedData)
        XCTAssertNil(persisted.activeUnlock)
        XCTAssertFalse(persisted.unlockUsedForDay)
    }

    func testActiveUnlockCrossingMidnightContinuesUntilEndTimeWhileResettingNewDayHabits() throws {
        clock.set(makeDate(year: 2026, month: 12, day: 30, hour: 23, minute: 50))
        let expectedEnd = clock.now().addingTimeInterval(20 * 60)
        let engine = makeEngine()
        try engine.reconcile()
        try completeAllHabits(on: engine)
        blocker.resetEvents()

        clock.set(makeDate(year: 2026, month: 12, day: 31, hour: 0, minute: 5))
        let statusAfterMidnight = try engine.reconcile()
        XCTAssertEqual(statusAfterMidnight, .unlocked(endTime: expectedEnd, remaining: 5 * 60))
        XCTAssertEqual(engine.state.day, CalendarDay(year: 2026, month: 12, day: 31))
        XCTAssertEqual(engine.state.completedHabits, [])
        XCTAssertFalse(engine.state.unlockUsedForDay)
        XCTAssertEqual(blocker.events, [])

        clock.set(makeDate(year: 2026, month: 12, day: 31, hour: 0, minute: 10))
        let statusAtExpiry = try engine.reconcile()
        XCTAssertEqual(statusAtExpiry, .blocked)
        XCTAssertEqual(blocker.events, [.block])
    }

    func testSetHabitBeforeReconcileLoadsPersistedStateAndDoesNotBypassDailyLimit() throws {
        let firstEngine = makeEngine()
        try firstEngine.reconcile()
        try completeAllHabits(on: firstEngine)

        clock.advance(by: 20 * 60)
        try firstEngine.reconcile()
        blocker.resetEvents()

        let restartedEngine = makeEngine()
        let status = try restartedEngine.setHabit(.coldShower, completed: true)

        XCTAssertEqual(status, .blocked)
        XCTAssertTrue(restartedEngine.isBlocked)
        XCTAssertTrue(restartedEngine.state.unlockUsedForDay)
        XCTAssertEqual(blocker.events, [.block])

        let savedData = try XCTUnwrap(store.storedData)
        let persisted = try SessionStateCodec().decode(savedData)
        XCTAssertTrue(persisted.unlockUsedForDay)
    }

    func testSetHabitBeforeReconcileEnforcesBlockOnFreshState() throws {
        let engine = makeEngine()

        let status = try engine.setHabit(.coldShower, completed: true)

        XCTAssertEqual(status, .blocked)
        XCTAssertEqual(engine.state.completedHabits, [.coldShower])
        XCTAssertEqual(blocker.events, [.block])
    }

    func testBlockerUnblockFailureWithRollbackPersistenceFailureThrowsRollbackFailed() throws {
        let engine = makeEngine()
        try engine.reconcile()
        try engine.setHabit(.coldShower, completed: true)
        try engine.setHabit(.gym, completed: true)
        blocker.resetEvents()

        blocker.unblockError = TestError.helperFailure
        store.failSaveAfterSuccesses(1, error: TestError.diskFailure)

        do {
            try engine.setHabit(.studyOneHour, completed: true)
            XCTFail("Expected rollbackFailed error")
        } catch let error as HabitTollError {
            guard case .rollbackFailed(_, let persistError, let reblockError) = error else {
                XCTFail("Expected rollbackFailed, got \(error)")
                return
            }
            XCTAssertNotNil(persistError)
            XCTAssertNil(reblockError)
        }

        XCTAssertTrue(engine.isBlocked)
        XCTAssertEqual(blocker.events, [.unblock, .block])
    }

    func testBlockerUnblockFailureWithReblockFailureThrowsRollbackFailed() throws {
        let engine = makeEngine()
        try engine.reconcile()
        try engine.setHabit(.coldShower, completed: true)
        try engine.setHabit(.gym, completed: true)
        blocker.resetEvents()

        blocker.unblockError = TestError.helperFailure
        blocker.blockError = TestError.helperFailure

        do {
            try engine.setHabit(.studyOneHour, completed: true)
            XCTFail("Expected rollbackFailed error")
        } catch let error as HabitTollError {
            guard case .rollbackFailed(_, let persistError, let reblockError) = error else {
                XCTFail("Expected rollbackFailed, got \(error)")
                return
            }
            XCTAssertNil(persistError)
            XCTAssertNotNil(reblockError)
        }

        XCTAssertTrue(engine.isBlocked)
        XCTAssertEqual(blocker.events, [.unblock, .block])
    }

    func testTamperedStateWithUnlockUsedFalseFailsClosed() throws {
        let start = clock.now()
        let tampered = SessionState(
            day: CalendarDay(date: start, calendar: calendar),
            completedHabits: Set(Habit.allCases),
            unlockUsedForDay: false,
            activeUnlock: UnlockWindow(startedAt: start, endTime: start.addingTimeInterval(20 * 60))
        )
        store.storedData = try SessionStateCodec().encode(tampered)

        let engine = makeEngine()
        let status = try engine.reconcile()

        XCTAssertEqual(status, .blocked)
        XCTAssertTrue(engine.isBlocked)
        XCTAssertNil(engine.state.activeUnlock)
        XCTAssertEqual(blocker.events, [.block])
    }

    func testTamperedStateWithIncompleteHabitsFailsClosed() throws {
        let start = clock.now()
        let tampered = SessionState(
            day: CalendarDay(date: start, calendar: calendar),
            completedHabits: [.coldShower, .gym],
            unlockUsedForDay: true,
            activeUnlock: UnlockWindow(startedAt: start, endTime: start.addingTimeInterval(20 * 60))
        )
        store.storedData = try SessionStateCodec().encode(tampered)

        let engine = makeEngine()
        let status = try engine.reconcile()

        XCTAssertEqual(status, .blocked)
        XCTAssertTrue(engine.isBlocked)
        XCTAssertNil(engine.state.activeUnlock)
        XCTAssertEqual(blocker.events, [.block])
    }

    func testReconcilePropagatesPersistenceErrorAfterEnforcingBlock() throws {
        let engine = makeEngine()
        try engine.reconcile()
        try completeAllHabits(on: engine)

        clock.advance(by: 20 * 60)
        blocker.resetEvents()
        store.saveError = TestError.diskFailure

        do {
            try engine.reconcile()
            XCTFail("Expected persistenceFailed error")
        } catch let error as HabitTollError {
            guard case .persistenceFailed = error else {
                XCTFail("Expected persistenceFailed, got \(error)")
                return
            }
        }

        XCTAssertTrue(engine.isBlocked)
        XCTAssertEqual(blocker.events, [.block])
    }

    func testForceSyncReconcileCallsUnblockWhileUnlocked() throws {
        let engine = makeEngine()
        try engine.reconcile()
        try completeAllHabits(on: engine)
        blocker.resetEvents()

        clock.advance(by: 60)
        let status = try engine.reconcile(forceSync: true)

        XCTAssertFalse(engine.isBlocked)
        if case .unlocked(_, let remaining) = status {
            XCTAssertEqual(remaining, 19 * 60)
        } else {
            XCTFail("Expected unlocked status")
        }
        XCTAssertEqual(blocker.events, [.unblock])
    }

    // MARK: - Helpers

    private func makeEngine(
        configuration: HabitTollConfiguration = .default
    ) -> HabitTollEngine {
        HabitTollEngine(
            clock: clock,
            calendar: calendar,
            configuration: configuration,
            store: store,
            blocker: blocker
        )
    }

    @discardableResult
    private func completeAllHabits(on engine: HabitTollEngine) throws -> AccessStatus {
        try engine.setHabit(.coldShower, completed: true)
        try engine.setHabit(.gym, completed: true)
        return try engine.setHabit(.studyOneHour, completed: true)
    }

    private func makeDate(year: Int, month: Int, day: Int, hour: Int, minute: Int) -> Date {
        let components = DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        )
        return components.date!
    }
}

private enum TestError: Error {
    case diskFailure
    case helperFailure
}

private final class FakeClock: Clock {
    private var current: Date

    init(now: Date) {
        self.current = now
    }

    func now() -> Date {
        current
    }

    func set(_ date: Date) {
        current = date
    }

    func advance(by interval: TimeInterval) {
        current = current.addingTimeInterval(interval)
    }
}

private final class InMemoryStateStore: StateStore {
    var storedData: Data?
    var loadError: Error?
    var saveError: Error?
    private var remainingSuccessfulSavesBeforeFailure: Int?

    func failSaveAfterSuccesses(_ count: Int, error: Error) {
        remainingSuccessfulSavesBeforeFailure = count
        saveError = error
    }

    func load() throws -> Data? {
        if let loadError {
            throw loadError
        }
        return storedData
    }

    func save(_ data: Data) throws {
        if let saveError {
            if let remaining = remainingSuccessfulSavesBeforeFailure, remaining > 0 {
                remainingSuccessfulSavesBeforeFailure = remaining - 1
            } else {
                throw saveError
            }
        }
        storedData = data
    }
}

private final class SpyBlocker: Blocker {
    enum Event: Equatable {
        case block
        case unblock
    }

    private(set) var events: [Event] = []
    var blockError: Error?
    var unblockError: Error?

    func block() throws {
        events.append(.block)
        if let blockError {
            throw blockError
        }
    }

    func unblock() throws {
        events.append(.unblock)
        if let unblockError {
            throw unblockError
        }
    }

    func resetEvents() {
        events.removeAll()
    }
}
