import Core
import SwiftUI

struct DashboardView: View {
    @ObservedObject var viewModel: TollViewModel

    @State private var showingAddHabitSheet: Bool = false
    @State private var showingAddRewardSheet: Bool = false
    @State private var editingReward: Reward?
    @State private var renewingReward: Reward?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            statusHeader

            if let errorMessage = viewModel.errorMessage {
                ErrorBannerView(viewModel: viewModel, message: errorMessage)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    habitsSection
                    rewardsSection
                }
                .padding(.bottom, 4)
            }

            Divider()
            footerBar
        }
        .padding(22)
        .sheet(isPresented: $showingAddHabitSheet) {
            HabitEditorSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $showingAddRewardSheet) {
            RewardEditorSheet(viewModel: viewModel, existingReward: nil)
        }
        .sheet(item: $editingReward) { reward in
            RewardEditorSheet(viewModel: viewModel, existingReward: reward)
        }
        .sheet(item: $renewingReward) { reward in
            RenewCommitmentSheet(viewModel: viewModel, reward: reward)
        }
    }

    private var statusColor: Color {
        if !viewModel.isVerified {
            return .orange
        }
        if viewModel.unlockedRewardsCount > 0 && viewModel.blockedRewardsCount == 0 {
            return .green
        }
        if viewModel.blockedRewardsCount > 0 {
            return .red
        }
        return .secondary
    }

    private var statusSymbol: String {
        if !viewModel.isVerified {
            return "exclamationmark.shield.fill"
        }
        if viewModel.unlockedRewardsCount > 0 && viewModel.blockedRewardsCount == 0 {
            return "lock.open.fill"
        }
        return "lock.shield.fill"
    }

    private var statusHeader: some View {
        HStack(spacing: 14) {
            Image(systemName: statusSymbol)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(statusColor)
                .frame(width: 46, height: 46)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(statusColor.opacity(0.14))
                )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(viewModel.statusHeadline)
                        .font(.title3.weight(.semibold))
                    if viewModel.isBusy {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                Text(viewModel.statusSubtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
    }

    private var habitsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Hábitos de hoy")
                    .font(.headline)
                Spacer()
                Button {
                    showingAddHabitSheet = true
                } label: {
                    Label("Nuevo hábito", systemImage: "plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!viewModel.canMutate)
            }

            if viewModel.habits.isEmpty {
                Text("No tienes hábitos registrados todavía.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    ForEach(viewModel.habits) { habit in
                        DashboardHabitRow(
                            habit: habit,
                            isCompleted: viewModel.completedHabitIDsToday.contains(habit.id),
                            isEnabled: viewModel.canMutate,
                            canDelete: viewModel.canDeleteHabit(habit.id),
                            onToggle: { viewModel.triggerToggleHabit(habit.id) },
                            onDelete: { viewModel.triggerRemoveHabit(id: habit.id) }
                        )
                    }
                }
            }
        }
    }

    private var rewardsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Recompensas y bloqueos")
                    .font(.headline)
                Spacer()
                Button {
                    showingAddRewardSheet = true
                } label: {
                    Label("Nueva recompensa", systemImage: "plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!viewModel.canMutate || viewModel.habits.isEmpty)
            }

            if viewModel.rewards.isEmpty {
                Text("Agrega una recompensa para bloquear uno o varios sitios y vincularlos a tus hábitos.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 12) {
                    ForEach(viewModel.rewards) { reward in
                        RewardCardView(
                            reward: reward,
                            progress: viewModel.rewardProgress[reward.id],
                            habitsByID: Dictionary(uniqueKeysWithValues: viewModel.habits.map { ($0.id, $0) }),
                            isVerified: viewModel.isVerified,
                            canMutate: viewModel.canMutate,
                            canModify: viewModel.canModifyReward(reward),
                            remainingText: viewModel.formattedRemainingTime(for: reward.id),
                            progressRatio: viewModel.unlockProgressRatio(for: reward),
                            now: viewModel.currentDate,
                            onUnlock: { viewModel.triggerUnlockReward(id: reward.id) },
                            onRenew: { renewingReward = reward },
                            onEdit: { editingReward = reward },
                            onDelete: { viewModel.triggerRemoveReward(id: reward.id) }
                        )
                    }
                }
            }
        }
    }

    private var footerBar: some View {
        HStack {
            Text(viewModel.isVerified ? "Protección fail-closed verificada" : "Sincronización requerida")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Sincronizar") {
                viewModel.triggerReconcile()
            }
            .buttonStyle(.borderless)
            .font(.caption.weight(.medium))
            .disabled(viewModel.isBusy)
        }
    }
}

private struct DashboardHabitRow: View {
    let habit: HabitItem
    let isCompleted: Bool
    let isEnabled: Bool
    let canDelete: Bool
    let onToggle: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onToggle) {
                HStack(spacing: 12) {
                    Image(systemName: isCompleted ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(isCompleted ? Color.accentColor : Color.secondary)

                    Image(systemName: habit.symbolName)
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .frame(width: 22)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(habit.title)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                            .strikethrough(isCompleted, color: .secondary)
                        if !habit.subtitle.isEmpty {
                            Text(habit.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled)

            if canDelete {
                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .disabled(!isEnabled)
                .help("Eliminar hábito")
            } else {
                Image(systemName: "lock.fill")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .help("Vinculado a un compromiso activo")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .opacity(isEnabled || isCompleted ? 1.0 : 0.65)
    }
}

private struct RewardCardView: View {
    let reward: Reward
    let progress: RewardProgress?
    let habitsByID: [UUID: HabitItem]
    let isVerified: Bool
    let canMutate: Bool
    let canModify: Bool
    let remainingText: String?
    let progressRatio: Double
    let now: Date
    let onUnlock: () -> Void
    let onRenew: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    private var badgeInfo: (text: String, color: Color, symbol: String) {
        guard isVerified else {
            return ("No verificado", .orange, "exclamationmark.shield.fill")
        }
        switch progress?.status ?? .blocked {
        case .blocked:
            if progress?.isEligibleToUnlock == true {
                return ("Lista para desbloquear", .accentColor, "checkmark.seal.fill")
            }
            return ("Bloqueado", .red, "lock.fill")
        case .unlocked:
            return ("Desbloqueado", .green, "lock.open.fill")
        case .commitmentExpired:
            return ("Compromiso vencido", .secondary, "clock.badge.checkmark")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(reward.title)
                        .font(.headline)
                    RewardHostsBadgeList(hosts: reward.hosts)
                    Text("\(RewardPresentation.conditionSummary(for: reward.condition)) · \(RewardPresentation.grantSummary(for: reward.grant))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Label(badgeInfo.text, systemImage: badgeInfo.symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(badgeInfo.color)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(badgeInfo.color.opacity(0.14)))
            }

            if let remainingText {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Tiempo restante")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(remainingText)
                            .font(.system(.title3, design: .monospaced).weight(.bold))
                            .foregroundStyle(.green)
                    }
                    ProgressView(value: progressRatio)
                        .tint(.green)
                }
            } else if isVerified && progress?.isEligibleToUnlock == true {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Hábitos cumplidos")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                        Text("Permanece bloqueado hasta que decidas desbloquearlo.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(action: onUnlock) {
                        Label(RewardPresentation.unlockActionTitle(for: reward.grant), systemImage: "lock.open.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!canMutate)
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.accentColor.opacity(0.10))
                )
            } else if progress?.unlockUsedInCurrentPeriod == true && progress?.commitmentActive == true {
                Text("Ya utilizaste el desbloqueo disponible para este período.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let progress {
                conditionProgressView(progress: progress)
            }

            Divider()

            HStack(spacing: 8) {
                Image(systemName: canModify ? "calendar.badge.exclamationmark" : "lock.doc.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(RewardPresentation.commitmentSummary(for: reward.commitment, at: now))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                Button("Renovar", action: onRenew)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(!canMutate)

                if canModify {
                    Button("Editar", action: onEdit)
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(!canMutate)

                    Button("Eliminar", role: .destructive, action: onDelete)
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(!canMutate)
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
    }

    @ViewBuilder
    private func conditionProgressView(progress: RewardProgress) -> some View {
        switch reward.condition {
        case .daily(let requiredIDs):
            let sortedIDs = requiredIDs.sorted {
                (habitsByID[$0]?.title ?? "") < (habitsByID[$1]?.title ?? "")
            }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(sortedIDs, id: \.self) { id in
                    let done = (progress.habitCounts[id] ?? 0) >= 1
                    HStack(spacing: 6) {
                        Image(systemName: done ? "checkmark.circle.fill" : "circle")
                            .font(.caption)
                            .foregroundStyle(done ? Color.green : Color.secondary)
                        Text(habitsByID[id]?.title ?? "Hábito")
                            .font(.caption)
                            .foregroundStyle(done ? .primary : .secondary)
                    }
                }
            }

        case .periodic(let period, let targets):
            let periodLabel = period == .weekly ? "esta semana" : "este mes"
            VStack(alignment: .leading, spacing: 6) {
                ForEach(targets, id: \.habitID) { target in
                    let count = progress.habitCounts[target.habitID] ?? 0
                    let capped = min(count, target.requiredDays)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(habitsByID[target.habitID]?.title ?? "Hábito")
                                .font(.caption)
                            Spacer()
                            Text("\(capped)/\(target.requiredDays) días \(periodLabel)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(capped >= target.requiredDays ? Color.green : Color.secondary)
                        }
                        ProgressView(value: Double(capped), total: Double(max(1, target.requiredDays)))
                            .tint(capped >= target.requiredDays ? .green : .accentColor)
                    }
                }
            }
        }
    }
}

struct RewardHostsBadgeList: View {
    let hosts: [String]

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 115), spacing: 6)],
            alignment: .leading,
            spacing: 4
        ) {
            ForEach(hosts, id: \.self) { host in
                Text(host)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.secondary.opacity(0.14)))
            }
        }
    }
}
