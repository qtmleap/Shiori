import Foundation

/// ISO-8601 date strings as exchanged with Jellyfin.
public enum JellyfinDateCoding {
    /// Accepts dates with or without fractional seconds.
    public static func parse(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        guard let date = try? fractionalStyle.parse(truncatingToMilliseconds(raw)) else {
            return try? wholeSecondStyle.parse(raw)
        }
        // The parsed fraction carries floating-point noise; whole milliseconds compare equal to other dates.
        return Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1000).rounded() / 1000)
    }

    /// .NET sends 7 fractional digits; only the first 3 count.
    private static func truncatingToMilliseconds(_ raw: String) -> String {
        guard let point = raw.firstIndex(of: ".") else { return raw }
        let fraction = raw[raw.index(after: point)...].prefix { $0.isASCII && $0.isNumber }
        return String(raw[...point] + fraction.prefix(3) + raw[fraction.endIndex...])
    }

    /// UTC with fractional seconds.
    public static func format(_ date: Date) -> String {
        // The style truncates to milliseconds, which would turn .123 (stored as .12299…) into .122: round first and
        // stay clear of the boundary.
        let milliseconds = (date.timeIntervalSince1970 * 1000).rounded()
        return fractionalStyle.format(Date(timeIntervalSince1970: milliseconds / 1000 + 0.0001))
    }

    private static let fractionalStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let wholeSecondStyle = Date.ISO8601FormatStyle()
}

public struct JellyfinServerSession: Codable, Equatable, Sendable {
    public var serverURL: String
    public var serverName: String
    public var serverId: String
    public var userId: String
    public var username: String
    public var deviceId: String

    public init(
        serverURL: String,
        serverName: String,
        serverId: String,
        userId: String,
        username: String,
        deviceId: String,
    ) {
        self.serverURL = serverURL
        self.serverName = serverName
        self.serverId = serverId
        self.userId = userId
        self.username = username
        self.deviceId = deviceId
    }
}

/// A login the server accepted, but which is not (necessarily) the active one: see `JellyfinClient.installSession(_:)`.
/// Holds the access token, so it must never be logged or stored as it is.
public struct JellyfinSession: Equatable, Sendable {
    public let serverSession: JellyfinServerSession
    public let accessToken: String

    public init(serverSession: JellyfinServerSession, accessToken: String) {
        self.serverSession = serverSession
        self.accessToken = accessToken
    }
}

public struct JellyfinPublicInfo: Codable, Sendable {
    public let localAddress: String?
    public let serverName: String?
    public let version: String?
    public let productName: String?
    public let id: String?

    enum CodingKeys: String, CodingKey {
        case localAddress = "LocalAddress"
        case serverName = "ServerName"
        case version = "Version"
        case productName = "ProductName"
        case id = "Id"
    }
}

public struct QuickConnectResult: Codable, Sendable {
    public let secret: String
    public let code: String
    public let dateAdded: String?
    public let authenticated: Bool?

    enum CodingKeys: String, CodingKey {
        case secret = "Secret"
        case code = "Code"
        case dateAdded = "DateAdded"
        case authenticated = "Authenticated"
    }
}

public struct JellyfinAuthResponse: Codable, Sendable {
    public let user: JellyfinUser
    public let accessToken: String
    public let serverId: String?

    enum CodingKeys: String, CodingKey {
        case user = "User"
        case accessToken = "AccessToken"
        case serverId = "ServerId"
    }
}

public struct JellyfinUser: Codable, Sendable {
    public let id: String
    public let name: String
    public let serverId: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case serverId = "ServerId"
    }
}

public struct JellyfinItemsResponse: Codable, Sendable {
    public let items: [JellyfinBaseItem]
    public let totalRecordCount: Int?

    enum CodingKeys: String, CodingKey {
        case items = "Items"
        case totalRecordCount = "TotalRecordCount"
    }
}

public struct JellyfinBaseItem: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let type: String?
    public let collectionType: String?
    public let isFolder: Bool?
    public let parentId: String?
    public let seriesName: String?
    public let indexNumber: Int?
    public let overview: String?
    public let path: String?
    public let dateCreated: String?
    public let productionYear: Int?
    public let premiereDate: String?
    public let imageTags: [String: String]?
    public let userData: JellyfinUserData?
    public let tags: [String]?
    public let genres: [String]?
    public let people: [JellyfinPerson]?
    public let runTimeTicks: Int64?

    public init(
        id: String,
        name: String,
        type: String? = nil,
        collectionType: String? = nil,
        isFolder: Bool? = nil,
        parentId: String? = nil,
        seriesName: String? = nil,
        indexNumber: Int? = nil,
        overview: String? = nil,
        path: String? = nil,
        dateCreated: String? = nil,
        productionYear: Int? = nil,
        premiereDate: String? = nil,
        imageTags: [String: String]? = nil,
        userData: JellyfinUserData? = nil,
        tags: [String]? = nil,
        genres: [String]? = nil,
        people: [JellyfinPerson]? = nil,
        runTimeTicks: Int64? = nil,
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.collectionType = collectionType
        self.isFolder = isFolder
        self.parentId = parentId
        self.seriesName = seriesName
        self.indexNumber = indexNumber
        self.overview = overview
        self.path = path
        self.dateCreated = dateCreated
        self.productionYear = productionYear
        self.premiereDate = premiereDate
        self.imageTags = imageTags
        self.userData = userData
        self.tags = tags
        self.genres = genres
        self.people = people
        self.runTimeTicks = runTimeTicks
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case type = "Type"
        case collectionType = "CollectionType"
        case isFolder = "IsFolder"
        case parentId = "ParentId"
        case seriesName = "SeriesName"
        case indexNumber = "IndexNumber"
        case overview = "Overview"
        case path = "Path"
        case dateCreated = "DateCreated"
        case productionYear = "ProductionYear"
        case premiereDate = "PremiereDate"
        case imageTags = "ImageTags"
        case userData = "UserData"
        case tags = "Tags"
        case genres = "Genres"
        case people = "People"
        case runTimeTicks = "RunTimeTicks"
    }

    public var primaryImageTag: String? {
        imageTags?["Primary"]
    }

    public var isDirectory: Bool {
        if isFolder == true {
            return true
        }
        return ["CollectionFolder", "Folder", "UserView", "BoxSet", "Series"].contains(type ?? "")
    }

    public var inferredExtension: String {
        guard let path else { return "epub" }
        let ext = (path as NSString).pathExtension.lowercased()
        return ext.isEmpty ? "epub" : ext
    }

    public var resolvedYear: Int? {
        if let productionYear, productionYear > 1900 {
            return productionYear
        }
        if let premiereDate, premiereDate.count >= 4, let y = Int(premiereDate.prefix(4)), y > 1900 {
            return y
        }
        return nil
    }

    public var parsedDateCreated: Date? {
        JellyfinDateCoding.parse(dateCreated)
    }

    public var primaryAuthor: String? {
        guard let people, !people.isEmpty else { return nil }
        let authorRoles: Set = ["author", "writer", "artist", "illustrator"]
        let roleMatches = people
            .filter { authorRoles.contains(($0.type ?? "").lowercased()) }
            .compactMap(\.name)
        let candidates = roleMatches.isEmpty ? people.compactMap(\.name) : roleMatches
        let cleaned = candidates
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return cleaned.isEmpty ? nil : cleaned.joined(separator: ", ")
    }
}

public struct JellyfinPerson: Codable, Hashable, Sendable {
    public let name: String?
    public let type: String?

    enum CodingKeys: String, CodingKey {
        case name = "Name"
        case type = "Type"
    }
}

public struct JellyfinUserData: Codable, Hashable, Sendable {
    public let playbackPositionTicks: Int64?
    public let playCount: Int?
    public let isFavorite: Bool?
    public let played: Bool?
    public let lastPlayedDate: String?
    public let playedPercentage: Double?

    public init(
        playbackPositionTicks: Int64? = nil,
        playCount: Int? = nil,
        isFavorite: Bool? = nil,
        played: Bool? = nil,
        lastPlayedDate: String? = nil,
        playedPercentage: Double? = nil,
    ) {
        self.playbackPositionTicks = playbackPositionTicks
        self.playCount = playCount
        self.isFavorite = isFavorite
        self.played = played
        self.lastPlayedDate = lastPlayedDate
        self.playedPercentage = playedPercentage
    }

    public var parsedLastPlayedDate: Date? {
        JellyfinDateCoding.parse(lastPlayedDate)
    }

    enum CodingKeys: String, CodingKey {
        case playbackPositionTicks = "PlaybackPositionTicks"
        case playCount = "PlayCount"
        case isFavorite = "IsFavorite"
        case played = "Played"
        case lastPlayedDate = "LastPlayedDate"
        case playedPercentage = "PlayedPercentage"
    }
}

public struct JellyfinUserDataUpdate: Codable, Sendable {
    public let playbackPositionTicks: Int64?
    public let played: Bool?
    public let isFavorite: Bool?
    public let lastPlayedDate: String?

    public init(playbackPositionTicks: Int64?, played: Bool?, isFavorite: Bool?, lastPlayedDate: String? = nil) {
        self.playbackPositionTicks = playbackPositionTicks
        self.played = played
        self.isFavorite = isFavorite
        self.lastPlayedDate = lastPlayedDate
    }

    enum CodingKeys: String, CodingKey {
        case playbackPositionTicks = "PlaybackPositionTicks"
        case played = "Played"
        case isFavorite = "IsFavorite"
        case lastPlayedDate = "LastPlayedDate"
    }
}

/// The exact session an outbox request was built for; requests fail once any part of it changes.
public struct JellyfinAuthenticatedContext: Equatable, Sendable {
    public let session: JellyfinServerSession
    public let token: String
    public let epoch: Int64

    public init(session: JellyfinServerSession, token: String, epoch: Int64) {
        self.session = session
        self.token = token
        self.epoch = epoch
    }
}

public struct JellyfinProgressPushRequest: Equatable, Sendable {
    public let itemId: String
    public let action: JellyfinProgressSyncAction
    /// Position ticks; only used by `.updatePosition`.
    public let ticks: Int64
    public let isCompleted: Bool
    public let lastReadDate: Date?

    public init(
        itemId: String,
        action: JellyfinProgressSyncAction,
        ticks: Int64,
        isCompleted: Bool,
        lastReadDate: Date?,
    ) {
        self.itemId = itemId
        self.action = action
        self.ticks = ticks
        self.isCompleted = isCompleted
        self.lastReadDate = lastReadDate
    }
}
