import Blocker
import Core
import Foundation

public final class StateBackedDomainPolicyExecutor: HelperOperationExecuting, @unchecked Sendable {
    private enum DecodedPolicyState {
        case notFound
        case v2(TollState)
        case v1(SessionState)
        case corrupted
    }

    private let stateStore: StateStore
    private let wrapped: HelperOperationExecuting
    private let clock: Clock
    private let calendar: Calendar
    private let v1Configuration: HabitTollConfiguration
    private let expander: DomainExpander
    private let validator: DomainValidator
    private let fallbackAllowedHosts: Set<String>
    private let ledger: CommittedHostsLedger?
    private let v2Codec: TollStateCodec
    private let v1Codec: SessionStateCodec

    public init(
        stateStore: StateStore,
        wrapped: HelperOperationExecuting,
        clock: Clock = SystemClock(),
        calendar: Calendar = .current,
        v1Configuration: HabitTollConfiguration = .default,
        expander: DomainExpander = DomainExpander(),
        validator: DomainValidator = DomainValidator(),
        fallbackAllowedHosts: Set<String> = ["instagram.com"],
        ledger: CommittedHostsLedger? = nil,
        v2Codec: TollStateCodec = TollStateCodec(),
        v1Codec: SessionStateCodec = SessionStateCodec()
    ) {
        self.stateStore = stateStore
        self.wrapped = wrapped
        self.clock = clock
        self.calendar = calendar
        self.v1Configuration = v1Configuration
        self.expander = expander
        self.validator = validator
        self.fallbackAllowedHosts = fallbackAllowedHosts
        self.ledger = ledger
        self.v2Codec = v2Codec
        self.v1Codec = v1Codec
    }

    public func execute(_ operation: HelperOperation) throws {
        let now = clock.now()
        let stateKind = loadPolicyState()

        switch operation {
        case .unblock:
            try authorizeUnblock(for: stateKind, at: now)
            try wrapped.execute(.unblock)

        case .block(let domains):
            let validated = try validator.validateAll(domains)
            try authorizeBlock(validated, for: stateKind, at: now)
            try wrapped.execute(.block(domains: validated))
        }
    }

    private func authorizeUnblock(for stateKind: DecodedPolicyState, at now: Date) throws {
        switch stateKind {
        case .corrupted:
            throw BlockerError.invalidDomain("corrupted-state")

        case .notFound:
            // Fail closed: never clear existing blocks when no verified unlock state exists
            throw BlockerError.invalidDomain("unverified-state")

        case .v2(let tollState):
            let existingLedger = try loadExistingLedgerSafely()
            let merge = CommittedHostsLedgerMerger.mergeV2(
                rewards: tollState.rewards,
                existingSnapshot: existingLedger,
                validator: validator,
                at: now
            )
            let requiredHosts = TollEngine.evaluateBlockedHosts(
                in: tollState,
                at: now,
                calendar: calendar
            ).union(merge.tamperedHosts)

            guard requiredHosts.isEmpty else {
                throw BlockerError.invalidDomain("active-block-required")
            }

            // Persist committed hosts durably BEFORE unblocking so a crash/restart
            // before the first daemon timer tick still fails closed.
            try ledger?.save(CommittedHostsSnapshot(records: merge.records))

        case .v1(let v1State):
            let existingLedger = try loadExistingLedgerSafely()
            if hasActiveV2Commitment(in: existingLedger, at: now) {
                throw BlockerError.invalidDomain("active-v2-commitment")
            }

            let status = HabitTollEngine.evaluateStatus(
                for: v1State,
                at: now,
                calendar: calendar,
                configuration: v1Configuration
            )
            guard status != .blocked else {
                throw BlockerError.invalidDomain("active-block-required")
            }

            let v1Snapshot = CommittedHostsSnapshot(
                records: [CommittedHostRecord(host: "instagram.com", commitmentEndsAt: nil)]
            )
            try ledger?.save(v1Snapshot)
        }
    }

    private func authorizeBlock(
        _ validatedDomains: [String],
        for stateKind: DecodedPolicyState,
        at now: Date
    ) throws {
        let requestedSet = Set(validatedDomains)

        switch stateKind {
        case .corrupted:
            // Fail closed: never allow a client request to overwrite/weaken hosts while state is corrupted
            throw BlockerError.invalidDomain("corrupted-state")

        case .notFound:
            let fallbackHosts = try resolveMissingStateAllowedHosts(at: now)
            let fallbackDomains = safeExpandHosts(fallbackHosts)
            guard !fallbackDomains.isEmpty,
                  requestedSet.isSubset(of: fallbackDomains),
                  fallbackDomains.isSubset(of: requestedSet) else {
                throw BlockerError.invalidDomain(validatedDomains.first ?? "unconfigured-domain")
            }

        case .v2(let tollState):
            let existingLedger = try loadExistingLedgerSafely()
            let merge = CommittedHostsLedgerMerger.mergeV2(
                rewards: tollState.rewards,
                existingSnapshot: existingLedger,
                validator: validator,
                at: now
            )
            let activeCommittedHosts = Set(merge.records.map(\.host))
            let configuredHosts = Set(tollState.rewards.flatMap(\.hosts)).union(activeCommittedHosts)
            let allowedDomains = safeExpandHosts(configuredHosts)
            let requiredHosts = TollEngine.evaluateBlockedHosts(
                in: tollState,
                at: now,
                calendar: calendar
            ).union(merge.tamperedHosts)
            let requiredDomains = safeExpandHosts(requiredHosts)

            for domain in validatedDomains {
                guard allowedDomains.contains(domain) else {
                    throw BlockerError.invalidDomain(domain)
                }
            }
            guard requiredDomains.isSubset(of: requestedSet) else {
                throw BlockerError.invalidDomain("missing-required-blocked-domains")
            }

            // If this block call leaves any committed host unlocked, persist ledger first.
            let activeCommittedDomains = safeExpandHosts(activeCommittedHosts)
            let ledgerSnapshot = CommittedHostsSnapshot(records: merge.records)
            if !activeCommittedDomains.isSubset(of: requestedSet) {
                try ledger?.save(ledgerSnapshot)
            } else {
                try? ledger?.save(ledgerSnapshot)
            }

        case .v1(let v1State):
            let existingLedger = try loadExistingLedgerSafely()
            if hasActiveV2Commitment(in: existingLedger, at: now) {
                throw BlockerError.invalidDomain("active-v2-commitment")
            }

            let v1Hosts = fallbackAllowedHosts.isEmpty ? Set(["instagram.com"]) : fallbackAllowedHosts
            let allowedDomains = safeExpandHosts(v1Hosts)
            for domain in validatedDomains {
                guard allowedDomains.contains(domain) else {
                    throw BlockerError.invalidDomain(domain)
                }
            }
            let status = HabitTollEngine.evaluateStatus(
                for: v1State,
                at: now,
                calendar: calendar,
                configuration: v1Configuration
            )
            if status == .blocked, !allowedDomains.isSubset(of: requestedSet) {
                throw BlockerError.invalidDomain("missing-required-blocked-domains")
            }
            let v1Snapshot = CommittedHostsSnapshot(
                records: [CommittedHostRecord(host: "instagram.com", commitmentEndsAt: nil)]
            )
            if !allowedDomains.isSubset(of: requestedSet) {
                try ledger?.save(v1Snapshot)
            } else {
                try? ledger?.save(v1Snapshot)
            }
        }
    }

    private func loadExistingLedgerSafely() throws -> CommittedHostsSnapshot? {
        guard let ledger else { return nil }
        do {
            return try ledger.load()
        } catch {
            // Corrupted/unreadable durable ledger: fail closed on policy mutations
            throw BlockerError.invalidDomain("corrupted-ledger")
        }
    }

    private func hasActiveV2Commitment(in snapshot: CommittedHostsSnapshot?, at now: Date) -> Bool {
        guard let snapshot else { return false }
        return snapshot.records.contains { $0.commitmentEndsAt != nil && $0.isActive(at: now) }
    }

    private func resolveMissingStateAllowedHosts(at now: Date) throws -> Set<String> {
        if let snapshot = try loadExistingLedgerSafely() {
            return Set(
                snapshot.records
                    .filter { $0.isActive(at: now) }
                    .map(\.host)
            )
        }
        return fallbackAllowedHosts
    }

    private func loadPolicyState() -> DecodedPolicyState {
        let data: Data?
        do {
            data = try stateStore.load()
        } catch {
            return .corrupted
        }

        guard let data else {
            return .notFound
        }

        if let v2 = try? v2Codec.decode(data) {
            return .v2(v2)
        }
        if let v1 = try? v1Codec.decode(data) {
            return .v1(v1)
        }
        return .corrupted
    }

    private func safeExpandHosts(_ hosts: Set<String>) -> Set<String> {
        var allowed = Set<String>()
        for host in hosts {
            if let expanded = try? expander.expandRootHost(host) {
                allowed.formUnion(expanded)
            }
        }
        return allowed
    }
}
