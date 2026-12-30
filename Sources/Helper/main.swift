import Blocker
import Core
import Darwin
import Foundation
import HelperCore

private struct HelperCLIOptions {
    static let defaultSocketPath = "/var/run/habittoll-helper.sock"
    static let defaultReconcileIntervalSeconds = 15
    static let defaultUnlockDurationSeconds = HabitTollConfiguration.defaultUnlockDuration

    let allowedUID: uid_t
    let allowedGID: gid_t?
    let socketPath: String
    let stateFilePath: String?
    let reconcileIntervalSeconds: Int
    let unlockDurationSeconds: TimeInterval

    static func parse(arguments: [String]) throws -> HelperCLIOptions {
        var allowedUID: uid_t?
        var allowedGID: gid_t?
        var socketPath = defaultSocketPath
        var stateFilePath: String?
        var reconcileIntervalSeconds = defaultReconcileIntervalSeconds
        var unlockDurationSeconds = defaultUnlockDurationSeconds

        var index = 1
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--allowed-uid":
                index += 1
                guard index < arguments.count, let value = UInt32(arguments[index]) else {
                    throw CLIError.invalidArgument("--allowed-uid requires a valid numeric UID")
                }
                allowedUID = uid_t(value)

            case "--allowed-gid":
                index += 1
                guard index < arguments.count, let value = UInt32(arguments[index]) else {
                    throw CLIError.invalidArgument("--allowed-gid requires a valid numeric GID")
                }
                allowedGID = gid_t(value)

            case "--socket-path":
                index += 1
                guard index < arguments.count, !arguments[index].isEmpty else {
                    throw CLIError.invalidArgument("--socket-path requires a path")
                }
                socketPath = arguments[index]

            case "--state-file":
                index += 1
                guard index < arguments.count, !arguments[index].isEmpty else {
                    throw CLIError.invalidArgument("--state-file requires a path")
                }
                stateFilePath = arguments[index]

            case "--reconcile-interval":
                index += 1
                guard index < arguments.count, let value = Int(arguments[index]), value >= 1 else {
                    throw CLIError.invalidArgument("--reconcile-interval requires an integer >= 1")
                }
                reconcileIntervalSeconds = value

            case "--unlock-duration":
                index += 1
                guard index < arguments.count, let value = TimeInterval(arguments[index]), value.isFinite, value > 0 else {
                    throw CLIError.invalidArgument("--unlock-duration requires a positive number of seconds")
                }
                unlockDurationSeconds = value

            case "-h", "--help":
                throw CLIError.helpRequested

            default:
                throw CLIError.invalidArgument("Unknown argument: \(arg)")
            }
            index += 1
        }

        guard let resolvedUID = allowedUID else {
            throw CLIError.invalidArgument("--allowed-uid is required")
        }

        return HelperCLIOptions(
            allowedUID: resolvedUID,
            allowedGID: allowedGID,
            socketPath: socketPath,
            stateFilePath: stateFilePath,
            reconcileIntervalSeconds: reconcileIntervalSeconds,
            unlockDurationSeconds: unlockDurationSeconds
        )
    }

    static let usage = """
    Usage: HabitTollHelper --allowed-uid <uid> [options]

    Privileged HabitToll daemon managing /etc/hosts strictly within the
    # HABIT-TOLL START ... # HABIT-TOLL END block.

    Options:
      --allowed-uid <uid>             Required. Local user UID authorized to connect.
      --allowed-gid <gid>             Optional. Group owner for socket (sets mode 0660).
      --socket-path <path>            Unix socket path (default: /var/run/habittoll-helper.sock).
      --state-file <path>             Optional persisted TollState/SessionState JSON for background auto-relock.
      --reconcile-interval <seconds>  Background reconcile interval in seconds (default: 15).
      --unlock-duration <seconds>     Max valid unlock duration in seconds (default: 1200).
    """
}

private enum CLIError: Error {
    case helpRequested
    case invalidArgument(String)
}

@main
struct HabitTollHelperMain {
    private static let hostsFileURL = URL(fileURLWithPath: "/etc/hosts")
    private static let backupDirectoryURL = URL(fileURLWithPath: "/var/backups/habittoll", isDirectory: true)
    private static let lockFileURL = URL(fileURLWithPath: "/var/backups/habittoll/.hosts.lock")
    private static let ledgerFileURL = URL(fileURLWithPath: "/var/backups/habittoll/committed-hosts.json")

    static func main() {
        let options: HelperCLIOptions
        do {
            options = try HelperCLIOptions.parse(arguments: CommandLine.arguments)
        } catch CLIError.helpRequested {
            print(HelperCLIOptions.usage)
            exit(0)
        } catch let CLIError.invalidArgument(message) {
            fputs("Error: \(message)\n\(HelperCLIOptions.usage)\n", stderr)
            exit(2)
        } catch {
            fputs("Error: \(error)\n", stderr)
            exit(2)
        }

        signal(SIGPIPE, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)

        let shutdownSemaphore = DispatchSemaphore(value: 0)
        let signalQueue = DispatchQueue(label: "com.habittoll.helper.signals")
        let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: signalQueue)
        let intSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: signalQueue)
        termSource.setEventHandler { shutdownSemaphore.signal() }
        intSource.setEventHandler { shutdownSemaphore.signal() }
        termSource.resume()
        intSource.resume()

        do {
            let hostsStore = FileSystemHostsStore(
                hostsFileURL: hostsFileURL,
                backupDirectoryURL: backupDirectoryURL,
                lockFileURL: lockFileURL
            )
            let localExecutor = LocalHostsOperationExecutor(
                hostsStore: hostsStore,
                dnsFlusher: SystemDNSFlusher()
            )

            let policyExecutor: HelperOperationExecuting
            let tollReconciler: TollDaemonReconciler?

            if let stateFilePath = options.stateFilePath {
                let stateStore = FileStateStore(fileURL: URL(fileURLWithPath: stateFilePath))
                let ledger = FileCommittedHostsLedger(fileURL: ledgerFileURL)
                let v1Config = HabitTollConfiguration(unlockDuration: options.unlockDurationSeconds)
                policyExecutor = StateBackedDomainPolicyExecutor(
                    stateStore: stateStore,
                    wrapped: localExecutor,
                    v1Configuration: v1Config,
                    fallbackAllowedHosts: ["instagram.com"],
                    ledger: ledger
                )
                let reconcilerBlocker = DynamicHostsBlocker(executor: localExecutor)
                tollReconciler = TollDaemonReconciler(
                    stateStore: stateStore,
                    hostBlocker: reconcilerBlocker,
                    v1Configuration: v1Config,
                    fallbackBlockedHosts: ["instagram.com"],
                    ledger: ledger
                )
            } else {
                let fallbackDomains = try DomainExpander().expand(.instagram)
                policyExecutor = try AllowedDomainsExecutor(
                    allowedDomains: fallbackDomains,
                    wrapped: localExecutor
                )
                tollReconciler = nil
            }

            let coordinator = HelperCoordinator(
                executor: policyExecutor,
                tollReconciler: tollReconciler
            )

            let socketMode: mode_t = options.allowedGID != nil ? 0o660 : 0o600
            let server = UnixSocketHelperServer(
                socketPath: options.socketPath,
                authorizer: AllowedUIDPeerAuthorizer(allowedUID: options.allowedUID, allowRoot: true),
                executor: coordinator,
                socketMode: socketMode,
                socketOwnerGroup: options.allowedGID
            )

            if tollReconciler != nil {
                do {
                    _ = try coordinator.reconcileTollOnce()
                } catch {
                    fputs("Initial reconcile failed: \(error)\n", stderr)
                }
            }

            try server.start()

            var timer: DispatchSourceTimer?
            var reconcileQueue: DispatchQueue?
            if tollReconciler != nil {
                let queue = DispatchQueue(label: "com.habittoll.helper.reconcile")
                reconcileQueue = queue

                let dispatchTimer = DispatchSource.makeTimerSource(queue: queue)
                dispatchTimer.schedule(
                    deadline: .now() + .seconds(options.reconcileIntervalSeconds),
                    repeating: .seconds(options.reconcileIntervalSeconds)
                )
                dispatchTimer.setEventHandler {
                    do {
                        _ = try coordinator.reconcileTollOnce()
                    } catch {
                        fputs("Reconcile failed: \(error)\n", stderr)
                    }
                }
                dispatchTimer.resume()
                timer = dispatchTimer
            }

            shutdownSemaphore.wait()

            timer?.cancel()
            server.stop()
            reconcileQueue?.sync {}
            termSource.cancel()
            intSource.cancel()
            exit(0)
        } catch {
            termSource.cancel()
            intSource.cancel()
            fputs("Fatal helper error: \(error)\n", stderr)
            exit(1)
        }
    }
}
