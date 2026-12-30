import Foundation
import ServiceManagement

public protocol LaunchAtLoginManaging: Sendable {
    var isSupported: Bool { get }
    var isEnabled: Bool { get }
    func setEnabled(_ enabled: Bool) throws
}

public struct SystemLaunchAtLoginManager: LaunchAtLoginManaging {
    private let bundleURL: URL

    public init(bundleURL: URL = Bundle.main.bundleURL) {
        self.bundleURL = bundleURL
    }

    public var isSupported: Bool {
        bundleURL.pathExtension == "app"
    }

    public var isEnabled: Bool {
        guard isSupported else { return false }
        return SMAppService.mainApp.status == .enabled
    }

    public func setEnabled(_ enabled: Bool) throws {
        guard isSupported else { return }
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}

@MainActor
public final class LaunchAtLoginController: ObservableObject {
    @Published public private(set) var isEnabled: Bool
    @Published public private(set) var errorMessage: String?

    public let isSupported: Bool
    private let manager: LaunchAtLoginManaging

    public init(manager: LaunchAtLoginManaging = SystemLaunchAtLoginManager()) {
        self.manager = manager
        self.isSupported = manager.isSupported
        self.isEnabled = manager.isEnabled
    }

    public func refresh() {
        isEnabled = manager.isEnabled
    }

    public func setEnabled(_ enabled: Bool) {
        guard isSupported else { return }
        do {
            try manager.setEnabled(enabled)
            isEnabled = manager.isEnabled
            errorMessage = nil
        } catch {
            isEnabled = manager.isEnabled
            errorMessage = "No se pudo actualizar el inicio automático al encender macOS."
        }
    }
}
