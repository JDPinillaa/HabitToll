import Core
import Darwin
import Foundation
import XCTest
@testable import Blocker

final class HostsBlockerTests: XCTestCase {
    private var tempDir: URL!
    private var hostsURL: URL!
    private var backupDir: URL!
    private var flusher: SpyDNSFlusher!

    private let initialHosts = """
    127.0.0.1\tlocalhost
    ::1\tlocalhost
    10.0.0.5\tcustom.internal
    """ + "\n"

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("habittoll-blocker-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        hostsURL = tempDir.appendingPathComponent("hosts")
        backupDir = tempDir.appendingPathComponent("backups", isDirectory: true)
        try initialHosts.write(to: hostsURL, atomically: true, encoding: .utf8)
        flusher = SpyDNSFlusher()
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    func testBlockCreatesBackupWritesManagedBlockAndFlushesDNS() throws {
        let store = FileSystemHostsStore(hostsFileURL: hostsURL, backupDirectoryURL: backupDir)
        let executor = LocalHostsOperationExecutor(hostsStore: store, dnsFlusher: flusher)
        let blocker = try HostsBlocker(site: .instagram, executor: executor)

        try blocker.block()

        let updatedHosts = try String(contentsOf: hostsURL, encoding: .utf8)
        XCTAssertTrue(updatedHosts.contains("10.0.0.5\tcustom.internal"))
        XCTAssertTrue(updatedHosts.contains(HostsFileEditor.startMarker))
        XCTAssertTrue(updatedHosts.contains("0.0.0.0 instagram.com"))
        XCTAssertTrue(updatedHosts.contains(":: instagram.com"))
        XCTAssertTrue(updatedHosts.contains("0.0.0.0 www.instagram.com"))
        XCTAssertTrue(updatedHosts.contains(HostsFileEditor.endMarker))
        XCTAssertEqual(flusher.flushCount, 1)

        let backups = try FileManager.default.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: nil)
        XCTAssertEqual(backups.count, 1)
        let backupContent = try String(contentsOf: backups[0], encoding: .utf8)
        XCTAssertEqual(backupContent, initialHosts)
    }

    func testUnblockCreatesBackupRemovesOnlyManagedBlockAndFlushesDNS() throws {
        let store = FileSystemHostsStore(hostsFileURL: hostsURL, backupDirectoryURL: backupDir)
        let executor = LocalHostsOperationExecutor(hostsStore: store, dnsFlusher: flusher)
        let blocker = try HostsBlocker(domains: ["instagram.com"], executor: executor)

        try blocker.block()
        flusher.reset()

        try blocker.unblock()

        let restoredHosts = try String(contentsOf: hostsURL, encoding: .utf8)
        XCTAssertEqual(restoredHosts, initialHosts)
        XCTAssertEqual(flusher.flushCount, 1)

        let backups = try FileManager.default.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: nil)
        XCTAssertEqual(backups.count, 2)
    }

    func testRepeatedBlockAndUnblockAreIdempotentWithoutRedundantWritesOrFlushes() throws {
        let store = FileSystemHostsStore(hostsFileURL: hostsURL, backupDirectoryURL: backupDir)
        let executor = LocalHostsOperationExecutor(hostsStore: store, dnsFlusher: flusher)
        let blocker = try HostsBlocker(domains: ["instagram.com"], executor: executor)

        try blocker.block()
        try blocker.block()
        XCTAssertEqual(flusher.flushCount, 1)

        let backupsAfterDoubleBlock = try FileManager.default.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: nil)
        XCTAssertEqual(backupsAfterDoubleBlock.count, 1)

        try blocker.unblock()
        try blocker.unblock()
        XCTAssertEqual(flusher.flushCount, 2)

        let backupsAfterDoubleUnblock = try FileManager.default.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: nil)
        XCTAssertEqual(backupsAfterDoubleUnblock.count, 2)
    }

    func testBackupFailureAbortsBeforeModifyingHostsOrFlushingDNS() throws {
        let spyStore = SpyHostsStore(content: initialHosts)
        spyStore.backupError = StubError.diskFull
        let executor = LocalHostsOperationExecutor(hostsStore: spyStore, dnsFlusher: flusher)
        let blocker = try HostsBlocker(domains: ["instagram.com"], executor: executor)

        XCTAssertThrowsError(try blocker.block()) { error in
            guard case BlockerError.backupFailed = error else {
                XCTFail("Expected backupFailed, got \(error)")
                return
            }
        }
        XCTAssertEqual(spyStore.writeCount, 0)
        XCTAssertEqual(spyStore.content, initialHosts)
        XCTAssertEqual(flusher.flushCount, 0)
    }

    func testDNSFlushFailurePropagatesAfterHostsEdit() throws {
        let spyStore = SpyHostsStore(content: initialHosts)
        flusher.flushError = StubError.dnsFailure
        let executor = LocalHostsOperationExecutor(hostsStore: spyStore, dnsFlusher: flusher)
        let blocker = try HostsBlocker(domains: ["instagram.com"], executor: executor)

        XCTAssertThrowsError(try blocker.block()) { error in
            guard case BlockerError.dnsFlushFailed = error else {
                XCTFail("Expected dnsFlushFailed, got \(error)")
                return
            }
        }
        XCTAssertEqual(spyStore.writeCount, 1)

        flusher.flushError = nil
        try blocker.block()
        XCTAssertEqual(spyStore.writeCount, 1)
        XCTAssertEqual(flusher.flushCount, 2)
    }

    func testIntegratesWithHabitTollEngineEndToEndOnTemporaryHostsFile() throws {
        let store = FileSystemHostsStore(hostsFileURL: hostsURL, backupDirectoryURL: backupDir)
        let executor = LocalHostsOperationExecutor(hostsStore: store, dnsFlusher: flusher)
        let blocker = try HostsBlocker(domains: ["instagram.com"], executor: executor)

        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let clock = FixedClock(now: Date(timeIntervalSince1970: 1_767_100_000))
        let stateStore = MemoryStateStore()
        let engine = HabitTollEngine(
            clock: clock,
            calendar: utcCalendar,
            store: stateStore,
            blocker: blocker
        )

        try engine.reconcile()
        XCTAssertTrue(try String(contentsOf: hostsURL, encoding: .utf8).contains("0.0.0.0 instagram.com"))

        try engine.setHabit(.coldShower, completed: true)
        try engine.setHabit(.gym, completed: true)
        try engine.setHabit(.studyOneHour, completed: true)
        XCTAssertEqual(try String(contentsOf: hostsURL, encoding: .utf8), initialHosts)

        clock.advance(by: 20 * 60)
        try engine.reconcile()
        XCTAssertTrue(try String(contentsOf: hostsURL, encoding: .utf8).contains("0.0.0.0 instagram.com"))
    }

    func testBlockAndUnblockPreservePermissionsAndExtendedAttributes() throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o640)],
            ofItemAtPath: hostsURL.path
        )
        let xattrName = "com.habittoll.test"
        let xattrValue = Data("keep-me".utf8)
        let setResult = xattrValue.withUnsafeBytes { buffer in
            setxattr(hostsURL.path, xattrName, buffer.baseAddress, buffer.count, 0, 0)
        }
        XCTAssertEqual(setResult, 0)

        let store = FileSystemHostsStore(hostsFileURL: hostsURL, backupDirectoryURL: backupDir)
        let executor = LocalHostsOperationExecutor(hostsStore: store, dnsFlusher: flusher)
        let blocker = try HostsBlocker(domains: ["instagram.com"], executor: executor)

        try blocker.block()
        try assertPermissions(0o640, andXattr: xattrName, equals: xattrValue, at: hostsURL)

        try blocker.unblock()
        try assertPermissions(0o640, andXattr: xattrName, equals: xattrValue, at: hostsURL)
    }

    func testConcurrentUpdatesSerializeWithoutLosingExternalEdits() throws {
        let targetURL = hostsURL!
        let backupsURL = backupDir!
        let iterations = 12
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "habittoll.concurrent.test", attributes: .concurrent)

        for index in 0..<iterations {
            group.enter()
            queue.async {
                defer { group.leave() }
                let workerStore = FileSystemHostsStore(
                    hostsFileURL: targetURL,
                    backupDirectoryURL: backupsURL
                )
                do {
                    _ = try workerStore.updateHosts { current in
                        current + "10.0.1.\(index)\tconcurrent-\(index).internal\n"
                    }
                } catch {
                    XCTFail("Concurrent update \(index) failed: \(error)")
                }
            }
        }
        group.wait()

        let finalHosts = try String(contentsOf: hostsURL, encoding: .utf8)
        for index in 0..<iterations {
            XCTAssertTrue(
                finalHosts.contains("10.0.1.\(index)\tconcurrent-\(index).internal"),
                "Missing concurrent edit \(index)"
            )
        }
    }

    private func assertPermissions(
        _ expectedPermissions: Int,
        andXattr name: String,
        equals expectedValue: Data,
        at url: URL
    ) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let permissions = try XCTUnwrap(attributes[.posixPermissions] as? NSNumber)
        XCTAssertEqual(permissions.intValue, expectedPermissions)

        let size = getxattr(url.path, name, nil, 0, 0, 0)
        XCTAssertEqual(size, expectedValue.count)
        var actual = Data(count: max(size, 0))
        if size > 0 {
            _ = actual.withUnsafeMutableBytes { buffer in
                getxattr(url.path, name, buffer.baseAddress, buffer.count, 0, 0)
            }
        }
        XCTAssertEqual(actual, expectedValue)
    }
}

private enum StubError: Error {
    case diskFull
    case dnsFailure
}

private final class SpyDNSFlusher: DNSFlushing {
    private(set) var flushCount = 0
    var flushError: Error?

    func flushDNSCache() throws {
        flushCount += 1
        if let flushError {
            throw flushError
        }
    }

    func reset() {
        flushCount = 0
    }
}

private final class SpyHostsStore: HostsFileAccessing {
    var content: String
    var backupError: Error?
    private(set) var writeCount = 0

    init(content: String) {
        self.content = content
    }

    @discardableResult
    func updateHosts(_ transform: (String) throws -> String) throws -> Bool {
        let updated = try transform(content)
        guard updated != content else {
            return false
        }
        if let backupError {
            throw BlockerError.backupFailed(underlying: backupError)
        }
        writeCount += 1
        content = updated
        return true
    }
}

private final class FixedClock: Clock {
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

private final class MemoryStateStore: StateStore {
    private var data: Data?

    func load() throws -> Data? {
        data
    }

    func save(_ data: Data) throws {
        self.data = data
    }
}
