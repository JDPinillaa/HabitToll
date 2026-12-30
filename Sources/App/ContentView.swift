import Core
import SwiftUI

struct ContentView: View {
    @ObservedObject var viewModel: HabitTollViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            statusHeader
            habitsSection
            if let errorMessage = viewModel.errorMessage {
                errorBanner(message: errorMessage)
            }
            footerBar
        }
        .padding(22)
        .frame(minWidth: 420, idealWidth: 440)
    }

    private var statusColor: Color {
        switch viewModel.enforcementState {
        case .unverified:
            return .orange
        case .blockedConfirmed:
            return .red
        case .unlockedConfirmed:
            return .green
        }
    }

    private var statusSymbol: String {
        switch viewModel.enforcementState {
        case .unverified:
            return "exclamationmark.shield.fill"
        case .blockedConfirmed:
            return "lock.shield.fill"
        case .unlockedConfirmed:
            return "lock.open.fill"
        }
    }

    private var statusHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: statusSymbol)
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(statusColor)
                    .frame(width: 44, height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(statusColor.opacity(0.12))
                    )

                VStack(alignment: .leading, spacing: 2) {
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
            }

            if let remaining = viewModel.formattedRemainingTime {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Tiempo restante")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(remaining)
                            .font(.system(.title2, design: .monospaced).weight(.bold))
                            .foregroundStyle(.green)
                    }
                    ProgressView(value: viewModel.remainingProgress)
                        .tint(.green)
                }
                .padding(.top, 4)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Progreso de hoy")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(viewModel.completedCount) de \(viewModel.totalHabitsCount)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(
                        value: Double(viewModel.completedCount),
                        total: Double(viewModel.totalHabitsCount)
                    )
                    .tint(viewModel.canToggleHabits ? .accentColor : .secondary)
                }
                .padding(.top, 4)
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
    }

    private var habitsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Hábitos de hoy")
                .font(.headline)

            VStack(spacing: 8) {
                ForEach(viewModel.orderedHabits, id: \.self) { habit in
                    HabitRowView(
                        habit: habit,
                        isCompleted: viewModel.completedHabits.contains(habit),
                        isEnabled: viewModel.canToggleHabits,
                        action: { viewModel.triggerToggleHabit(habit) }
                    )
                }
            }
        }
    }

    private func errorBanner(message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if viewModel.isHelperUnavailable {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Desde la carpeta del repositorio:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("sudo ./scripts/install-helper.sh")
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color(nsColor: .textBackgroundColor))
                        )
                }
            }

            HStack {
                Spacer()
                Button("Reintentar") {
                    viewModel.triggerReconcile(forceSync: true)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(viewModel.isBusy)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.orange.opacity(0.12))
        )
    }

    private var footerBar: some View {
        HStack {
            Text(viewModel.isVerified ? "Bloqueo activo por defecto" : "Sincronización requerida")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Sincronizar") {
                viewModel.triggerReconcile(forceSync: true)
            }
            .buttonStyle(.borderless)
            .font(.caption.weight(.medium))
            .disabled(viewModel.isBusy)
        }
    }
}

private struct HabitRowView: View {
    let habit: Habit
    let isCompleted: Bool
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: isCompleted ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(isCompleted ? Color.accentColor : Color.secondary)

                Image(systemName: HabitPresentation.symbolName(for: habit))
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text(HabitPresentation.title(for: habit))
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .strikethrough(isCompleted, color: .secondary)
                    Text(HabitPresentation.subtitle(for: habit))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled || isCompleted ? 1.0 : 0.6)
    }
}
