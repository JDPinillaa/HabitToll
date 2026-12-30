import Blocker
import Darwin
import Foundation

public enum HelperErrorCode: String, Codable, Equatable, Sendable {
    case unauthorized
    case invalidRequest
    case invalidDomain
    case malformedHosts
    case operationFailed
}

public struct HelperRequest: Codable, Equatable, Sendable {
    public let operation: HelperOperation

    public init(operation: HelperOperation) {
        self.operation = operation
    }
}

public enum HelperResponse: Equatable, Sendable {
    case ok
    case error(code: HelperErrorCode, message: String)
}

extension HelperResponse: Codable {
    private enum CodingKeys: String, CodingKey {
        case status
        case code
        case message
    }

    private static let okStatus = "ok"
    private static let errorStatus = "error"

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let status = try container.decode(String.self, forKey: .status)
        switch status {
        case Self.okStatus:
            self = .ok
        case Self.errorStatus:
            let code = try container.decode(HelperErrorCode.self, forKey: .code)
            let message = try container.decode(String.self, forKey: .message)
            self = .error(code: code, message: message)
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .status,
                in: container,
                debugDescription: "Unknown helper response status: \(status)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .ok:
            try container.encode(Self.okStatus, forKey: .status)
        case let .error(code, message):
            try container.encode(Self.errorStatus, forKey: .status)
            try container.encode(code, forKey: .code)
            try container.encode(message, forKey: .message)
        }
    }
}

public enum HelperTransportError: Error {
    case invalidSocketPath(String)
    case frameTooLarge(Int)
    case truncatedFrame
    case invalidPayload(underlying: Error)
    case socketFailed(operation: String, code: Int32)
    case serverError(code: HelperErrorCode, message: String)
}

public struct HelperFrameCodec: Sendable {
    public static let maxFrameBytes = 65_536

    public init() {}

    public func encode<T: Encodable>(_ value: T) throws -> Data {
        let payload = try JSONEncoder().encode(value)
        guard !payload.isEmpty, payload.count <= Self.maxFrameBytes else {
            throw HelperTransportError.frameTooLarge(payload.count)
        }

        var bigEndianLength = UInt32(payload.count).bigEndian
        var framed = Data(capacity: 4 + payload.count)
        withUnsafeBytes(of: &bigEndianLength) { bytes in
            framed.append(contentsOf: bytes)
        }
        framed.append(payload)
        return framed
    }

    public func decode<T: Decodable>(_ type: T.Type, from framedData: Data) throws -> T {
        guard framedData.count >= 4 else {
            throw HelperTransportError.truncatedFrame
        }

        let declaredLength = framedData.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let payloadLength = Int(declaredLength)
        guard payloadLength > 0 else {
            throw HelperTransportError.truncatedFrame
        }
        guard payloadLength <= Self.maxFrameBytes else {
            throw HelperTransportError.frameTooLarge(payloadLength)
        }
        guard framedData.count == 4 + payloadLength else {
            throw HelperTransportError.truncatedFrame
        }

        let payload = framedData.dropFirst(4)
        do {
            return try JSONDecoder().decode(type, from: payload)
        } catch {
            throw HelperTransportError.invalidPayload(underlying: error)
        }
    }
}

enum UnixSocketIO {
    static func makeAddress(for path: String) throws -> sockaddr_un {
        guard !path.isEmpty else {
            throw HelperTransportError.invalidSocketPath(path)
        }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let utf8Path = Array(path.utf8CString)
        let maxPathSize = MemoryLayout.size(ofValue: address.sun_path)
        guard utf8Path.count <= maxPathSize else {
            throw HelperTransportError.invalidSocketPath(path)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in utf8Path.enumerated() {
                raw[index] = UInt8(bitPattern: byte)
            }
        }
        return address
    }

    static func configureSocket(_ fd: Int32, timeoutSeconds: Int) throws {
        if fcntl(fd, F_SETFD, FD_CLOEXEC) != 0 {
            throw HelperTransportError.socketFailed(operation: "fcntl(FD_CLOEXEC)", code: errno)
        }

        var noSigPipe: Int32 = 1
        if setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size)) != 0 {
            throw HelperTransportError.socketFailed(operation: "setsockopt(SO_NOSIGPIPE)", code: errno)
        }

        var timeout = timeval(tv_sec: max(timeoutSeconds, 1), tv_usec: 0)
        if setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) != 0 {
            throw HelperTransportError.socketFailed(operation: "setsockopt(SO_RCVTIMEO)", code: errno)
        }
        if setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) != 0 {
            throw HelperTransportError.socketFailed(operation: "setsockopt(SO_SNDTIMEO)", code: errno)
        }
    }

    static func deadlineNanos(timeoutSeconds: Int) -> UInt64 {
        let clamped = UInt64(max(timeoutSeconds, 1))
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        return now &+ (clamped &* 1_000_000_000)
    }

    static func readFrame(
        from fd: Int32,
        maxBytes: Int = HelperFrameCodec.maxFrameBytes,
        timeoutSeconds: Int = 5
    ) throws -> Data {
        let deadline = deadlineNanos(timeoutSeconds: timeoutSeconds)
        let header = try readExact(from: fd, count: 4, deadlineNanos: deadline)
        let declaredLength = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let payloadLength = Int(declaredLength)
        guard payloadLength > 0 else {
            throw HelperTransportError.truncatedFrame
        }
        guard payloadLength <= maxBytes else {
            throw HelperTransportError.frameTooLarge(payloadLength)
        }
        let payload = try readExact(from: fd, count: payloadLength, deadlineNanos: deadline)
        var framed = Data(capacity: 4 + payloadLength)
        framed.append(header)
        framed.append(payload)
        return framed
    }

    static func readExact(from fd: Int32, count: Int, deadlineNanos: UInt64) throws -> Data {
        var result = Data(count: count)
        var received = 0
        try result.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            while received < count {
                try waitUntilReady(fd: fd, events: Int16(POLLIN), deadlineNanos: deadlineNanos)
                let n = Darwin.read(fd, baseAddress.advanced(by: received), count - received)
                if n < 0 {
                    if errno == EINTR {
                        continue
                    }
                    throw HelperTransportError.socketFailed(operation: "read", code: errno)
                }
                if n == 0 {
                    throw HelperTransportError.truncatedFrame
                }
                received += n
            }
        }
        return result
    }

    static func writeAll(to fd: Int32, data: Data, timeoutSeconds: Int = 5) throws {
        let deadline = deadlineNanos(timeoutSeconds: timeoutSeconds)
        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < rawBuffer.count {
                try waitUntilReady(fd: fd, events: Int16(POLLOUT), deadlineNanos: deadline)
                let written = Darwin.write(fd, baseAddress.advanced(by: offset), rawBuffer.count - offset)
                if written < 0 {
                    if errno == EINTR {
                        continue
                    }
                    throw HelperTransportError.socketFailed(operation: "write", code: errno)
                }
                if written == 0 {
                    throw HelperTransportError.socketFailed(operation: "write", code: EIO)
                }
                offset += written
            }
        }
    }

    private static func waitUntilReady(fd: Int32, events: Int16, deadlineNanos: UInt64) throws {
        while true {
            let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            guard now < deadlineNanos else {
                throw HelperTransportError.socketFailed(operation: "timeout", code: ETIMEDOUT)
            }
            let remainingNanos = deadlineNanos - now
            let remainingMillis = max(Int64(remainingNanos / 1_000_000), 1)
            let pollTimeout = Int32(min(remainingMillis, Int64(Int32.max)))

            var pfd = pollfd(fd: fd, events: events, revents: 0)
            let ready = Darwin.poll(&pfd, 1, pollTimeout)
            if ready < 0 {
                if errno == EINTR {
                    continue
                }
                throw HelperTransportError.socketFailed(operation: "poll", code: errno)
            }
            if ready == 0 {
                throw HelperTransportError.socketFailed(operation: "timeout", code: ETIMEDOUT)
            }
            return
        }
    }
}
