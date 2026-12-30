import Core

public final class DynamicHostsBlocker: HostBlocking {
    private let executor: HelperOperationExecuting
    private let expander: DomainExpander

    public init(
        executor: HelperOperationExecuting,
        expander: DomainExpander = DomainExpander()
    ) {
        self.executor = executor
        self.expander = expander
    }

    public func applyBlockedHosts(_ hosts: Set<String>) throws {
        if hosts.isEmpty {
            try executor.execute(.unblock)
            return
        }
        let expandedDomains = try expander.expandRootHosts(hosts)
        try executor.execute(.block(domains: expandedDomains))
    }
}
