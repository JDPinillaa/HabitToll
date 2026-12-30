import Darwin

public struct PeerCredentials: Equatable, Sendable {
    public let uid: uid_t
    public let gid: gid_t

    public init(uid: uid_t, gid: gid_t) {
        self.uid = uid
        self.gid = gid
    }
}

public protocol PeerAuthorizing: Sendable {
    func isAuthorized(_ credentials: PeerCredentials) -> Bool
}

public struct AllowedUIDPeerAuthorizer: PeerAuthorizing {
    public let allowedUIDs: Set<uid_t>

    public init(allowedUID: uid_t, allowRoot: Bool = true) {
        var set: Set<uid_t> = [allowedUID]
        if allowRoot {
            set.insert(0)
        }
        self.allowedUIDs = set
    }

    public func isAuthorized(_ credentials: PeerCredentials) -> Bool {
        allowedUIDs.contains(credentials.uid)
    }
}

enum PeerCredentialReader {
    static func readCredentials(from fd: Int32) throws -> PeerCredentials {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0 else {
            throw HelperTransportError.socketFailed(operation: "getpeereid", code: errno)
        }
        return PeerCredentials(uid: uid, gid: gid)
    }
}
