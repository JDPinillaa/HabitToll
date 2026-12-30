import Foundation

public protocol StateStore {
    func load() throws -> Data?
    func save(_ data: Data) throws
}

public struct SessionStateCodec: Sendable {
    public init() {}

    public func encode(_ state: SessionState) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(state)
    }

    public func decode(_ data: Data) throws -> SessionState {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(SessionState.self, from: data)
    }
}
