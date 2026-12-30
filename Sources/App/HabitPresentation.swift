import Blocker
import Core
import Darwin
import Foundation
import HelperCore

public enum HabitPresentation {
    public static func title(for habit: Habit) -> String {
        switch habit {
        case .coldShower:
            return "Ducha fría"
        case .gym:
            return "Ir al gimnasio"
        case .studyOneHour:
            return "Estudiar 1 hora"
        }
    }

    public static func subtitle(for habit: Habit) -> String {
        switch habit {
        case .coldShower:
            return "Completar una ducha con agua fría"
        case .gym:
            return "Completar una sesión de entrenamiento"
        case .studyOneHour:
            return "Completar 60 minutos de estudio"
        }
    }

    public static func symbolName(for habit: Habit) -> String {
        switch habit {
        case .coldShower:
            return "snowflake"
        case .gym:
            return "dumbbell.fill"
        case .studyOneHour:
            return "book.fill"
        }
    }
}

public enum TimeRemainingFormatter {
    public static func format(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else {
            return "00:00"
        }
        let totalSeconds = Int(ceil(seconds))
        let minutes = totalSeconds / 60
        let remainingSeconds = totalSeconds % 60
        return String(format: "%02d:%02d", minutes, remainingSeconds)
    }
}

public enum AppErrorPresenter {
    public static func isHelperUnavailable(_ error: Error) -> Bool {
        let root = unwrapUnderlyingError(error)
        guard case let HelperTransportError.socketFailed(operation, code) = root else {
            return false
        }
        return operation == "connect" && (code == ENOENT || code == ECONNREFUSED || code == EACCES)
    }

    public static func message(for error: Error) -> String {
        if case .rollbackFailed = error as? HabitTollError {
            return "Error crítico: falló el desbloqueo y no se pudo confirmar el rebloqueo en /etc/hosts. Pulsa Reintentar para forzar el bloqueo o verifica el estado del helper privilegiado."
        }

        if case .persistenceFailed = error as? HabitTollError {
            return "El bloqueo se aplicó correctamente, pero no se pudo guardar el estado local."
        }

        let root = unwrapUnderlyingError(error)
        if let transportError = root as? HelperTransportError {
            switch transportError {
            case let .socketFailed(operation, code)
                where operation == "connect" && (code == ENOENT || code == ECONNREFUSED):
                return "El helper privilegiado no está activo. Desde la carpeta del repositorio, compila e instala el helper con sudo ./scripts/install-helper.sh para aplicar el bloqueo."
            case let .socketFailed(operation, code) where operation == "connect" && code == EACCES:
                return "No hay permisos para conectar con el helper privilegiado. Desde la carpeta del repositorio, reinstálalo desde tu usuario con sudo ./scripts/install-helper.sh."
            case let .serverError(code, _):
                switch code {
                case .unauthorized:
                    return "El helper privilegiado rechazó la conexión por permisos de usuario."
                case .malformedHosts:
                    return "Los marcadores de HabitToll en /etc/hosts están dañados. Desde la carpeta del repositorio, restaura un respaldo limpio de /var/backups/habittoll con sudo ./scripts/restore-hosts.sh --from-backup <archivo> o corrige los marcadores manualmente."
                case .invalidDomain, .invalidRequest:
                    return "El helper rechazó la operación por validación de seguridad."
                case .operationFailed:
                    return "El helper no pudo actualizar /etc/hosts o vaciar la caché DNS. Pulsa Reintentar."
                }
            default:
                return "No se pudo comunicar con el helper privilegiado. Pulsa Reintentar para verificar el estado."
            }
        }

        if case .malformedBlockMarkers = root as? BlockerError {
            return "Los marcadores de HabitToll en /etc/hosts están dañados. Desde la carpeta del repositorio, restaura un respaldo limpio de /var/backups/habittoll con sudo ./scripts/restore-hosts.sh --from-backup <archivo> o corrige los marcadores manualmente."
        }

        return "No se pudo confirmar el estado del bloqueo. Pulsa Reintentar para sincronizar con el helper."
    }

    private static func unwrapUnderlyingError(_ error: Error) -> Error {
        if let coreError = error as? HabitTollError {
            switch coreError {
            case .blockEnforcementFailed(let underlying),
                 .persistenceFailed(let underlying),
                 .unblockFailed(let underlying):
                return unwrapUnderlyingError(underlying)
            case .rollbackFailed(let unblockError, _, _):
                return unwrapUnderlyingError(unblockError)
            }
        }
        return error
    }
}
