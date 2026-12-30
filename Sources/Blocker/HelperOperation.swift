import Foundation

public enum HelperOperation: Equatable, Sendable {
    case block(domains: [String])
    case unblock
}

extension HelperOperation: Codable {
    private enum CodingKeys: String, CodingKey {
        case action
        case domains
    }

    private static let blockAction = "block"
    private static let unblockAction = "unblock"

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let action = try container.decode(String.self, forKey: .action)

        switch action {
        case Self.blockAction:
            let rawDomains = try container.decode([String].self, forKey: .domains)
            let validator = DomainValidator()
            do {
                let validated = try validator.validateAll(rawDomains)
                self = .block(domains: validated)
            } catch {
                throw DecodingError.dataCorruptedError(
                    forKey: .domains,
                    in: container,
                    debugDescription: "Invalid domain list in block operation: \(error)"
                )
            }

        case Self.unblockAction:
            self = .unblock

        default:
            throw DecodingError.dataCorruptedError(
                forKey: .action,
                in: container,
                debugDescription: "Unsupported helper action: \(action)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .block(let domains):
            let validated = try DomainValidator().validateAll(domains)
            try container.encode(Self.blockAction, forKey: .action)
            try container.encode(validated, forKey: .domains)
        case .unblock:
            try container.encode(Self.unblockAction, forKey: .action)
        }
    }
}

public protocol HelperOperationExecuting {
    func execute(_ operation: HelperOperation) throws
}
