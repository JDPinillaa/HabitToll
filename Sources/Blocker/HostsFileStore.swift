import Core
import Foundation

public protocol HostsFileAccessing {
    func readHosts() throws -> String
    @discardableResult
    func backupHosts() throws -> URL
    func writeHosts(_ content: String) throws
}

public final class FileSystemHostsStore: HostsFileAccessing {
    public let hostsFileURL: URL
    public let backupDirectoryURL: URL

    private let clock: Clock
    private let fileManager: FileManager

    public init(
        hostsFileURL: URL,
        backupDirectoryURL: URL,
        clock: Clock = SystemClock(),
        fileManager: FileManager = .default
    ) {
        self.hostsFileURL = hostsFileURL
        self.backupDirectoryURL = backupDirectoryURL
        self.clock = clock
        self.fileManager = fileManager
    }

    public func readHosts() throws -> String {
        do {
            return try String(contentsOf: hostsFileURL, encoding: .utf8)
        } catch {
            throw BlockerError.hostsReadFailed(underlying: error)
        }
    }

    @discardableResult
    public func backupHosts() throws -> URL {
        do {
            try fileManager.createDirectory(
                at: backupDirectoryURL,
                withIntermediateDirectories: true
            )
            let timestamp = Int64(clock.now().timeIntervalSince1970 * 1_000)
            let uniqueSuffix = UUID().uuidString.prefix(8)
            let backupURL = backupDirectoryURL
                .appendingPathComponent("hosts-backup-\(timestamp)-\(uniqueSuffix).bak")
            let currentData = try Data(contentsOf: hostsFileURL)
            try currentData.write(to: backupURL, options: .atomic)
            return backupURL
        } catch {
            throw BlockerError.backupFailed(underlying: error)
        }
    }

    public func writeHosts(_ content: String) throws {
        do {
            let existingPermissions = (try? fileManager.attributesOfItem(atPath: hostsFileURL.path)[.posixPermissions] as? NSNumber)
                ?? NSNumber(value: 0o644)
            let data = Data(content.utf8)
            try data.write(to: hostsFileURL, options: .atomic)
            try? fileManager.setAttributes(
                [.posixPermissions: existingPermissions],
                ofItemAtPath: hostsFileURL.path
            )
        } catch {
            throw BlockerError.hostsWriteFailed(underlying: error)
        }
    }
}
