import Blocker

public final class AllowedDomainsExecutor: HelperOperationExecuting, @unchecked Sendable {
    public let allowedDomains: Set<String>
    private let wrapped: HelperOperationExecuting
    private let validator: DomainValidator

    public init(
        allowedDomains: [String],
        wrapped: HelperOperationExecuting,
        validator: DomainValidator = DomainValidator()
    ) throws {
        self.allowedDomains = Set(try validator.validateAll(allowedDomains))
        self.wrapped = wrapped
        self.validator = validator
    }

    public func execute(_ operation: HelperOperation) throws {
        switch operation {
        case .block(let domains):
            let validated = try validator.validateAll(domains)
            for domain in validated {
                guard allowedDomains.contains(domain) else {
                    throw BlockerError.invalidDomain(domain)
                }
            }
            try wrapped.execute(.block(domains: validated))
        case .unblock:
            try wrapped.execute(.unblock)
        }
    }
}
