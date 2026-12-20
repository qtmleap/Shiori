import Foundation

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
    }

    public var primaryImageTag: String? { imageTags?["Primary"] }

    public var isDirectory: Bool {
        if isFolder == true { return true }
        return ["CollectionFolder", "Folder", "UserView", "BoxSet", "Series"].contains(type ?? "")
    }

    public var inferredExtension: String {
        guard let path else { return "epub" }
        let ext = (path as NSString).pathExtension.lowercased()
        return ext.isEmpty ? "epub" : ext
    }

    public var resolvedYear: Int? {
        if let productionYear, productionYear > 1900 { return productionYear }
        if let premiereDate, premiereDate.count >= 4, let y = Int(premiereDate.prefix(4)), y > 1900 {
            return y
        }
        return nil
    }

    public var parsedDateCreated: Date? {
        guard let dateCreated, !dateCreated.isEmpty else { return nil }
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFrac.date(from: dateCreated) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: dateCreated)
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

    public init(playbackPositionTicks: Int64?, played: Bool?, isFavorite: Bool?) {
        self.playbackPositionTicks = playbackPositionTicks
        self.played = played
        self.isFavorite = isFavorite
    }

    enum CodingKeys: String, CodingKey {
        case playbackPositionTicks = "PlaybackPositionTicks"
        case played = "Played"
        case isFavorite = "IsFavorite"
    }
}
