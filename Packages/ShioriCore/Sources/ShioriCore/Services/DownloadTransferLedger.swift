import Foundation
import os

/// One accepted download request. Only what is needed to recognize or repeat it after a relaunch; never credentials.
struct PersistedDownloadAttempt: Codable, Equatable, Sendable {
    /// How far the attempt has come. Only a transfer goes on without the app; the other two are taken up again by the next
    /// launch (`DownloadManager.resumeWaitingDownloads(with:)`). A transfer the app or the system lost becomes one of them
    /// (`DownloadManager.recoverInterruptedTransfers(except:)`).
    enum Phase: Codable, Equatable, Sendable {
        /// Waiting for a free slot.
        case queued
        case transferring
        /// Downloaded into `StagedDownload.directory`, but not validated and installed yet.
        case staged(fileName: String)
    }

    let bookId: String
    private(set) var token: UUID
    let serverId: String?
    let userId: String?
    let quality: DownloadQuality
    let createdAt: Date
    /// The item to request from the server. Optional because ledgers of earlier versions do not have it.
    let jellyfinItemId: String?
    /// Optional for the same reason; those only recorded transfers.
    private var recordedPhase: Phase?

    var phase: Phase {
        get { recordedPhase ?? .transferring }
        set { recordedPhase = newValue == .transferring ? nil : newValue }
    }

    init(
        bookId: String,
        token: UUID = UUID(),
        scope: JellyfinLibraryScope?,
        quality: DownloadQuality,
        createdAt: Date = Date(),
        jellyfinItemId: String? = nil,
        phase: Phase = .transferring,
    ) {
        self.bookId = bookId
        self.token = token
        serverId = scope?.stableServerId
        userId = scope?.stableUserId
        self.quality = quality
        self.createdAt = createdAt
        self.jellyfinItemId = jellyfinItemId
        self.phase = phase
    }

    /// The same request as a new attempt, so nothing that still arrives for the old one is mistaken for its result.
    func requeued() -> PersistedDownloadAttempt {
        var copy = self
        copy.token = UUID()
        copy.phase = .queued
        return copy
    }

    var attempt: DownloadAttempt {
        DownloadAttempt(bookId: bookId, token: token)
    }

    func belongs(to scope: JellyfinLibraryScope?) -> Bool {
        guard let scope, let serverId, let userId else { return false }
        return serverId == scope.stableServerId && userId == scope.stableUserId
    }
}

/// A downloaded file that is in place while the library may not have saved it yet. Exists as long as the file does or
/// until the book's row is on disk, so a download that finished right before a crash or a failed write is not lost.
struct PersistedDownloadCompletion: Codable, Equatable, Sendable {
    let bookId: String
    let token: UUID
    let serverId: String?
    let userId: String?
    let fileName: String
    let appliedQuality: DownloadQuality

    init(_ attempt: PersistedDownloadAttempt, fileName: String, appliedQuality: DownloadQuality) {
        bookId = attempt.bookId
        token = attempt.token
        serverId = attempt.serverId
        userId = attempt.userId
        self.fileName = fileName
        self.appliedQuality = appliedQuality
    }
}

/// `URLSessionTask.taskDescription` of a transfer. It only names a ledger entry: a task without a matching one is never
/// trusted, whatever its description says.
struct BackgroundTaskMetadata: Codable, Equatable, Sendable {
    let bookId: String
    let token: UUID
    let serverId: String?
    let userId: String?
    let qualityRaw: String

    init(_ attempt: PersistedDownloadAttempt) {
        bookId = attempt.bookId
        token = attempt.token
        serverId = attempt.serverId
        userId = attempt.userId
        qualityRaw = attempt.quality.rawValue
    }

    init?(taskDescription: String?) {
        guard let data = taskDescription?.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = decoded
    }

    var taskDescription: String? {
        (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) }
    }
}

/// Durable record of the accepted downloads (waiting, running or yet to be processed), the cancelled ones and the finished
/// ones the library has yet to save. The system continues background transfers while the app is not running, so after a
/// relaunch this decides which of them are still wanted, and what else has to be started or finished.
///
/// Every change is on disk before the call returns, unless it cannot be written: then the last complete file stays, because
/// it is the only record of the other downloads. `writeError` says so, and the next change or `retryFailedSave()` writes
/// everything again. A cancellation the file misses is also noted in `DownloadCancellationFallback`.
@MainActor
final class DownloadTransferLedger {
    static let tombstoneLifetime: TimeInterval = 7 * 24 * 60 * 60
    private static let logger = Logger(subsystem: "jp.qleap.shiori", category: "DownloadTransferLedger")

    private struct Contents: Codable {
        /// The attempt of each book in whatever phase, until it delivered its result.
        var activeAttempts: [String: PersistedDownloadAttempt] = [:]
        /// Cancellation date by token.
        var cancelledTokens: [String: Date] = [:]
        /// By book. Optional because ledgers of earlier versions do not have it.
        var completions: [String: PersistedDownloadCompletion]?
    }

    static var defaultFileURL: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Shiori/download-ledger.json")
    }

    /// `nil` = kept in memory only (foreground sessions, whose transfers end with the process).
    private let fileURL: URL?
    private let fallback: DownloadCancellationFallback?
    private var contents: Contents
    /// Why the file is older than what is in memory; `nil` once it is up to date.
    private(set) var writeError: (any Error)?
    /// How often the file was written, or should have been. For tests.
    private(set) var writeCount = 0

    init(fileURL: URL?, now: Date = Date()) {
        self.fileURL = fileURL
        fallback = fileURL.map(DownloadCancellationFallback.init(ledgerURL:))
        contents = fileURL
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(Contents.self, from: $0) } ?? Contents()
        contents.cancelledTokens = contents.cancelledTokens.filter {
            now.timeIntervalSince($0.value) < Self.tombstoneLifetime
        }
        applyMissedCancellations(now: now)
    }

    /// Ends the attempts of an earlier launch whose cancellation did not reach the file, and tries to write that now.
    private func applyMissedCancellations(now: Date) {
        guard let bookIds = fallback?.bookIds, !bookIds.isEmpty else { return }
        for bookId in bookIds {
            guard let attempt = contents.activeAttempts.removeValue(forKey: bookId) else { continue }
            contents.cancelledTokens[attempt.token.uuidString] = now
        }
        save()
    }

    var activeAttempts: [PersistedDownloadAttempt] {
        Array(contents.activeAttempts.values)
    }

    var completions: [PersistedDownloadCompletion] {
        (contents.completions ?? [:]).values.map(\.self)
    }

    func completion(forBookId bookId: String) -> PersistedDownloadCompletion? {
        contents.completions?[bookId]
    }

    func isCancelled(_ token: UUID) -> Bool {
        contents.cancelledTokens[token.uuidString] != nil
    }

    func isCurrentAttempt(bookId: String, token: UUID) -> Bool {
        currentAttempt(bookId: bookId, token: token) != nil
    }

    func currentAttempt(bookId: String, token: UUID) -> PersistedDownloadAttempt? {
        guard let attempt = contents.activeAttempts[bookId], attempt.token == token, !isCancelled(token) else { return nil }
        return attempt
    }

    /// Records an attempt that waits for a free slot. Replaces an older attempt for the same book.
    func enqueue(_ attempt: PersistedDownloadAttempt) {
        enqueue([attempt])
    }

    /// Records any number of waiting attempts with a single write.
    func enqueue(_ attempts: [PersistedDownloadAttempt]) {
        record(attempts, phase: .queued)
    }

    /// Must be called before the transfer starts. Replaces an older attempt for the same book.
    func begin(_ attempt: PersistedDownloadAttempt) {
        record([attempt], phase: .transferring)
    }

    /// The transfer of a current attempt is complete; `fileName` in `StagedDownload.directory` is still to be processed.
    func stage(bookId: String, token: UUID, fileName: String) {
        guard let attempt = currentAttempt(bookId: bookId, token: token) else { return }
        record([attempt], phase: .staged(fileName: fileName))
    }

    /// Whether the file in `StagedDownload.directory` is still to be processed.
    func isStaged(_ fileName: String) -> Bool {
        contents.activeAttempts.values.contains { $0.phase == .staged(fileName: fileName) }
    }

    private func record(_ attempts: [PersistedDownloadAttempt], phase: PersistedDownloadAttempt.Phase) {
        guard !attempts.isEmpty else { return }
        for var attempt in attempts {
            attempt.phase = phase
            contents.activeAttempts[attempt.bookId] = attempt
        }
        save()
    }

    /// The attempt delivered its result; anything else that arrives for it is stale. `completion` is recorded in the same
    /// write, so a finished file is always known as one or the other.
    func end(bookId: String, token: UUID, completion: PersistedDownloadCompletion? = nil) {
        guard contents.activeAttempts[bookId]?.token == token else { return }
        contents.activeAttempts[bookId] = nil
        if let completion {
            contents.completions = (contents.completions ?? [:]).merging([bookId: completion]) { $1 }
        }
        save()
    }

    /// Call once the book's row is on disk or its file is gone. With a `token`, a later download's record is kept.
    func discardCompletion(bookId: String, token: UUID? = nil) {
        guard let completion = contents.completions?[bookId], token == nil || completion.token == token else { return }
        contents.completions?[bookId] = nil
        save()
    }

    /// Ends the book's attempt for good and returns it.
    @discardableResult
    func cancel(bookId: String, recordTombstone: Bool = true, now: Date = Date()) -> PersistedDownloadAttempt? {
        cancel(bookIds: [bookId], recordTombstones: recordTombstone, now: now).first
    }

    /// Ends the attempts of any number of books with a single write and returns them.
    @discardableResult
    func cancel(bookIds: Set<String>, recordTombstones: Bool = true, now: Date = Date()) -> [PersistedDownloadAttempt] {
        let attempts = bookIds.compactMap { contents.activeAttempts.removeValue(forKey: $0) }
        // While the file is behind, it may still hold an attempt that is already over here.
        guard !attempts.isEmpty || (writeError != nil && !bookIds.isEmpty) else { return [] }
        if recordTombstones {
            for attempt in attempts {
                contents.cancelledTokens[attempt.token.uuidString] = now
            }
        }
        save()
        if writeError != nil {
            fallback?.insert(bookIds)
        }
        return attempts
    }

    func eraseAll() throws {
        contents = Contents()
        writeError = nil
        if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
        fallback?.clear()
    }

    /// Writes what an earlier change could not. Does nothing when the file is up to date.
    func retryFailedSave() {
        if writeError != nil {
            save()
        }
    }

    private func save() {
        guard let fileURL else { return }
        writeCount += 1
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
            )
            try JSONEncoder().encode(contents).write(to: fileURL, options: .atomic)
            writeError = nil
            fallback?.clear()
        } catch {
            // An atomic write that fails leaves the previous file as it was.
            writeError = error
            let code = (error as NSError).code
            Self.logger.error("The download ledger could not be saved (code \(code, privacy: .public)).")
        }
    }
}
