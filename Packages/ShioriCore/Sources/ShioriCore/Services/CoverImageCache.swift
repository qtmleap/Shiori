import Foundation
import Nuke
import UIKit

/// Cover artwork loader & disk/memory cache powered by MIT-licensed `Nuke` (`ImagePipeline` + `DataCache`).
@MainActor
public final class CoverImageCache: ObservableObject {
    public static let shared = CoverImageCache()

    private let pipeline: ImagePipeline
    private let dataCache: DataCache?

    private init() {
        let diskCache = try? DataCache(name: "jp.qleap.shiori.covers")
        diskCache?.sizeLimit = 150 * 1024 * 1024
        self.dataCache = diskCache
        self.pipeline = ImagePipeline { config in
            config.dataCache = diskCache
            config.imageCache = ImageCache.shared
            config.dataLoadingQueue.maxConcurrentOperationCount = 4
        }
    }

    private func cacheURL(forKey key: String) -> URL {
        let safe = key.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        return URL(string: "shiori-cover://\(safe)")!
    }

    public func cachedImage(forKey key: String) -> UIImage? {
        let request = ImageRequest(url: cacheURL(forKey: key))
        if let container = pipeline.cache.cachedImage(for: request) {
            return container.image
        }
        if let data = dataCache?.cachedData(for: key), let image = UIImage(data: data) {
            pipeline.cache.storeCachedImage(ImageContainer(image: image), for: request)
            return image
        }
        return nil
    }

    public func store(_ image: UIImage, forKey key: String) {
        let request = ImageRequest(url: cacheURL(forKey: key))
        pipeline.cache.storeCachedImage(ImageContainer(image: image), for: request)
        if let data = image.jpegData(compressionQuality: 0.82) {
            dataCache?.storeData(data, for: key)
        }
    }

    public func loadCover(for item: MangaItem, jellyfinClient: JellyfinClient, localFileURL: URL?) async -> UIImage? {
        if let existing = cachedImage(forKey: item.id) {
            return existing
        }

        // 1. Prefer extracting cover from local EPUB if already downloaded/imported
        if let localFileURL, FileManager.default.fileExists(atPath: localFileURL.path) {
            let extracted: UIImage? = await Task.detached(priority: .utility) {
                guard let doc = try? EPUBParser.open(url: localFileURL) else { return nil }
                return doc.coverImage()
            }.value
            if let extracted {
                store(extracted, forKey: item.id)
                return extracted
            }
        }

        // 2. Otherwise fetch from Jellyfin server via Nuke's ImagePipeline
        if let jfId = item.jellyfinItemId,
           let url = jellyfinClient.coverImageURL(itemId: jfId, tag: item.primaryImageTag) {
            do {
                let image = try await pipeline.image(for: url)
                store(image, forKey: item.id)
                return image
            } catch {
                return nil
            }
        }
        return nil
    }

    public func clearAll() {
        pipeline.cache.removeAll()
        dataCache?.removeAll()
    }
}
