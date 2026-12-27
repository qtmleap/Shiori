import Foundation
import enum JellyfinSDK.JellyfinAPIError
import ShioriCore

/// Wording of a sync that did not do what was asked.
enum SyncFeedback {
    /// `nil` when there is nothing to tell: success, a cancelled refresh, or another sync doing the work.
    static func errorMessage(for outcome: JellyfinSyncOutcome, isAuthenticationExpired: Bool = false) -> String? {
        let message: String? = switch outcome {
            case let .failed(reason) where ConnectionSecurityFeedback.isBlocked(description: reason):
                ConnectionSecurityFeedback.message
            case let .failed(reason): String(localized: "同期エラー: \(reason)")
            case let .partialSyncFailure(failedOutboundCount, message):
                String(localized: "一部の変更を同期できませんでした（\(failedOutboundCount) 件）: \(message)")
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

/// A connection iOS refused because it is not encrypted (`NSURLErrorAppTransportSecurityRequiresSecureConnection`).
enum ConnectionSecurityFeedback {
    static var message: String {
        String(localized: "暗号化されていない接続がブロックされました。https:// で始まるアドレスを使うか、サーバーアドレスを確認してください。")
    }

    static func isBlocked(_ error: any Error) -> Bool {
        if let apiError = error as? JellyfinAPIError {
            guard case let .transportError(code) = apiError else { return false }
            return code == "\(NSURLErrorDomain)#\(NSURLErrorAppTransportSecurityRequiresSecureConnection)"
        }
        let error = error as NSError
        if error.domain == NSURLErrorDomain, error.code == NSURLErrorAppTransportSecurityRequiresSecureConnection {
            return true
        }
        return (error.userInfo[NSUnderlyingErrorKey] as? any Error).map(isBlocked) ?? false
    }

    /// For failures that only survive as the system's text, which names the policy in every language.
    static func isBlocked(description: String) -> Bool {
        description.contains("App Transport Security")
            || (description.contains(NSURLErrorDomain)
                && description.contains(String(NSURLErrorAppTransportSecurityRequiresSecureConnection)))
    }
}

extension JellyfinClient {
    /// Whether a download button would do anything. A refused login cannot fetch files either.
    var canDownloadBooks: Bool { isConnected && !isAuthenticationExpired }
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
        message(forExtension: book.normalizedFileExtension)
    }

    static func message(forExtension fileExtension: String?) -> String {
        guard let ext = fileExtension, !ext.isEmpty else {
            return String(localized: "この形式には対応していません")
        }
        return String(localized: "この形式には対応していません（\(ext.uppercased())）")
    }
}

enum PersistenceFeedback {
    static func writeFailure(_ reason: String) -> String {
        String(localized: "保存に失敗しました: \(reason)")
    }

    /// Damaged records that the migration of an old library had to leave out.
    static func skippedRecords(_ count: Int) -> String {
        String(localized: "破損した\(count)件のデータを読み込めませんでした。元のファイルは残しています")
    }

    /// Tells again about a save that is still failing: the reader may have been in front of the first toast.
    @MainActor
    static func reportOutstandingFailure(_ reason: String?, to toasts: AppToastCenter) {
        guard let reason else { return }
        toasts.show(writeFailure(reason), isError: true)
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

/// Wording of a finished batch optimization. A failed book is always mentioned.
@MainActor
enum OptimizationFeedback {
    static func result(
        optimized: Int, failed: Int, savedBytes: Int64, wasCancelled: Bool,
    ) -> (message: String, isError: Bool) {
        if wasCancelled {
            return failed > 0
                ? (String(localized: "最適化を中止しました（\(optimized) 冊完了、\(failed) 冊失敗）"), true)
                : (String(localized: "最適化を中止しました（\(optimized) 冊完了）"), false)
        }
        if failed > 0 {
            return optimized > 0
                ? (String(localized: "\(optimized) 冊を最適化しました（\(failed) 冊は失敗）"), true)
                : (String(localized: "最適化に失敗しました（\(failed) 冊）"), true)
        }
        if optimized == 0 {
            return (String(localized: "すべての保存済み書籍は最適化済みです"), false)
        }
        if savedBytes > 0 {
            let savedText = ByteSizeText.total(savedBytes)
            return (String(localized: "\(optimized) 冊を最適化しました（\(savedText) 節約）"), false)
        }
        return (String(localized: "\(optimized) 冊を最適化済みとして記録しました"), false)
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
