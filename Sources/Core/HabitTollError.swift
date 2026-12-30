public enum HabitTollError: Error {
    case blockEnforcementFailed(underlying: Error)
    case persistenceFailed(underlying: Error)
    case unblockFailed(underlying: Error)
    case rollbackFailed(unblockError: Error, persistError: Error?, reblockError: Error?)
}
