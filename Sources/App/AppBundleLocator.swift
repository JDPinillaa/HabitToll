import Core
import Foundation

public struct AppBundleCommands: Equatable, Sendable {
    public let isRunningFromAppBundle: Bool
    public let installHelperContextLabel: String
    public let installHelperCommand: String
    public let restoreFromBackupCommand: String

    public init(
        isRunningFromAppBundle: Bool,
        installHelperContextLabel: String,
        installHelperCommand: String,
        restoreFromBackupCommand: String
    ) {
        self.isRunningFromAppBundle = isRunningFromAppBundle
        self.installHelperContextLabel = installHelperContextLabel
        self.installHelperCommand = installHelperCommand
        self.restoreFromBackupCommand = restoreFromBackupCommand
    }
}

public enum AppBundleLocator {
    public static func resolve(
        bundleURL: URL = Bundle.main.bundleURL,
        fileManager: FileManager = .default
    ) -> AppBundleCommands {
        let scriptsDir = bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
            .appendingPathComponent("scripts", isDirectory: true)
        let installScript = scriptsDir.appendingPathComponent("install-helper.sh")
        let restoreScript = scriptsDir.appendingPathComponent("restore-hosts.sh")

        if bundleURL.pathExtension == "app",
           fileManager.fileExists(atPath: installScript.path) {
            let quotedInstall = shellQuote(installScript.path)
            let restorePath = fileManager.fileExists(atPath: restoreScript.path)
                ? shellQuote(restoreScript.path)
                : "./scripts/restore-hosts.sh"
            return AppBundleCommands(
                isRunningFromAppBundle: true,
                installHelperContextLabel: "Ejecuta en Terminal:",
                installHelperCommand: "sudo \(quotedInstall)",
                restoreFromBackupCommand: "sudo \(restorePath) --from-backup /var/backups/habittoll/<archivo>"
            )
        }

        return AppBundleCommands(
            isRunningFromAppBundle: false,
            installHelperContextLabel: "Desde la carpeta del repositorio:",
            installHelperCommand: "sudo ./scripts/install-helper.sh",
            restoreFromBackupCommand: "sudo ./scripts/restore-hosts.sh --from-backup <archivo>"
        )
    }

    private static func shellQuote(_ path: String) -> String {
        let escaped = path.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }
}

public struct MenuBarSummary: Equatable, Sendable {
    public let symbolName: String
    public let titleText: String?

    public init(symbolName: String, titleText: String?) {
        self.symbolName = symbolName
        self.titleText = titleText
    }
}

public enum MenuBarPresentation {
    public static func summarize(
        isVerified: Bool,
        rewardProgress: [UUID: RewardProgress]
    ) -> MenuBarSummary {
        guard isVerified else {
            return MenuBarSummary(symbolName: "exclamationmark.shield.fill", titleText: nil)
        }

        var shortestRemaining: TimeInterval?
        var readyCount = 0

        for progress in rewardProgress.values {
            switch progress.status {
            case .unlocked(_, let remaining):
                if let current = shortestRemaining {
                    shortestRemaining = min(current, remaining)
                } else {
                    shortestRemaining = remaining
                }
            case .blocked:
                if progress.isEligibleToUnlock {
                    readyCount += 1
                }
            case .commitmentExpired:
                break
            }
        }

        if let shortestRemaining {
            return MenuBarSummary(
                symbolName: "lock.open.fill",
                titleText: TimeRemainingFormatter.format(shortestRemaining)
            )
        }

        if readyCount > 0 {
            let label = readyCount == 1 ? "1 lista" : "\(readyCount) listas"
            return MenuBarSummary(symbolName: "checkmark.seal.fill", titleText: label)
        }

        return MenuBarSummary(symbolName: "lock.shield.fill", titleText: nil)
    }
}
