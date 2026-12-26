import ShioriCore
import SwiftUI

extension BookshelfView {
    // MARK: - Custom Shelves Bar

    var customShelvesBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                shelfPill(title: String(localized: "全巻"), icon: "books.vertical.fill", isSelected: selectedShelfId == nil) {
                    selectedShelfId = nil
                }
                ForEach(catalog.shelves) { shelf in
                    shelfPill(title: shelf.displayName, icon: shelf.iconName, isSelected: selectedShelfId == shelf.id) {
                        selectedShelfId = shelf.id
                    }
                    .contextMenu {
                        Button(role: .destructive) {
                            shelfPendingDeletion = shelf
                        } label: {
                            Label("本棚を削除", systemImage: "trash")
                        }
                    }
                }
                Button {
                    showingNewShelfAlert = true
                } label: {
                    Image(systemName: "plus")
                        .font(.caption.weight(.bold))
                        .frame(width: 32, height: 32)
                        .background(palette.surface.opacity(0.85), in: Circle())
                        .foregroundStyle(palette.primaryText)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("本棚を作成")
            }
            .padding(.horizontal, 16)
        }
    }

    func deleteShelf(_ shelf: CustomShelf) {
        if selectedShelfId == shelf.id { selectedShelfId = nil }
        libraryStore.deleteShelf(id: shelf.id)
    }

    func shelfPill(title: String, icon: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .background(
                    isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(palette.surface.opacity(0.88)),
                    in: Capsule(),
                )
                .foregroundStyle(isSelected ? .white : palette.primaryText)
        }
    }

    // MARK: - Continue Reading (Full-width for 1 book, ~85% width horizontal carousel for 2+)

    func continueReadingSection(_ items: [MangaItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("続きから読む")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(palette.primaryText)
                .padding(.horizontal, 16)

            if isRegularWidth {
                if items.count == 1, let onlyBook = items.first {
                    HStack {
                        continueReadingCard(book: onlyBook)
                            .frame(maxWidth: 420)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(items) { book in
                                continueReadingCard(book: book)
                                    .frame(width: 340)
                            }
                        }
                        .scrollTargetLayout()
                        .padding(.horizontal, 16)
                    }
                    .scrollTargetBehavior(.viewAligned)
                }
            } else if items.count == 1, let onlyBook = items.first {
                continueReadingCard(book: onlyBook)
                    .padding(.horizontal, 16)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(items) { book in
                            continueReadingCard(book: book)
                                .containerRelativeFrame(.horizontal, count: 10, span: 8, spacing: 12)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, 16)
                }
                .scrollTargetBehavior(.viewAligned)
            }
        }
    }

    func continueReadingCard(book: MangaItem) -> some View {
        ContinueReadingCard(
            book: book,
            isRegularWidth: isRegularWidth,
            palette: palette,
            onTap: { handleBookTap(book) },
        )
    }

    var emptyShelfView: some View {
        VStack(spacing: 16) {
            Image(systemName: "books.vertical")
                .font(.largeTitle)
                .foregroundStyle(palette.primaryText.opacity(0.45))
            Text("書籍なし")
                .font(.headline)
                .foregroundStyle(palette.primaryText)

            if jellyfinClient.isAuthenticationExpired {
                Button {
                    showingConnectionSheet = true
                } label: {
                    Label("再ログイン", systemImage: "person.badge.key")
                }
                .buttonStyle(.borderedProminent)
            } else if !jellyfinClient.isConnected {
                Button {
                    showingConnectionSheet = true
                } label: {
                    Label("Jellyfin に接続", systemImage: "server.rack")
                }
                .buttonStyle(.borderedProminent)
            } else if catalog.isEmpty {
                Button {
                    Task { await libraryStore.syncJellyfinLibraryReportingFailure(to: toastCenter) }
                } label: {
                    Label("Jellyfin と同期", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.borderedProminent)
            }

            importButton
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }

    func handleBookTap(_ book: MangaItem) {
        onOpenBook(book, nil)
    }
}
