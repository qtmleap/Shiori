import Foundation

/// A furigana reading over part of a text page. Offsets are UTF-16 code units of the page's body.
public struct EPUBRubyAnnotation: Codable, Hashable, Sendable {
    public let location: Int
    public let length: Int
    public let reading: String

    public init(location: Int, length: Int, reading: String) {
        self.location = location
        self.length = length
        self.reading = reading
    }

    /// Keeps the annotations that can be drawn over `body`, sorted by location: a non-empty reading over a non-empty,
    /// in-bounds range that splits no character and does not overlap an earlier one.
    static func validated(_ annotations: [EPUBRubyAnnotation], in body: String) -> [EPUBRubyAnnotation] {
        guard !annotations.isEmpty else { return [] }
        let text = body as NSString
        var previousEnd = 0
        return annotations.sorted { $0.location < $1.location }.filter { annotation in
            let (end, overflows) = annotation.location.addingReportingOverflow(annotation.length)
            guard !annotation.reading.isEmpty, annotation.length > 0, !overflows,
                  annotation.location >= previousEnd, end <= text.length else { return false }
            let range = NSRange(location: annotation.location, length: annotation.length)
            guard text.rangeOfComposedCharacterSequences(for: range) == range else { return false }
            previousEnd = end
            return true
        }
    }
}
