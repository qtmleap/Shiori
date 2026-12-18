import Foundation

public struct CustomShelf: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var iconName: String
    public var appearanceOverride: ShelfAppearance?
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        name: String,
        iconName: String = "books.vertical.fill",
        appearanceOverride: ShelfAppearance? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.iconName = iconName
        self.appearanceOverride = appearanceOverride
        self.createdAt = createdAt
    }

    /// Default custom shelves that do not duplicate status filters (Reading / Favorites live in the filter menu).
    public static let defaultShelves: [CustomShelf] = [
        CustomShelf(id: "shelf-tsundoku", name: "積読", iconName: "tray.full.fill"),
        CustomShelf(id: "shelf-completed", name: "殿堂入り", iconName: "star.fill")
    ]
}
