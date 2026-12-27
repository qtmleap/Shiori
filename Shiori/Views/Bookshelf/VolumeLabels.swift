import Foundation
import ShioriCore

enum VolumeNumberText {
    /// "5" or "5.5"; `nil` for numbers no volume has.
    static func string(_ number: Double?) -> String? {
        guard let number, number.isFinite, number >= 0, number < 10000 else { return nil }
        return number.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(number))" : "\(number)"
    }
}

/// Title of the button that opens a series where the reader left off.
enum SeriesResumeLabel {
    static func text(volumeNumber: Double?, isStarted: Bool) -> String {
        guard let volume = VolumeNumberText.string(volumeNumber) else {
            return isStarted ? String(localized: "続きから読む") : String(localized: "最初から読む")
        }
        return isStarted
            ? String(localized: "続きを読む・第\(volume)巻")
            : String(localized: "\(volume)巻から読む")
    }
}

/// Text of a cover without artwork. The volume stands apart from the series, so it never ends up alone with the last
/// character of the title.
struct PlaceholderCoverCaption: Equatable {
    let title: String
    let volume: String?

    init(bookTitle: String) {
        let fullTitle = MangaItem.stripPublisherSuffixes(from: bookTitle)
        let series = MangaItem.inferSeriesName(from: bookTitle)
        // An unchanged name still has the number in it.
        guard let number = VolumeNumberText.string(MangaItem.inferVolumeNumber(from: bookTitle)),
              !series.isEmpty, series != fullTitle
        else {
            title = fullTitle
            volume = nil
            return
        }
        title = series
        volume = number
    }
}
