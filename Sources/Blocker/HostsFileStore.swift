import Core
import Darwin
import Foundation

public protocol HostsFileAccessing {
    @discardableResult
    func updateHosts(_ transform: (String) throws -> String) throws -> Bool
}

public final class FileSystemHostsStore: HostsFileAccessing {
    private enum StoreError: Error {
        case invalidUTF8
        case posix(operation: String, code: Int32)
    }

    public let hostsFileURL: URL
    public let backupDirectoryURL: URL
    public let lockFileURL: URL

    private let clock: Clock
    private let fileManager: FileManager

    public init(
        hostsFileURL: URL,
        backupDirectoryURL: URL,
        lockFileURL: URL? = nil,
        clock: Clock = SystemClock(),
        fileManager: FileManager = .default
    ) {
        self.hostsFileURL = hostsFileURL
        self.backupDirectoryURL = backupDirectoryURL
        self.lockFileURL = lockFileURL ?? hostsFileURL
            .deletingLastPathComponent()
            .appendingPathComponent(".\(hostsFileURL.lastPathComponent).habittoll.lock")
        self.clock = clock
        self.fileManager = fileManager
    }

    @discardableResult
    public func updateHosts(_ transform: (String) throws -> String) throws -> Bool {
        try withExclusiveLock {
            let originalData = try readRawHosts()
            guard let current = String(data: originalData, encoding: .utf8) else {
                throw BlockerError.hostsReadFailed(underlying: StoreError.invalidUTF8)
            }

            let updated = try transform(current)
            guard updated != current else {
                return false
            }

            _ = try writeBackup(originalData)
            try writeAtomicallyPreservingMetadata(Data(updated.utf8))
            return true
        }
    }

    private func withExclusiveLock<T>(_ body: () throws -> T) throws -> T {
        let lockDir = lockFileURL.deletingLastPathComponent()
        do {
            try fileManager.createDirectory(at: lockDir, withIntermediateDirectories: true)
        } catch {
            throw BlockerError.hostsWriteFailed(underlying: error)
        }

        let fd = open(lockFileURL.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else {
            throw BlockerError.hostsWriteFailed(
                underlying: StoreError.posix(operation: "open(lock)", code: errno)
            )
        }
        defer {
            _ = flock(fd, LOCK_UN)
            _ = close(fd)
        }

        while flock(fd, LOCK_EX) != 0 {
            if errno == EINTR {
                continue
            }
            throw BlockerError.hostsWriteFailed(
                underlying: StoreError.posix(operation: "flock", code: errno)
            )
        }

        return try body()
    }

    private func readRawHosts() throws -> Data {
        do {
            return try Data(contentsOf: hostsFileURL)
        } catch {
            throw BlockerError.hostsReadFailed(underlying: error)
        }
    }

    private func writeBackup(_ originalData: Data) throws -> URL {
        do {
            try fileManager.createDirectory(
                at: backupDirectoryURL,
                withIntermediateDirectories: true
            )
            let timestamp = Int64(clock.now().timeIntervalSince1970 * 1_000)
            let uniqueSuffix = UUID().uuidString.prefix(8)
            let backupURL = backupDirectoryURL
                .appendingPathComponent("hosts-backup-\(timestamp)-\(uniqueSuffix).bak")
            try originalData.write(to: backupURL, options: .atomic)
            return backupURL
        } catch {
            throw BlockerError.backupFailed(underlying: error)
        }
    }

    private func writeAtomicallyPreservingMetadata(_ data: Data) throws {
        let tempURL = hostsFileURL
            .deletingLastPathComponent()
            .appendingPathComponent(".habittoll-hosts-tmp-\(UUID().uuidString)")

        let fd = open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else {
            throw BlockerError.hostsWriteFailed(
                underlying: StoreError.posix(operation: "open(temp)", code: errno)
            )
        }

        var renamed = false
        defer {
            if !renamed {
                _ = unlink(tempURL.path)
            }
        }

        do {
            try writeAll(data, to: fd)
            if fsync(fd) != 0 {
                let code = errno
                _ = close(fd)
                throw StoreError.posix(operation: "fsync", code: code)
            }
            if close(fd) != 0 {
                throw StoreError.posix(operation: "close", code: errno)
            }

            if copyfile(hostsFileURL.path, tempURL.path, nil, copyfile_flags_t(COPYFILE_METADATA)) != 0 {
                throw StoreError.posix(operation: "copyfile(metadata)", code: errno)
            }

            if utimensat(AT_FDCWD, tempURL.path, nil, 0) != 0 {
                throw StoreError.posix(operation: "utimensat", code: errno)
            }

            if rename(tempURL.path, hostsFileURL.path) != 0 {
                throw StoreError.posix(operation: "rename", code: errno)
            }
            renamed = true
        } catch let error as BlockerError {
            throw error
        } catch {
            throw BlockerError.hostsWriteFailed(underlying: error)
        }
    }

    private func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else {
                return
            }
            var offset = 0
            while offset < rawBuffer.count {
                let written = Darwin.write(fd, baseAddress.advanced(by: offset), rawBuffer.count - offset)
                if written < 0 {
                    if errno == EINTR {
                        continue
                    }
                    let code = errno
                    _ = close(fd)
                    throw StoreError.posix(operation: "write", code: code)
                }
                if written == 0 {
                    _ = close(fd)
                    throw StoreError.posix(operation: "write", code: EIO)
                }
                offset += written
            }
        }
    }
}
