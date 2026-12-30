public protocol HostBlocking {
    func applyBlockedHosts(_ hosts: Set<String>) throws
}
