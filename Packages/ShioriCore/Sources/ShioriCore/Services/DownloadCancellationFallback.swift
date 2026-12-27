import Foundation

/// Books whose cancellation the ledger file could not record. Kept in `UserDefaults`, which can still be written when that
/// file cannot, so that a relaunch before the next successful save does not bring a cancelled download back.
///
/// Every successful save clears it. Whatever the file holds for one of these books is therefore older than the
/// cancellation.
struct DownloadCancellationFallback {
    private let key: String
    private var defaults: UserDefaults {
        .standard
    }

    init(ledgerURL: URL) {
        // Relative to the home directory: an app update can move the container.
        let path = ledgerURL.standardizedFileURL.path
        let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path
        let relative = path.hasPrefix(home) ? String(path.dropFirst(home.count)) : path
        key = "shiori.downloadLedger.cancelledBooks:\(relative)"
    }

    var bookIds: Set<String> {
        Set(defaults.stringArray(forKey: key) ?? [])
    }

    func insert(_ cancelled: Set<String>) {
        defaults.set(Array(bookIds.union(cancelled)), forKey: key)
    }

    func clear() {
        defaults.removeObject(forKey: key)
    }
}
