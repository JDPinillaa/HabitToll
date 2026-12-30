import Core
import Foundation

public final class LocalHostsOperationExecutor: HelperOperationExecuting {
    private let hostsStore: HostsFileAccessing
    private let dnsFlusher: DNSFlushing
    private let editor: HostsFileEditor
    private let validator: DomainValidator
    private var pendingDNSFlush = false

    public init(
        hostsStore: HostsFileAccessing,
        dnsFlusher: DNSFlushing,
        editor: HostsFileEditor = HostsFileEditor(),
        validator: DomainValidator = DomainValidator()
    ) {
        self.hostsStore = hostsStore
        self.dnsFlusher = dnsFlusher
        self.editor = editor
        self.validator = validator
    }

    public func execute(_ operation: HelperOperation) throws {
        let current = try readCurrentHosts()
        let updated: String

        switch operation {
        case .block(let domains):
            let validated = try validator.validateAll(domains)
            updated = try editor.applyingBlock(to: current, domains: validated)
        case .unblock:
            updated = try editor.removingBlock(from: current)
        }

        if updated == current {
            if pendingDNSFlush {
                try flushDNS()
                pendingDNSFlush = false
            }
            return
        }

        try createBackup()
        try writeUpdatedHosts(updated)
        pendingDNSFlush = true
        try flushDNS()
        pendingDNSFlush = false
    }

    private func readCurrentHosts() throws -> String {
        do {
            return try hostsStore.readHosts()
        } catch let error as BlockerError {
            throw error
        } catch {
            throw BlockerError.hostsReadFailed(underlying: error)
        }
    }

    private func createBackup() throws {
        do {
            try hostsStore.backupHosts()
        } catch let error as BlockerError {
            throw error
        } catch {
            throw BlockerError.backupFailed(underlying: error)
        }
    }

    private func writeUpdatedHosts(_ content: String) throws {
        do {
            try hostsStore.writeHosts(content)
        } catch let error as BlockerError {
            throw error
        } catch {
            throw BlockerError.hostsWriteFailed(underlying: error)
        }
    }

    private func flushDNS() throws {
        do {
            try dnsFlusher.flushDNSCache()
        } catch let error as BlockerError {
            throw error
        } catch {
            throw BlockerError.dnsFlushFailed(underlying: error)
        }
    }
}

public final class HostsBlocker: Blocker {
    public let domains: [String]
    private let executor: HelperOperationExecuting

    public init(
        site: BlockedSite,
        executor: HelperOperationExecuting,
        expander: DomainExpander = DomainExpander()
    ) throws {
        self.domains = try expander.expand(site)
        self.executor = executor
    }

    public init(
        domains: [String],
        executor: HelperOperationExecuting,
        validator: DomainValidator = DomainValidator()
    ) throws {
        self.domains = try validator.validateAll(domains)
        self.executor = executor
    }

    public func block() throws {
        try executor.execute(.block(domains: domains))
    }

    public func unblock() throws {
        try executor.execute(.unblock)
    }
}
