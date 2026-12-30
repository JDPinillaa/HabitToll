import AppKit
import Combine
import Core
import SwiftUI

private final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}

@main
struct HabitTollApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var viewModel: HabitTollViewModel
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    init() {
        let engine: HabitTollEngine
        do {
            engine = try AppEnvironment.makeLiveEngine()
        } catch {
            fatalError("Failed to initialize HabitTollEngine: \(error)")
        }
        _viewModel = StateObject(wrappedValue: HabitTollViewModel(engine: engine))
    }

    var body: some Scene {
        WindowGroup("HabitToll") {
            ContentView(viewModel: viewModel)
                .onAppear {
                    viewModel.reconcile()
                }
                .onReceive(timer) { _ in
                    viewModel.tick()
                }
                .onReceive(
                    NSWorkspace.shared.notificationCenter.publisher(
                        for: NSWorkspace.didWakeNotification
                    )
                ) { _ in
                    viewModel.reconcile()
                }
        }
        .windowResizability(.contentSize)
    }
}
