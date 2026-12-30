import Blocker
import Core
import Darwin
import Foundation
import XCTest
@testable import HelperCore

final class UnixSocketHelperTests: XCTestCase {
    private var tempDir: URL!
    private var hostsURL: URL!
    private var backupDir: URL!
    private var socketPath: String!
    private var flusher: FakeDNSFlusher!

    private let initialHosts = "127.0.0.1\tlocalhost\n10.0.0.5\tcustom.internal\n"

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ht-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        hostsURL = tempDir.appendingPathComponent("hosts")
        backupDir = tempDir.appendingPathComponent("backups", isDirectory: true)
        socketPath = tempDir.appendingPathComponent("helper.sock").path
        try initialHosts.write(to: hostsURL, atomically: true, encoding: .utf8)
        flusher = FakeDNSFlusher()
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    func testAuthorizedClientBlocksAndUnblocksTemporaryHostsOverUnixSocket() throws {
        let store = FileSystemHostsStore(hostsFileURL: hostsURL, backupDirectoryURL: backupDir)
        let executor = LocalHostsOperationExecutor(hostsStore: store, dnsFlusher: flusher)
        let server = UnixSocketHelperServer(
            socketPath: socketPath,
            authorizer: AllowedUIDPeerAuthorizer(allowedUID: geteuid()),
            executor: executor
        )
        try server.start()
        defer { server.stop() }

        let client = UnixSocketHelperClient(socketPath: socketPath)
        let blocker = try HostsBlocker(domains: ["instagram.com", "www.instagram.com"], executor: client)

        try blocker.block()
        let blockedHosts = try String(contentsOf: hostsURL, encoding: .utf8)
        XCTAssertTrue(blockedHosts.contains("0.0.0.0 instagram.com"))
        XCTAssertTrue(blockedHosts.contains(":: www.instagram.com"))
        XCTAssertTrue(blockedHosts.contains("10.0.0.5\tcustom.internal"))
        XCTAssertEqual(flusher.flushCount, 1)

        try blocker.unblock()
        XCTAssertEqual(try String(contentsOf: hostsURL, encoding: .utf8), initialHosts)
        XCTAssertEqual(flusher.flushCount, 2)
    }

    func testUnauthorizedPeerIsRejectedWithoutTouchingHosts() throws {
        let store = FileSystemHostsStore(hostsFileURL: hostsURL, backupDirectoryURL: backupDir)
        let executor = LocalHostsOperationExecutor(hostsStore: store, dnsFlusher: flusher)
        let server = UnixSocketHelperServer(
            socketPath: socketPath,
            authorizer: DenyAllAuthorizer(),
            executor: executor
        )
        try server.start()
        defer { server.stop() }

        let client = UnixSocketHelperClient(socketPath: socketPath)
        XCTAssertThrowsError(try client.execute(.block(domains: ["instagram.com"]))) { error in
            guard case HelperTransportError.serverError(let code, _) = error else {
                XCTFail("Expected serverError(.unauthorized), got \(error)")
                return
            }
            XCTAssertEqual(code, .unauthorized)
        }

        XCTAssertEqual(try String(contentsOf: hostsURL, encoding: .utf8), initialHosts)
        XCTAssertEqual(flusher.flushCount, 0)
    }

    func testMalformedRawRequestReturnsInvalidRequestAndServerContinuesServing() throws {
        let store = FileSystemHostsStore(hostsFileURL: hostsURL, backupDirectoryURL: backupDir)
        let executor = LocalHostsOperationExecutor(hostsStore: store, dnsFlusher: flusher)
        let server = UnixSocketHelperServer(
            socketPath: socketPath,
            authorizer: AllowedUIDPeerAuthorizer(allowedUID: geteuid()),
            executor: executor
        )
        try server.start()
        defer { server.stop() }

        let badResponse = try sendRawPayload(
            Data(#"{"operation":{"action":"exec","command":"id"}}"#.utf8),
            to: socketPath
        )
        guard case .error(let code, _) = badResponse else {
            XCTFail("Expected error response, got \(badResponse)")
            return
        }
        XCTAssertEqual(code, .invalidRequest)

        let client = UnixSocketHelperClient(socketPath: socketPath)
        try client.execute(.block(domains: ["instagram.com"]))
        XCTAssertTrue(try String(contentsOf: hostsURL, encoding: .utf8).contains("0.0.0.0 instagram.com"))
    }

    func testServerRefusesToOverwriteExistingRegularFileAtSocketPath() throws {
        let existingFile = tempDir.appendingPathComponent("not-a-socket")
        try Data("precious".utf8).write(to: existingFile)

        let store = FileSystemHostsStore(hostsFileURL: hostsURL, backupDirectoryURL: backupDir)
        let executor = LocalHostsOperationExecutor(hostsStore: store, dnsFlusher: flusher)
        let server = UnixSocketHelperServer(
            socketPath: existingFile.path,
            authorizer: AllowedUIDPeerAuthorizer(allowedUID: geteuid()),
            executor: executor
        )

        XCTAssertThrowsError(try server.start())
        XCTAssertEqual(try Data(contentsOf: existingFile), Data("precious".utf8))
    }

    func testServerRejectsSymlinkAndOverlongSocketPath() throws {
        let targetFile = tempDir.appendingPathComponent("target")
        try Data("safe".utf8).write(to: targetFile)
        let symlinkURL = tempDir.appendingPathComponent("sym.sock")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: targetFile)

        let store = FileSystemHostsStore(hostsFileURL: hostsURL, backupDirectoryURL: backupDir)
        let executor = LocalHostsOperationExecutor(hostsStore: store, dnsFlusher: flusher)
        let symlinkServer = UnixSocketHelperServer(
            socketPath: symlinkURL.path,
            authorizer: AllowedUIDPeerAuthorizer(allowedUID: geteuid()),
            executor: executor
        )
        XCTAssertThrowsError(try symlinkServer.start())
        XCTAssertEqual(try Data(contentsOf: targetFile), Data("safe".utf8))

        let overlongPath = tempDir.path + "/" + String(repeating: "a", count: 120) + ".sock"
        let overlongServer = UnixSocketHelperServer(
            socketPath: overlongPath,
            authorizer: AllowedUIDPeerAuthorizer(allowedUID: geteuid()),
            executor: executor
        )
        XCTAssertThrowsError(try overlongServer.start()) { error in
            guard case HelperTransportError.invalidSocketPath = error else {
                XCTFail("Expected invalidSocketPath, got \(error)")
                return
            }
        }
    }

    func testSlowlorisClientTimesOutWithinCumulativeDeadlineAndServerStaysResponsive() throws {
        let store = FileSystemHostsStore(hostsFileURL: hostsURL, backupDirectoryURL: backupDir)
        let executor = HelperCoordinator(
            executor: LocalHostsOperationExecutor(hostsStore: store, dnsFlusher: flusher)
        )
        let server = UnixSocketHelperServer(
            socketPath: socketPath,
            authorizer: AllowedUIDPeerAuthorizer(allowedUID: geteuid()),
            executor: executor,
            ioTimeoutSeconds: 1
        )
        try server.start()
        defer { server.stop() }

        let slowDone = expectation(description: "slowloris disconnected")
        let targetSocketPath = socketPath!
        DispatchQueue.global().async {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            defer {
                if fd >= 0 { _ = close(fd) }
                slowDone.fulfill()
            }
            var noSigPipe: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let pathBytes = Array(targetSocketPath.utf8CString)
            withUnsafeMutableBytes(of: &addr.sun_path) { raw in
                for (i, byte) in pathBytes.enumerated() {
                    raw[i] = UInt8(bitPattern: byte)
                }
            }
            let connected = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard connected == 0 else { return }

            // Declare 30-byte frame, then trickle 1 byte every 250ms (would take 7.5s without cumulative deadline)
            var len = UInt32(30).bigEndian
            _ = withUnsafeBytes(of: &len) { Darwin.write(fd, $0.baseAddress!, 4) }
            var byte: UInt8 = 0x7B
            for _ in 0..<20 {
                usleep(250_000)
                let written = Darwin.write(fd, &byte, 1)
                if written <= 0 {
                    break
                }
            }
        }

        let start = Date()
        let client = UnixSocketHelperClient(socketPath: socketPath, ioTimeoutSeconds: 4)
        try client.execute(.block(domains: ["instagram.com"]))
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertLessThan(elapsed, 3.5, "Slowloris client held server beyond cumulative 1s deadline")
        XCTAssertTrue(try String(contentsOf: hostsURL, encoding: .utf8).contains("0.0.0.0 instagram.com"))
        wait(for: [slowDone], timeout: 5)
    }

    func testSlowClientDoesNotBlockConcurrentLegitimateClient() throws {
        let store = FileSystemHostsStore(hostsFileURL: hostsURL, backupDirectoryURL: backupDir)
        let executor = HelperCoordinator(
            executor: LocalHostsOperationExecutor(hostsStore: store, dnsFlusher: flusher)
        )
        let server = UnixSocketHelperServer(
            socketPath: socketPath,
            authorizer: AllowedUIDPeerAuthorizer(allowedUID: geteuid()),
            executor: executor,
            ioTimeoutSeconds: 3
        )
        try server.start()
        defer { server.stop() }

        let slowConnected = expectation(description: "slow client connected")
        let slowDone = expectation(description: "slow client finished")
        let targetSocketPath = socketPath!
        DispatchQueue.global().async {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            defer {
                if fd >= 0 { _ = close(fd) }
                slowDone.fulfill()
            }
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let pathBytes = Array(targetSocketPath.utf8CString)
            withUnsafeMutableBytes(of: &addr.sun_path) { raw in
                for (i, byte) in pathBytes.enumerated() {
                    raw[i] = UInt8(bitPattern: byte)
                }
            }
            let connected = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard connected == 0 else {
                slowConnected.fulfill()
                return
            }
            var len = UInt32(40).bigEndian
            _ = withUnsafeBytes(of: &len) { Darwin.write(fd, $0.baseAddress!, 4) }
            slowConnected.fulfill()
            usleep(1_500_000)
        }

        wait(for: [slowConnected], timeout: 2)
        let start = Date()
        let client = UnixSocketHelperClient(socketPath: socketPath, ioTimeoutSeconds: 3)
        try client.execute(.block(domains: ["instagram.com"]))
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertLessThan(elapsed, 0.75, "Slow client blocked legitimate client from proceeding concurrently")
        XCTAssertTrue(try String(contentsOf: hostsURL, encoding: .utf8).contains("0.0.0.0 instagram.com"))
        wait(for: [slowDone], timeout: 5)
    }

    private func sendRawPayload(_ payload: Data, to path: String) throws -> HelperResponse {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { _ = close(fd) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8CString)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, byte) in pathBytes.enumerated() {
                raw[i] = UInt8(bitPattern: byte)
            }
        }
        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(connectResult, 0)

        var len = UInt32(payload.count).bigEndian
        var frame = Data(bytes: &len, count: 4)
        frame.append(payload)
        frame.withUnsafeBytes { raw in
            _ = Darwin.write(fd, raw.baseAddress!, raw.count)
        }

        var responseData = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n <= 0 { break }
            responseData.append(buffer, count: n)
        }
        return try HelperFrameCodec().decode(HelperResponse.self, from: responseData)
    }
}

private struct DenyAllAuthorizer: PeerAuthorizing {
    func isAuthorized(_ credentials: PeerCredentials) -> Bool {
        false
    }
}

private final class FakeDNSFlusher: DNSFlushing {
    private(set) var flushCount = 0

    func flushDNSCache() throws {
        flushCount += 1
    }
}
