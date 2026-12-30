import Blocker
import Core
import Darwin
import Foundation

public struct CommittedHostRecord: Codable, Equatable, Hashable, Sendable {
    public var host: String
    /// Commitment end timestamp for v2 rewards, or `nil` for legacy v1 state.
    public var commitmentEndsAt: Date?

    public init(host: String, commitmentEndsAt: Date?) {
        self.host = host
        self.commitmentEndsAt = commitmentEndsAt
    }

    public func isActive(at date: Date) -> Bool {
        guard let commitmentEndsAt else {
            return true
        }
        return date < commitmentEndsAt
    }
}

public struct CommittedHostsSnapshot: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var records: [CommittedHostRecord]

    public init(schemaVersion: Int = 1, records: [CommittedHostRecord]) {
        self.schemaVersion = schemaVersion
        self.records = records
    }
}

public protocol CommittedHostsLedger: Sendable {
    /// Returns `nil` when no ledger file exists on disk yet.
    /// Throws if an existing ledger is unreadable, non-regular, oversized, or corrupted.
    func load() throws -> CommittedHostsSnapshot?
    func save(_ snapshot: CommittedHostsSnapshot) throws
}

public final class FileCommittedHostsLedger: CommittedHostsLedger {
    public enum LedgerError: Error {
        case nonRegularFile
        case fileTooLarge(Int)
        case posix(operation: String, code: Int32)
    }

    public static let maxLedgerBytes = 65_536

    public let fileURL: URL
    private let maxBytes: Int

    public init(fileURL: URL, maxBytes: Int = FileCommittedHostsLedger.maxLedgerBytes) {
        self.fileURL = fileURL
        self.maxBytes = maxBytes
    }

    public func load() throws -> CommittedHostsSnapshot? {
        let fd = open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 {
            let code = errno
            if code == ENOENT {
                return nil
            }
            if code == ELOOP {
                throw LedgerError.nonRegularFile
            }
            throw LedgerError.posix(operation: "open", code: code)
        }
        defer { _ = close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else {
            throw LedgerError.posix(operation: "fstat", code: errno)
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw LedgerError.nonRegularFile
        }
        guard st.st_size <= Int64(maxBytes) else {
            throw LedgerError.fileTooLarge(Int(min(st.st_size, Int64(Int.max))))
        }

        var result = Data()
        result.reserveCapacity(Int(max(st.st_size, 0)))
        var buffer = [UInt8](repeating: 0, count: 4096)

        while true {
            let bytesRead = Darwin.read(fd, &buffer, buffer.count)
            if bytesRead < 0 {
                if errno == EINTR {
                    continue
                }
                throw LedgerError.posix(operation: "read", code: errno)
            }
            if bytesRead == 0 {
                break
            }
            if result.count + bytesRead > maxBytes {
                throw LedgerError.fileTooLarge(result.count + bytesRead)
            }
            result.append(buffer, count: bytesRead)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(CommittedHostsSnapshot.self, from: result)
    }

    public func save(_ snapshot: CommittedHostsSnapshot) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(snapshot)
        guard data.count <= maxBytes else {
            throw LedgerError.fileTooLarge(data.count)
        }

        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let tempURL = directory.appendingPathComponent(".committed-hosts.\(UUID().uuidString).tmp")
        let fd = open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if fd < 0 {
            throw LedgerError.posix(operation: "open-temp", code: errno)
        }

        var tempMoved = false
        var fdOpen = true
        defer {
            if fdOpen {
                _ = close(fd)
            }
            if !tempMoved {
                _ = unlink(tempURL.path)
            }
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let count = Darwin.write(fd, base.advanced(by: written), rawBuffer.count - written)
                if count < 0 {
                    if errno == EINTR {
                        continue
                    }
                    throw LedgerError.posix(operation: "write", code: errno)
                }
                written += count
            }
        }
        guard fsync(fd) == 0 else {
            throw LedgerError.posix(operation: "fsync", code: errno)
        }
        fdOpen = false
        guard close(fd) == 0 else {
            throw LedgerError.posix(operation: "close", code: errno)
        }

        guard rename(tempURL.path, fileURL.path) == 0 else {
            throw LedgerError.posix(operation: "rename", code: errno)
        }
        tempMoved = true

        let dirFD = open(directory.path, O_RDONLY | O_CLOEXEC)
        if dirFD >= 0 {
            _ = fsync(dirFD)
            _ = close(dirFD)
        }
    }
}

enum CommittedHostsLedgerMerger {
    /// Tolerance for ISO-8601 sub-second rounding in `TollStateCodec` when comparing commitment end times.
    private static let roundingTolerance: TimeInterval = 1.0

    struct MergeResult {
        let records: [CommittedHostRecord]
        /// Hosts still actively committed in the durable ledger that are missing from or shortened in `state.json`.
        let tamperedHosts: Set<String>
    }

    static func mergeV2(
        rewards: [Reward],
        existingSnapshot: CommittedHostsSnapshot?,
        validator: DomainValidator,
        at now: Date
    ) -> MergeResult {
        var maxEndByHost: [String: Date] = [:]
        var currentEndByHost: [String: Date] = [:]

        for reward in rewards {
            for rawHost in reward.hosts {
                guard let host = try? validator.validate(rawHost) else {
                    continue
                }
                if let existing = currentEndByHost[host] {
                    currentEndByHost[host] = max(existing, reward.commitment.endsAt)
                } else {
                    currentEndByHost[host] = reward.commitment.endsAt
                }
                if reward.commitment.isActive(at: now) {
                    if let existing = maxEndByHost[host] {
                        maxEndByHost[host] = max(existing, reward.commitment.endsAt)
                    } else {
                        maxEndByHost[host] = reward.commitment.endsAt
                    }
                }
            }
        }

        var tamperedHosts = Set<String>()
        if let existingSnapshot {
            for record in existingSnapshot.records {
                // Legacy v1 records (commitmentEndsAt == nil) are replaced when v2 state is active.
                guard let ledgerEndsAt = record.commitmentEndsAt, record.isActive(at: now) else {
                    continue
                }
                guard let host = try? validator.validate(record.host) else {
                    continue
                }
                if let stateEndsAt = currentEndByHost[host] {
                    if stateEndsAt.addingTimeInterval(roundingTolerance) < ledgerEndsAt {
                        tamperedHosts.insert(host)
                    }
                    maxEndByHost[host] = max(maxEndByHost[host] ?? ledgerEndsAt, ledgerEndsAt)
                } else {
                    tamperedHosts.insert(host)
                    maxEndByHost[host] = ledgerEndsAt
                }
            }
        }

        let mergedRecords = maxEndByHost
            .keys
            .sorted()
            .compactMap { host -> CommittedHostRecord? in
                guard let endsAt = maxEndByHost[host], now < endsAt else {
                    return nil
                }
                return CommittedHostRecord(host: host, commitmentEndsAt: endsAt)
            }

        return MergeResult(records: mergedRecords, tamperedHosts: tamperedHosts)
    }
}
