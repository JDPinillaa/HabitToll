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
            try enforceFailClosedFallback()
            return .corruptedOrUnreadable
        }

        guard let data else {
            let failClosedHosts = validHosts(from: lastKnownCommittedHosts.union(fallbackBlockedHosts))
            if !failClosedHosts.isEmpty {
                try hostBlocker.applyBlockedHosts(failClosedHosts)
            }
            return .uninitialized(blockedHosts: failClosedHosts)
        }

        if let tollState = try? v2Codec.decode(data) {
            let activeCommitted = Set(
                tollState.rewards
                    .filter { $0.commitment.isActive(at: now) }
                    .map(\.host)
            )
            lastKnownCommittedHosts = validHosts(from: activeCommitted)

            let rawBlockedHosts = TollEngine.evaluateBlockedHosts(
                in: tollState,
                at: now,
                calendar: calendar
            )
            let safeBlockedHosts = validHosts(from: rawBlockedHosts)

            if !rawBlockedHosts.isEmpty && safeBlockedHosts.isEmpty {
                // Fail closed: do not unblock existing hosts if every blocked entry was invalid/protected
                return .reconciledV2(blockedHosts: [])
            }

            try hostBlocker.applyBlockedHosts(safeBlockedHosts)
            return .reconciledV2(blockedHosts: safeBlockedHosts)
        }

        if let v1State = try? v1Codec.decode(data) {
            lastKnownCommittedHosts = ["instagram.com"]
            let status = HabitTollEngine.evaluateStatus(
                for: v1State,
                at: now,
                calendar: calendar,
                configuration: v1Configuration
            )
            let hosts: Set<String> = status == .blocked ? ["instagram.com"] : []
            try hostBlocker.applyBlockedHosts(hosts)
            return .reconciledV1(status: status)
        }

        try enforceFailClosedFallback()
        return .corruptedOrUnreadable
    }

    private func enforceFailClosedFallback() throws {
        let failClosedHosts = validHosts(from: lastKnownCommittedHosts.union(fallbackBlockedHosts))
        if !failClosedHosts.isEmpty {
            try hostBlocker.applyBlockedHosts(failClosedHosts)
        }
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
