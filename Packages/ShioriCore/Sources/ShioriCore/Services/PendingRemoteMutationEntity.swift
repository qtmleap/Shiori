import Foundation
import SwiftData

/// Durable outbox row for one `PendingRemoteMutation`.
@Model
public final class PendingRemoteMutationEntity {
    /// `PendingRemoteMutationKey.storageKey`.
    @Attribute(.unique) public var storageKey: String
    public var serverId: String
    public var userId: String
    public var bookId: String
    public var fieldRaw: String
    public var jellyfinItemId: String
    public var generation: Int64
    public var updatedAt: Date

    public var favoriteValue: Bool?
    public var progressActionRaw: String?
    public var currentPage: Int?
    public var totalPages: Int?
    public var chapterProgress: Double?
    public var isCompleted: Bool?
    public var lastReadDate: Date?
    public var fileExtension: String
    public var runTimeTicks: Int64?

    public init(from mutation: PendingRemoteMutation) {
        storageKey = mutation.key.storageKey
        serverId = mutation.key.serverId
        userId = mutation.key.userId
        bookId = mutation.key.bookId
        fieldRaw = mutation.key.field.rawValue
        jellyfinItemId = mutation.jellyfinItemId
        generation = mutation.generation
        updatedAt = mutation.updatedAt
        favoriteValue = mutation.favoriteValue
        progressActionRaw = mutation.progressAction?.rawValue
        currentPage = mutation.currentPage
        totalPages = mutation.totalPages
        chapterProgress = mutation.chapterProgress
        isCompleted = mutation.isCompleted
        lastReadDate = mutation.lastReadDate
        fileExtension = mutation.fileExtension
        runTimeTicks = mutation.runTimeTicks
    }

    /// Replaces the payload (the key columns are immutable per `storageKey`).
    public func update(from mutation: PendingRemoteMutation) {
        jellyfinItemId = mutation.jellyfinItemId
        generation = mutation.generation
        updatedAt = mutation.updatedAt
        favoriteValue = mutation.favoriteValue
        progressActionRaw = mutation.progressAction?.rawValue
        currentPage = mutation.currentPage
        totalPages = mutation.totalPages
        chapterProgress = mutation.chapterProgress
        isCompleted = mutation.isCompleted
        lastReadDate = mutation.lastReadDate
        fileExtension = mutation.fileExtension
        runTimeTicks = mutation.runTimeTicks
    }

    /// `nil` for rows written by a newer app version with an unknown field.
    public func toMutation() -> PendingRemoteMutation? {
        guard let field = RemoteMutationField(rawValue: fieldRaw) else { return nil }
        return PendingRemoteMutation(
            key: PendingRemoteMutationKey(serverId: serverId, userId: userId, bookId: bookId, field: field),
            jellyfinItemId: jellyfinItemId,
            generation: generation,
            updatedAt: updatedAt,
            favoriteValue: favoriteValue,
            progressAction: progressActionRaw.flatMap(JellyfinProgressSyncAction.init(rawValue:)),
            currentPage: currentPage,
            totalPages: totalPages,
            chapterProgress: chapterProgress,
            isCompleted: isCompleted,
            lastReadDate: lastReadDate,
            fileExtension: fileExtension,
            runTimeTicks: runTimeTicks,
        )
    }
}

enum PendingMutationPersistence {
    /// Oldest edit first.
    static func fetchAll(in context: ModelContext) throws -> [PendingRemoteMutation] {
        try context.fetch(FetchDescriptor<PendingRemoteMutationEntity>(
            sortBy: [SortDescriptor(\.updatedAt), SortDescriptor(\.storageKey)],
        )).compactMap { $0.toMutation() }
    }

    /// Applies the outbox part of `batch`: deletes before upserts, without saving.
    static func stage(_ batch: PersistenceBatch, in context: ModelContext) throws {
        for bookId in batch.pendingMutationDeletesForBooks {
            let descriptor = FetchDescriptor<PendingRemoteMutationEntity>(predicate: #Predicate { $0.bookId == bookId })
            for entity in try context.fetch(descriptor) {
                context.delete(entity)
            }
        }
        for storageKey in batch.pendingMutationDeletes {
            for entity in try context.fetch(descriptor(storageKey: storageKey)) {
                context.delete(entity)
            }
        }
        for mutation in batch.pendingMutationUpserts.values {
            if let existing = try context.fetch(descriptor(storageKey: mutation.key.storageKey)).first {
                existing.update(from: mutation)
            } else {
                context.insert(PendingRemoteMutationEntity(from: mutation))
            }
        }
    }

    private static func descriptor(storageKey: String) -> FetchDescriptor<PendingRemoteMutationEntity> {
        FetchDescriptor(predicate: #Predicate { $0.storageKey == storageKey })
    }
}
