import Core
import SwiftUI

private enum ConditionMode: String, CaseIterable, Identifiable {
    case daily = "Diaria"
    case weekly = "Semanal"
    case monthly = "Mensual"

    var id: String { rawValue }

    var recurrencePeriod: RecurrencePeriod? {
        switch self {
        case .daily:
            return nil
        case .weekly:
            return .weekly
        case .monthly:
            return .monthly
        }
    }
}

private enum GrantMode: String, CaseIterable, Identifiable {
    case timed = "Tiempo limitado"
    case restOfDay = "Resto del día"

    var id: String { rawValue }
}

struct RewardEditorSheet: View {
    @ObservedObject var viewModel: TollViewModel
    let existingReward: Reward?
    let availableHabits: [HabitItem]
    let existingDraftRewards: [Reward]?
    let onSaveDraft: ((Reward) -> Void)?

    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var hosts: [String]
    @State private var newHostInput: String = ""
    @State private var conditionMode: ConditionMode
    @State private var selectedHabitIDs: Set<UUID>
    @State private var targetDaysByHabit: [UUID: Int]
    @State private var grantMode: GrantMode
    @State private var timedMinutes: Int
    @State private var commitmentDays: Int
    @State private var localValidationError: String?

    init(
        viewModel: TollViewModel,
        existingReward: Reward?,
        draftHabits: [HabitItem]? = nil,
        existingDraftRewards: [Reward]? = nil,
        onSaveDraft: ((Reward) -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.existingReward = existingReward
        let habits = draftHabits ?? viewModel.habits
        self.availableHabits = habits
        self.existingDraftRewards = existingDraftRewards
        self.onSaveDraft = onSaveDraft

        if let existing = existingReward {
            _title = State(initialValue: existing.title)
            _hosts = State(initialValue: existing.hosts)
            switch existing.condition {
            case .daily(let ids):
                _conditionMode = State(initialValue: .daily)
                _selectedHabitIDs = State(initialValue: ids)
                _targetDaysByHabit = State(initialValue: [:])
            case .periodic(let period, let targets):
                _conditionMode = State(initialValue: period == .weekly ? .weekly : .monthly)
                let ids = Set(targets.map(\.habitID))
                _selectedHabitIDs = State(initialValue: ids)
                let existingMap = Dictionary(uniqueKeysWithValues: targets.map { ($0.habitID, $0.requiredDays) })
                _targetDaysByHabit = State(
                    initialValue: RewardFormDefaults.resolvedTargetDays(
                        existing: existingMap,
                        selectedHabitIDs: ids,
                        period: period
                    )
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
            let existingDays = max(1, Int(round(existing.commitment.endsAt.timeIntervalSince(existing.commitment.startedAt) / (24 * 3600))))
            let matchingOption = TollCatalog.commitmentDurationOptions.first { $0.days == existingDays }?.days ?? 30
            _commitmentDays = State(initialValue: matchingOption)
        } else {
            _title = State(initialValue: "")
            _hosts = State(initialValue: [])
            _conditionMode = State(initialValue: .daily)
            _selectedHabitIDs = State(initialValue: Set(habits.map(\.id)))
            _targetDaysByHabit = State(initialValue: [:])
            _grantMode = State(initialValue: .timed)
            _timedMinutes = State(initialValue: 20)
            _commitmentDays = State(initialValue: 30)
        }
        _localValidationError = State(initialValue: nil)
    }

    private var isDraftMode: Bool {
        onSaveDraft != nil
    }

    private var maxDaysForMode: Int {
        conditionMode.recurrencePeriod?.maxRequiredDays ?? 7
    }

    private var submitButtonTitle: String {
        if isDraftMode {
            return existingReward == nil ? "Agregar al borrador" : "Guardar borrador"
        }
        return existingReward == nil ? "Guardar y bloquear" : "Guardar y activar compromiso"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(existingReward == nil ? "Nueva recompensa" : "Editar recompensa")
                .font(.title3.weight(.bold))

            if let error = localValidationError ?? (isDraftMode ? nil : viewModel.errorMessage) {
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
                Button(submitButtonTitle) {
                    submit()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!isDraftMode && viewModel.isBusy)
            }
        }
        .padding(20)
        .frame(width: 520, height: 640)
    }

    private var siteSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Sitios a bloquear")
                    .font(.headline)
                Spacer()
                if !hosts.isEmpty {
                    Text(RewardPresentation.hostsCountLabel(for: hosts))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }

            TextField("Título (ej. Redes sociales, Streaming, Instagram)", text: $title)
                .textFieldStyle(.roundedBorder)

            Text("Selecciona uno o varios sitios sugeridos, o agrega dominios personalizados:")
                .font(.caption)
                .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(TollCatalog.rewardSiteSuggestions) { suggestion in
                        let isSelected = hosts.contains {
                            $0.caseInsensitiveCompare(suggestion.host) == .orderedSame
                        }
                        Button {
                            let updated = RewardHostListEditor.toggleSuggestion(suggestion, in: hosts)
                            if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && updated.count == 1 {
                                title = suggestion.title
                            }
                            hosts = updated
                            localValidationError = nil
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "plus.circle")
                                    .font(.caption)
                                Text(suggestion.title)
                                    .font(.caption.weight(.medium))
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                Capsule().fill(isSelected ? Color.accentColor.opacity(0.2) : Color(nsColor: .controlBackgroundColor))
                            )
                            .overlay(
                                Capsule().strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 8) {
                TextField("Agregar host raíz (ej. instagram.com, tiktok.com)", text: $newHostInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        addPendingHosts()
                    }
                Button("Agregar") {
                    addPendingHosts()
                }
                .buttonStyle(.bordered)
                .disabled(newHostInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if !hosts.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(hosts, id: \.self) { item in
                        HStack(spacing: 6) {
                            Text(item)
                                .font(.caption.monospaced())
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Button {
                                hosts = RewardHostListEditor.remove(item, from: hosts)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Quitar \(item)")
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.secondary.opacity(0.14))
                        )
                    }
                }
            }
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
                if let period = newMode.recurrencePeriod {
                    grantMode = .restOfDay
                    targetDaysByHabit = RewardFormDefaults.resolvedTargetDays(
                        existing: targetDaysByHabit,
                        selectedHabitIDs: selectedHabitIDs,
                        period: period
                    )
                }
            }

            Text(
                conditionMode == .daily
                    ? "Selecciona los hábitos que debes cumplir hoy:"
                    : "Elige los hábitos y cuántos días debes cumplirlos \(conditionMode == .weekly ? "en la semana" : "en el mes"):"
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            VStack(spacing: 6) {
                ForEach(availableHabits) { habit in
                    let isSelected = selectedHabitIDs.contains(habit.id)
                    HStack {
                        Toggle(isOn: Binding(
                            get: { isSelected },
                            set: { checked in
                                if checked {
                                    selectedHabitIDs.insert(habit.id)
                                    if let period = conditionMode.recurrencePeriod,
                                       targetDaysByHabit[habit.id] == nil {
                                        targetDaysByHabit[habit.id] = RewardFormDefaults.defaultTargetDays(for: period)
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

                        if isSelected, let period = conditionMode.recurrencePeriod {
                            let defaultDays = RewardFormDefaults.defaultTargetDays(for: period)
                            let binding = Binding<Int>(
                                get: { min(max(targetDaysByHabit[habit.id] ?? defaultDays, 1), maxDaysForMode) },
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
                Text("Al cumplir la meta, todos los sitios de esta recompensa quedarán desbloqueados hasta las 23:59 del mismo día.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var commitmentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(existingReward != nil && !isDraftMode ? "Nuevo contrato de compromiso" : "Contrato de compromiso")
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
                Text(
                    isDraftMode
                        ? "Este compromiso comenzará recién cuando pulses Activar HabitToll. Mientras esté activo no podrás borrar ni debilitar la recompensa."
                        : "Al guardar, se activará un nuevo compromiso por la duración elegida. Mientras esté activo no podrás eliminar ni debilitar esta recompensa."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.1)))
        }
    }

    private func addPendingHosts() {
        let appended = RewardHostListEditor.append(newHostInput, to: hosts)
        hosts = appended.hosts
        newHostInput = ""
        if let duplicate = appended.duplicate {
            localValidationError = "El dominio \(duplicate) ya está agregado en esta recompensa."
        } else {
            localValidationError = nil
        }
    }

    private func submit() {
        localValidationError = nil
        let finalHosts = RewardHostListEditor.mergedForSubmit(hosts: hosts, pendingInput: newHostInput)
        hosts = finalHosts
        newHostInput = ""

        guard !finalHosts.isEmpty else {
            localValidationError = AppErrorPresenter.message(for: TollError.invalidRewardHost(""))
            return
        }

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
            let resolvedMap = RewardFormDefaults.resolvedTargetDays(
                existing: targetDaysByHabit,
                selectedHabitIDs: selectedHabitIDs,
                period: period
            )
            let targets = availableHabits
                .filter { selectedHabitIDs.contains($0.id) }
                .map { habit in
                    let days = resolvedMap[habit.id] ?? RewardFormDefaults.defaultTargetDays(for: period)
                    return HabitTarget(habitID: habit.id, requiredDays: days)
                }
            condition = .periodic(period: period, targets: targets)
        }

        let grant: UnlockGrant = grantMode == .timed
            ? .timed(duration: TimeInterval(timedMinutes) * 60)
            : .restOfDay

        if let onSaveDraft {
            let now = viewModel.currentDate
            let draft = Reward(
                id: existingReward?.id ?? UUID(),
                title: title,
                hosts: finalHosts,
                condition: condition,
                grant: grant,
                commitment: Commitment(
                    startedAt: now,
                    endsAt: now.addingTimeInterval(TimeInterval(commitmentDays) * 24 * 3600)
                )
            )
            do {
                let validated = try TollEngine.validateDraftReward(
                    draft,
                    against: availableHabits,
                    existingRewards: existingDraftRewards ?? [],
                    at: now
                )
                onSaveDraft(validated)
                dismiss()
            } catch {
                localValidationError = AppErrorPresenter.message(for: error)
            }
            return
        }

        Task {
            let ok: Bool
            if var updated = existingReward {
                let now = viewModel.currentDate
                updated.title = title
                updated.hosts = finalHosts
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
                    hosts: finalHosts,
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

            Text("Extiende el compromiso de \"\(reward.title)\" (\(reward.hosts.joined(separator: ", "))). Mientras siga vigente no podrás borrar ni debilitar esta recompensa.")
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
