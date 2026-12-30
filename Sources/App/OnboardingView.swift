import Core
import SwiftUI

struct OnboardingView: View {
    @ObservedObject var viewModel: TollViewModel

    @State private var step: Int = 1
    @State private var customHabitTitle: String = ""
    @State private var customHabitSubtitle: String = ""
    @State private var selectedSymbol: String = "checkmark.circle.fill"
    @State private var showingRewardSheet: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header

            if let errorMessage = viewModel.errorMessage {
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
        .sheet(isPresented: $showingRewardSheet) {
            RewardEditorSheet(
                viewModel: viewModel,
                existingReward: nil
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
                    ? "Define tus propios hábitos diarios. Más adelante decidirás cuáles desbloquean cada sitio."
                    : "Cada sitio bloqueado se desbloquea solo cuando cumples sus hábitos. Mientras dure el compromiso, no podrás borrarlo ni debilitarlo."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var habitsStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Custom habit form
            VStack(alignment: .leading, spacing: 10) {
                Text("Agregar hábito personalizado")
                    .font(.headline)

                HStack(spacing: 8) {
                    TextField("Ej. Estudiar 1 hora, Correr 5 km...", text: $customHabitTitle)
                        .textFieldStyle(.roundedBorder)
                    Button("Agregar") {
                        let title = customHabitTitle
                        let subtitle = customHabitSubtitle
                        let symbol = selectedSymbol
                        Task {
                            let ok = await viewModel.addHabit(
                                title: title,
                                subtitle: subtitle,
                                symbolName: symbol
                            )
                            if ok {
                                customHabitTitle = ""
                                customHabitSubtitle = ""
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        !viewModel.canMutate
                            || customHabitTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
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

            // Quick suggestions
            VStack(alignment: .leading, spacing: 8) {
                Text("Sugerencias rápidas (opcionales)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 165), spacing: 8)], spacing: 8) {
                    ForEach(TollCatalog.habitSuggestions) { suggestion in
                        let alreadyAdded = viewModel.habits.contains {
                            $0.title.caseInsensitiveCompare(suggestion.title) == .orderedSame
                        }
                        Button {
                            Task {
                                _ = await viewModel.addHabit(
                                    title: suggestion.title,
                                    subtitle: suggestion.subtitle,
                                    symbolName: suggestion.symbolName
                                )
                            }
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
                        .disabled(!viewModel.canMutate || alreadyAdded)
                        .opacity(alreadyAdded ? 0.55 : 1.0)
                    }
                }
            }

            // Added habits list
            VStack(alignment: .leading, spacing: 8) {
                Text("Tus hábitos (\(viewModel.habits.count))")
                    .font(.headline)

                if viewModel.habits.isEmpty {
                    Text("Agrega al menos un hábito para continuar.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    ForEach(viewModel.habits) { habit in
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
                                viewModel.triggerRemoveHabit(id: habit.id)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .disabled(!viewModel.canMutate || !viewModel.canDeleteHabit(habit.id))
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
                Text("Recompensas configuradas (\(viewModel.rewards.count))")
                    .font(.headline)
                Spacer()
                Button {
                    showingRewardSheet = true
                } label: {
                    Label("Agregar recompensa", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!viewModel.canMutate)
            }

            if viewModel.rewards.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Todavía no has configurado ningún sitio bloqueado.")
                        .font(.body.weight(.medium))
                    Text("Puedes agregar una o varias recompensas simultáneas, cada una con sus propios hábitos, duración de desbloqueo y período de compromiso.")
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
                ForEach(viewModel.rewards) { reward in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(reward.title)
                                .font(.headline)
                            Text(reward.host)
                                .font(.caption.monospaced())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.secondary.opacity(0.15)))
                            Spacer()
                            Label("Bloqueado", systemImage: "lock.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.red)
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
                .disabled(viewModel.habits.isEmpty || !viewModel.canMutate)
            } else {
                Button("Activar HabitToll") {
                    Task {
                        _ = await viewModel.completeOnboarding()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.rewards.isEmpty || !viewModel.canMutate)
            }
        }
    }
}
