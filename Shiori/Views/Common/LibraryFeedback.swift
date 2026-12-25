import Foundation
import ShioriCore

/// Wording of a sync that did not do what was asked.
enum SyncFeedback {
    /// `nil` when there is nothing to tell: success, a cancelled refresh, or another sync doing the work.
    static func errorMessage(for outcome: JellyfinSyncOutcome, isAuthenticationExpired: Bool = false) -> String? {
        let message: String? = switch outcome {
            case let .failed(reason): String(localized: "同期エラー: \(reason)")
            case .sessionChanged: String(localized: "サーバーまたはアカウントが切り替わったため、同期を中止しました")
            case .notConnected: String(localized: "Jellyfin サーバーに接続していません")
            case .completed, .alreadyRunning, .cancelled: nil
        }
        guard message != nil, isAuthenticationExpired else { return message }
        return authenticationExpiredMessage
    }

    static var authenticationExpiredMessage: String {
        String(localized: "認証の有効期限が切れました。再ログインしてください。")
    }
}

/// What the app may claim about the Jellyfin login.
enum JellyfinConnectionStatus: Equatable {
    case connected
    /// The server refused the stored login; the local library stays.
    case expired
    case disconnected

    init(hasSession: Bool, isAuthenticationExpired: Bool) {
        if isAuthenticationExpired {
            self = .expired
        } else {
            self = hasSession ? .connected : .disconnected
        }
    }
}

enum UnsupportedFormatFeedback {
    static func message(for book: MangaItem) -> String {
        guard let ext = book.normalizedFileExtension, !ext.isEmpty else {
            return String(localized: "この形式には対応していません")
        }
        return String(localized: "この形式には対応していません（\(ext.uppercased())）")
    }
}

enum PersistenceFeedback {
    static func writeFailure(_ reason: String) -> String {
        String(localized: "保存に失敗しました: \(reason)")
    }

    /// Never reports success for books that are not on disk.
    static func importResult(
        count: Int, firstError: String?, writeError: String?,
    ) -> (message: String, isError: Bool) {
        if let firstError { return (firstError, true) }
        if let writeError { return (writeFailure(writeError), true) }
        return (String(localized: "\(count)冊をインポートしました"), false)
    }
}

extension LibraryStore {
    /// Syncs and returns how it ended. While another sync is running, waits for it first.
    func syncJellyfinLibraryAwaitingResult() async -> JellyfinSyncOutcome {
        let outcome = await syncJellyfinLibrary()
        guard outcome == .alreadyRunning else { return outcome }
        while catalog.isSyncingJellyfin {
            do {
                try await Task.sleep(for: .milliseconds(200))
            } catch {
                return .cancelled
            }
        }
        // The other sync may have belonged to the login before this one, so only its success counts.
        if let other = lastJellyfinSyncOutcome, case .completed = other { return other }
        return await syncJellyfinLibrary()
    }

    /// The sync behind every user action: a failure is always told.
    @discardableResult
    func syncJellyfinLibraryReportingFailure(to toasts: AppToastCenter?) async -> JellyfinSyncOutcome {
        let outcome = await syncJellyfinLibraryAwaitingResult()
        if let message = SyncFeedback.errorMessage(
            for: outcome, isAuthenticationExpired: jellyfinClient.isAuthenticationExpired,
        ) {
            toasts?.show(message, isError: true)
        }
        return outcome
    }
}
