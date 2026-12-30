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
        calendar: Calendar = .current
    ) -> TollEngine {
        let client = UnixSocketHelperClient(socketPath: socketPath)
        let blocker = DynamicHostsBlocker(executor: client)
        let store = FileStateStore(fileURL: stateFileURL)
        return TollEngine(
            clock: clock,
            calendar: calendar,
            store: store,
            hostBlocker: blocker
        )
    }

    public static func makeLiveService(
        socketPath: String = defaultSocketPath,
        stateFileURL: URL = defaultStateFileURL(),
        clock: Clock = SystemClock(),
        calendar: Calendar = .current
    ) -> TollEngineService {
        let engine = makeLiveEngine(
            socketPath: socketPath,
            stateFileURL: stateFileURL,
            clock: clock,
            calendar: calendar
        )
        return TollEngineService(engine: engine, clock: clock, calendar: calendar)
    }
}
