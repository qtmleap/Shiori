import Foundation

extension FileManager {
    /// Deletes everything inside `directory`, hidden files included, and confirms that it is empty. Throws the first
    /// failure after trying every entry. A missing directory is empty.
    func eraseContents(of directory: URL) throws {
        guard fileExists(atPath: directory.path) else { return }
        var firstError: (any Error)?
        for name in try contentsOfDirectory(atPath: directory.path) {
            do {
                try removeItem(at: directory.appendingPathComponent(name))
            } catch {
                firstError = firstError ?? error
            }
        }
        // A file that was already being removed in the background is no failure.
        if try !contentsOfDirectory(atPath: directory.path).isEmpty {
            throw firstError ?? CocoaError(.fileWriteUnknown)
        }
    }
}
