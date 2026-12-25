import Foundation

extension FileManager {
    /// Keeps a file that can be downloaded again out of iCloud and device backups. Set it on the installed file: replacing
    /// a file may drop the flag. Failures are not reported, since the next launch tries again.
    func excludeFromBackup(_ url: URL) {
        // A copy without the values cached on the caller's instance.
        var url = URL(fileURLWithPath: url.path)
        let isExcluded = try? url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        guard isExcluded != true else { return }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}
