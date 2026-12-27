import Foundation
import Nuke

// MARK: - Keys & Requests

extension CoverImageCache {
    /// Stable cache key for a book's cover. Includes `primaryImageTag` so a changed server artwork busts the cache.
    public nonisolated static func cacheKey(bookId: String, imageTag: String?) -> String {
        if let imageTag, !imageTag.isEmpty {
            return "\(bookId)#\(imageTag)"
        }
        return bookId
    }

    public nonisolated static func cacheKey(for item: MangaItem) -> String {
        cacheKey(bookId: item.id, imageTag: item.primaryImageTag)
    }

    private static func placeholderURL(forKey key: String) -> URL {
        var safe = String()
        safe.reserveCapacity(key.count)
        for scalar in key.unicodeScalars {
            let value = scalar.value
            let isSafe = (value >= 48 && value <= 57) || (value >= 65 && value <= 90) || (value >= 97 && value <= 122) ||
                value ==
                45 || value == 95
            safe.unicodeScalars.append(isSafe ? scalar : UnicodeScalar(95)!)
        }
        return URL(string: "shiori-cover://\(safe)")!
    }

    /// The single request builder used for every lookup / store / load, so memory-cache keys always match
    /// (Nuke's memory key includes `imageID` **and** processors).
    /// Remote loads do not write to the caches themselves, because Nuke could not tell that the key was invalidated.
    func request(forKey key: String, remoteRequest: URLRequest? = nil) -> ImageRequest {
        var request = ImageRequest(
            urlRequest: remoteRequest ?? URLRequest(url: Self.placeholderURL(forKey: key)),
            processors: [.resize(size: Self.remoteCoverSize)],
            options: remoteRequest == nil ? [] : [.disableMemoryCacheWrites, .disableDiskCacheWrites],
        )
        request.imageID = "shiori-cover/\(key)"
        return request
    }
}
