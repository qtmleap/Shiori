import Foundation

extension NSRegularExpression {
    /// Compiles a pattern that is known at build time. An invalid constant pattern is a programmer error and traps.
    static func literal(pattern: String, options: Options = []) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern, options: options)
        } catch {
            preconditionFailure("Invalid regular expression literal \(pattern): \(error)")
        }
    }
}
