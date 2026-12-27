import QuantumLeapUI

/// The one-time tips Shiori sells through the shared tip jar. Nothing in the app depends on them.
enum ShioriTipJar {
    /// From smallest to largest. The identifiers are those in App Store Connect.
    static let options = [
        TipJarOption(
            id: "jp.qleap.shiori.tip.coffee",
            fallbackTitle: String(localized: "コーヒー"),
            systemImage: "cup.and.saucer.fill",
        ),
        TipJarOption(
            id: "jp.qleap.shiori.tip.book",
            fallbackTitle: String(localized: "本"),
            systemImage: "book.closed.fill",
        ),
        TipJarOption(
            id: "jp.qleap.shiori.tip.shelf",
            fallbackTitle: String(localized: "本棚"),
            systemImage: "books.vertical.fill",
        ),
    ]
}
