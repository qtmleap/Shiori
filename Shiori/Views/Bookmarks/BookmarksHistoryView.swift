import ShioriCore
import SwiftUI

/// Unified Bookmarks (複数しおり) & Reading History view.
struct BookmarksHistoryView: View {
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(ReadingStateStore.self) private var readingStore
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.bookOpener) private var bookOpener

    private var isRegularWidth: Bool {
        sizeClass == .regular
    }

    enum Segment: String, CaseIterable, Identifiable {
        case bookmarks = "しおり"
        case history = "読書履歴"
        var id: String {
            rawValue
        }

        var title: LocalizedStringKey {
            LocalizedStringKey(rawValue)
        }
    }

    @State private var segment: Segment = .bookmarks
    @State private var colorFilter: BookmarkRibbonColor?
    @State private var pendingRemoval: ShioriBookmark?
    @State private var confirmingClearHistory = false

    private var appearance: ShelfAppearance {
        settingsStore.shelfAppearance
    }

    private var palette: ShioriPalette {
        ShioriPalette(appearance: appearance)
    }

    private static let relativeDateFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale.autoupdatingCurrent
        formatter.dateTimeStyle = .named
        formatter.unitsStyle = .short
        return formatter
    }()

    private func formattedRelativeDate(_ date: Date) -> String {
        if abs(date.timeIntervalSinceNow) < 45 {
            return String(localized: "たった今")
        }
        return Self.relativeDateFormatter.localizedString(for: date, relativeTo: Date())
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("表示切替", selection: $segment) {
                    ForEach(Segment.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("bookmarksHistory.segment")
                .frame(maxWidth: isRegularWidth ? 380 : .infinity)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                if segment == .bookmarks {
                    bookmarksContent
                } else {
                    historyContent
                }
            }
            .navigationTitle("しおり・履歴")
            .toolbar {
                if segment == .history, !readingStore.history.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("履歴をクリア", role: .destructive) {
                            confirmingClearHistory = true
                        }
                        .tint(.red)
                        .accessibilityIdentifier("history.clear")
                    }
                }
            }
            .confirmationDialog("履歴をクリアしますか？", isPresented: $confirmingClearHistory, titleVisibility: .visible) {
                Button("履歴をクリア", role: .destructive) {
                    libraryStore.clearReadingHistory()
                }
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("しおりと読書の進捗は残ります。この操作は取り消せません。")
            }
            .shioriScreenStyle(appearance)
        }
    }

    // MARK: - Bookmarks

    private var usedRibbonColors: [BookmarkRibbonColor] {
        BookmarkColorFilter.usedColors(in: readingStore.bookmarks)
    }

    private func filteredBookmarks(by color: BookmarkRibbonColor?) -> [ShioriBookmark] {
        readingStore.bookmarks
            .filter { color == nil || $0.ribbonColor == color }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    private var bookmarksContent: some View {
        let usedRibbonColors = usedRibbonColors
        let activeFilter = BookmarkColorFilter.resolvedColorFilter(selected: colorFilter, available: usedRibbonColors)
        let filteredBookmarks = filteredBookmarks(by: activeFilter)
        return VStack(spacing: 0) {
            // Only show color filter strip when 2+ distinct bookmark colors are actually in use
            if BookmarkColorFilter.isStripVisible(usedColors: usedRibbonColors) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Button {
                            colorFilter = nil
                        } label: {
                            Text("すべて (\(readingStore.bookmarks.count))")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(activeFilter == nil ? Color.accentColor : palette.surface, in: Capsule())
                                .foregroundStyle(activeFilter == nil ? .white : palette.primaryText)
                        }
                        ForEach(usedRibbonColors) { ribbon in
                            Button {
                                colorFilter = (activeFilter == ribbon) ? nil : ribbon
                            } label: {
                                HStack(spacing: 5) {
                                    Circle().fill(ribbon.color).frame(width: 9, height: 9)
                                    Text(ribbon.label)
                                        .font(.caption.weight(.medium))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(activeFilter == ribbon ? ribbon.color.opacity(0.22) : palette.surface, in: Capsule())
                                .overlay(Capsule().stroke(activeFilter == ribbon ? ribbon.color : .clear, lineWidth: 1))
                            }
                            .foregroundStyle(palette.primaryText)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                }
            }

            if filteredBookmarks.isEmpty {
                ContentUnavailableView(
                    "しおりなし", systemImage: "bookmark",
                    description: Text("読書中に挟んだしおりがここに並びます。"),
                )
            } else {
                List {
                    ForEach(filteredBookmarks) { mark in
                        let sourceID = "bookmark-\(mark.id)"
                        Button {
                            bookOpener?.open(
                                bookId: mark.bookId,
                                page: mark.pageIndex,
                                chapterProgress: mark.chapterProgress,
                                sourceID: sourceID,
                            )
                        } label: {
                            HStack(spacing: 12) {
                                // Left: page thumbnail (or cover fallback) — larger on iPad for readability
                                BookmarkPageThumbView(
                                    book: libraryStore.book(id: mark.bookId),
                                    pageIndex: mark.pageIndex,
                                )
                                .frame(width: isRegularWidth ? 52 : 40, height: isRegularWidth ? 74 : 56)
                                .shioriReaderZoomSource(id: sourceID)

                                // Center: Book title (.primary) + note / page / chapter (.secondary)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(MangaItem.stripPublisherSuffixes(from: mark.bookTitle))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)

                                    if !mark.note.isEmpty {
                                        Text(mark.note)
                                            .font(.caption)
                                            .foregroundStyle(.primary)
                                            .lineLimit(2)
                                    }

                                    HStack(spacing: 4) {
                                        Text(mark.pageLabel)
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(palette.secondaryText)
                                        if let chapter = mark.chapterTitle, !chapter.isEmpty {
                                            Text(verbatim: "·")
                                                .font(.caption)
                                                .foregroundStyle(palette.secondaryText)
                                            Text(chapter)
                                                .font(.caption)
                                                .foregroundStyle(palette.secondaryText)
                                                .lineLimit(1)
                                        }
                                    }
                                }

                                Spacer(minLength: 4)

                                // Right: Colored silk ribbon + natural relative timestamp
                                VStack(alignment: .trailing, spacing: 6) {
                                    ShioriRibbonShape()
                                        .fill(mark.ribbonColor.color)
                                        .frame(width: 13, height: 22)
                                    Text(formattedRelativeDate(mark.updatedAt))
                                        .font(.caption2)
                                        .foregroundStyle(palette.secondaryText)
                                }
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("bookmarks.row.\(mark.bookId).\(mark.pageIndex)")
                        .shioriCardRow(appearance)
                        // No destructive role: it would animate the row away before the removal is confirmed.
                        .swipeActions(allowsFullSwipe: false) {
                            Button {
                                pendingRemoval = mark
                            } label: {
                                Label("削除", systemImage: "trash")
                            }
                            .tint(.red)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .contentMargins(.top, 4, for: .scrollContent)
                .shioriReadableScrollWidth(maxWidth: ShioriLayout.readableMaxWidth)
            }
        }
        .bookmarkRemovalConfirmation($pendingRemoval) { libraryStore.removeBookmark(id: $0.id) }
        // `initial` covers bookmarks removed while the history segment was showing.
        .onChange(of: usedRibbonColors, initial: true) { _, available in
            colorFilter = BookmarkColorFilter.resolvedColorFilter(selected: colorFilter, available: available)
        }
    }

    // MARK: - Reading History

    @ViewBuilder
    private var historyContent: some View {
        if readingStore.history.isEmpty {
            ContentUnavailableView(
                "履歴なし", systemImage: "clock.arrow.circlepath",
                description: Text("読んだ本がここに並びます。"),
            )
        } else {
            List {
                ForEach(groupedHistory, id: \.0) { sectionTitle, entries in
                    Section(sectionTitle) {
                        ForEach(entries) { entry in
                            let sourceID = "history-\(entry.id)"
                            Button {
                                bookOpener?.open(bookId: entry.bookId, page: entry.pageIndex, sourceID: sourceID)
                            } label: {
                                HStack(spacing: 12) {
                                    if let book = libraryStore.book(id: entry.bookId) {
                                        BookStateReader(book: book) { reading, download in
                                            BookCoverView(
                                                book: book,
                                                readingState: reading,
                                                downloadProgress: download,
                                                usesCompactBadge: true,
                                            )
                                        }
                                        .frame(width: isRegularWidth ? 52 : 40)
                                        .shioriReaderZoomSource(id: sourceID)
                                    }
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(MangaItem.stripPublisherSuffixes(from: entry.bookTitle))
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(2)
                                        HStack {
                                            Text(entry.totalPages > 0
                                                ? "P.\(entry.pageIndex + 1) / \(entry.totalPages)"
                                                : "P.\(entry.pageIndex + 1)")
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(palette.secondaryText)
                                            Spacer()
                                            Text(formattedRelativeDate(entry.readAt))
                                                .font(.caption2)
                                                .foregroundStyle(palette.secondaryText)
                                        }
                                    }
                                }
                                .padding(.vertical, 2)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("history.row.\(entry.bookId)")
                            .shioriCardRow(appearance)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .contentMargins(.top, 4, for: .scrollContent)
            .shioriReadableScrollWidth(maxWidth: ShioriLayout.readableMaxWidth)
        }
    }

    private var groupedHistory: [(String, [ReadingHistoryEntry])] {
        HistoryDateBucket.sections(readingStore.history, now: Date(), calendar: .current)
            .map { ($0.bucket.title, $0.entries) }
    }
}
