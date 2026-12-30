import AppKit
import Core
import SwiftUI

struct ContentView: View {
    @ObservedObject var viewModel: TollViewModel

    var body: some View {
        Group {
            if viewModel.shouldShowOnboarding {
                OnboardingView(viewModel: viewModel)
            } else {
                DashboardView(viewModel: viewModel)
            }
        }
        .frame(minWidth: 560, idealWidth: 620, minHeight: 540, idealHeight: 680)
    }
}

struct ErrorBannerView: View {
    @ObservedObject var viewModel: TollViewModel
    let message: String

    @State private var copiedCommand: Bool = false

    private var commands: AppBundleCommands {
        AppBundleLocator.resolve()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if !viewModel.isHelperUnavailable && viewModel.isVerified {
                    Button {
                        viewModel.dismissError()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }

            if viewModel.isHelperUnavailable {
                VStack(alignment: .leading, spacing: 4) {
                    Text(commands.installHelperContextLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Text(commands.installHelperCommand)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color(nsColor: .textBackgroundColor))
                            )
                        Button(copiedCommand ? "Copiado" : "Copiar") {
                            let pasteboard = NSPasteboard.general
                            pasteboard.clearContents()
                            pasteboard.setString(commands.installHelperCommand, forType: .string)
                            copiedCommand = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
            }

            if !viewModel.isVerified || viewModel.isHelperUnavailable {
                HStack {
                    Spacer()
                    Button("Reintentar") {
                        viewModel.triggerReconcile()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(viewModel.isBusy)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.orange.opacity(0.12))
        )
    }
}
