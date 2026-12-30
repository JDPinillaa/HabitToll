import Foundation

public struct HabitItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var title: String
    public var subtitle: String
    public var symbolName: String

    public init(
        id: UUID = UUID(),
        title: String,
        subtitle: String = "",
        symbolName: String = "checkmark.circle.fill"
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbolName = symbolName
    }
}
