import Foundation
import os

/// The JSON library of early versions. Records are decoded one by one, so a damaged one costs only itself.
struct LegacyLibraryState: Decodable {
    var books: [MangaItem]
    var bookmarks: [ShioriBookmark]
    var history: [ReadingHistoryEntry]
    var shelves: [CustomShelf]
    /// `nil` when unreadable, so that the current settings stay.
    var settings: ReaderSettings?
    var didSeedSamples: Bool?
    /// Records that could not be decoded.
    var skippedRecordCount: Int

    private static let logger = Logger(subsystem: "jp.qleap.shiori", category: "LegacyLibraryState")

    private enum CodingKeys: String, CodingKey {
        case books, bookmarks, history, shelves, settings, didSeedSamples
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var skipped = 0
        func records<Record: Decodable>(_ list: [LossyDecodable<Record>]) -> [Record] {
            let values = list.compactMap(\.value)
            skipped += list.count - values.count
            return values
        }
        func optionalRecords<Record: Decodable>(forKey key: CodingKeys) -> [Record] {
            guard container.contains(key) else { return [] }
            guard let list = try? container.decode([LossyDecodable<Record>].self, forKey: key) else {
                skipped += 1
                return []
            }
            return records(list)
        }

        let storedBooks = try container.decode([LossyDecodable<MangaItem>].self, forKey: .books)
        books = records(storedBooks)
        // Not damage but another format: leave the file for a version that can read it.
        guard storedBooks.isEmpty || !books.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .books, in: container, debugDescription: "No readable book")
        }
        bookmarks = optionalRecords(forKey: .bookmarks)
        history = optionalRecords(forKey: .history)
        shelves = optionalRecords(forKey: .shelves)
        settings = try? container.decode(ReaderSettings.self, forKey: .settings)
        didSeedSamples = try? container.decode(Bool.self, forKey: .didSeedSamples)
        skippedRecordCount = skipped
    }

    /// `nil` when there is no file, or nothing in it can be read.
    static func read(from url: URL?) -> LegacyLibraryState? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        do {
            let state = try JSONDecoder().decode(Self.self, from: data)
            if state.skippedRecordCount > 0 {
                logger.error("Skipped \(state.skippedRecordCount, privacy: .public) unreadable records of the legacy library.")
            }
            return state
        } catch {
            logger.error("The legacy library could not be read.")
            return nil
        }
    }
}

/// Decodes to `nil` instead of failing the array it is an element of.
struct LossyDecodable<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) {
        value = try? Value(from: decoder)
    }
}
