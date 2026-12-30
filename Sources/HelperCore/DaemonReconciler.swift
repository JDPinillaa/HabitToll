import Blocker
import Core
import Foundation

public final class DaemonReconciler {
    private let stateStore: StateStore
    private let blocker: Blocker
    private let clock: Clock
    private let calendar: Calendar
    private let configuration: HabitTollConfiguration
    private let codec: SessionStateCodec

    public init(
        stateStore: StateStore,
        blocker: Blocker,
        clock: Clock = SystemClock(),
        calendar: Calendar = .current,
        configuration: HabitTollConfiguration = .default,
        codec: SessionStateCodec = SessionStateCodec()
    ) {
        self.stateStore = stateStore
        self.blocker = blocker
        self.clock = clock
        self.calendar = calendar
        self.configuration = configuration
        self.codec = codec
    }

    @discardableResult
    public func reconcileOnce() throws -> AccessStatus {
        let now = clock.now()

        if let sessionState = loadSessionState() {
            let evaluated = HabitTollEngine.evaluateStatus(
                for: sessionState,
                at: now,
                calendar: calendar,
                configuration: configuration
            )
            if case .unlocked = evaluated {
                try blocker.unblock()
                return evaluated
            }
        }

        try blocker.block()
        return .blocked
    }

    private func loadSessionState() -> SessionState? {
        do {
            guard let data = try stateStore.load() else {
                return nil
            }
            return try codec.decode(data)
        } catch {
            return nil
        }
    }
}
