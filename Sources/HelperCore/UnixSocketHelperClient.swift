import Blocker
import Darwin
import Foundation

public final class UnixSocketHelperClient: HelperOperationExecuting {
    public let socketPath: String
    private let ioTimeoutSeconds: Int
    private let codec: HelperFrameCodec

    public init(
        socketPath: String,
        ioTimeoutSeconds: Int = 5,
        codec: HelperFrameCodec = HelperFrameCodec()
    ) {
        self.socketPath = socketPath
        self.ioTimeoutSeconds = ioTimeoutSeconds
        self.codec = codec
    }

    public func execute(_ operation: HelperOperation) throws {
        let framedRequest = try codec.encode(HelperRequest(operation: operation))
        var address = try UnixSocketIO.makeAddress(for: socketPath)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw HelperTransportError.socketFailed(operation: "socket", code: errno)
        }
        defer { _ = close(fd) }

        try UnixSocketIO.configureSocket(fd, timeoutSeconds: ioTimeoutSeconds)

        let connectResult = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else {
            throw HelperTransportError.socketFailed(operation: "connect", code: errno)
        }

        try UnixSocketIO.writeAll(to: fd, data: framedRequest, timeoutSeconds: ioTimeoutSeconds)
        let framedResponse = try UnixSocketIO.readFrame(from: fd, timeoutSeconds: ioTimeoutSeconds)
        let response = try codec.decode(HelperResponse.self, from: framedResponse)

        switch response {
        case .ok:
            return
        case let .error(code, message):
            throw HelperTransportError.serverError(code: code, message: message)
        }
    }
}
