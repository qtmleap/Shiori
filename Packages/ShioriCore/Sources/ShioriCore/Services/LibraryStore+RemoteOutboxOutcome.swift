import Foundation

/// What became of one attempt to send a mutation.
enum PushOutcome: Equatable {
    case succeeded
    /// A newer edit replaced this one, or it was already sent; nothing to do.
    case superseded
    /// Stays queued without blocking others (hidden row, or no longer owned by this account).
    case skipped
    /// The book was deleted.
    case dropped
    /// The server had newer progress, which was adopted instead.
    case resolvedFromServer
    /// The server has newer activity but no usable position. Stays queued: neither side may overwrite the other.
    case unresolvedConflict
    /// The user may not change this item (HTTP 403). Does not affect other edits, and is tried again by the next flush.
    case forbidden(String)
    /// The server claims not to know the item (HTTP 404). Stays queued until a complete listing confirms it, because a
    /// proxy or a restarting server answers the same. Does not affect other edits.
    case notFoundUnverified(String)
    /// The server refuses this very edit; sending it again cannot help. Does not affect other edits.
    case rejectedPermanent(String)
    /// Not sent, because it was rejected for good earlier.
    case heldRejection(String)
    case cancelled
    case persistenceFailed(String)
    case abortAuth(String)
    case abortTransient(String)

    /// Worth repeating after a while.
    var isTransientFailure: Bool {
        switch self {
            case .abortTransient, .notFoundUnverified: true
            default: false
        }
    }

    /// Time alone does not change the answer, so no timer should repeat it.
    var makesRetryPointless: Bool {
        switch self {
            case .skipped, .unresolvedConflict, .forbidden, .rejectedPermanent, .heldRejection: true
            default: false
        }
    }

    /// Would hit the remaining edits too.
    var stopsFlush: Bool {
        switch self {
            case .cancelled, .persistenceFailed, .abortAuth, .abortTransient: true
            default: false
        }
    }

    /// Why the edit has not reached the server although it should have; `nil` when there is nothing to tell the user.
    var failureReason: String? {
        switch self {
            case .succeeded, .superseded, .skipped, .dropped, .resolvedFromServer:
                nil
            case .unresolvedConflict:
                ShioriL10n.text("サーバーに別の読書記録があります。")
            case .cancelled:
                URLError(.cancelled).localizedDescription
            case let .forbidden(reason), let .notFoundUnverified(reason), let .rejectedPermanent(reason),
                 let .heldRejection(reason), let .persistenceFailed(reason), let .abortAuth(reason),
                 let .abortTransient(reason):
                reason
        }
    }
}

/// `RemoteOutboxFlushResult` together with the edits behind it that did not reach the server.
struct OutboxFlushReport: Sendable {
    struct Failure: Sendable {
        let key: PendingRemoteMutationKey
        let reason: String
    }

    private(set) var result = RemoteOutboxFlushResult()
    /// In the order they were noticed, at most one per key. Unlike `result.failed`, this includes edits held back after an
    /// earlier rejection and those behind the failure that stopped the flush.
    private(set) var failures: [Failure] = []

    mutating func record(_ outcome: PushOutcome, of key: PendingRemoteMutationKey) {
        result.count(outcome)
        note(outcome.failureReason, for: key)
    }

    /// `keys` were not tried because `outcome` stopped the flush.
    mutating func recordUntried(_ keys: some Sequence<PendingRemoteMutationKey>, after outcome: PushOutcome) {
        for key in keys {
            note(outcome.failureReason, for: key)
        }
    }

    private mutating func note(_ reason: String?, for key: PendingRemoteMutationKey) {
        failures.removeAll { $0.key == key }
        if let reason {
            failures.append(Failure(key: key, reason: reason))
        }
    }
}

extension RemoteOutboxFlushResult {
    fileprivate mutating func count(_ outcome: PushOutcome) {
        switch outcome {
            case .superseded, .skipped, .heldRejection, .cancelled:
                return
            case .succeeded:
                succeeded += 1
            case .dropped:
                dropped += 1
            case .resolvedFromServer:
                resolvedFromServer += 1
            case .unresolvedConflict, .forbidden, .notFoundUnverified, .rejectedPermanent, .persistenceFailed, .abortAuth,
                 .abortTransient:
                failed += 1
        }
        attempted += 1
    }
}
