import Foundation
import Get

extension JellyfinClient {
    // MARK: - Serialized Book Mutations

    /// Runs `operation` after every earlier one queued with the same `tailKey` (`serverId␟userId␟itemId`) finished,
    /// whether it succeeded or not. The slot is taken before the first suspension, so call order is send order.
    ///
    /// Cancelling the caller does not cancel `operation`: an aborted request may still reach the server, and letting
    /// it finish is what keeps the next one strictly after it.
    @discardableResult
    public func enqueueBookMutation<T: Sendable>(
        tailKey: String,
        operation: @escaping @MainActor () async throws -> T,
    ) async throws -> T {
        let entryId = UUID()
        let previous = mutationTails[tailKey]?.task
        let work = Task { @MainActor () throws -> T in
            await previous?.value
            return try await operation()
        }
        let tail = Task { @MainActor [weak self] in
            _ = await work.result
            guard let self, mutationTails[tailKey]?.id == entryId else { return }
            mutationTails[tailKey] = nil
        }
        mutationTails[tailKey] = MutationTailEntry(id: entryId, task: tail)
        return try await work.value
    }

    // MARK: - Session-bound Requests

    private func ensureCurrent(_ auth: JellyfinAuthenticatedContext) throws {
        guard session == auth.session, accessToken == auth.token, sessionEpoch == auth.epoch else {
            throw JellyfinSnapshotError.sessionChanged
        }
    }

    /// Sends `request` only while `auth` is still the active login.
    private func sendVoid(_ request: Request<Void>, auth: JellyfinAuthenticatedContext) async throws {
        try ensureCurrent(auth)
        let client = try makeAPIClient(baseURL: auth.session.serverURL, token: auth.token)
        do {
            _ = try await client.send(request)
        } catch {
            throw mapError(error)
        }
    }

    public func fetchUserData(itemId: String, auth: JellyfinAuthenticatedContext) async throws -> JellyfinUserData {
        try ensureCurrent(auth)
        let client = try makeAPIClient(baseURL: auth.session.serverURL, token: auth.token)
        let userData: JellyfinUserData
        do {
            let request = Request<JellyfinUserData>(path: "/Users/\(auth.session.userId)/Items/\(itemId)/UserData")
            userData = try await client.send(request).value
        } catch {
            throw mapError(error)
        }
        // The answer decides whether a local edit is discarded, so it must belong to the current login.
        try ensureCurrent(auth)
        return userData
    }

    public func pushFavorite(itemId: String, isFavorite: Bool, auth: JellyfinAuthenticatedContext) async throws {
        let request = Request<Void>(
            path: "/Users/\(auth.session.userId)/FavoriteItems/\(itemId)",
            method: isFavorite ? .post : .delete,
        )
        try await sendVoid(request, auth: auth)
    }

    /// One request per action. Only the explicit `.markUnplayed` uses `DELETE PlayedItems`, which also resets the
    /// server position.
    public func pushReadingProgress(_ request: JellyfinProgressPushRequest, auth: JellyfinAuthenticatedContext) async throws {
        let userPath = "/Users/\(auth.session.userId)"
        let isMarkingCompleted = request.action == .markCompleted
        switch request.action {
            case .updatePosition, .markCompleted:
                let update = JellyfinUserDataUpdate(
                    playbackPositionTicks: isMarkingCompleted ? 0 : request.ticks,
                    played: isMarkingCompleted || request.isCompleted,
                    isFavorite: nil,
                    lastPlayedDate: request.lastReadDate.map(JellyfinDateCoding.format),
                )
                try await sendVoid(
                    Request(path: "\(userPath)/Items/\(request.itemId)/UserData", method: .post, body: update),
                    auth: auth,
                )
            case .markUnplayed:
                try await sendVoid(Request(path: "\(userPath)/PlayedItems/\(request.itemId)", method: .delete), auth: auth)
        }
    }

    /// Does nothing: unsent progress lives in `LibraryStore`'s outbox (see `LibraryStore.flushPendingWrites()`).
    /// Kept for existing callers.
    public func flushPendingProgressSync() {}

    /// `0 ... 1`; implausible values (e.g. `PlayedPercentage > 100`) count as no progress.
    public static func progressRatio(from userData: JellyfinUserData?) -> Double {
        switch ReadingProgressMath.decodeJellyfinProgress(userData: userData, fileExtension: "epub", runTimeTicks: nil) {
            case .completed: 1.0
            case let .ratio(ratio): ratio
            case .none, .pageIndex: 0
        }
    }
}
