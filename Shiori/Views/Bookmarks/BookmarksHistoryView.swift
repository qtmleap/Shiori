import ShioriCore
import SwiftUI

/// Unified Bookmarks (複数しおり) & Reading History view.
struct BookmarksHistoryView: View {
    let onOpenBook: (MangaItem, Int?) -> Void

    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var downloadManager: DownloadManager
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var isRegularWidth: Bool {
        sizeClass == .regular
    }

    enum Segment: String, CaseIterable, Identifiable {
        case bookmarks = "しおり"
        case history = "読書履歴"
        var id: String { rawValue }
        var title: LocalizedStringKey { LocalizedStringKey(rawValue) }
    }

    @State private var segment: Segment = .bookmarks
    @State private var colorFilter: BookmarkRibbonColor? = nil

    private var appearance: ShelfAppearance {
        libraryStore.settings.shelfAppearance
    }

    private var palette: ShioriPalette {
        ShioriPalette(appearance: appearance)
    }

    private static let relativeDateFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale.autoupdatingCurrent
        f.dateTimeStyle = .named
        f.unitsStyle = .short
        return f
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
            .shioriScreenStyle(appearance)
        }
    }

    // MARK: - Bookmarks

    private var usedRibbonColors: [BookmarkRibbonColor] {
        let usedSet = Set(libraryStore.bookmarks.map(\.ribbonColor))
        return BookmarkRibbonColor.allCases.filter { usedSet.contains($0) }
    }

    private var filteredBookmarks: [ShioriBookmark] {
        libraryStore.bookmarks
            .filter { colorFilter == nil || $0.ribbonColor == colorFilter }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    private var bookmarksContent: some View {
        VStack(spacing: 0) {
            // Only show color filter strip when 2+ distinct bookmark colors are actually in use
            if usedRibbonColors.count >= 2 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Button {
                            colorFilter = nil
                        } label: {
                            Text("すべて (\(libraryStore.bookmarks.count))")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(colorFilter == nil ? Color.accentColor : palette.surface, in: Capsule())
                                .foregroundStyle(colorFilter == nil ? .white : palette.primaryText)
                        }
                        ForEach(usedRibbonColors) { ribbon in
                            Button {
                                colorFilter = (colorFilter == ribbon) ? nil : ribbon
                            } label: {
                                HStack(spacing: 5) {
                                    Circle().fill(ribbon.color).frame(width: 9, height: 9)
                                    Text(ribbon.label)
                                        .font(.caption.weight(.medium))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(colorFilter == ribbon ? ribbon.color.opacity(0.22) : palette.surface, in: Capsule())
                                .overlay(Capsule().stroke(colorFilter == ribbon ? ribbon.color : .clear, lineWidth: 1))
                            }
                            .foregroundStyle(palette.primaryText)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                }
            }

            if filteredBookmarks.isEmpty {
                ContentUnavailableView("しおりなし", systemImage: "bookmark")
            } else {
                List {
                    ForEach(filteredBookmarks) { mark in
                        Button {
                            if let book = libraryStore.books.first(where: { $0.id == mark.bookId }) {
                                onOpenBook(book, mark.pageIndex)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                // Left: page thumbnail (or cover fallback) — larger on iPad for readability
                                BookmarkPageThumbView(
                                    book: libraryStore.books.first(where: { $0.id == mark.bookId }),
                                    pageIndex: mark.pageIndex
                                )
                                .frame(width: isRegularWidth ? 52 : 40, height: isRegularWidth ? 74 : 56)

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
                                            .foregroundStyle(.secondary)
                                        if let chapter = mark.chapterTitle, !chapter.isEmpty {
                                            Text(verbatim: "·")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                            Text(chapter)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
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
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .shioriCardRow(appearance)
                        .swipeActions {
                            Button(role: .destructive) {
                                libraryStore.removeBookmark(id: mark.id)
                            } label: {
                                Label("削除", systemImage: "trash")
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .contentMargins(.top, 4, for: .scrollContent)
                .shioriReadableScrollWidth(maxWidth: ShioriLayout.readableMaxWidth)
            }
        }
    }

    // MARK: - Reading History

    private var historyContent: some View {
        Group {
            if libraryStore.history.isEmpty {
                ContentUnavailableView("履歴なし", systemImage: "clock.arrow.circlepath")
            } else {
                List {
                    ForEach(groupedHistory, id: \.0) { sectionTitle, entries in
                        Section(sectionTitle) {
                            ForEach(entries) { entry in
                                Button {
                                    if let book = libraryStore.books.first(where: { $0.id == entry.bookId }) {
                                        onOpenBook(book, entry.pageIndex)
                                    }
                                } label: {
                                    HStack(spacing: 12) {
                                        if let book = libraryStore.books.first(where: { $0.id == entry.bookId }) {
                                            BookCoverView(
                                                book: book,
                                                bookmarkColor: libraryStore.bookmarks(for: book.id).first?.ribbonColor,
                                                downloadState: downloadManager.state(for: book)
                                            )
                                            .frame(width: isRegularWidth ? 52 : 40)
                                        }
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(MangaItem.stripPublisherSuffixes(from: entry.bookTitle))
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                                .lineLimit(2)
                                            HStack {
                                                Text("P.\(entry.pageIndex + 1) / \(max(entry.totalPages, 1))")
                                                    .font(.caption.monospacedDigit())
                                                    .foregroundStyle(.secondary)
                                                Spacer()
                                                Text(formattedRelativeDate(entry.readAt))
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                    .padding(.vertical, 2)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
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
    }

    private var groupedHistory: [(String, [ReadingHistoryEntry])] {
        let cal = Calendar.current
        var today: [ReadingHistoryEntry] = []
        var yesterday: [ReadingHistoryEntry] = []
        var earlier: [ReadingHistoryEntry] = []

        for entry in libraryStore.history {
            if cal.isDateInToday(entry.readAt) {
                today.append(entry)
            } else if cal.isDateInYesterday(entry.readAt) {
                yesterday.append(entry)
            } else {
                earlier.append(entry)
            }
        }

        var sections: [(String, [ReadingHistoryEntry])] = []
        if !today.isEmpty { sections.append((String(localized: "今日"), today)) }
        if !yesterday.isEmpty { sections.append((String(localized: "昨日"), yesterday)) }
        if !earlier.isEmpty { sections.append((String(localized: "それ以前"), earlier)) }
        return sections
    }
}

private struct BookmarkPageThumbView: View {
    let book: MangaItem?
    let pageIndex: Int

    @EnvironmentObject private var downloadManager: DownloadManager
    @EnvironmentObject private var jellyfinClient: JellyfinClient
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color.secondary.opacity(0.12))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            } else {
                Image(systemName: "doc.text")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .stroke(.primary.opacity(0.14), lineWidth: 0.6)
        )
        .task(id: "\(book?.id ?? "")-\(pageIndex)") {
            guard let book else { return }
            if let localURL = downloadManager.localURL(for: book),
               FileManager.default.fileExists(atPath: localURL.path) {
                let idx = pageIndex
                let pageThumb: UIImage? = await Task.detached(priority: .utility) {
                    guard let doc = try? EPUBParser.open(url: localURL) else { return nil }
                    return doc.thumbnailImage(at: idx, maxDimension: 140)
                }.value
                if let pageThumb {
                    self.image = pageThumb
                    return
                }
            }
            self.image = await CoverImageCache.shared.loadCover(
                for: book,
                jellyfinClient: jellyfinClient,
                localFileURL: downloadManager.localURL(for: book)
            )
        }
    }
}
