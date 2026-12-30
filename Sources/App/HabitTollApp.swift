import AppKit
import Core
import SwiftUI

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    let viewModel: TollViewModel
    let launchAtLogin: LaunchAtLoginController
    var openMainWindowHandler: (() -> Void)?
    private var tickTimer: Timer?
    private var wakeObserver: NSObjectProtocol?

    override init() {
        let service = AppEnvironment.makeLiveService()
        self.viewModel = TollViewModel(service: service)
        self.launchAtLogin = LaunchAtLoginController()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)

        startAppLifecycle()
        viewModel.triggerReconcile()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        launchAtLogin.refresh()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep running in the menu bar so the 1s timer and wake observer stay active.
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            if let openMainWindowHandler {
                openMainWindowHandler()
                return false
            }
            for window in sender.windows where window.canBecomeMain {
                window.makeKeyAndOrderFront(nil)
            }
        }
        sender.activate(ignoringOtherApps: true)
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopAppLifecycle()
    }

    private func startAppLifecycle() {
        guard tickTimer == nil else { return }

        tickTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.viewModel.isBusy else { return }
                await self.viewModel.tick()
            }
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.launchAtLogin.refresh()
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
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("HabitToll", id: "main") {
            ContentView(viewModel: appDelegate.viewModel)
                .onAppear {
                    appDelegate.openMainWindowHandler = {
                        openWindow(id: "main")
                        NSApplication.shared.activate(ignoringOtherApps: true)
                    }
                }
        }
        .windowResizability(.contentMinSize)

        MenuBarExtra {
            MenuBarMenuView(
                viewModel: appDelegate.viewModel,
                launchAtLogin: appDelegate.launchAtLogin,
                openMainWindow: {
                    openWindow(id: "main")
                    NSApplication.shared.activate(ignoringOtherApps: true)
                }
            )
        } label: {
            MenuBarLabelView(viewModel: appDelegate.viewModel)
        }
        .menuBarExtraStyle(.menu)
    }
}
