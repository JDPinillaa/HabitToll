import Foundation

public protocol DNSFlushing {
    func flushDNSCache() throws
}

public struct SystemDNSFlusher: DNSFlushing, Sendable {
    private enum CommandError: Error {
        case nonZeroExit(executable: String, status: Int32)
    }

    public init() {}

    public func flushDNSCache() throws {
        try run(executable: "/usr/bin/dscacheutil", arguments: ["-flushcache"])
        try run(executable: "/usr/bin/killall", arguments: ["-HUP", "mDNSResponder"])
    }

    private func run(executable: String, arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            throw BlockerError.dnsFlushFailed(underlying: error)
        }

        guard process.terminationStatus == 0 else {
            throw BlockerError.dnsFlushFailed(
                underlying: CommandError.nonZeroExit(
                    executable: executable,
                    status: process.terminationStatus
                )
            )
        }
    }
}
