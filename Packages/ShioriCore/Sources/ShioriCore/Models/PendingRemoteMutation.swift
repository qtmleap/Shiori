import Foundation

/// The independently pushed parts of a book's Jellyfin user data.
public enum RemoteMutationField: String, Codable, Hashable, Sendable {
    case favorite
    case progress
}

public enum JellyfinProgressSyncAction: String, Codable, Hashable, Sendable {
    /// Push the current position (keeps `Played` as given; never clears it on its own).
    case updatePosition
    /// Mark as finished (position 0, `Played = true`).
    case markCompleted
    /// Explicit "mark as unread" reset.
    case markUnplayed
}

/// Identity of one outbox row: at most one pending mutation exists per account, book and field.
public struct PendingRemoteMutationKey: Hashable, Sendable {
    public let serverId: String
    public let userId: String
    public let bookId: String
    public let field: RemoteMutationField

    public init(serverId: String, userId: String, bookId: String, field: RemoteMutationField) {
        self.serverId = serverId
        self.userId = userId
        self.bookId = bookId
        self.field = field
    }

    public var storageKey: String {
        "\(serverId)\u{1F}\(userId)\u{1F}\(bookId)\u{1F}\(field.rawValue)"
    }
}

/// A local favorite / progress edit that still has to reach the Jellyfin server.
public struct PendingRemoteMutation: Identifiable, Hashable, Sendable {
    public var id: String {
        key.storageKey
    }

    public let key: PendingRemoteMutationKey
    public let jellyfinItemId: String
    /// Monotonically increasing per-key generation for ack fencing.
    public var generation: Int64
    public var updatedAt: Date

    public var favoriteValue: Bool?
    public var progressAction: JellyfinProgressSyncAction?
    public var currentPage: Int?
    public var totalPages: Int?
    public var chapterProgress: Double?
    public var isCompleted: Bool?
    public var lastReadDate: Date?
    public var fileExtension: String
    public var runTimeTicks: Int64?

    public init(
        key: PendingRemoteMutationKey,
        jellyfinItemId: String,
        generation: Int64,
        updatedAt: Date,
        favoriteValue: Bool? = nil,
        progressAction: JellyfinProgressSyncAction? = nil,
        currentPage: Int? = nil,
        totalPages: Int? = nil,
        chapterProgress: Double? = nil,
        isCompleted: Bool? = nil,
        lastReadDate: Date? = nil,
        fileExtension: String = "epub",
        runTimeTicks: Int64? = nil,
    ) {
        self.key = key
        self.jellyfinItemId = jellyfinItemId
        self.generation = generation
        self.updatedAt = updatedAt
        self.favoriteValue = favoriteValue
        self.progressAction = progressAction
        self.currentPage = currentPage
        self.totalPages = totalPages
        self.chapterProgress = chapterProgress
        self.isCompleted = isCompleted
        self.lastReadDate = lastReadDate
        self.fileExtension = fileExtension
        self.runTimeTicks = runTimeTicks
    }
}

// MARK: - Validation

extension PendingRemoteMutation {
    /// What a mutation asks the server to do, with everything that takes known to be present and plausible.
    public enum ValidatedPayload: Equatable, Sendable {
        case favorite(Bool)
        case updatePosition(
            currentPage: Int,
            totalPages: Int,
            chapterProgress: Double,
            isCompleted: Bool,
            lastReadDate: Date?,
            fileExtension: String,
            runTimeTicks: Int64?,
        )
        case markCompleted(lastReadDate: Date?)
        case markUnplayed
    }

    /// `nil` when the mutation is damaged. It must then never be sent: a guessed value would overwrite what the server
    /// knows.
    public var validatedPayload: ValidatedPayload? {
        guard generation > 0, [key.serverId, key.userId, key.bookId, jellyfinItemId].allSatisfy(Self.isPresent) else {
            return nil
        }
        switch key.field {
            case .favorite:
                return favoriteValue.map(ValidatedPayload.favorite)
            case .progress:
                return validatedProgress
        }
    }

    private var validatedProgress: ValidatedPayload? {
        switch progressAction {
            case .updatePosition:
                validatedPosition
            case .markCompleted:
                isCompleted == false ? nil : .markCompleted(lastReadDate: lastReadDate)
            case .markUnplayed:
                isUnreadState ? .markUnplayed : nil
            case nil:
                nil
        }
    }

    /// "Mark as unread" resets everything, so a row that still carries reading state contradicts itself.
    private var isUnreadState: Bool {
        // `NaN` and infinity are not equal to 0 either.
        isCompleted != true && (currentPage ?? 0) == 0 && (chapterProgress ?? 0) == 0 && lastReadDate == nil
    }

    private var validatedPosition: ValidatedPayload? {
        // Rows without chapter progress are at the start of the chapter.
        let chapterProgress = chapterProgress ?? 0
        guard let currentPage, currentPage >= 0,
              let totalPages, totalPages >= 0,
              let isCompleted,
              chapterProgress.isFinite, (0 ... 1).contains(chapterProgress),
              Self.isPresent(fileExtension)
        else { return nil }
        return .updatePosition(
            currentPage: currentPage,
            totalPages: totalPages,
            chapterProgress: chapterProgress,
            isCompleted: isCompleted,
            lastReadDate: lastReadDate,
            fileExtension: fileExtension,
            runTimeTicks: runTimeTicks,
        )
    }

    private static func isPresent(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Why one generation of a mutation is no longer sent automatically.
struct RejectedRemoteMutation: Equatable {
    let generation: Int64
    let message: String
}

/// Fields a pull-sync must not overwrite, per book.
public struct PendingMutationProtection: Sendable, Hashable {
    public var protectedFieldsByBookId: [String: Set<RemoteMutationField>]

    public init(protectedFieldsByBookId: [String: Set<RemoteMutationField>] = [:]) {
        self.protectedFieldsByBookId = protectedFieldsByBookId
    }

    public func fields(forBookId bookId: String) -> Set<RemoteMutationField> {
        protectedFieldsByBookId[bookId] ?? []
    }
}

public struct RemoteOutboxFlushResult: Sendable, Equatable {
    public var attempted: Int
    public var succeeded: Int
    /// Edits that were tried but are still unsent: the send failed, the server refused the edit, or its newer
    /// progress could not be used.
    public var failed: Int
    public var dropped: Int
    /// Local edits discarded because the server already had newer progress.
    public var resolvedFromServer: Int

    public init(
        attempted: Int = 0,
        succeeded: Int = 0,
        failed: Int = 0,
        dropped: Int = 0,
        resolvedFromServer: Int = 0,
    ) {
        self.attempted = attempted
        self.succeeded = succeeded
        self.failed = failed
        self.dropped = dropped
        self.resolvedFromServer = resolvedFromServer
    }
}
