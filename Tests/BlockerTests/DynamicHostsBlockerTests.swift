import Core
import Foundation
import XCTest
@testable import Blocker

final class DynamicHostsBlockerTests: XCTestCase {
    private var tempDir: URL!
    private var hostsURL: URL!
    private var backupDir: URL!
    private var flusher: DynamicSpyFlusher!

    private let initialHosts = "127.0.0.1\tlocalhost\n10.0.0.9\tdev.internal\n"

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ht-dyn-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        hostsURL = tempDir.appendingPathComponent("hosts")
        backupDir = tempDir.appendingPathComponent("backups", isDirectory: true)
        try initialHosts.write(to: hostsURL, atomically: true, encoding: .utf8)
        flusher = DynamicSpyFlusher()
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    func testExpandsKnownPresetsAndCustomRootHosts() throws {
        let expander = DomainExpander()

        let youtube = try expander.expandRootHost("YouTube.com")
        XCTAssertTrue(youtube.contains("youtube.com"))
        XCTAssertTrue(youtube.contains("www.youtube.com"))
        XCTAssertTrue(youtube.contains("m.youtube.com"))
        XCTAssertTrue(youtube.contains("youtu.be"))

        let custom = try expander.expandRootHost("news.ycombinator.com")
        XCTAssertTrue(custom.contains("news.ycombinator.com"))
        XCTAssertTrue(custom.contains("www.news.ycombinator.com"))
        XCTAssertTrue(custom.contains("m.news.ycombinator.com"))
    }

    func testDynamicBlockerIntegratesWithTollEngineAcrossMultipleRewards() throws {
        let hostsStore = FileSystemHostsStore(hostsFileURL: hostsURL, backupDirectoryURL: backupDir)
        let executor = LocalHostsOperationExecutor(hostsStore: hostsStore, dnsFlusher: flusher)
        let blocker = DynamicHostsBlocker(executor: executor)

        var iso = Calendar(identifier: .iso8601)
        iso.timeZone = TimeZone(secondsFromGMT: 0)!
        let clock = DynamicFakeClock(now: Date(timeIntervalSince1970: 1_767_600_000))
        let stateStore = DynamicMemoryStateStore()
        let engine = TollEngine(
            clock: clock,
            calendar: iso,
            store: stateStore,
            hostBlocker: blocker
        )

        let study = HabitItem(title: "Estudiar")
        let gym = HabitItem(title: "Gimnasio")
        try engine.addHabit(study)
        try engine.addHabit(gym)

        let end = clock.now().addingTimeInterval(30 * 24 * 3600)
        let instagram = Reward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .timed(duration: 20 * 60),
            commitment: Commitment(startedAt: clock.now(), endsAt: end)
        )
        let youtube = Reward(
            title: "YouTube",
            hosts: ["youtube.com"],
            condition: .daily(requiredHabitIDs: [gym.id]),
            grant: .restOfDay,
            commitment: Commitment(startedAt: clock.now(), endsAt: end)
        )
        try engine.addReward(instagram)
        try engine.addReward(youtube)

        let bothBlocked = try String(contentsOf: hostsURL, encoding: .utf8)
        XCTAssertTrue(bothBlocked.contains("0.0.0.0 instagram.com"))
        XCTAssertTrue(bothBlocked.contains("0.0.0.0 youtube.com"))
        XCTAssertTrue(bothBlocked.contains("0.0.0.0 youtu.be"))

        // Complete study & unlock Instagram only -> YouTube remains blocked
        _ = try engine.setHabitCompleted(study.id, completed: true)
        _ = try engine.unlockReward(id: instagram.id)
        let onlyYouTube = try String(contentsOf: hostsURL, encoding: .utf8)
        XCTAssertFalse(onlyYouTube.contains("instagram.com"))
        XCTAssertTrue(onlyYouTube.contains("0.0.0.0 youtube.com"))

        // Complete gym & unlock YouTube too -> hosts cleanly restored to external content
        _ = try engine.setHabitCompleted(gym.id, completed: true)
        _ = try engine.unlockReward(id: youtube.id)
        XCTAssertEqual(try String(contentsOf: hostsURL, encoding: .utf8), initialHosts)

        // 20 minutes later -> Instagram re-blocks while YouTube stays unlocked
        clock.advance(by: 20 * 60)
        _ = try engine.reconcile()
        let onlyInstagram = try String(contentsOf: hostsURL, encoding: .utf8)
        XCTAssertTrue(onlyInstagram.contains("0.0.0.0 instagram.com"))
        XCTAssertFalse(onlyInstagram.contains("youtube.com"))
    }

    func testDynamicBlockerAppliesUnionOfAllRootHostsInOneOperationPreservingExternalLines() throws {
        let hostsStore = FileSystemHostsStore(hostsFileURL: hostsURL, backupDirectoryURL: backupDir)
        let localExecutor = LocalHostsOperationExecutor(hostsStore: hostsStore, dnsFlusher: flusher)
        let recorder = DynamicRecordingExecutor(wrapping: localExecutor)
        let blocker = DynamicHostsBlocker(executor: recorder)

        let roots: Set<String> = ["instagram.com", "youtube.com"]
        let expectedUnion = try DomainExpander().expandRootHosts(roots)
        try blocker.applyBlockedHosts(roots)

        XCTAssertEqual(recorder.operations.count, 1)
        guard case .block(let domains) = recorder.operations.first else {
            XCTFail("Expected a single block operation")
            return
        }
        XCTAssertEqual(domains, expectedUnion)

        let content = try String(contentsOf: hostsURL, encoding: .utf8)
        XCTAssertTrue(content.hasPrefix(initialHosts))
        XCTAssertEqual(content.components(separatedBy: HostsFileEditor.startMarker).count - 1, 1)
        XCTAssertEqual(content.components(separatedBy: HostsFileEditor.endMarker).count - 1, 1)
        for domain in expectedUnion {
            XCTAssertTrue(content.contains("0.0.0.0 \(domain)"))
            XCTAssertTrue(content.contains(":: \(domain)"))
        }
        XCTAssertEqual(try HostsFileEditor().removingBlock(from: content), initialHosts)
    }
}

private final class DynamicSpyFlusher: DNSFlushing {
    private(set) var count = 0
    func flushDNSCache() throws { count += 1 }
}

private final class DynamicFakeClock: Clock {
    private var current: Date
    init(now: Date) { self.current = now }
    func now() -> Date { current }
    func advance(by interval: TimeInterval) { current = current.addingTimeInterval(interval) }
}

private final class DynamicMemoryStateStore: StateStore {
    private var data: Data?
    func load() throws -> Data? { data }
    func save(_ data: Data) throws { self.data = data }
}

private final class DynamicRecordingExecutor: HelperOperationExecuting {
    private let wrapped: HelperOperationExecuting
    private(set) var operations: [HelperOperation] = []

    init(wrapping wrapped: HelperOperationExecuting) {
        self.wrapped = wrapped
    }

    func execute(_ operation: HelperOperation) throws {
        operations.append(operation)
        try wrapped.execute(operation)
    }
}
