import Core
import Darwin
import Foundation

public final class FileStateStore: StateStore {
    public enum StoreError: Error {
        case nonRegularFile
        case fileTooLarge(Int)
        case posix(operation: String, code: Int32)
    }

    public static let maxStateBytes = 65_536

    public let fileURL: URL
    private let fileManager: FileManager
    private let maxBytes: Int

    public init(
        fileURL: URL,
        maxBytes: Int = FileStateStore.maxStateBytes,
        fileManager: FileManager = .default
    ) {
        self.fileURL = fileURL
        self.maxBytes = maxBytes
        self.fileManager = fileManager
    }

    public func load() throws -> Data? {
        let fd = open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 {
            let code = errno
            if code == ENOENT {
                return nil
            }
            if code == ELOOP {
                throw StoreError.nonRegularFile
            }
            throw StoreError.posix(operation: "open", code: code)
        }
        defer { _ = close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else {
            throw StoreError.posix(operation: "fstat", code: errno)
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw StoreError.nonRegularFile
        }
        guard st.st_size <= Int64(maxBytes) else {
            throw StoreError.fileTooLarge(Int(min(st.st_size, Int64(Int.max))))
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
                throw StoreError.posix(operation: "read", code: errno)
            }
            if bytesRead == 0 {
                break
            }
            if result.count + bytesRead > maxBytes {
                throw StoreError.fileTooLarge(result.count + bytesRead)
            }
            result.append(buffer, count: bytesRead)
        }

        return result
    }

    public func save(_ data: Data) throws {
        guard data.count <= maxBytes else {
            throw StoreError.fileTooLarge(data.count)
        }
        let directory = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }
}
