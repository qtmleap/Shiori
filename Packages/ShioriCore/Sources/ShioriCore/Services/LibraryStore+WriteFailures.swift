import Foundation

/// Failed database writes. The writer keeps what it could not save queued; these make the failure visible and retry it.
extension LibraryStore {
    #if DEBUG
    /// Posted after a transaction was committed and nothing newer is being written, so UI tests know when to relaunch.
    public static let debugPersistenceSettledNotification = Notification.Name("shiori.debug.persistenceSettled")
    #endif

    /// Mirrors the outcome of every transaction, also of the ones nobody awaits. Call after `writer` was replaced.
    func observeWriteOutcomes() {
        writer?.onTransactionSettled = { [weak self] error in
            let message = error?.localizedDescription
            guard let self else { return }
            if persistenceWriteError != message {
                persistenceWriteError = message
            }
            #if DEBUG
            if error == nil {
                NotificationCenter.default.post(name: Self.debugPersistenceSettledNotification, object: nil)
            }
            #endif
        }
    }

    /// Tries to save everything that is still queued. Returns whether nothing is left unsaved.
    public func retryPendingPersistenceWrites() async -> Bool {
        guard !persistenceLoadFailed, let writer, !writer.isReadOnly else { return false }
        do {
            try await writer.flush()
        } catch {
            return false
        }
        // Nothing is sent to the server before it is saved.
        flushPendingRemoteMutationsInBackground()
        return true
    }
}
