import Core
import SwiftUI

struct OnboardingView: View {
    @ObservedObject var viewModel: TollViewModel

    @State private var step: Int = 1
    @State private var draftHabits: [HabitItem] = []
    @State private var draftRewards: [Reward] = []
    @State private var customHabitTitle: String = ""
    @State private var customHabitSubtitle: String = ""
    @State private var selectedSymbol: String = "checkmark.circle.fill"
    @State private var showingNewRewardSheet: Bool = false
    @State private var editingDraftReward: Reward?
    @State private var localValidationError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header

            if let errorMessage = localValidationError ?? viewModel.errorMessage {
                ErrorBannerView(viewModel: viewModel, message: errorMessage)
            }

            ScrollView {
                if step == 1 {
                    habitsStep
                } else {
                    rewardsStep
                }
            }

            Divider()
            navigationFooter
        }
        .padding(24)
        .onAppear {
            if draftHabits.isEmpty && !viewModel.habits.isEmpty {
                draftHabits = viewModel.habits
            }
            if draftRewards.isEmpty && !viewModel.rewards.isEmpty {
                draftRewards = viewModel.rewards
            }
        }
        .sheet(isPresented: $showingNewRewardSheet) {
            RewardEditorSheet(
                viewModel: viewModel,
                existingReward: nil,
                draftHabits: draftHabits,
                existingDraftRewards: draftRewards,
                onSaveDraft: { validated in
                    draftRewards.append(validated)
                    localValidationError = nil
                }
            )
        }
        .sheet(item: $editingDraftReward) { reward in
            RewardEditorSheet(
                viewModel: viewModel,
                existingReward: reward,
                draftHabits: draftHabits,
                existingDraftRewards: draftRewards,
                onSaveDraft: { validated in
                    if let idx = draftRewards.firstIndex(where: { $0.id == validated.id }) {
                        draftRewards[idx] = validated
                    }
                    localValidationError = nil
                }
            )
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Configuración inicial", systemImage: "lock.shield.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Spacer()
                Text("Paso \(step) de 2")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            Text(step == 1 ? "Elige los hábitos que quieres construir" : "Configura tus recompensas y compromiso")
                .font(.title2.weight(.bold))

            Text(
                step == 1
                    ? "Define tus propios hábitos diarios. Puedes editar o quitar cualquier elemento libremente antes de activar."
                    : "Revisa bien cada host y regla. El bloqueo y el contrato de compromiso comenzarán recién cuando pulses Activar HabitToll."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var habitsStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Agregar hábito personalizado")
                    .font(.headline)

                HStack(spacing: 8) {
                    TextField("Ej. Estudiar 1 hora, Correr 5 km...", text: $customHabitTitle)
                        .textFieldStyle(.roundedBorder)
                    Button("Agregar") {
                        addDraftHabit(
                            title: customHabitTitle,
                            subtitle: customHabitSubtitle,
                            symbolName: selectedSymbol
                        )
                        customHabitTitle = ""
                        customHabitSubtitle = ""
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(customHabitTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                TextField("Descripción opcional (ej. Sin celular ni distracciones)", text: $customHabitSubtitle)
                    .textFieldStyle(.roundedBorder)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(TollCatalog.habitSymbolChoices, id: \.self) { symbol in
                            Button {
                                selectedSymbol = symbol
                            } label: {
                                Image(systemName: symbol)
                                    .font(.system(size: 14))
                                    .frame(width: 28, height: 28)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(selectedSymbol == symbol ? Color.accentColor.opacity(0.2) : Color.clear)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )

            VStack(alignment: .leading, spacing: 8) {
                Text("Sugerencias rápidas (opcionales)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 165), spacing: 8)], spacing: 8) {
                    ForEach(TollCatalog.habitSuggestions) { suggestion in
                        let alreadyAdded = draftHabits.contains {
                            $0.title.caseInsensitiveCompare(suggestion.title) == .orderedSame
                        }
                        Button {
                            addDraftHabit(
                                title: suggestion.title,
                                subtitle: suggestion.subtitle,
                                symbolName: suggestion.symbolName
                            )
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: suggestion.symbolName)
                                    .foregroundStyle(alreadyAdded ? .secondary : Color.accentColor)
                                Text(suggestion.title)
                                    .font(.callout)
                                    .lineLimit(1)
                                Spacer()
                                Image(systemName: alreadyAdded ? "checkmark" : "plus")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color(nsColor: .controlBackgroundColor))
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(alreadyAdded)
                        .opacity(alreadyAdded ? 0.55 : 1.0)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Tus hábitos (\(draftHabits.count))")
                    .font(.headline)

                if draftHabits.isEmpty {
                    Text("Agrega al menos un hábito para continuar.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    ForEach(draftHabits) { habit in
                        HStack(spacing: 10) {
                            Image(systemName: habit.symbolName)
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(habit.title)
                                    .font(.body.weight(.medium))
                                if !habit.subtitle.isEmpty {
                                    Text(habit.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button {
                                removeDraftHabit(id: habit.id)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor))
                        )
                    }
                }
            }
        }
    }

    private var rewardsStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Recompensas en borrador (\(draftRewards.count))")
                    .font(.headline)
                Spacer()
                Button {
                    showingNewRewardSheet = true
                } label: {
                    Label("Agregar recompensa", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }

            if draftRewards.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Todavía no has configurado ningún sitio bloqueado.")
                        .font(.body.weight(.medium))
                    Text("Puedes agregar, editar o eliminar recompensas libremente aquí. Ningún compromiso quedará bloqueado hasta que pulses Activar HabitToll.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
            } else {
                ForEach(draftRewards) { reward in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(reward.title)
                                .font(.headline)
                            Text(reward.hosts.joined(separator: ", "))
                                .font(.caption.monospaced())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.secondary.opacity(0.15)))
                            Spacer()
                            Button("Editar") {
                                editingDraftReward = reward
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)

                            Button("Eliminar", role: .destructive) {
                                draftRewards.removeAll { $0.id == reward.id }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }

                        Text("\(RewardPresentation.conditionSummary(for: reward.condition)) · \(RewardPresentation.grantSummary(for: reward.grant))")
                            .font(.callout)
                            .foregroundStyle(.secondary)

                        Text(RewardPresentation.commitmentSummary(for: reward.commitment, at: viewModel.currentDate))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor))
                    )
                }
            }
        }
    }

    private var navigationFooter: some View {
        HStack {
            if step == 2 {
                Button("Volver a hábitos") {
                    step = 1
                }
                .disabled(viewModel.isBusy)
            } else if !viewModel.isVerified {
                Button("Sincronizar helper") {
                    viewModel.triggerReconcile()
                }
                .disabled(viewModel.isBusy)
            }

            Spacer()

            if step == 1 {
                Button("Continuar a recompensas") {
                    step = 2
                }
                .buttonStyle(.borderedProminent)
                .disabled(draftHabits.isEmpty)
            } else {
                Button("Activar HabitToll") {
                    localValidationError = nil
                    let habitsToCommit = draftHabits
                    let rewardsToCommit = draftRewards
                    Task {
                        _ = await viewModel.activateOnboarding(
                            habits: habitsToCommit,
                            rewards: rewardsToCommit
                        )
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(draftHabits.isEmpty || draftRewards.isEmpty || !viewModel.canMutate)
            }
        }
    }

    private func addDraftHabit(title: String, subtitle: String, symbolName: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        localValidationError = nil
        draftHabits.append(
            HabitItem(
                title: trimmed,
                subtitle: subtitle.trimmingCharacters(in: .whitespacesAndNewlines),
                symbolName: symbolName
            )
        )
    }

    private func removeDraftHabit(id: UUID) {
        draftHabits.removeAll { $0.id == id }
        // Remove any draft reward that only referenced the removed habit or prune its reference cleanly
        draftRewards = draftRewards.compactMap { reward in
            var copy = reward
            switch reward.condition {
            case .daily(var ids):
                ids.remove(id)
                guard !ids.isEmpty else { return nil }
                copy.condition = .daily(requiredHabitIDs: ids)
                return copy
            case .periodic(let period, let targets):
                let remaining = targets.filter { $0.habitID != id }
                guard !remaining.isEmpty else { return nil }
                copy.condition = .periodic(period: period, targets: remaining)
                return copy
            }
        }
    }
}
