import Blocker
import Core
import Foundation

public enum TollReconcileOutcome: Equatable, Sendable {
    case reconciledV2(blockedHosts: Set<String>)
    case reconciledV1(status: AccessStatus)
    case uninitialized(blockedHosts: Set<String>)
    case corruptedOrUnreadable
}

public final class TollDaemonReconciler {
    private let stateStore: StateStore
    private let hostBlocker: HostBlocking
    private let clock: Clock
    private let calendar: Calendar
    private let v1Configuration: HabitTollConfiguration
    private let fallbackBlockedHosts: Set<String>
    private let validator: DomainValidator
    private let ledger: CommittedHostsLedger?
    private let v2Codec: TollStateCodec
    private let v1Codec: SessionStateCodec
    private var lastKnownCommittedHosts: Set<String> = []

    public init(
        stateStore: StateStore,
        hostBlocker: HostBlocking,
        clock: Clock = SystemClock(),
        calendar: Calendar = .current,
        v1Configuration: HabitTollConfiguration = .default,
        fallbackBlockedHosts: Set<String> = [],
        validator: DomainValidator = DomainValidator(),
        ledger: CommittedHostsLedger? = nil,
        v2Codec: TollStateCodec = TollStateCodec(),
        v1Codec: SessionStateCodec = SessionStateCodec()
    ) {
        self.stateStore = stateStore
        self.hostBlocker = hostBlocker
        self.clock = clock
        self.calendar = calendar
        self.v1Configuration = v1Configuration
        self.fallbackBlockedHosts = fallbackBlockedHosts
        self.validator = validator
        self.ledger = ledger
        self.v2Codec = v2Codec
        self.v1Codec = v1Codec
    }

    @discardableResult
    public func reconcileOnce() throws -> TollReconcileOutcome {
        let now = clock.now()

        let data: Data?
        do {
            data = try stateStore.load()
        } catch {
            try enforceFailClosedFallback(at: now)
            return .corruptedOrUnreadable
        }

        guard let data else {
            let failClosedHosts = resolveFailClosedHosts(at: now)
            if !failClosedHosts.isEmpty {
                try hostBlocker.applyBlockedHosts(failClosedHosts)
            }
            return .uninitialized(blockedHosts: failClosedHosts)
        }

        if let tollState = try? v2Codec.decode(data) {
            let existingLedger: CommittedHostsSnapshot?
            do {
                existingLedger = try ledger?.load()
            } catch {
                let stateCommitted = Set(
                    tollState.rewards
                        .filter { $0.commitment.isActive(at: now) }
                        .flatMap(\.hosts)
                )
                let failClosedHosts = validHosts(
                    from: lastKnownCommittedHosts
                        .union(fallbackBlockedHosts)
                        .union(stateCommitted)
                )
                if !failClosedHosts.isEmpty {
                    try hostBlocker.applyBlockedHosts(failClosedHosts)
                }
                return .corruptedOrUnreadable
            }

            let merge = CommittedHostsLedgerMerger.mergeV2(
                rewards: tollState.rewards,
                existingSnapshot: existingLedger,
                validator: validator,
                at: now
            )
            let activeCommittedHosts = Set(merge.records.map(\.host))
            lastKnownCommittedHosts = activeCommittedHosts

            let rawBlockedHosts = TollEngine.evaluateBlockedHosts(
                in: tollState,
                at: now,
                calendar: calendar
            )
            var safeBlockedHosts = validHosts(from: rawBlockedHosts).union(merge.tamperedHosts)

            if !rawBlockedHosts.isEmpty && safeBlockedHosts.isEmpty {
                // Fail closed: do not unblock existing hosts if every blocked entry was invalid/protected
                return .reconciledV2(blockedHosts: [])
            }

            // Persist durable ledger: if any committed host is about to remain unlocked,
            // require durable persistence first; otherwise fail closed by blocking all committed hosts.
            let ledgerSnapshot = CommittedHostsSnapshot(records: merge.records)
            let leavesCommittedHostUnlocked = !safeBlockedHosts.isSuperset(of: activeCommittedHosts)
            if leavesCommittedHostUnlocked {
                do {
                    try ledger?.save(ledgerSnapshot)
                } catch {
                    safeBlockedHosts.formUnion(activeCommittedHosts)
                }
            } else {
                try? ledger?.save(ledgerSnapshot)
            }

            try hostBlocker.applyBlockedHosts(safeBlockedHosts)
            return .reconciledV2(blockedHosts: safeBlockedHosts)
        }

        if let v1State = try? v1Codec.decode(data) {
            // Prevent v2 -> v1 downgrade attack while active v2 commitments exist in the durable ledger
            let existingLedger: CommittedHostsSnapshot?
            do {
                existingLedger = try ledger?.load()
            } catch {
                let failClosedHosts = validHosts(
                    from: lastKnownCommittedHosts
                        .union(fallbackBlockedHosts)
                        .union(["instagram.com"])
                )
                if !failClosedHosts.isEmpty {
                    try hostBlocker.applyBlockedHosts(failClosedHosts)
                }
                return .corruptedOrUnreadable
            }

            if let existingLedger {
                let activeV2Hosts = validHosts(from: Set(
                    existingLedger.records
                        .filter { $0.commitmentEndsAt != nil && $0.isActive(at: now) }
                        .map(\.host)
                ))
                if !activeV2Hosts.isEmpty {
                    lastKnownCommittedHosts = activeV2Hosts
                    try hostBlocker.applyBlockedHosts(activeV2Hosts)
                    return .reconciledV2(blockedHosts: activeV2Hosts)
                }
            }

            lastKnownCommittedHosts = ["instagram.com"]
            let v1LedgerSnapshot = CommittedHostsSnapshot(
                records: [CommittedHostRecord(host: "instagram.com", commitmentEndsAt: nil)]
            )
            var status = HabitTollEngine.evaluateStatus(
                for: v1State,
                at: now,
                calendar: calendar,
                configuration: v1Configuration
            )
            if status != .blocked {
                do {
                    try ledger?.save(v1LedgerSnapshot)
                } catch {
                    status = .blocked
                }
            } else {
                try? ledger?.save(v1LedgerSnapshot)
            }
            let hosts: Set<String> = status == .blocked ? ["instagram.com"] : []
            try hostBlocker.applyBlockedHosts(hosts)
            return .reconciledV1(status: status)
        }

        try enforceFailClosedFallback(at: now)
        return .corruptedOrUnreadable
    }

    private func enforceFailClosedFallback(at now: Date) throws {
        let failClosedHosts = resolveFailClosedHosts(at: now)
        if !failClosedHosts.isEmpty {
            try hostBlocker.applyBlockedHosts(failClosedHosts)
        }
    }

    private func resolveFailClosedHosts(at now: Date) -> Set<String> {
        if let ledger {
            do {
                if let snapshot = try ledger.load() {
                    let activeFromLedger = Set(
                        snapshot.records
                            .filter { $0.isActive(at: now) }
                            .map(\.host)
                    )
                    return validHosts(from: activeFromLedger.union(lastKnownCommittedHosts))
                }
                // No ledger file initialized yet (fresh install or pre-v2 state) -> apply configured fallback
                return validHosts(from: lastKnownCommittedHosts.union(fallbackBlockedHosts))
            } catch {
                // Ledger itself is corrupted/unreadable -> fail closed with memory cache + fallback
                return validHosts(from: lastKnownCommittedHosts.union(fallbackBlockedHosts))
            }
        }
        return validHosts(from: lastKnownCommittedHosts.union(fallbackBlockedHosts))
    }

    private func validHosts(from rawHosts: Set<String>) -> Set<String> {
        var filtered = Set<String>()
        for host in rawHosts {
            if let normalized = try? validator.validate(host) {
                filtered.insert(normalized)
            }
        }
        return filtered
    }
}
