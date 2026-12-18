import ShioriCore
import SwiftUI

/// Unified Bookmarks (複数しおり) & Reading History view.
struct BookmarksHistoryView: View {
    let onOpenBook: (MangaItem, Int?) -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(ReadingStateStore.self) private var readingStore
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.readerTransition) private var readerTransition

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
        settingsStore.shelfAppearance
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
        let usedSet = Set(readingStore.bookmarks.map(\.ribbonColor))
        return BookmarkRibbonColor.allCases.filter { usedSet.contains($0) }
    }

    private var filteredBookmarks: [ShioriBookmark] {
        readingStore.bookmarks
            .filter { colorFilter == nil || $0.ribbonColor == colorFilter }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    private var bookmarksContent: some View {
        let usedRibbonColors = usedRibbonColors
        let filteredBookmarks = filteredBookmarks
        return VStack(spacing: 0) {
            // Only show color filter strip when 2+ distinct bookmark colors are actually in use
            if usedRibbonColors.count >= 2 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Button {
                            colorFilter = nil
                        } label: {
                            Text("すべて (\(readingStore.bookmarks.count))")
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
                        let sourceID = "bookmark-\(mark.id)"
                        Button {
                            if let book = libraryStore.book(id: mark.bookId) {
                                readerTransition?.markSource(sourceID)
                                onOpenBook(book, mark.pageIndex)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                // Left: page thumbnail (or cover fallback) — larger on iPad for readability
                                BookmarkPageThumbView(
                                    book: libraryStore.book(id: mark.bookId),
                                    pageIndex: mark.pageIndex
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
            if readingStore.history.isEmpty {
                ContentUnavailableView("履歴なし", systemImage: "clock.arrow.circlepath")
            } else {
                List {
                    ForEach(groupedHistory, id: \.0) { sectionTitle, entries in
                        Section(sectionTitle) {
                            ForEach(entries) { entry in
                                let sourceID = "history-\(entry.id)"
                                Button {
                                    if let book = libraryStore.book(id: entry.bookId) {
                                        readerTransition?.markSource(sourceID)
                                        onOpenBook(book, entry.pageIndex)
                                    }
                                } label: {
                                    HStack(spacing: 12) {
                                        if let book = libraryStore.book(id: entry.bookId) {
                                            BookStateReader(book: book) { reading, download in
                                                BookCoverView(
                                                    book: book,
                                                    readingState: reading,
                                                    downloadProgress: download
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
                                                let secondaryInk = ShioriPalette(appearance: appearance).secondaryText
                                                Text("P.\(entry.pageIndex + 1) / \(max(entry.totalPages, 1))")
                                                    .font(.caption.monospacedDigit())
                                                    .foregroundStyle(secondaryInk)
                                                Spacer()
                                                Text(formattedRelativeDate(entry.readAt))
                                                    .font(.caption2)
                                                    .foregroundStyle(secondaryInk)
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

        for entry in readingStore.history {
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

    @Environment(\.coverSourceResolver) private var coverSources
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
        .task(id: "\(book?.id ?? "")-\(pageIndex)-\(book?.localFileName ?? "")") {
            guard let book else { return }
            let cover = CoverDescriptor(book: book)
            if let localURL = coverSources?.localFileURL(for: cover) {
                // Disk cache hit → no EPUB parsing at all; miss → cached open + async thumbnail decode, then persist.
                let pageThumb = await BookmarkThumbnailCache.thumbnail(
                    bookId: book.id,
                    pageIndex: pageIndex,
                    epubURL: localURL
                )
                guard !Task.isCancelled else { return }
                if let pageThumb {
                    self.image = pageThumb
                    return
                }
            }
            let coverImage = await CoverImageCache.shared.loadCover(
                bookId: cover.bookId,
                imageTag: cover.imageTag,
                localFileURL: coverSources?.localFileURL(for: cover),
                remoteURL: coverSources?.remoteURL(for: cover)
            )
            guard !Task.isCancelled, let coverImage else { return }
            self.image = coverImage
        }
    }
}

/// Persistent page-thumbnail cache for bookmark rows (`Caches/ShioriBookmarkThumbs/`).
///
/// All work runs off the main actor inside the caller's structured task, so a row scrolled off-screen
/// (cancelled `.task`) stops decoding immediately.
enum BookmarkThumbnailCache {
    static let maxDimension: CGFloat = 180

    private static let directory: URL? = {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = caches.appendingPathComponent("ShioriBookmarkThumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static func fileURL(bookId: String, pageIndex: Int) -> URL? {
        let safeId = String(bookId.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_" ? Character(scalar) : "_"
        })
        return directory?.appendingPathComponent("\(safeId)-p\(pageIndex)-\(Int(maxDimension)).jpg")
    }

    /// Disk hit → decoded thumbnail; miss → `EPUBParser.openCached` + `loadThumbnail`, persisted as JPEG.
    nonisolated static func thumbnail(bookId: String, pageIndex: Int, epubURL: URL) async -> UIImage? {
        let cacheURL = fileURL(bookId: bookId, pageIndex: pageIndex)
        if let cacheURL,
           let data = try? Data(contentsOf: cacheURL),
           let cached = UIImage(data: data) {
            return cached.preparingForDisplay() ?? cached
        }
        if Task.isCancelled { return nil }
        // Serialized per process so several cold rows of the same book parse the EPUB once
        // (later callers hit `EPUBParser`'s document cache).
        guard let doc = await DocumentOpener.shared.open(epubURL) else { return nil }
        if Task.isCancelled { return nil }
        guard let thumb = await doc.loadThumbnail(at: pageIndex, maxDimension: maxDimension) else { return nil }
        if let cacheURL, let data = thumb.jpegData(compressionQuality: 0.82) {
            try? data.write(to: cacheURL, options: .atomic)
        }
        return thumb
    }

    /// Removes every persisted bookmark thumbnail (Settings → キャッシュ削除).
    static func clearAll() {
        guard let directory else { return }
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private actor DocumentOpener {
        static let shared = DocumentOpener()

        func open(_ url: URL) -> EPUBDocument? {
            guard !Task.isCancelled, FileManager.default.fileExists(atPath: url.path) else { return nil }
            return try? EPUBParser.openCached(url: url)
        }
    }
}
