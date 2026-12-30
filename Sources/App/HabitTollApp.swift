import AppKit
import Core
import SwiftUI

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    let viewModel: HabitTollViewModel
    private var tickTimer: Timer?
    private var wakeObserver: NSObjectProtocol?

    override init() {
        let service: HabitTollEngineService
        do {
            service = try AppEnvironment.makeLiveService()
        } catch {
            fatalError("Failed to initialize HabitTollEngineService: \(error)")
        }
        self.viewModel = HabitTollViewModel(service: service)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)

        startAppLifecycle()
        viewModel.triggerReconcile()
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopAppLifecycle()
    }

    private func startAppLifecycle() {
        guard tickTimer == nil else { return }

        tickTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.viewModel.tick()
            }
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.viewModel.reconcile()
            }
        }
    }

    private func stopAppLifecycle() {
        tickTimer?.invalidate()
        tickTimer = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }
}

@main
struct HabitTollApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("HabitToll") {
            ContentView(viewModel: appDelegate.viewModel)
        }
        .windowResizability(.contentSize)
    }
}
