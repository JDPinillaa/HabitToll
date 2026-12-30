import Core
import SwiftUI

private enum ConditionMode: String, CaseIterable, Identifiable {
    case daily = "Diaria"
    case weekly = "Semanal"
    case monthly = "Mensual"

    var id: String { rawValue }
}

private enum GrantMode: String, CaseIterable, Identifiable {
    case timed = "Tiempo limitado"
    case restOfDay = "Resto del día"

    var id: String { rawValue }
}

struct RewardEditorSheet: View {
    @ObservedObject var viewModel: TollViewModel
    let existingReward: Reward?

    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var host: String
    @State private var conditionMode: ConditionMode
    @State private var selectedHabitIDs: Set<UUID>
    @State private var targetDaysByHabit: [UUID: Int]
    @State private var grantMode: GrantMode
    @State private var timedMinutes: Int
    @State private var commitmentDays: Int
    @State private var localValidationError: String?

    init(viewModel: TollViewModel, existingReward: Reward?) {
        self.viewModel = viewModel
        self.existingReward = existingReward

        if let existing = existingReward {
            _title = State(initialValue: existing.title)
            _host = State(initialValue: existing.host)
            switch existing.condition {
            case .daily(let ids):
                _conditionMode = State(initialValue: .daily)
                _selectedHabitIDs = State(initialValue: ids)
                _targetDaysByHabit = State(initialValue: [:])
            case .periodic(let period, let targets):
                _conditionMode = State(initialValue: period == .weekly ? .weekly : .monthly)
                _selectedHabitIDs = State(initialValue: Set(targets.map(\.habitID)))
                _targetDaysByHabit = State(
                    initialValue: Dictionary(uniqueKeysWithValues: targets.map { ($0.habitID, $0.requiredDays) })
                )
            }
            switch existing.grant {
            case .timed(let duration):
                _grantMode = State(initialValue: .timed)
                _timedMinutes = State(initialValue: max(1, Int(round(duration / 60))))
            case .restOfDay:
                _grantMode = State(initialValue: .restOfDay)
                _timedMinutes = State(initialValue: 20)
            }
            _commitmentDays = State(initialValue: 30)
        } else {
            _title = State(initialValue: "")
            _host = State(initialValue: "")
            _conditionMode = State(initialValue: .daily)
            _selectedHabitIDs = State(initialValue: Set(viewModel.habits.map(\.id)))
            _targetDaysByHabit = State(initialValue: [:])
            _grantMode = State(initialValue: .timed)
            _timedMinutes = State(initialValue: 20)
            _commitmentDays = State(initialValue: 30)
        }
        _localValidationError = State(initialValue: nil)
    }

    private var maxDaysForMode: Int {
        conditionMode == .weekly ? RecurrencePeriod.weekly.maxRequiredDays : RecurrencePeriod.monthly.maxRequiredDays
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(existingReward == nil ? "Nueva recompensa" : "Editar recompensa")
                .font(.title3.weight(.bold))

            if let error = localValidationError ?? viewModel.errorMessage {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(0.1)))
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    siteSection
                    conditionSection
                    grantSection
                    commitmentSection
                }
            }

            Divider()

            HStack {
                Button("Cancelar") {
                    dismiss()
                }
                Spacer()
                Button(existingReward == nil ? "Guardar y bloquear" : "Guardar cambios") {
                    submit()
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.isBusy)
            }
        }
        .padding(20)
        .frame(width: 500, height: 580)
    }

    private var siteSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sitio a bloquear")
                .font(.headline)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(TollCatalog.rewardSiteSuggestions) { suggestion in
                        Button(suggestion.title) {
                            title = suggestion.title
                            host = suggestion.host
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }

            TextField("Título (ej. Instagram, YouTube)", text: $title)
                .textFieldStyle(.roundedBorder)

            TextField("Host raíz (ej. instagram.com)", text: $host)
                .textFieldStyle(.roundedBorder)
        }
    }

    private var conditionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Regla de cumplimiento")
                .font(.headline)

            Picker("Tipo de regla", selection: $conditionMode) {
                ForEach(ConditionMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: conditionMode) { newMode in
                if newMode != .daily {
                    grantMode = .restOfDay
                }
                clampTargetDays()
            }

            Text(
                conditionMode == .daily
                    ? "Selecciona los hábitos que debes cumplir hoy:"
                    : "Elige los hábitos y cuántos días debes cumplirlos \(conditionMode == .weekly ? "en la semana" : "en el mes"):"
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            VStack(spacing: 6) {
                ForEach(viewModel.habits) { habit in
                    let isSelected = selectedHabitIDs.contains(habit.id)
                    HStack {
                        Toggle(isOn: Binding(
                            get: { isSelected },
                            set: { checked in
                                if checked {
                                    selectedHabitIDs.insert(habit.id)
                                    if targetDaysByHabit[habit.id] == nil {
                                        targetDaysByHabit[habit.id] = conditionMode == .weekly ? 4 : 15
                                    }
                                } else {
                                    selectedHabitIDs.remove(habit.id)
                                }
                            }
                        )) {
                            Label(habit.title, systemImage: habit.symbolName)
                        }
                        .toggleStyle(.checkbox)

                        Spacer()

                        if isSelected && conditionMode != .daily {
                            let binding = Binding<Int>(
                                get: { min(max(targetDaysByHabit[habit.id] ?? 1, 1), maxDaysForMode) },
                                set: { targetDaysByHabit[habit.id] = $0 }
                            )
                            Stepper("\(binding.wrappedValue) días", value: binding, in: 1...maxDaysForMode)
                                .font(.caption)
                                .fixedSize()
                        }
                    }
                    .padding(.vertical, 3)
                }
            }
        }
    }

    private var grantSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Duración del desbloqueo")
                .font(.headline)

            Picker("Duración", selection: $grantMode) {
                ForEach(GrantMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            if grantMode == .timed {
                HStack(spacing: 8) {
                    Stepper("\(timedMinutes) minutos", value: $timedMinutes, in: 1...240, step: 5)
                    Spacer()
                    ForEach(TollCatalog.timedDurationPresetsMinutes, id: \.self) { preset in
                        Button("\(preset)m") {
                            timedMinutes = preset
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
            } else {
                Text("Al cumplir la meta, el sitio quedará desbloqueado hasta las 23:59 del mismo día.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var commitmentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Contrato de compromiso")
                .font(.headline)

            Picker("Duración total del compromiso", selection: $commitmentDays) {
                ForEach(TollCatalog.commitmentDurationOptions) { option in
                    Text(option.label).tag(option.days)
                }
            }

            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "lock.fill")
                    .foregroundStyle(.orange)
                    .font(.caption)
                Text("Mientras el compromiso esté activo, no podrás eliminar ni debilitar esta recompensa ni borrar sus hábitos vinculados.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.1)))
        }
    }

    private func clampTargetDays() {
        let cap = maxDaysForMode
        for (id, value) in targetDaysByHabit {
            targetDaysByHabit[id] = min(max(value, 1), cap)
        }
    }

    private func submit() {
        localValidationError = nil
        guard !selectedHabitIDs.isEmpty else {
            localValidationError = "Selecciona al menos un hábito requerido."
            return
        }

        let condition: UnlockCondition
        switch conditionMode {
        case .daily:
            condition = .daily(requiredHabitIDs: selectedHabitIDs)
        case .weekly, .monthly:
            let period: RecurrencePeriod = conditionMode == .weekly ? .weekly : .monthly
            let targets = viewModel.habits
                .filter { selectedHabitIDs.contains($0.id) }
                .map { habit in
                    let days = min(max(targetDaysByHabit[habit.id] ?? 1, 1), period.maxRequiredDays)
                    return HabitTarget(habitID: habit.id, requiredDays: days)
                }
            condition = .periodic(period: period, targets: targets)
        }

        let grant: UnlockGrant = grantMode == .timed
            ? .timed(duration: TimeInterval(timedMinutes) * 60)
            : .restOfDay

        Task {
            let ok: Bool
            if var updated = existingReward {
                let now = viewModel.currentDate
                updated.title = title
                updated.host = host
                updated.condition = condition
                updated.grant = grant
                updated.commitment = Commitment(
                    startedAt: now,
                    endsAt: now.addingTimeInterval(TimeInterval(commitmentDays) * 24 * 3600)
                )
                ok = await viewModel.updateReward(updated)
            } else {
                ok = await viewModel.addReward(
                    title: title,
                    host: host,
                    condition: condition,
                    grant: grant,
                    commitmentDays: commitmentDays
                )
            }
            if ok {
                dismiss()
            }
        }
    }
}

struct HabitEditorSheet: View {
    @ObservedObject var viewModel: TollViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var title: String = ""
    @State private var subtitle: String = ""
    @State private var selectedSymbol: String = "checkmark.circle.fill"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Nuevo hábito")
                .font(.title3.weight(.bold))

            TextField("Nombre del hábito (ej. Leer 30 minutos)", text: $title)
                .textFieldStyle(.roundedBorder)

            TextField("Descripción opcional", text: $subtitle)
                .textFieldStyle(.roundedBorder)

            HStack(spacing: 6) {
                ForEach(TollCatalog.habitSymbolChoices, id: \.self) { symbol in
                    Button {
                        selectedSymbol = symbol
                    } label: {
                        Image(systemName: symbol)
                            .frame(width: 28, height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(selectedSymbol == symbol ? Color.accentColor.opacity(0.2) : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()

            HStack {
                Button("Cancelar") { dismiss() }
                Spacer()
                Button("Agregar hábito") {
                    Task {
                        let ok = await viewModel.addHabit(
                            title: title,
                            subtitle: subtitle,
                            symbolName: selectedSymbol
                        )
                        if ok { dismiss() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.isBusy)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

struct RenewCommitmentSheet: View {
    @ObservedObject var viewModel: TollViewModel
    let reward: Reward

    @Environment(\.dismiss) private var dismiss
    @State private var extensionDays: Int = 30

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Renovar compromiso")
                .font(.title3.weight(.bold))

            Text("Extiende el compromiso de \"\(reward.title)\" (\(reward.host)). Mientras siga vigente no podrás borrar ni debilitar esta recompensa.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Picker("Extender por", selection: $extensionDays) {
                ForEach(TollCatalog.commitmentDurationOptions) { option in
                    Text(option.label).tag(option.days)
                }
            }

            Divider()

            HStack {
                Button("Cancelar") { dismiss() }
                Spacer()
                Button("Confirmar renovación") {
                    Task {
                        let ok = await viewModel.renewReward(id: reward.id, extensionDays: extensionDays)
                        if ok { dismiss() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.isBusy)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}
