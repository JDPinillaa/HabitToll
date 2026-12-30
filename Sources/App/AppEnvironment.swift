import Blocker
import Core
import Foundation
import HelperCore

public enum AppEnvironment {
    public static let defaultSocketPath = "/var/run/habittoll-helper.sock"

    public static func defaultStateFileURL(fileManager: FileManager = .default) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("HabitToll", isDirectory: true)
            .appendingPathComponent("state.json")
    }

    public static func makeLiveEngine(
        socketPath: String = defaultSocketPath,
        stateFileURL: URL = defaultStateFileURL(),
        clock: Clock = SystemClock(),
        calendar: Calendar = .current,
        configuration: HabitTollConfiguration = .default
    ) throws -> HabitTollEngine {
        let client = UnixSocketHelperClient(socketPath: socketPath)
        let blocker = try HostsBlocker(site: .instagram, executor: client)
        let store = FileStateStore(fileURL: stateFileURL)
        return HabitTollEngine(
            clock: clock,
            calendar: calendar,
            configuration: configuration,
            store: store,
            blocker: blocker
        )
    }

    public static func makeLiveService(
        socketPath: String = defaultSocketPath,
        stateFileURL: URL = defaultStateFileURL(),
        clock: Clock = SystemClock(),
        calendar: Calendar = .current,
        configuration: HabitTollConfiguration = .default
    ) throws -> HabitTollEngineService {
        let engine = try makeLiveEngine(
            socketPath: socketPath,
            stateFileURL: stateFileURL,
            clock: clock,
            calendar: calendar,
            configuration: configuration
        )
        return HabitTollEngineService(engine: engine)
    }
}
