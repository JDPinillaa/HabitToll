import AppKit
import Core
import SwiftUI

struct MenuBarLabelView: View {
    @ObservedObject var viewModel: TollViewModel

    var body: some View {
        let summary = MenuBarPresentation.summarize(
            isVerified: viewModel.isVerified,
            rewardProgress: viewModel.rewardProgress
        )
        HStack(spacing: 4) {
            Image(systemName: summary.symbolName)
            if let titleText = summary.titleText {
                Text(titleText)
                    .monospacedDigit()
            }
        }
    }
}

struct MenuBarMenuView: View {
    @ObservedObject var viewModel: TollViewModel
    @ObservedObject var launchAtLogin: LaunchAtLoginController
    let openMainWindow: () -> Void

    var body: some View {
        Text(viewModel.statusHeadline)

        if !viewModel.rewards.isEmpty {
            Divider()
            ForEach(viewModel.rewards) { reward in
                rewardMenuEntry(for: reward)
            }
        }

        Divider()

        Button("Abrir HabitToll") {
            openMainWindow()
        }

        Button("Sincronizar ahora") {
            viewModel.triggerReconcile()
        }
        .disabled(viewModel.isBusy)

        if launchAtLogin.isSupported {
            Divider()
            Toggle(
                "Abrir al iniciar sesión",
                isOn: Binding(
                    get: { launchAtLogin.isEnabled },
                    set: { launchAtLogin.setEnabled($0) }
                )
            )
            if let errorMessage = launchAtLogin.errorMessage {
                Text(errorMessage)
            }
        }

        Divider()

        Button("Salir de HabitToll") {
            NSApplication.shared.terminate(nil)
        }
    }

    @ViewBuilder
    private func rewardMenuEntry(for reward: Reward) -> some View {
        let progress = viewModel.rewardProgress[reward.id]
        if let remaining = viewModel.formattedRemainingTime(for: reward.id) {
            Text("\(reward.title) · \(remaining)")
        } else if viewModel.isVerified && progress?.isEligibleToUnlock == true {
            Button("\(reward.title): \(RewardPresentation.unlockActionTitle(for: reward.grant))") {
                viewModel.triggerUnlockReward(id: reward.id)
            }
            .disabled(!viewModel.canMutate)
        } else if progress?.status == .commitmentExpired {
            Text("\(reward.title) · Compromiso vencido")
        } else {
            Text("\(reward.title) · Bloqueado")
        }
    }
}
