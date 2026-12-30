import Blocker
import Core
import Darwin
import Foundation
import XCTest
@testable import HelperCore

final class DaemonReconcilerTests: XCTestCase {
    private var tempDir: URL!
    private var stateURL: URL!
    private var clock: MutableClock!
    private var calendar: Calendar!
    private var blocker: RecordingBlocker!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ht-reconcile-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        stateURL = tempDir.appendingPathComponent("state.json")

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar = utc
        clock = MutableClock(now: Date(timeIntervalSince1970: 1_767_100_000))
        blocker = RecordingBlocker()
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    func testMissingStateFailsClosedAndBlocksWithoutCreatingStateFile() throws {
        let reconciler = makeReconciler()

        let status = try reconciler.reconcileOnce()

        XCTAssertEqual(status, .blocked)
        XCTAssertEqual(blocker.events, [.block])
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateURL.path))
    }

    func testCorruptedStateFailsClosedAndBlocksWithoutMutatingStateFile() throws {
        let corrupted = Data("{ corrupt json".utf8)
        try corrupted.write(to: stateURL)

        let reconciler = makeReconciler()
        let status = try reconciler.reconcileOnce()

        XCTAssertEqual(status, .blocked)
        XCTAssertEqual(blocker.events, [.block])
        XCTAssertEqual(try Data(contentsOf: stateURL), corrupted)
    }

    func testValidActiveUnlockRemainsUnlockedWithoutCallingBlock() throws {
        let start = clock.now()
        let end = start.addingTimeInterval(20 * 60)
        let state = SessionState(
            day: CalendarDay(date: start, calendar: calendar),
            completedHabits: Set(Habit.allCases),
            unlockUsedForDay: true,
            activeUnlock: UnlockWindow(startedAt: start, endTime: end)
        )
        try SessionStateCodec().encode(state).write(to: stateURL)

        clock.advance(by: 5 * 60)
        let reconciler = makeReconciler()
        let status = try reconciler.reconcileOnce()

        XCTAssertEqual(status, .unlocked(endTime: end, remaining: 15 * 60))
        XCTAssertEqual(blocker.events, [.unblock])
    }

    func testExpiredUnlockRelocksWithoutMutatingStateFileOwnershipOrBytes() throws {
        let start = clock.now()
        let end = start.addingTimeInterval(20 * 60)
        let state = SessionState(
            day: CalendarDay(date: start, calendar: calendar),
            completedHabits: Set(Habit.allCases),
            unlockUsedForDay: true,
            activeUnlock: UnlockWindow(startedAt: start, endTime: end)
        )
        let originalBytes = try SessionStateCodec().encode(state)
        try originalBytes.write(to: stateURL)

        clock.advance(by: 21 * 60)
        let reconciler = makeReconciler()
        let status = try reconciler.reconcileOnce()

        XCTAssertEqual(status, .blocked)
        XCTAssertEqual(blocker.events, [.block])
        XCTAssertEqual(try Data(contentsOf: stateURL), originalBytes)
    }

    func testTamperedStateWithUnlockUsedFalseFailsClosed() throws {
        let start = clock.now()
        let tampered = SessionState(
            day: CalendarDay(date: start, calendar: calendar),
            completedHabits: Set(Habit.allCases),
            unlockUsedForDay: false,
            activeUnlock: UnlockWindow(startedAt: start, endTime: start.addingTimeInterval(20 * 60))
        )
        try SessionStateCodec().encode(tampered).write(to: stateURL)

        let reconciler = makeReconciler()
        let status = try reconciler.reconcileOnce()

        XCTAssertEqual(status, .blocked)
        XCTAssertEqual(blocker.events, [.block])
    }

    func testFIFOAtStatePathFailsClosedWithoutHanging() throws {
        XCTAssertEqual(mkfifo(stateURL.path, 0o600), 0)

        let reconciler = makeReconciler()
        let status = try reconciler.reconcileOnce()

        XCTAssertEqual(status, .blocked)
        XCTAssertEqual(blocker.events, [.block])
    }

    func testCoordinatorSerializesReconcileAndOperationsAndConvergesBlockedHostsDuringValidUnlock() throws {
        let hostsURL = tempDir.appendingPathComponent("hosts")
        let backupDir = tempDir.appendingPathComponent("backups", isDirectory: true)
        let initialHosts = "127.0.0.1\tlocalhost\n"
        try initialHosts.write(to: hostsURL, atomically: true, encoding: .utf8)

        let flusher = CountingFlusher()
        let hostsStore = FileSystemHostsStore(hostsFileURL: hostsURL, backupDirectoryURL: backupDir)
        let localExecutor = LocalHostsOperationExecutor(hostsStore: hostsStore, dnsFlusher: flusher)
        let hostsBlocker = try HostsBlocker(domains: ["instagram.com"], executor: localExecutor)
        let reconciler = DaemonReconciler(
            stateStore: FileStateStore(fileURL: stateURL),
            blocker: hostsBlocker,
            clock: clock,
            calendar: calendar
        )
        let coordinator = HelperCoordinator(executor: localExecutor, reconciler: reconciler)

        // Start blocked
        XCTAssertEqual(try coordinator.reconcileOnce(), .blocked)
        XCTAssertTrue(try String(contentsOf: hostsURL, encoding: .utf8).contains("0.0.0.0 instagram.com"))
        XCTAssertEqual(flusher.count, 1)

        // Persist valid active unlock while hosts is still blocked -> reconcile converges to unblocked!
        let start = clock.now()
        let end = start.addingTimeInterval(20 * 60)
        let activeState = SessionState(
            day: CalendarDay(date: start, calendar: calendar),
            completedHabits: Set(Habit.allCases),
            unlockUsedForDay: true,
            activeUnlock: UnlockWindow(startedAt: start, endTime: end)
        )
        try SessionStateCodec().encode(activeState).write(to: stateURL)

        XCTAssertEqual(try coordinator.reconcileOnce(), .unlocked(endTime: end, remaining: 20 * 60))
        XCTAssertEqual(try String(contentsOf: hostsURL, encoding: .utf8), initialHosts)
        XCTAssertEqual(flusher.count, 2)

        // Second reconcile while already unblocked is idempotent (no extra flush)
        XCTAssertEqual(try coordinator.reconcileOnce(), .unlocked(endTime: end, remaining: 20 * 60))
        XCTAssertEqual(flusher.count, 2)
    }

    private func makeReconciler() -> DaemonReconciler {
        DaemonReconciler(
            stateStore: FileStateStore(fileURL: stateURL),
            blocker: blocker,
            clock: clock,
            calendar: calendar
        )
    }
}

private final class MutableClock: Clock {
    private var current: Date

    init(now: Date) {
        self.current = now
    }

    func now() -> Date {
        current
    }

    func advance(by interval: TimeInterval) {
        current = current.addingTimeInterval(interval)
    }
}

private final class RecordingBlocker: Blocker {
    enum Event: Equatable {
        case block
        case unblock
    }

    private(set) var events: [Event] = []

    func block() throws {
        events.append(.block)
    }

    func unblock() throws {
        events.append(.unblock)
    }
}

private final class CountingFlusher: DNSFlushing {
    private(set) var count = 0

    func flushDNSCache() throws {
        count += 1
    }
}
