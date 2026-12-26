import Foundation

/// Resolves localized strings from the host app's `Localizable.xcstrings` (`.main` bundle),
/// falling back cleanly to the Japanese source text when running headless package tests.
public enum ShioriL10n {
    @inlinable
    public static func text(_ key: String.LocalizationValue) -> String {
        String(localized: key, bundle: .main)
    }
}
