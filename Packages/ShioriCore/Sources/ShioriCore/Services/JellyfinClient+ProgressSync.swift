import Foundation
import Get

extension JellyfinClient {
    // MARK: - Reading Progress & Favorites Sync

    public func syncFavorite(itemId: String, isFavorite: Bool) async {
        guard let session, let token = accessToken,
              let client = try? makeAPIClient(baseURL: session.serverURL, token: token) else { return }
        let req = Request<Void>(
            path: "/Users/\(session.userId)/FavoriteItems/\(itemId)",
            method: isFavorite ? .post : .delete
        )
        _ = try? await client.send(req)
    }

    public func syncReadingProgress(itemId: String, currentPage: Int, totalPages: Int, isCompleted: Bool) async {
        guard let session, let token = accessToken,
              let client = try? makeAPIClient(baseURL: session.serverURL, token: token) else { return }

        let progressRatio: Double
        if isCompleted {
            progressRatio = 1.0
        } else if totalPages > 0 {
            progressRatio = min(max(Double(currentPage + 1) / Double(totalPages), 0.0), 1.0)
        } else {
            progressRatio = 0.0
        }
        let ticks = Int64(progressRatio * Double(Self.progressTicksScale))

        let update = JellyfinUserDataUpdate(
            playbackPositionTicks: ticks,
            played: isCompleted,
            isFavorite: nil
        )
        let userDataReq = Request<Void>(
            path: "/Users/\(session.userId)/Items/\(itemId)/UserData",
            method: .post,
            body: update
        )
        _ = try? await client.send(userDataReq)

        let playedReq = Request<Void>(
            path: "/Users/\(session.userId)/PlayedItems/\(itemId)",
            method: isCompleted ? .post : .delete
        )
        _ = try? await client.send(playedReq)
    }

    // MARK: - Throttled Progress Sync (reader page turns)

    /// Records the latest reading position for `itemId` and pushes it to the server at most once every
    /// `progressSyncInterval` seconds. Completion (`isCompleted == true`) is sent immediately.
    /// Call `flushPendingProgressSync()` when the reader closes or the app goes to background.
    public func scheduleReadingProgressSync(itemId: String, currentPage: Int, totalPages: Int, isCompleted: Bool) {
        guard isConnected else { return }
        pendingProgress[itemId] = PendingProgress(currentPage: currentPage, totalPages: totalPages, isCompleted: isCompleted)
        let now = Date()
        let last = lastProgressSentAt[itemId] ?? .distantPast
        let elapsed = now.timeIntervalSince(last)
        if isCompleted || elapsed >= Self.progressSyncInterval {
            sendPendingProgress(itemId: itemId)
            return
        }
        guard progressFlushTasks[itemId] == nil else { return }
        let wait = Self.progressSyncInterval - elapsed
        progressFlushTasks[itemId] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, wait) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.progressFlushTasks[itemId] = nil
            self.sendPendingProgress(itemId: itemId)
        }
    }

    /// Sends every pending throttled progress update immediately.
    public func flushPendingProgressSync() {
        for itemId in Array(pendingProgress.keys) {
            sendPendingProgress(itemId: itemId)
        }
    }

    private func sendPendingProgress(itemId: String) {
        progressFlushTasks.removeValue(forKey: itemId)?.cancel()
        guard let pending = pendingProgress.removeValue(forKey: itemId) else { return }
        lastProgressSentAt[itemId] = Date()
        Task {
            await self.syncReadingProgress(
                itemId: itemId,
                currentPage: pending.currentPage,
                totalPages: pending.totalPages,
                isCompleted: pending.isCompleted
            )
        }
    }

    public static func progressRatio(from userData: JellyfinUserData?) -> Double {
        guard let userData else { return 0 }
        if userData.played == true { return 1.0 }
        if let pct = userData.playedPercentage, pct > 0 {
            return min(max(pct / 100.0, 0), 1)
        }
        if let ticks = userData.playbackPositionTicks, ticks > 0 {
            return min(max(Double(ticks) / Double(progressTicksScale), 0), 1)
        }
        return 0
    }
}
