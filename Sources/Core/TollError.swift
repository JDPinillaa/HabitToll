import Foundation

public enum TollError: Error {
    case invalidHabitTitle
    case invalidRewardTitle
    case invalidRewardHost(String)
    case protectedSystemDomain(String)
    case duplicateRewardHost(String)
    case invalidCondition(String)
    case invalidGrant
    case invalidCommitment
    case invalidCommitmentRenewal
    case onboardingIncomplete
    case habitNotFound(UUID)
    case rewardNotFound(UUID)
    case commitmentActive(rewardID: UUID)
    case habitLockedForCurrentPeriod(habitID: UUID)
    case rewardNotEligibleForUnlock(rewardID: UUID)
    case unlockAlreadyUsedForPeriod(rewardID: UUID)
    case corruptedOrUnreadableState(underlying: Error)
    case enforcementFailed(underlying: Error)
    case persistenceFailed(underlying: Error)
    case rollbackFailed(enforcementError: Error, persistError: Error?, revertEnforcementError: Error?)
}
