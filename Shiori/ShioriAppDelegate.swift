import ShioriCore
import UIKit

/// Receives the system callbacks SwiftUI has no equivalent for.
@MainActor
final class ShioriAppDelegate: NSObject, UIApplicationDelegate {
    /// The app's download manager. Set by `ShioriApp.init`, which also runs when the system relaunches the app in the
    /// background without any scene. `nil` in unit tests.
    static var downloadManager: DownloadManager?

    func application(
        _: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void,
    ) {
        guard let downloadManager = Self.downloadManager else {
            completionHandler()
            return
        }
        downloadManager.registerBackgroundSessionCompletionHandler(
            identifier: identifier, completionHandler: completionHandler,
        )
    }

    /// Drops everything that can be decoded again. What is on screen keeps its own references.
    func applicationDidReceiveMemoryWarning(_: UIApplication) {
        guard Self.downloadManager != nil else { return }
        CoverImageCache.shared.clearMemoryCache()
        EPUBParser.clearDocumentCache()
        ImageProcessor.shared.clearCache()
    }
}
