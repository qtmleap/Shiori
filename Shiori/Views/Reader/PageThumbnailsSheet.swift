import ShioriCore
import SwiftUI

struct PageThumbnailsSheet: View {
    let book: MangaItem
    let document: EPUBDocument
    let widePageIndices: Set<Int>
    let currentPage: Int
    var direction: ReadingDirection = .rtl
    let onSelectPage: (Int) -> Void
    /// Opens a bookmark at its exact position; without it only its page is selected.
    var onSelectBookmark: ((ShioriBookmark) -> Void)?

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var availableWidth: CGFloat = 0

    private var readingState: ReadingStateStore {
        libraryStore.readingState
    }

    enum Tab: String, CaseIterable, Identifiable {
        case thumbnails = "ページ一覧"
        case bookmarks = "しおり"
        case toc = "目次"
        var id: String {
            rawValue
        }

        var title: LocalizedStringKey {
            LocalizedStringKey(rawValue)
        }
    }

    @State private var selectedTab: Tab = .thumbnails
    @State private var pendingRemoval: ShioriBookmark?

    private var appearance: ShelfAppearance {
        libraryStore.settingsStore.shelfAppearance
    }

    private var palette: ShioriPalette {
        ShioriPalette(appearance: appearance)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("表示", selection: $selectedTab) {
                    ForEach(Tab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                switch selectedTab {
                    case .thumbnails:
                        thumbnailGrid
                    case .bookmarks:
                        bookmarksList
                    case .toc:
                        tocList
                }
            }
            .navigationTitle(book.displayTitle.isEmpty ? String(localized: "ページ") : book.displayTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .shioriSheetStyle(appearance)
    }

    private var thumbnailGrid: some View {
        let count = ShioriLayout.thumbnailColumnCount(for: availableWidth, isRegular: sizeClass == .regular)
        let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: count)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(0 ..< document.pageCount, id: \.self) { index in
                        let isCurrent = (index == currentPage)
                        let isWide = widePageIndices.contains(index)
                        let mark = readingState.bookmark(forBookId: book.id, pageIndex: index)
                        Button {
                            onSelectPage(index)
                            dismiss()
                        } label: {
                            VStack(spacing: 5) {
                                // Fixed portrait container with scaledToFit + clipped: prevents wide spread overflow (P0 fix!)
                                ZStack(alignment: .topTrailing) {
                                    Color(palette.surface)
                                        .aspectRatio(0.70, contentMode: .fit)
                                        .overlay {
                                            PageThumbnailImage(document: document, pageIndex: index)
                                                .padding(isWide ? 4 : 0)
                                        }
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .stroke(
                                                    isCurrent ? Color.accentColor : Color.primary.opacity(0.18),
                                                    lineWidth: isCurrent ? 2.5 : 0.8,
                                                ),
                                        )

                                    if let mark {
                                        ShioriRibbonShape()
                                            .fill(mark.ribbonColor.color)
                                            .frame(width: 12, height: 22)
                                            .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                                            .padding(.trailing, 5)
                                    }

                                    if isWide {
                                        Text("見開き")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(.black.opacity(0.68), in: Capsule())
                                            .padding(5)
                                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                                    }
                                }

                                Text("P.\(index + 1)")
                                    .font(.caption2.monospacedDigit().weight(isCurrent ? .bold : .regular))
                                    .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(thumbnailLabel(page: index, isWide: isWide, hasBookmark: mark != nil))
                        .accessibilityAddTraits(isCurrent ? .isSelected : [])
                        .environment(\.layoutDirection, .leftToRight)
                        .id(index)
                    }
                }
                .environment(\.layoutDirection, direction == .rtl ? .rightToLeft : .leftToRight)
                .padding(16)
            }
            .onGeometryChange(for: CGFloat.self) { geometry in
                geometry.size.width
            } action: { newWidth in
                if abs(newWidth - availableWidth) > 1 {
                    availableWidth = newWidth
                }
            }
            .onAppear {
                proxy.scrollTo(currentPage, anchor: .center)
            }
            // The column count is only known after the first layout, which moves the current page.
            .onChange(of: count) { _, _ in
                proxy.scrollTo(currentPage, anchor: .center)
            }
        }
    }

    private func thumbnailLabel(page: Int, isWide: Bool, hasBookmark: Bool) -> String {
        var parts = [String(localized: "\(String(page + 1))ページ")]
        if isWide {
            parts.append(String(localized: "見開き"))
        }
        if hasBookmark {
            parts.append(String(localized: "しおり"))
        }
        return parts.joined(separator: "、")
    }

    private var bookmarksList: some View {
        let marks = readingState.bookmarks(forBookId: book.id)
        return Group {
            if marks.isEmpty {
                ContentUnavailableView("しおりなし", systemImage: "bookmark")
            } else {
                List {
                    ForEach(marks) { mark in
                        Button {
                            if let onSelectBookmark {
                                onSelectBookmark(mark)
                            } else {
                                onSelectPage(mark.pageIndex)
                            }
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                ShioriRibbonShape()
                                    .fill(mark.ribbonColor.color)
                                    .frame(width: 14, height: 24)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(mark.note.isEmpty ? mark.pageLabel : mark.note)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text(mark.pageLabel)
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .buttonStyle(.plain)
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
            }
        }
        .bookmarkRemovalConfirmation($pendingRemoval) { libraryStore.removeBookmark(id: $0.id) }
    }

    @ViewBuilder
    private var tocList: some View {
        if document.toc.isEmpty {
            ContentUnavailableView("目次なし", systemImage: "list.bullet.rectangle")
        } else {
            List(document.toc) { entry in
                Button {
                    onSelectPage(entry.pageIndex)
                    dismiss()
                } label: {
                    HStack {
                        Text(entry.title)
                            .foregroundStyle(.primary)
                        Spacer()
                        Text("P.\(entry.pageIndex + 1)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .shioriCardRow(appearance)
            }
        }
    }
}

private struct PageThumbnailImage: View {
    let document: EPUBDocument
    let pageIndex: Int
    @State private var thumb: UIImage?

    var body: some View {
        Group {
            if let thumb {
                Image(uiImage: thumb)
                    .resizable()
                    .scaledToFit()
            } else {
                Text("\(pageIndex + 1)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        // Structured task: cancelled automatically when the cell scrolls off-screen (LazyVGrid) or the sheet closes.
        .task(id: pageIndex) {
            let img = await document.loadThumbnail(at: pageIndex, maxDimension: 240)
            guard !Task.isCancelled else { return }
            thumb = img
        }
    }
}
