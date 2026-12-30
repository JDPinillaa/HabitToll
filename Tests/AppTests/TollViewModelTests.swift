import Blocker
import Core
import Darwin
import Foundation
import HelperCore
import XCTest
@testable import HabitTollApp

@MainActor
final class TollViewModelTests: XCTestCase {
    private var clock: FakeV2AppClock!
    private var calendar: Calendar!
    private var store: FakeV2AppStateStore!
    private var blocker: FakeV2AppHostBlocker!
    private var service: TollEngineService!
    private var viewModel: TollViewModel!

    override func setUp() async throws {
        try await super.setUp()
        var iso = Calendar(identifier: .iso8601)
        iso.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar = iso
        // 2026-01-05 is a Monday in ISO-8601
        clock = FakeV2AppClock(now: makeDate(year: 2026, month: 1, day: 5, hour: 9, minute: 0))
        store = FakeV2AppStateStore()
        blocker = FakeV2AppHostBlocker()
        let engine = TollEngine(
            clock: clock,
            calendar: calendar,
            store: store,
            hostBlocker: blocker
        )
        service = TollEngineService(engine: engine, clock: clock, calendar: calendar)
        viewModel = TollViewModel(
            service: service,
            clock: clock,
            calendar: calendar
        )
    }

    func testStartsUnverifiedAndEntersOnboardingOnFreshInstall() async {
        XCTAssertEqual(viewModel.enforcementState, .unverified)
        XCTAssertTrue(viewModel.shouldShowOnboarding)
        XCTAssertFalse(viewModel.canMutate)
        XCTAssertEqual(viewModel.statusHeadline, "Estado de bloqueo no verificado")

        await viewModel.reconcile()

        XCTAssertEqual(viewModel.enforcementState, .confirmed)
        XCTAssertTrue(viewModel.shouldShowOnboarding)
        XCTAssertTrue(viewModel.canMutate)
        XCTAssertTrue(viewModel.habits.isEmpty)
        XCTAssertTrue(viewModel.rewards.isEmpty)
        XCTAssertNil(viewModel.errorMessage)
    }

    func testOnboardingCustomHabitsMultipleRewardsAndEnforcementOffMainThread() async {
        await viewModel.reconcile()

        let addedStudy = await viewModel.addHabit(
            title: "Estudiar 1 hora",
            subtitle: "Enfoque profundo",
            symbolName: "book.fill"
        )
        let addedCold = await viewModel.addHabit(
            title: "Ducha fría",
            subtitle: "",
            symbolName: "snowflake"
        )
        XCTAssertTrue(addedStudy)
        XCTAssertTrue(addedCold)
        XCTAssertEqual(viewModel.habits.count, 2)

        let studyID = viewModel.habits[0].id
        let coldID = viewModel.habits[1].id

        // Reward 1: Daily timed (20 min) for Instagram
        let addedIG = await viewModel.addReward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [studyID]),
            grant: .timed(duration: 20 * 60),
            commitmentDays: 30
        )
        // Reward 2: Daily rest-of-day for YouTube
        let addedYT = await viewModel.addReward(
            title: "YouTube",
            hosts: ["youtube.com"],
            condition: .daily(requiredHabitIDs: [studyID, coldID]),
            grant: .restOfDay,
            commitmentDays: 90
        )
        XCTAssertTrue(addedIG)
        XCTAssertTrue(addedYT)

        let finished = await viewModel.completeOnboarding()
        XCTAssertTrue(finished)
        XCTAssertFalse(viewModel.shouldShowOnboarding)
        XCTAssertEqual(viewModel.blockedHosts, ["instagram.com", "youtube.com"])
        XCTAssertTrue(blocker.calledOnMainThread.allSatisfy { !$0 })

        let igReward = viewModel.rewards[0]
        let ytReward = viewModel.rewards[1]

        // Complete study -> Instagram becomes ready (still blocked), then user manually unlocks Instagram (20 min) while YouTube remains blocked
        await viewModel.toggleHabit(studyID)
        XCTAssertEqual(viewModel.blockedHosts, ["instagram.com", "youtube.com"])
        XCTAssertTrue(viewModel.canUnlockReward(igReward.id))
        XCTAssertFalse(viewModel.canUnlockReward(ytReward.id))

        let unlockedIG = await viewModel.unlockReward(id: igReward.id)
        XCTAssertTrue(unlockedIG)
        XCTAssertEqual(viewModel.blockedHosts, ["youtube.com"])
        XCTAssertEqual(viewModel.formattedRemainingTime(for: igReward.id), "20:00")
        XCTAssertNil(viewModel.formattedRemainingTime(for: ytReward.id))
        XCTAssertFalse(viewModel.canDeleteHabit(studyID))
        XCTAssertFalse(viewModel.canModifyReward(igReward))

        // Tick 5 min 15 s -> Instagram countdown updates live without calling blocker
        blocker.reset()
        clock.advance(by: 5 * 60 + 15)
        await viewModel.tick()
        XCTAssertEqual(viewModel.formattedRemainingTime(for: igReward.id), "14:45")
        XCTAssertTrue(blocker.appliedHostSets.isEmpty)

        // Tick past 20 min -> Instagram auto-relocks
        clock.advance(by: 14 * 60 + 45)
        await viewModel.tick()
        XCTAssertEqual(viewModel.blockedHosts, ["instagram.com", "youtube.com"])
        XCTAssertNil(viewModel.formattedRemainingTime(for: igReward.id))
        XCTAssertEqual(blocker.appliedHostSets.last, ["instagram.com", "youtube.com"])
    }

    func testPeriodicWeeklyRewardTracksCountsAndUnlocksRestOfDay() async {
        await viewModel.reconcile()
        _ = await viewModel.addHabit(title: "Estudiar", subtitle: "", symbolName: "book.fill")
        _ = await viewModel.addHabit(title: "Ducha fría", subtitle: "", symbolName: "snowflake")
        let studyID = viewModel.habits[0].id
        let coldID = viewModel.habits[1].id

        let added = await viewModel.addReward(
            title: "Twitch",
            hosts: ["twitch.tv"],
            condition: .periodic(
                period: .weekly,
                targets: [
                    HabitTarget(habitID: studyID, requiredDays: 2),
                    HabitTarget(habitID: coldID, requiredDays: 1)
                ]
            ),
            grant: .restOfDay,
            commitmentDays: 30
        )
        XCTAssertTrue(added)
        _ = await viewModel.completeOnboarding()
        let twitchID = viewModel.rewards[0].id

        // Day 1 (Monday): complete both -> study 1/2, cold 1/1 -> still blocked
        await viewModel.toggleHabit(studyID)
        await viewModel.toggleHabit(coldID)
        XCTAssertEqual(viewModel.blockedHosts, ["twitch.tv"])
        XCTAssertEqual(viewModel.rewardProgress[twitchID]?.habitCounts[studyID], 1)
        XCTAssertEqual(viewModel.rewardProgress[twitchID]?.habitCounts[coldID], 1)

        // Day 2 (Tuesday): complete study -> study 2/2, cold 1/1 -> ready, then user unlocks for rest of day!
        clock.set(makeDate(year: 2026, month: 1, day: 6, hour: 10, minute: 0))
        await viewModel.tick()
        await viewModel.toggleHabit(studyID)
        XCTAssertEqual(viewModel.blockedHosts, ["twitch.tv"])
        XCTAssertTrue(viewModel.canUnlockReward(twitchID))

        let unlockedTwitch = await viewModel.unlockReward(id: twitchID)
        XCTAssertTrue(unlockedTwitch)
        XCTAssertEqual(viewModel.blockedHosts, [])
        // 14 hours remaining until midnight -> formatted as HH:MM:SS
        XCTAssertEqual(viewModel.formattedRemainingTime(for: twitchID), "14:00:00")
    }

    func testCommitmentLockPreventsDeletionAndRenewalExtendsAfterExpiry() async {
        await viewModel.reconcile()
        _ = await viewModel.addHabit(title: "Leer", subtitle: "", symbolName: "book.fill")
        let readID = viewModel.habits[0].id
        _ = await viewModel.addReward(
            title: "Reddit",
            hosts: ["reddit.com"],
            condition: .daily(requiredHabitIDs: [readID]),
            grant: .timed(duration: 15 * 60),
            commitmentDays: 7
        )
        _ = await viewModel.completeOnboarding()
        let reward = viewModel.rewards[0]

        // Active commitment -> cannot delete or edit
        XCTAssertFalse(viewModel.canModifyReward(reward))
        await viewModel.removeReward(id: reward.id)
        XCTAssertEqual(viewModel.rewards.count, 1)
        XCTAssertNotNil(viewModel.errorMessage)

        // Advance past 7-day commitment expiry -> commitmentExpired, can renew or delete
        clock.advance(by: 7 * 24 * 3600 + 60)
        await viewModel.tick()
        XCTAssertEqual(viewModel.rewardProgress[reward.id]?.status, .commitmentExpired)
        XCTAssertTrue(viewModel.canModifyReward(reward))
        XCTAssertEqual(viewModel.blockedHosts, [])

        // Renew for 30 more days -> active & blocked again
        let renewed = await viewModel.renewReward(id: reward.id, extensionDays: 30)
        XCTAssertTrue(renewed)
        XCTAssertEqual(viewModel.blockedHosts, ["reddit.com"])
        XCTAssertFalse(viewModel.canModifyReward(viewModel.rewards[0]))
    }

    func testHelperUnavailableMarksUnverifiedAndPresentsRecoveryGuidance() async {
        await viewModel.reconcile()
        blocker.nextError = HelperTransportError.socketFailed(operation: "connect", code: ENOENT)

        let added = await viewModel.addHabit(title: "Estudiar", subtitle: "", symbolName: "book.fill")
        XCTAssertFalse(added)
        XCTAssertEqual(viewModel.enforcementState, .unverified)
        XCTAssertTrue(viewModel.isHelperUnavailable)
        XCTAssertFalse(viewModel.canMutate)
        XCTAssertEqual(viewModel.statusHeadline, "Estado de bloqueo no verificado")
        XCTAssertTrue(viewModel.errorMessage?.contains("install-helper.sh") == true)
    }

    func testProtectedSystemDomainRejectedWithClearSpanishMessage() async {
        await viewModel.reconcile()
        _ = await viewModel.addHabit(title: "Estudiar", subtitle: "", symbolName: "book.fill")
        let studyID = viewModel.habits[0].id

        let added = await viewModel.addReward(
            title: "Apple",
            hosts: ["apple.com"],
            condition: .daily(requiredHabitIDs: [studyID]),
            grant: .timed(duration: 20 * 60),
            commitmentDays: 30
        )
        XCTAssertFalse(added)
        XCTAssertTrue(viewModel.rewards.isEmpty)
        XCTAssertTrue(viewModel.errorMessage?.contains("sistema") == true)
    }

    func testRecoveryMessagesSeparateFailClosedRollbackFromRestoreBackupAndFormatTimes() {
        let rollbackMsg = AppErrorPresenter.message(
            for: TollError.rollbackFailed(
                enforcementError: HelperTransportError.truncatedFrame,
                persistError: nil,
                revertEnforcementError: HelperTransportError.truncatedFrame
            )
        )
        XCTAssertFalse(rollbackMsg.contains("restore-hosts.sh"))

        let malformedMsg = AppErrorPresenter.message(
            for: HelperTransportError.serverError(code: .malformedHosts, message: "Malformed")
        )
        XCTAssertTrue(malformedMsg.contains("--from-backup"))

        XCTAssertEqual(TimeRemainingFormatter.format(1200), "20:00")
        XCTAssertEqual(TimeRemainingFormatter.format(65), "01:05")
        XCTAssertEqual(TimeRemainingFormatter.format(3661), "01:01:01")
        XCTAssertEqual(TimeRemainingFormatter.format(0), "00:00")
    }

    func testRollbackFailedCausedByHelperOutagePreservesCriticalRollbackWarning() {
        let rollbackHelperOutage = TollError.rollbackFailed(
            enforcementError: HelperTransportError.socketFailed(operation: "connect", code: ENOENT),
            persistError: nil,
            revertEnforcementError: HelperTransportError.socketFailed(operation: "connect", code: ENOENT)
        )

        XCTAssertTrue(AppErrorPresenter.isHelperUnavailable(rollbackHelperOutage))
        let msg = AppErrorPresenter.message(for: rollbackHelperOutage)
        XCTAssertTrue(msg.contains("Error crítico"), "Must preserve critical rollback warning, got: \(msg)")
        XCTAssertTrue(msg.contains("reversión"), "Must warn that rollback could not be confirmed, got: \(msg)")
        XCTAssertTrue(msg.contains("install-helper.sh"), "Must still include helper recovery hint, got: \(msg)")
        XCTAssertFalse(msg.contains("restore-hosts.sh"), "Must never recommend restore-hosts.sh on rollbackFailed")

        // Also when helper died specifically during the revert call
        let revertOutage = TollError.rollbackFailed(
            enforcementError: HelperTransportError.truncatedFrame,
            persistError: nil,
            revertEnforcementError: HelperTransportError.socketFailed(operation: "connect", code: ECONNREFUSED)
        )
        XCTAssertTrue(AppErrorPresenter.isHelperUnavailable(revertOutage))
        let revertMsg = AppErrorPresenter.message(for: revertOutage)
        XCTAssertTrue(revertMsg.contains("Error crítico"))
        XCTAssertTrue(revertMsg.contains("install-helper.sh"))
        XCTAssertFalse(revertMsg.contains("restore-hosts.sh"))
    }

    func testActivateOnboardingCommitsDraftAtomicallyWithoutIntermediateUnblock() async {
        await viewModel.reconcile()
        blocker.reset()

        let study = HabitItem(title: "Estudiar 1 hora", symbolName: "book.fill")
        let reward = Reward(
            title: "YouTube",
            hosts: ["youtube.com"],
            condition: .daily(requiredHabitIDs: [study.id]),
            grant: .restOfDay,
            commitment: Commitment(
                startedAt: clock.now(),
                endsAt: clock.now().addingTimeInterval(30 * 24 * 3600)
            )
        )

        let activated = await viewModel.activateOnboarding(habits: [study], rewards: [reward])
        XCTAssertTrue(activated)
        XCTAssertFalse(viewModel.shouldShowOnboarding)
        XCTAssertEqual(viewModel.blockedHosts, ["youtube.com"])
        // Only one enforcement call: blocking youtube.com directly, no intermediate .unblock ([])
        XCTAssertEqual(blocker.appliedHostSets, [["youtube.com"]])
    }

    func testTickSkipsWhileMutationIsInFlightPreventingStaleOverwrite() async {
        let gatedService = GatedTollService(clock: clock, calendar: calendar)
        let gatedVM = TollViewModel(service: gatedService, clock: clock, calendar: calendar)
        await gatedVM.reconcile()
        XCTAssertEqual(gatedVM.enforcementState, .confirmed)

        // Start a slow mutation that suspends inside the service while isBusy == true
        await gatedService.armSuspendNextMutation()
        let mutationTask = Task {
            await gatedVM.addHabit(title: "Meditar", subtitle: "", symbolName: "brain.head.profile")
        }
        await gatedService.waitUntilSuspended()
        XCTAssertTrue(gatedVM.isBusy)

        // Advance day and fire tick() while mutation is in flight -> must NOT race or call reconcile
        clock.advance(by: 24 * 3600)
        await gatedVM.tick()
        let calls = await gatedService.reconcileCalls
        XCTAssertEqual(calls, 1)

        await gatedService.resumeSuspendedMutation()
        let ok = await mutationTask.value
        XCTAssertTrue(ok)
        XCTAssertEqual(gatedVM.habits.count, 1)
    }

    func testPeriodicTargetDaysDefaultsPopulateFourWeeklyAndFifteenMonthly() {
        let h1 = UUID()
        let h2 = UUID()

        let weekly = RewardFormDefaults.resolvedTargetDays(
            existing: [:],
            selectedHabitIDs: [h1, h2],
            period: .weekly
        )
        XCTAssertEqual(weekly[h1], 4)
        XCTAssertEqual(weekly[h2], 4)

        let monthly = RewardFormDefaults.resolvedTargetDays(
            existing: [h1: 6],
            selectedHabitIDs: [h1, h2],
            period: .monthly
        )
        XCTAssertEqual(monthly[h1], 6)
        XCTAssertEqual(monthly[h2], 15)

        // Switching monthly -> weekly clamps 15 down to 7
        let clampedWeekly = RewardFormDefaults.resolvedTargetDays(
            existing: [h1: 20, h2: 15],
            selectedHabitIDs: [h1, h2],
            period: .weekly
        )
        XCTAssertEqual(clampedWeekly[h1], 7)
        XCTAssertEqual(clampedWeekly[h2], 7)
    }

    func testMultiHostRewardBlocksUnlocksAndRelocksAllHostsTogether() async {
        await viewModel.reconcile()
        _ = await viewModel.addHabit(title: "Estudiar", subtitle: "", symbolName: "book.fill")
        let studyID = viewModel.habits[0].id

        let added = await viewModel.addReward(
            title: "Redes sociales",
            hosts: ["instagram.com", "tiktok.com", "x.com"],
            condition: .daily(requiredHabitIDs: [studyID]),
            grant: .timed(duration: 20 * 60),
            commitmentDays: 30
        )
        XCTAssertTrue(added)
        _ = await viewModel.completeOnboarding()

        XCTAssertEqual(viewModel.blockedHosts, ["instagram.com", "tiktok.com", "x.com"])
        XCTAssertEqual(viewModel.statusHeadline, "3 sitios bloqueados")
        XCTAssertEqual(viewModel.rewards.first?.hosts, ["instagram.com", "tiktok.com", "x.com"])

        // Completing required habit makes reward ready; manual unlock releases ALL hosts together
        await viewModel.toggleHabit(studyID)
        let rewardID = viewModel.rewards[0].id
        XCTAssertEqual(viewModel.blockedHosts, ["instagram.com", "tiktok.com", "x.com"])
        XCTAssertTrue(viewModel.canUnlockReward(rewardID))

        let unlocked = await viewModel.unlockReward(id: rewardID)
        XCTAssertTrue(unlocked)
        XCTAssertEqual(viewModel.blockedHosts, [])
        XCTAssertEqual(viewModel.formattedRemainingTime(for: rewardID), "20:00")

        // Expiring the shared window re-blocks ALL hosts together
        clock.advance(by: 20 * 60)
        await viewModel.tick()
        XCTAssertEqual(viewModel.blockedHosts, ["instagram.com", "tiktok.com", "x.com"])
        XCTAssertEqual(blocker.appliedHostSets.last, ["instagram.com", "tiktok.com", "x.com"])
    }

    func testEditingExpiredMultiHostRewardUpdatesFullHostList() async {
        await viewModel.reconcile()
        _ = await viewModel.addHabit(title: "Estudiar", subtitle: "", symbolName: "book.fill")
        let studyID = viewModel.habits[0].id

        _ = await viewModel.addReward(
            title: "Entretenimiento",
            hosts: ["youtube.com", "twitch.tv"],
            condition: .daily(requiredHabitIDs: [studyID]),
            grant: .restOfDay,
            commitmentDays: 7
        )
        _ = await viewModel.completeOnboarding()

        // Expire commitment and update host list (remove twitch.tv, add reddit.com)
        clock.advance(by: 7 * 24 * 3600 + 60)
        await viewModel.tick()
        var updated = viewModel.rewards[0]
        updated.hosts = ["youtube.com", "reddit.com"]
        updated.commitment = Commitment(
            startedAt: clock.now(),
            endsAt: clock.now().addingTimeInterval(30 * 24 * 3600)
        )

        let ok = await viewModel.updateReward(updated)
        XCTAssertTrue(ok)
        XCTAssertEqual(viewModel.rewards[0].hosts, ["youtube.com", "reddit.com"])
        XCTAssertEqual(viewModel.blockedHosts, ["youtube.com", "reddit.com"])
    }

    func testRewardHostListEditorParsesTogglesDeduplicatesAndMergesPendingInput() {
        let initial = RewardHostListEditor.append("Instagram.COM, tiktok.com", to: [])
        XCTAssertEqual(initial.hosts, ["instagram.com", "tiktok.com"])
        XCTAssertNil(initial.duplicate)

        // Duplicate rejected within same reward
        let dup = RewardHostListEditor.append("INSTAGRAM.com", to: initial.hosts)
        XCTAssertEqual(dup.hosts, ["instagram.com", "tiktok.com"])
        XCTAssertEqual(dup.duplicate, "instagram.com")

        // Toggling suggestion removes existing host, then adds a new one
        let igSuggestion = RewardSiteSuggestion(id: "instagram", title: "Instagram", host: "instagram.com")
        let ytSuggestion = RewardSiteSuggestion(id: "youtube", title: "YouTube", host: "youtube.com")
        let toggledOff = RewardHostListEditor.toggleSuggestion(igSuggestion, in: initial.hosts)
        XCTAssertEqual(toggledOff, ["tiktok.com"])
        let toggledOn = RewardHostListEditor.toggleSuggestion(ytSuggestion, in: toggledOff)
        XCTAssertEqual(toggledOn, ["tiktok.com", "youtube.com"])

        // mergedForSubmit includes untoggled pending input without duplicating existing hosts
        let merged = RewardHostListEditor.mergedForSubmit(
            hosts: toggledOn,
            pendingInput: "x.com, tiktok.com"
        )
        XCTAssertEqual(merged, ["tiktok.com", "youtube.com", "x.com"])

        // Empty host error message guides user to add at least one root host
        let emptyHostMsg = AppErrorPresenter.message(for: TollError.invalidRewardHost(""))
        XCTAssertTrue(emptyHostMsg.contains("al menos un dominio"))
        XCTAssertEqual(RewardPresentation.hostsCountLabel(for: merged), "3 sitios")
    }

    func testCompletingHabitsMakesRewardReadyAndManualUnlockStartsTimerOnDemand() async {
        await viewModel.reconcile()
        _ = await viewModel.addHabit(title: "Estudiar", subtitle: "", symbolName: "book.fill")
        let studyID = viewModel.habits[0].id
        _ = await viewModel.addReward(
            title: "Instagram",
            hosts: ["instagram.com"],
            condition: .daily(requiredHabitIDs: [studyID]),
            grant: .timed(duration: 20 * 60),
            commitmentDays: 30
        )
        _ = await viewModel.completeOnboarding()
        let rewardID = viewModel.rewards[0].id
        blocker.reset()

        // Completing habit keeps site blocked and flags reward as ready to unlock
        await viewModel.toggleHabit(studyID)
        XCTAssertEqual(viewModel.blockedHosts, ["instagram.com"])
        XCTAssertTrue(viewModel.canUnlockReward(rewardID))
        XCTAssertEqual(viewModel.readyToUnlockRewardsCount, 1)
        XCTAssertNil(viewModel.formattedRemainingTime(for: rewardID))
        XCTAssertTrue(blocker.appliedHostSets.isEmpty)

        // User chooses to unlock 2 hours later -> timer starts now, off-MainActor
        clock.advance(by: 2 * 3600)
        let unlocked = await viewModel.unlockReward(id: rewardID)
        XCTAssertTrue(unlocked)
        XCTAssertEqual(viewModel.blockedHosts, [])
        XCTAssertFalse(viewModel.canUnlockReward(rewardID))
        XCTAssertEqual(viewModel.readyToUnlockRewardsCount, 0)
        XCTAssertEqual(viewModel.formattedRemainingTime(for: rewardID), "20:00")
        XCTAssertEqual(blocker.appliedHostSets, [[]])
        XCTAssertEqual(blocker.calledOnMainThread, [false])
    }

    func testAppBundleLocatorDetectsBundledScriptsVsRepositoryFallback() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ht-bundle-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Plain non-bundle directory -> repo fallback
        let repoCommands = AppBundleLocator.resolve(bundleURL: tempDir)
        XCTAssertFalse(repoCommands.isRunningFromAppBundle)
        XCTAssertEqual(repoCommands.installHelperCommand, "sudo ./scripts/install-helper.sh")
        XCTAssertTrue(repoCommands.restoreFromBackupCommand.contains("./scripts/restore-hosts.sh --from-backup"))

        // Simulated HabitToll.app bundle with embedded scripts
        let appURL = tempDir.appendingPathComponent("HabitToll.app", isDirectory: true)
        let scriptsDir = appURL
            .appendingPathComponent("Contents/Resources/scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: scriptsDir, withIntermediateDirectories: true)
        let installScript = scriptsDir.appendingPathComponent("install-helper.sh")
        let restoreScript = scriptsDir.appendingPathComponent("restore-hosts.sh")
        try Data("#!/bin/sh\n".utf8).write(to: installScript)
        try Data("#!/bin/sh\n".utf8).write(to: restoreScript)

        let bundledCommands = AppBundleLocator.resolve(bundleURL: appURL)
        XCTAssertTrue(bundledCommands.isRunningFromAppBundle)
        XCTAssertEqual(bundledCommands.installHelperCommand, "sudo '\(installScript.path)'")
        XCTAssertTrue(bundledCommands.restoreFromBackupCommand.contains(restoreScript.path))
        XCTAssertTrue(bundledCommands.restoreFromBackupCommand.contains("--from-backup"))

        // AppErrorPresenter embeds bundled path instead of repo-relative path
        let helperDownMsg = AppErrorPresenter.message(
            for: HelperTransportError.socketFailed(operation: "connect", code: ENOENT),
            commands: bundledCommands
        )
        XCTAssertTrue(helperDownMsg.contains(installScript.path))
        XCTAssertFalse(helperDownMsg.contains("./scripts/install-helper.sh"))

        let malformedMsg = AppErrorPresenter.message(
            for: HelperTransportError.serverError(code: .malformedHosts, message: "Malformed"),
            commands: bundledCommands
        )
        XCTAssertTrue(malformedMsg.contains(restoreScript.path))
        XCTAssertTrue(malformedMsg.contains("--from-backup"))
    }

    func testMenuBarPresentationReflectsUnverifiedBlockedReadyAndShortestCountdown() {
        let now = clock.now()
        let unverified = MenuBarPresentation.summarize(
            isVerified: false,
            rewardProgress: [:]
        )
        XCTAssertEqual(unverified.symbolName, "exclamationmark.shield.fill")
        XCTAssertNil(unverified.titleText)

        let r1 = UUID()
        let r2 = UUID()
        let blocked = MenuBarPresentation.summarize(
            isVerified: true,
            rewardProgress: [
                r1: RewardProgress(
                    rewardID: r1,
                    status: .blocked,
                    unlockUsedInCurrentPeriod: false,
                    isEligibleToUnlock: false,
                    commitmentActive: true,
                    habitCounts: [:],
                    habitTargets: [:]
                )
            ]
        )
        XCTAssertEqual(blocked.symbolName, "lock.shield.fill")
        XCTAssertNil(blocked.titleText)

        let ready = MenuBarPresentation.summarize(
            isVerified: true,
            rewardProgress: [
                r1: RewardProgress(
                    rewardID: r1,
                    status: .blocked,
                    unlockUsedInCurrentPeriod: false,
                    isEligibleToUnlock: true,
                    commitmentActive: true,
                    habitCounts: [:],
                    habitTargets: [:]
                )
            ]
        )
        XCTAssertEqual(ready.symbolName, "checkmark.seal.fill")
        XCTAssertEqual(ready.titleText, "1 lista")

        let unlocked = MenuBarPresentation.summarize(
            isVerified: true,
            rewardProgress: [
                r1: RewardProgress(
                    rewardID: r1,
                    status: .unlocked(endTime: now.addingTimeInterval(900), remaining: 900),
                    unlockUsedInCurrentPeriod: true,
                    isEligibleToUnlock: false,
                    commitmentActive: true,
                    habitCounts: [:],
                    habitTargets: [:]
                ),
                r2: RewardProgress(
                    rewardID: r2,
                    status: .unlocked(endTime: now.addingTimeInterval(300), remaining: 300),
                    unlockUsedInCurrentPeriod: true,
                    isEligibleToUnlock: false,
                    commitmentActive: true,
                    habitCounts: [:],
                    habitTargets: [:]
                )
            ]
        )
        XCTAssertEqual(unlocked.symbolName, "lock.open.fill")
        XCTAssertEqual(unlocked.titleText, "05:00")
    }

    func testLaunchAtLoginControllerTogglesAndHandlesUnsupportedAndErrors() {
        let unsupportedManager = FakeLaunchAtLoginManager(isSupported: false)
        let unsupportedController = LaunchAtLoginController(manager: unsupportedManager)
        XCTAssertFalse(unsupportedController.isSupported)
        XCTAssertFalse(unsupportedController.isEnabled)

        let manager = FakeLaunchAtLoginManager(isSupported: true)
        let controller = LaunchAtLoginController(manager: manager)
        XCTAssertTrue(controller.isSupported)
        XCTAssertFalse(controller.isEnabled)

        controller.setEnabled(true)
        XCTAssertTrue(controller.isEnabled)
        XCTAssertNil(controller.errorMessage)

        manager.nextError = NSError(domain: "test", code: 1)
        controller.setEnabled(false)
        XCTAssertTrue(controller.isEnabled)
        XCTAssertNotNil(controller.errorMessage)
    }

    private func makeDate(year: Int, month: Int, day: Int, hour: Int, minute: Int) -> Date {
        DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        ).date!
    }
}

private final class FakeV2AppClock: Clock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(now: Date) {
        self.current = now
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func set(_ date: Date) {
        lock.lock()
        current = date
        lock.unlock()
    }

    func advance(by interval: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(interval)
        lock.unlock()
    }
}

private final class FakeV2AppStateStore: StateStore {
    private var data: Data?
    func load() throws -> Data? { data }
    func save(_ data: Data) throws { self.data = data }
}

private final class FakeV2AppHostBlocker: HostBlocking, @unchecked Sendable {
    private let lock = NSLock()
    private var _appliedHostSets: [Set<String>] = []
    private var _calledOnMainThread: [Bool] = []
    var nextError: Error?

    var appliedHostSets: [Set<String>] {
        lock.lock()
        defer { lock.unlock() }
        return _appliedHostSets
    }

    var calledOnMainThread: [Bool] {
        lock.lock()
        defer { lock.unlock() }
        return _calledOnMainThread
    }

    func applyBlockedHosts(_ hosts: Set<String>) throws {
        lock.lock()
        _appliedHostSets.append(hosts)
        _calledOnMainThread.append(Thread.isMainThread)
        let err = nextError
        nextError = nil
        lock.unlock()
        if let err { throw err }
    }

    func reset() {
        lock.lock()
        _appliedHostSets.removeAll()
        _calledOnMainThread.removeAll()
        lock.unlock()
    }
}

private actor GatedTollService: TollServiceProtocol {
    private let clock: Clock
    private let calendar: Calendar
    private var habits: [HabitItem] = []
    private(set) var reconcileCalls = 0
    private var suspendContinuation: CheckedContinuation<Void, Never>?
    private var waiterContinuation: CheckedContinuation<Void, Never>?
    private var isSuspended = false
    private var suspendNextMutation = false

    init(clock: Clock, calendar: Calendar) {
        self.clock = clock
        self.calendar = calendar
    }

    func armSuspendNextMutation() {
        suspendNextMutation = true
    }

    func waitUntilSuspended() async {
        if isSuspended { return }
        await withCheckedContinuation { cont in
            waiterContinuation = cont
        }
    }

    func resumeSuspendedMutation() {
        let cont = suspendContinuation
        suspendContinuation = nil
        isSuspended = false
        cont?.resume()
    }

    private func makeSnapshot() -> TollSnapshot {
        TollSnapshot(
            hasCompletedOnboarding: true,
            habits: habits,
            rewards: [],
            rewardProgress: [:],
            completedHabitIDsToday: [],
            blockedHosts: [],
            day: CalendarDay(date: clock.now(), calendar: calendar)
        )
    }

    func currentSnapshot() async -> TollSnapshot { makeSnapshot() }

    func reconcile() async throws -> TollSnapshot {
        reconcileCalls += 1
        return makeSnapshot()
    }

    func addHabit(_ habit: HabitItem) async throws -> TollSnapshot {
        if suspendNextMutation {
            suspendNextMutation = false
            await withCheckedContinuation { cont in
                suspendContinuation = cont
                isSuspended = true
                let waiter = waiterContinuation
                waiterContinuation = nil
                waiter?.resume()
            }
        }
        habits.append(habit)
        return makeSnapshot()
    }

    func removeHabit(id: UUID) async throws -> TollSnapshot { makeSnapshot() }
    func addReward(_ reward: Reward) async throws -> TollSnapshot { makeSnapshot() }
    func updateReward(_ reward: Reward) async throws -> TollSnapshot { makeSnapshot() }
    func removeReward(id: UUID) async throws -> TollSnapshot { makeSnapshot() }
    func renewReward(id: UUID, until newEndsAt: Date) async throws -> TollSnapshot { makeSnapshot() }
    func completeOnboarding() async throws -> TollSnapshot { makeSnapshot() }
    func completeOnboarding(habits: [HabitItem], rewards: [Reward]) async throws -> TollSnapshot { makeSnapshot() }
    func setHabitCompleted(_ habitID: UUID, completed: Bool) async throws -> TollSnapshot { makeSnapshot() }
    func unlockReward(id: UUID) async throws -> TollSnapshot { makeSnapshot() }
}

private final class FakeLaunchAtLoginManager: LaunchAtLoginManaging, @unchecked Sendable {
    let isSupported: Bool
    private(set) var isEnabled: Bool = false
    var nextError: Error?

    init(isSupported: Bool) {
        self.isSupported = isSupported
    }

    func setEnabled(_ enabled: Bool) throws {
        if let error = nextError {
            nextError = nil
            throw error
        }
        isEnabled = enabled
    }
}
