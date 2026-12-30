public enum BlockerError: Error {
    case invalidDomain(String)
    case protectedSystemDomain(String)
    case emptyDomainList
    case malformedBlockMarkers
    case backupFailed(underlying: Error)
    case hostsReadFailed(underlying: Error)
    case hostsWriteFailed(underlying: Error)
    case dnsFlushFailed(underlying: Error)
}
