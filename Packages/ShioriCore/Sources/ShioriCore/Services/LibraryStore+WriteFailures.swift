import Foundation

/// Failed database writes. The writer keeps what it could not save queued; these make the failure visible and retry it.
extension LibraryStore {
    /// Mirrors the outcome of every transaction, also of the ones nobody awaits. Call after `writer` was replaced.
    func observeWriteOutcomes() {
        writer?.onTransactionSettled = { [weak self] error in
            let message = error?.localizedDescription
            guard let self, persistenceWriteError != message else { return }
            persistenceWriteError = message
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
