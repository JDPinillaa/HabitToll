import Blocker
import Core
import Darwin
import Foundation
import HelperCore

public struct HabitSuggestion: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let symbolName: String

    public init(id: String, title: String, subtitle: String, symbolName: String) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbolName = symbolName
    }
}

public struct RewardSiteSuggestion: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let host: String

    public init(id: String, title: String, host: String) {
        self.id = id
        self.title = title
        self.host = host
    }
}

public struct CommitmentDurationOption: Identifiable, Equatable, Hashable, Sendable {
    public let days: Int
    public let label: String

    public var id: Int { days }

    public init(days: Int, label: String) {
        self.days = days
        self.label = label
    }
}

public enum TollCatalog {
    public static let habitSuggestions: [HabitSuggestion] = [
        HabitSuggestion(
            id: "study",
            title: "Estudiar 1 hora",
            subtitle: "60 minutos de estudio concentrado",
            symbolName: "book.fill"
        ),
        HabitSuggestion(
            id: "gym",
            title: "Ir al gimnasio",
            subtitle: "Completar sesión de entrenamiento",
            symbolName: "dumbbell.fill"
        ),
        HabitSuggestion(
            id: "cold-shower",
            title: "Ducha fría",
            subtitle: "Completar una ducha con agua fría",
            symbolName: "snowflake"
        ),
        HabitSuggestion(
            id: "read",
            title: "Leer 30 minutos",
            subtitle: "Lectura sin distracciones",
            symbolName: "text.book.closed.fill"
        ),
        HabitSuggestion(
            id: "meditate",
            title: "Meditar 15 minutos",
            subtitle: "Sesión de atención plena",
            symbolName: "brain.head.profile"
        ),
        HabitSuggestion(
            id: "walk",
            title: "Caminar 30 minutos",
            subtitle: "Actividad física al aire libre",
            symbolName: "figure.walk"
        )
    ]

    public static let habitSymbolChoices: [String] = [
        "checkmark.circle.fill",
        "book.fill",
        "dumbbell.fill",
        "snowflake",
        "text.book.closed.fill",
        "brain.head.profile",
        "figure.walk",
        "laptopcomputer",
        "pencil.and.outline",
        "flame.fill"
    ]

    public static let rewardSiteSuggestions: [RewardSiteSuggestion] = [
        RewardSiteSuggestion(id: "instagram", title: "Instagram", host: "instagram.com"),
        RewardSiteSuggestion(id: "youtube", title: "YouTube", host: "youtube.com"),
        RewardSiteSuggestion(id: "x", title: "X / Twitter", host: "x.com"),
        RewardSiteSuggestion(id: "reddit", title: "Reddit", host: "reddit.com"),
        RewardSiteSuggestion(id: "tiktok", title: "TikTok", host: "tiktok.com"),
        RewardSiteSuggestion(id: "twitch", title: "Twitch", host: "twitch.tv"),
        RewardSiteSuggestion(id: "facebook", title: "Facebook", host: "facebook.com")
    ]

    public static let commitmentDurationOptions: [CommitmentDurationOption] = [
        CommitmentDurationOption(days: 7, label: "1 semana"),
        CommitmentDurationOption(days: 14, label: "2 semanas"),
        CommitmentDurationOption(days: 30, label: "1 mes"),
        CommitmentDurationOption(days: 90, label: "3 meses"),
        CommitmentDurationOption(days: 180, label: "6 meses"),
        CommitmentDurationOption(days: 365, label: "1 año")
    ]

    public static let timedDurationPresetsMinutes: [Int] = [10, 15, 20, 30, 45, 60]
}

public enum TimeRemainingFormatter {
    public static func format(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else {
            return "00:00"
        }
        let totalSeconds = Int(ceil(seconds))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let remainingSeconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%02d:%02d:%02d", hours, minutes, remainingSeconds)
        }
        return String(format: "%02d:%02d", minutes, remainingSeconds)
    }
}

public enum RewardPresentation {
    private static let shortDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "es")
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()

    public static func grantSummary(for grant: UnlockGrant) -> String {
        switch grant {
        case .timed(let duration):
            let minutes = max(1, Int(round(duration / 60)))
            return "\(minutes) min al desbloquear"
        case .restOfDay:
            return "Por el resto del día"
        }
    }

    public static func unlockActionTitle(for grant: UnlockGrant) -> String {
        switch grant {
        case .timed(let duration):
            let minutes = max(1, Int(round(duration / 60)))
            return "Desbloquear (\(minutes) min)"
        case .restOfDay:
            return "Desbloquear hoy"
        }
    }

    public static func conditionSummary(for condition: UnlockCondition) -> String {
        switch condition {
        case .daily(let requiredIDs):
            let count = requiredIDs.count
            return count == 1 ? "Diaria · 1 hábito hoy" : "Diaria · \(count) hábitos hoy"
        case .periodic(let period, let targets):
            let periodName = period == .weekly ? "Semanal" : "Mensual"
            let count = targets.count
            return count == 1 ? "\(periodName) · 1 meta" : "\(periodName) · \(count) metas"
        }
    }

    public static func hostsCountLabel(for hosts: [String]) -> String {
        hosts.count == 1 ? "1 sitio" : "\(hosts.count) sitios"
    }

    public static func commitmentSummary(for commitment: Commitment, at now: Date) -> String {
        let dateText = shortDateFormatter.string(from: commitment.endsAt)
        guard commitment.isActive(at: now) else {
            return "Compromiso vencido el \(dateText)"
        }
        let remainingDays = max(1, Int(ceil(commitment.endsAt.timeIntervalSince(now) / (24 * 3600))))
        let dayLabel = remainingDays == 1 ? "día" : "días"
        return "Compromiso activo · \(remainingDays) \(dayLabel) restantes (hasta \(dateText))"
    }
}

public enum RewardFormDefaults {
    public static func defaultTargetDays(for period: RecurrencePeriod) -> Int {
        switch period {
        case .weekly:
            return 4
        case .monthly:
            return 15
        }
    }

    public static func resolvedTargetDays(
        existing: [UUID: Int],
        selectedHabitIDs: Set<UUID>,
        period: RecurrencePeriod
    ) -> [UUID: Int] {
        var result = existing
        let cap = period.maxRequiredDays
        let fallback = defaultTargetDays(for: period)
        for (id, value) in result {
            result[id] = min(max(value, 1), cap)
        }
        for id in selectedHabitIDs where result[id] == nil {
            result[id] = fallback
        }
        return result
    }
}

public enum RewardHostListEditor {
    public static func parseInput(_ raw: String) -> [String] {
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;"))
        return raw
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    public static func append(_ raw: String, to current: [String]) -> (hosts: [String], duplicate: String?) {
        let tokens = parseInput(raw)
        var result = current
        var seen = Set(current.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        var firstDuplicate: String?

        for token in tokens {
            if seen.insert(token).inserted {
                result.append(token)
            } else if firstDuplicate == nil {
                firstDuplicate = token
            }
        }
        return (result, firstDuplicate)
    }

    public static func remove(_ host: String, from current: [String]) -> [String] {
        let target = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return current.filter { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != target }
    }

    public static func toggleSuggestion(
        _ suggestion: RewardSiteSuggestion,
        in current: [String]
    ) -> [String] {
        let normalized = suggestion.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if current.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalized }) {
            return remove(normalized, from: current)
        }
        return current + [normalized]
    }

    public static func mergedForSubmit(hosts: [String], pendingInput: String) -> [String] {
        append(pendingInput, to: hosts).hosts
    }
}

public enum AppErrorPresenter {
    public static func isHelperUnavailable(_ error: Error) -> Bool {
        if case let .rollbackFailed(enforcementError, _, revertError) = error as? TollError {
            if isSocketUnavailable(unwrapUnderlyingError(enforcementError)) {
                return true
            }
            if let revertError, isSocketUnavailable(unwrapUnderlyingError(revertError)) {
                return true
            }
            return false
        }
        return isSocketUnavailable(unwrapUnderlyingError(error))
    }

    private static func isSocketUnavailable(_ root: Error) -> Bool {
        guard case let HelperTransportError.socketFailed(operation, code) = root else {
            return false
        }
        return operation == "connect" && (code == ENOENT || code == ECONNREFUSED || code == EACCES)
    }

    public static func message(
        for error: Error,
        commands: AppBundleCommands = AppBundleLocator.resolve()
    ) -> String {
        // Always surface critical rollback failure BEFORE generic helper-unavailable copy!
        if case .rollbackFailed = error as? TollError {
            if isHelperUnavailable(error) {
                return "Error crítico: falló la actualización del bloqueo y el helper privilegiado dejó de responder, por lo que no se pudo confirmar la reversión en /etc/hosts. Verifica el helper (\(commands.installHelperCommand)) y pulsa Reintentar."
            }
            return "Error crítico: falló la actualización del bloqueo y no se pudo confirmar la reversión en /etc/hosts. Pulsa Reintentar para sincronizar con el helper privilegiado."
        }

        if isHelperUnavailable(error) {
            let root = unwrapUnderlyingError(error)
            let locationHint = commands.isRunningFromAppBundle
                ? "Ejecuta en Terminal"
                : "Desde la carpeta del repositorio, ejecuta"
            if case let HelperTransportError.socketFailed(_, code) = root, code == EACCES {
                return "No hay permisos para conectar con el helper privilegiado. \(locationHint) \(commands.installHelperCommand) desde tu usuario."
            }
            return "El helper privilegiado no está activo. \(locationHint) \(commands.installHelperCommand) para aplicar el bloqueo."
        }

        if let tollError = error as? TollError {
            switch tollError {
            case .invalidHabitTitle:
                return "Ingresa un nombre válido para el hábito."
            case .invalidRewardTitle:
                return "Ingresa un título válido para la recompensa."
            case .invalidRewardHost(let host):
                if host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return "Agrega al menos un dominio raíz válido (por ejemplo, instagram.com o youtube.com)."
                }
                return "El dominio \"\(host)\" no es válido. Usa un host raíz como instagram.com o youtube.com."
            case .protectedSystemDomain(let host):
                return "No se puede bloquear \"\(host)\" porque es un dominio crítico del sistema."
            case .duplicateRewardHost(let host):
                return "El dominio \(host) ya está incluido en esta u otra recompensa."
            case .invalidCondition:
                return "Revisa las condiciones de hábitos y días requeridos para esta recompensa."
            case .invalidGrant:
                return "La duración de desbloqueo seleccionada no es válida."
            case .invalidCommitment:
                return "La duración del compromiso debe ser mayor a la fecha actual."
            case .invalidCommitmentRenewal:
                return "La nueva fecha de compromiso debe extender el vencimiento actual."
            case .onboardingIncomplete:
                return "Agrega al menos un hábito y una recompensa antes de activar HabitToll."
            case .habitNotFound:
                return "No se encontró el hábito seleccionado."
            case .rewardNotFound:
                return "No se encontró la recompensa seleccionada."
            case .commitmentActive:
                return "Este compromiso sigue activo; no se puede editar ni eliminar hasta su vencimiento."
            case .habitLockedForCurrentPeriod:
                return "Este hábito ya se utilizó para desbloquear una recompensa en el período actual."
            case .rewardNotEligibleForUnlock:
                return "Todavía no cumples los requisitos activos para desbloquear esta recompensa."
            case .unlockAlreadyUsedForPeriod:
                return "Ya utilizaste el desbloqueo disponible para esta recompensa en el período actual."
            case .corruptedOrUnreadableState:
                return "No se pudo leer el estado local guardado. El sistema permanece en modo seguro (fail-closed)."
            case .persistenceFailed:
                return "No se pudo guardar el estado local en disco."
            case .rollbackFailed:
                return "Error crítico: falló la actualización del bloqueo y no se pudo confirmar la reversión en /etc/hosts. Pulsa Reintentar para sincronizar con el helper privilegiado."
            case .enforcementFailed(let underlying):
                return message(for: underlying, commands: commands)
            }
        }

        let root = unwrapUnderlyingError(error)
        if let transportError = root as? HelperTransportError {
            switch transportError {
            case let .serverError(code, _):
                switch code {
                case .unauthorized:
                    return "El helper privilegiado rechazó la conexión por permisos de usuario."
                case .malformedHosts:
                    return "Los marcadores de HabitToll en /etc/hosts están dañados. Restaura un respaldo limpio de /var/backups/habittoll con \(commands.restoreFromBackupCommand) o corrige los marcadores manualmente."
                case .invalidDomain, .invalidRequest:
                    return "El helper rechazó la operación por validación de seguridad."
                case .operationFailed:
                    return "El helper no pudo actualizar /etc/hosts o vaciar la caché DNS. Pulsa Reintentar."
                }
            default:
                return "No se pudo comunicar con el helper privilegiado. Pulsa Reintentar para verificar el estado."
            }
        }

        if let blockerError = root as? BlockerError {
            switch blockerError {
            case .protectedSystemDomain(let host):
                return "No se puede bloquear \"\(host)\" porque es un dominio crítico del sistema."
            case .malformedBlockMarkers:
                return "Los marcadores de HabitToll en /etc/hosts están dañados. Restaura un respaldo limpio de /var/backups/habittoll con \(commands.restoreFromBackupCommand) o corrige los marcadores manualmente."
            default:
                break
            }
        }

        return "No se pudo confirmar el estado del bloqueo. Pulsa Reintentar para sincronizar con el helper."
    }

    private static func unwrapUnderlyingError(_ error: Error) -> Error {
        if let tollError = error as? TollError {
            switch tollError {
            case .enforcementFailed(let underlying),
                 .persistenceFailed(let underlying),
                 .corruptedOrUnreadableState(let underlying):
                return unwrapUnderlyingError(underlying)
            case .rollbackFailed(let enforcementError, _, _):
                return unwrapUnderlyingError(enforcementError)
            default:
                return tollError
            }
        }
        return error
    }
}
