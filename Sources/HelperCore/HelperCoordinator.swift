import Blocker
import Core
import Foundation

public final class HelperCoordinator: HelperOperationExecuting, @unchecked Sendable {
    private let queue: DispatchQueue
    private let executor: HelperOperationExecuting
    private let reconciler: DaemonReconciler?
    private let tollReconciler: TollDaemonReconciler?

    public init(
        executor: HelperOperationExecuting,
        reconciler: DaemonReconciler? = nil,
        tollReconciler: TollDaemonReconciler? = nil,
        label: String = "com.habittoll.helper.coordinator"
    ) {
        self.queue = DispatchQueue(label: label)
        self.executor = executor
        self.reconciler = reconciler
        self.tollReconciler = tollReconciler
    }

    public func execute(_ operation: HelperOperation) throws {
        try queue.sync {
            try executor.execute(operation)
        }
    }

    @discardableResult
    public func reconcileOnce() throws -> AccessStatus {
        try queue.sync {
            guard let reconciler else {
                return .blocked
            }
            return try reconciler.reconcileOnce()
        }
    }

    @discardableResult
    public func reconcileTollOnce() throws -> TollReconcileOutcome {
        try queue.sync {
            guard let tollReconciler else {
                return .uninitialized(blockedHosts: [])
            }
            return try tollReconciler.reconcileOnce()
        }
    }
}
