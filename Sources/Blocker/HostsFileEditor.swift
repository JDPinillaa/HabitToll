import Foundation

public struct HostsFileEditor: Sendable {
    public static let startMarker = "# HABIT-TOLL START"
    public static let endMarker = "# HABIT-TOLL END"

    private let validator: DomainValidator

    public init(validator: DomainValidator = DomainValidator()) {
        self.validator = validator
    }

    public func applyingBlock(to content: String, domains: [String]) throws -> String {
        let validatedDomains = try validator.validateAll(domains)
        var (lines, _) = splitLines(content)
        let usesCRLF = lines.contains { $0.unicodeScalars.last == "\r" }
        let cr = usesCRLF ? "\r" : ""

        var blockLines = [Self.startMarker + cr]
        blockLines.reserveCapacity(validatedDomains.count * 2 + 2)
        for domain in validatedDomains {
            blockLines.append("0.0.0.0 \(domain)\(cr)")
            blockLines.append(":: \(domain)\(cr)")
        }
        blockLines.append(Self.endMarker + cr)

        if let range = try findBlockRange(in: lines) {
            lines.replaceSubrange(range, with: blockLines)
        } else {
            lines.append(contentsOf: blockLines)
        }

        return lines.joined(separator: "\n") + "\n"
    }

    public func removingBlock(from content: String) throws -> String {
        var (lines, hasTrailingNewline) = splitLines(content)
        guard let range = try findBlockRange(in: lines) else {
            return content
        }

        lines.removeSubrange(range)
        if lines.isEmpty {
            return ""
        }

        return lines.joined(separator: "\n") + (hasTrailingNewline ? "\n" : "")
    }

    public func containsBlock(in content: String) throws -> Bool {
        let (lines, _) = splitLines(content)
        return try findBlockRange(in: lines) != nil
    }

    private func splitLines(_ content: String) -> (lines: [String], hasTrailingNewline: Bool) {
        guard !content.isEmpty else {
            return ([], false)
        }

        let newlineScalar: UnicodeScalar = "\n"
        let scalars = content.unicodeScalars
        let hasTrailingNewline = scalars.last == newlineScalar
        let body = hasTrailingNewline ? scalars.dropLast() : scalars[...]

        var lines: [String] = []
        var current = String.UnicodeScalarView()
        for scalar in body {
            if scalar == newlineScalar {
                lines.append(String(current))
                current.removeAll(keepingCapacity: true)
            } else {
                current.append(scalar)
            }
        }
        lines.append(String(current))
        return (lines, hasTrailingNewline)
    }

    private func findBlockRange(in lines: [String]) throws -> ClosedRange<Int>? {
        var startIndex: Int?
        var endIndex: Int?

        for (index, rawLine) in lines.enumerated() {
            let normalized = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if normalized == Self.startMarker {
                guard startIndex == nil else {
                    throw BlockerError.malformedBlockMarkers
                }
                startIndex = index
            } else if normalized == Self.endMarker {
                guard endIndex == nil, startIndex != nil else {
                    throw BlockerError.malformedBlockMarkers
                }
                endIndex = index
            }
        }

        switch (startIndex, endIndex) {
        case (nil, nil):
            return nil
        case let (start?, end?):
            return start...end
        default:
            throw BlockerError.malformedBlockMarkers
        }
    }
}
