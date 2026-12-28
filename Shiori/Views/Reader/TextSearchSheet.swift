import ShioriCore
import SwiftUI

/// Searches the text of the open book; a tap on a result opens the page it is on.
struct TextSearchSheet: View {
    let document: EPUBDocument
    let appearance: ShelfAppearance
    let onSelect: (_ match: TextSearchMatch, _ query: String) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isFieldFocused: Bool
    @State private var query: String
    /// `nil` until the text of the book has been collected.
    @State private var search: TextBookSearch?
    @State private var outcome: Outcome?

    /// A finished search, grouped once rather than on every update of the list.
    private struct Outcome {
        let query: String
        let count: Int
        let isTruncated: Bool
        let groups: [TextSearchResult.ChapterGroup]
    }

    /// The text to search arrives after the first keystrokes; it starts the search again.
    private struct SearchKey: Equatable {
        let query: String
        let isReady: Bool
    }

    init(
        document: EPUBDocument,
        initialQuery: String = "",
        appearance: ShelfAppearance,
        onSelect: @escaping (_ match: TextSearchMatch, _ query: String) -> Void,
    ) {
        self.document = document
        self.appearance = appearance
        self.onSelect = onSelect
        _query = State(initialValue: initialQuery)
    }

    private var palette: ShioriPalette {
        ShioriPalette(appearance: appearance)
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchField
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                results
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .navigationTitle("本文を検索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .shioriSheetStyle(appearance)
        .onAppear {
            // With the results of the last search on screen the keyboard would only cover them.
            if trimmedQuery.isEmpty {
                isFieldFocused = true
            }
        }
        .task {
            let document = document
            search = await Task.detached(priority: .userInitiated) { TextBookSearch(document: document) }.value
        }
        .task(id: SearchKey(query: trimmedQuery, isReady: search != nil)) {
            await runSearch()
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline)
                .foregroundStyle(palette.secondaryText)
                .accessibilityHidden(true)
            TextField("検索", text: $query)
                .focused($isFieldFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .foregroundStyle(palette.primaryText)
                .accessibilityIdentifier("reader.search.field")
            if !query.isEmpty {
                Button {
                    query = ""
                    isFieldFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("クリア")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, query.isEmpty ? 12 : 0)
        .frame(minHeight: 44)
        .background(palette.surface, in: Capsule())
    }

    @ViewBuilder
    private var results: some View {
        if trimmedQuery.isEmpty {
            Color.clear
        } else if let outcome {
            if outcome.groups.isEmpty {
                ContentUnavailableView("一致なし", systemImage: "magnifyingglass")
            } else {
                resultList(outcome)
            }
        } else {
            ProgressView()
        }
    }

    private func resultList(_ outcome: Outcome) -> some View {
        List {
            ForEach(outcome.groups) { group in
                Section {
                    ForEach(group.matches) { match in
                        Button {
                            onSelect(match, outcome.query)
                            dismiss()
                        } label: {
                            Text(Self.highlighted(match))
                                .font(.subheadline)
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .shioriCardRow(appearance)
                    }
                } header: {
                    chapterHeader(group)
                }
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .safeAreaInset(edge: .top, spacing: 0) {
            countLabel(outcome)
                .font(.caption.monospacedDigit())
                .foregroundStyle(palette.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.bottom, 6)
                .accessibilityIdentifier("reader.search.count")
        }
    }

    private func countLabel(_ outcome: Outcome) -> Text {
        outcome.isTruncated ? Text("\(outcome.count)件以上") : Text("\(outcome.count)件")
    }

    private func chapterHeader(_ group: TextSearchResult.ChapterGroup) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: group.chapterTitle ?? "P.\(group.chapterIndex + 1)")
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(verbatim: "\(group.matches.count)")
                .monospacedDigit()
        }
        .foregroundStyle(palette.secondaryText)
        .textCase(nil)
    }

    private static func highlighted(_ match: TextSearchMatch) -> AttributedString {
        var matched = AttributedString(match.matchedText)
        matched.foregroundColor = .accentColor
        matched.inlinePresentationIntent = .stronglyEmphasized
        return AttributedString(match.snippetPrefix) + matched + AttributedString(match.snippetSuffix)
    }

    /// Runs again for every change of the query; the old results stay until the new ones are known.
    private func runSearch() async {
        let needle = trimmedQuery
        guard !needle.isEmpty else {
            outcome = nil
            return
        }
        guard let search else { return }
        do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
        let work = Task.detached(priority: .userInitiated) {
            let result = search.search(needle)
            return Outcome(
                query: needle, count: result.matches.count, isTruncated: result.isTruncated,
                groups: result.chapterGroups,
            )
        }
        let finished = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        guard !Task.isCancelled else { return }
        outcome = finished
    }
}
