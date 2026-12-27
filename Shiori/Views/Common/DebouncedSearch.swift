import SwiftUI

/// Remembers the last result of an expensive list query.
///
/// A plain (non-observable) reference held in `@State` and resolved synchronously from `body`, so a keystroke that has
/// not reached the query yet never filters or sorts again.
@MainActor
final class DirectoryQueryCache<Key: Equatable, Value> {
    private var entry: (key: Key, value: Value)?

    func value(for key: Key, compute: () -> Value) -> Value {
        if let entry, entry.key == key {
            return entry.value
        }
        let value = compute()
        entry = (key, value)
        return value
    }
}

private struct DebouncedSearchModifier: ViewModifier {
    let text: String
    @Binding var query: String

    func body(content: Content) -> some View {
        content.task(id: text) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            // Clearing applies immediately.
            if !trimmed.isEmpty {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
            }
            if query != trimmed {
                query = trimmed
            }
        }
    }
}

extension View {
    /// Copies `text`, trimmed, to `query` once typing has paused for 150 ms.
    func debouncedSearch(_ text: String, into query: Binding<String>) -> some View {
        modifier(DebouncedSearchModifier(text: text, query: query))
    }
}
