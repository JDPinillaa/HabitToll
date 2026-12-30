import Blocker
import Darwin
import Foundation

public final class UnixSocketHelperServer: @unchecked Sendable {
    public let socketPath: String

    private let authorizer: PeerAuthorizing
    private let executor: HelperOperationExecuting
    private let socketMode: mode_t
    private let socketOwnerGroup: gid_t?
    private let ioTimeoutSeconds: Int
    private let codec: HelperFrameCodec
    private let stateLock = NSLock()
    private let acceptQueue: DispatchQueue
    private let clientQueue: DispatchQueue
    private let acceptGroup = DispatchGroup()
    private let clientGroup = DispatchGroup()
    private let clientSemaphore: DispatchSemaphore

    private var serverFD: Int32 = -1
    private var wakeupReadFD: Int32 = -1
    private var wakeupWriteFD: Int32 = -1
    private var isRunning = false

    public init(
        socketPath: String,
        authorizer: PeerAuthorizing,
        executor: HelperOperationExecuting,
        socketMode: mode_t = 0o600,
        socketOwnerGroup: gid_t? = nil,
        ioTimeoutSeconds: Int = 5,
        maxConcurrentClients: Int = 4,
        codec: HelperFrameCodec = HelperFrameCodec()
    ) {
        self.socketPath = socketPath
        self.authorizer = authorizer
        self.executor = executor
        self.socketMode = socketMode
        self.socketOwnerGroup = socketOwnerGroup
        self.ioTimeoutSeconds = ioTimeoutSeconds
        self.codec = codec
        self.acceptQueue = DispatchQueue(label: "com.habittoll.helper.socket-accept")
        self.clientQueue = DispatchQueue(
            label: "com.habittoll.helper.socket-clients",
            attributes: .concurrent
        )
        self.clientSemaphore = DispatchSemaphore(value: max(maxConcurrentClients, 1))
    }

    deinit {
        stop()
    }

    public func start() throws {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isRunning else { return }

        var address = try UnixSocketIO.makeAddress(for: socketPath)
        try prepareSocketPath()

        var pipes: [Int32] = [-1, -1]
        guard pipe(&pipes) == 0 else {
            throw HelperTransportError.socketFailed(operation: "pipe", code: errno)
        }
        _ = fcntl(pipes[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(pipes[1], F_SETFD, FD_CLOEXEC)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            let code = errno
            _ = close(pipes[0])
            _ = close(pipes[1])
            throw HelperTransportError.socketFailed(operation: "socket", code: code)
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        let bindResult = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let code = errno
            _ = close(fd)
            _ = close(pipes[0])
            _ = close(pipes[1])
            throw HelperTransportError.socketFailed(operation: "bind", code: code)
        }

        if let groupID = socketOwnerGroup {
            if lchown(socketPath, geteuid(), groupID) != 0 {
                let code = errno
                _ = close(fd)
                _ = close(pipes[0])
                _ = close(pipes[1])
                _ = unlink(socketPath)
                throw HelperTransportError.socketFailed(operation: "lchown", code: code)
            }
        }

        if chmod(socketPath, socketMode) != 0 {
            let code = errno
            _ = close(fd)
            _ = close(pipes[0])
            _ = close(pipes[1])
            _ = unlink(socketPath)
            throw HelperTransportError.socketFailed(operation: "chmod", code: code)
        }

        guard listen(fd, 16) == 0 else {
            let code = errno
            _ = close(fd)
            _ = close(pipes[0])
            _ = close(pipes[1])
            _ = unlink(socketPath)
            throw HelperTransportError.socketFailed(operation: "listen", code: code)
        }

        let wakeupRead = pipes[0]
        let wakeupWrite = pipes[1]
        serverFD = fd
        wakeupReadFD = wakeupRead
        wakeupWriteFD = wakeupWrite
        isRunning = true

        let group = acceptGroup
        group.enter()
        acceptQueue.async { [weak self] in
            defer { group.leave() }
            self?.runAcceptLoop(listenFD: fd, wakeupFD: wakeupRead)
        }
    }

    public func stop() {
        let fdsToClose: (server: Int32, wakeRead: Int32, wakeWrite: Int32)?

        stateLock.lock()
        if isRunning {
            isRunning = false
            var byte: UInt8 = 1
            _ = Darwin.write(wakeupWriteFD, &byte, 1)
            fdsToClose = (serverFD, wakeupReadFD, wakeupWriteFD)
            serverFD = -1
            wakeupReadFD = -1
            wakeupWriteFD = -1
        } else {
            fdsToClose = nil
        }
        stateLock.unlock()

        guard let fds = fdsToClose else { return }

        acceptGroup.wait()
        clientGroup.wait()
        _ = close(fds.server)
        _ = close(fds.wakeRead)
        _ = close(fds.wakeWrite)
        removeSocketIfSocket()
    }

    private func prepareSocketPath() throws {
        let parentDir = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        var st = stat()
        if lstat(socketPath, &st) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFSOCK else {
                throw HelperTransportError.invalidSocketPath(
                    "Refusing to overwrite non-socket path: \(socketPath)"
                )
            }
            guard unlink(socketPath) == 0 else {
                throw HelperTransportError.socketFailed(operation: "unlink", code: errno)
            }
        }
    }

    private func removeSocketIfSocket() {
        var st = stat()
        if lstat(socketPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFSOCK {
            _ = unlink(socketPath)
        }
    }

    private func runAcceptLoop(listenFD: Int32, wakeupFD: Int32) {
        var pollFDs = [
            pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0),
            pollfd(fd: wakeupFD, events: Int16(POLLIN), revents: 0)
        ]

        while true {
            pollFDs[0].revents = 0
            pollFDs[1].revents = 0

            let ready = Darwin.poll(&pollFDs, nfds_t(pollFDs.count), -1)
            if ready < 0 {
                if errno == EINTR {
                    continue
                }
                break
            }

            if (pollFDs[1].revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 {
                break
            }

            if (pollFDs[0].revents & Int16(POLLIN)) != 0 {
                let clientFD = Darwin.accept(listenFD, nil, nil)
                if clientFD < 0 {
                    let code = errno
                    if code == EINTR || code == EAGAIN || code == EWOULDBLOCK || code == ECONNABORTED {
                        continue
                    }
                    if code == EMFILE || code == ENFILE {
                        usleep(50_000)
                        continue
                    }
                    break
                }
                if clientSemaphore.wait(timeout: .now()) == .success {
                    let group = clientGroup
                    let semaphore = clientSemaphore
                    group.enter()
                    clientQueue.async { [weak self] in
                        defer {
                            semaphore.signal()
                            group.leave()
                        }
                        guard let self else {
                            _ = close(clientFD)
                            return
                        }
                        self.handleClient(clientFD)
                    }
                } else {
                    if (try? UnixSocketIO.configureSocket(clientFD, timeoutSeconds: 1)) != nil,
                       let framed = try? codec.encode(
                           HelperResponse.error(code: .operationFailed, message: "Server busy")
                       ) {
                        try? UnixSocketIO.writeAll(to: clientFD, data: framed, timeoutSeconds: 1)
                    }
                    _ = close(clientFD)
                }
            } else if (pollFDs[0].revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 {
                break
            }
        }
    }

    private func handleClient(_ clientFD: Int32) {
        defer { _ = close(clientFD) }

        do {
            try UnixSocketIO.configureSocket(clientFD, timeoutSeconds: ioTimeoutSeconds)
            let credentials = try PeerCredentialReader.readCredentials(from: clientFD)
            guard authorizer.isAuthorized(credentials) else {
                sendResponse(
                    .error(code: .unauthorized, message: "Unauthorized peer UID"),
                    to: clientFD
                )
                return
            }

            let framedRequest = try UnixSocketIO.readFrame(
                from: clientFD,
                timeoutSeconds: ioTimeoutSeconds
            )
            let request = try codec.decode(HelperRequest.self, from: framedRequest)
            try executor.execute(request.operation)
            sendResponse(.ok, to: clientFD)
        } catch let error as BlockerError {
            sendResponse(mapBlockerError(error), to: clientFD)
        } catch let error as HelperTransportError {
            switch error {
            case .frameTooLarge, .truncatedFrame, .invalidPayload:
                sendResponse(
                    .error(code: .invalidRequest, message: "Invalid helper request payload"),
                    to: clientFD
                )
            default:
                break
            }
        } catch {
            sendResponse(
                .error(code: .operationFailed, message: "Helper operation failed"),
                to: clientFD
            )
        }
    }

    private func mapBlockerError(_ error: BlockerError) -> HelperResponse {
        switch error {
        case .invalidDomain, .protectedSystemDomain, .emptyDomainList:
            return .error(code: .invalidDomain, message: "Invalid domain in request")
        case .malformedBlockMarkers:
            return .error(code: .malformedHosts, message: "Malformed HabitToll markers in hosts file")
        case .backupFailed, .hostsReadFailed, .hostsWriteFailed, .dnsFlushFailed:
            return .error(code: .operationFailed, message: "Failed to apply hosts operation")
        }
    }

    private func sendResponse(_ response: HelperResponse, to clientFD: Int32) {
        guard let framed = try? codec.encode(response) else { return }
        try? UnixSocketIO.writeAll(to: clientFD, data: framed, timeoutSeconds: ioTimeoutSeconds)
    }
}
