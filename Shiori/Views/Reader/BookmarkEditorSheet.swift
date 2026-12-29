import ShioriCore
import SwiftUI

struct BookmarkEditorSheet: View {
    let book: MangaItem
    let pageIndex: Int
    let totalPages: Int
    let chapterTitle: String?
    /// Position inside a text chapter; `nil` on image pages.
    var chapterProgress: Double?
    let existing: ShioriBookmark?

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var note: String = ""
    @State private var ribbonColor: BookmarkRibbonColor = .crimson
    @State private var pendingRemoval: ShioriBookmark?

    private var appearance: ShelfAppearance {
        libraryStore.settingsStore.shelfAppearance
    }

    /// Worded like the saved bookmark.
    private var pageLabel: String {
        ShioriBookmark(
            bookId: book.id,
            bookTitle: book.title,
            pageIndex: pageIndex,
            totalPages: max(totalPages, 1),
            chapterProgress: chapterProgress,
        ).pageLabel
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("ページ") {
                    HStack(spacing: 12) {
                        ShioriRibbonShape()
                            .fill(ribbonColor.color)
                            .frame(width: 18, height: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(book.displayTitle)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(2)
                            Text(verbatim: pageLabel + (chapterTitle.map { "・\($0)" } ?? ""))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .shioriCardRow(appearance)
                }

                Section("しおり紐の色") {
                    HStack(spacing: 14) {
                        ForEach(BookmarkRibbonColor.allCases) { colorOption in
                            Button {
                                ribbonColor = colorOption
                            } label: {
                                VStack(spacing: 4) {
                                    ZStack {
                                        Circle()
                                            .fill(colorOption.color)
                                            .frame(width: 34, height: 34)
                                        if ribbonColor == colorOption {
                                            Image(systemName: "checkmark")
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(.white)
                                        }
                                    }
                                    Text(colorOption.label)
                                        .font(.caption2)
                                        .foregroundStyle(.primary)
                                }
                            }
                            .buttonStyle(.plain)
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.vertical, 4)
                    .shioriCardRow(appearance)
                }

                Section("メモ") {
                    TextField("任意", text: $note, axis: .vertical)
                        .lineLimit(3 ... 6)
                        .shioriCardRow(appearance)
                }

                if let existing {
                    Section {
                        Button("しおりを外す", role: .destructive) {
                            pendingRemoval = existing
                        }
                        .accessibilityIdentifier("bookmarkEditor.remove")
                        .bookmarkRemovalConfirmation($pendingRemoval) { mark in
                            libraryStore.removeBookmark(id: mark.id)
                            dismiss()
                        }
                        .shioriCardRow(appearance)
                    }
                }
            }
            .navigationTitle(existing == nil ? String(localized: "しおりを挟む") : String(localized: "しおりを編集"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("bookmarkEditor.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        libraryStore.upsertBookmark(
                            existingId: existing?.id,
                            book: book,
                            pageIndex: pageIndex,
                            totalPages: totalPages,
                            chapterTitle: chapterTitle,
                            chapterProgress: chapterProgress,
                            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                            ribbonColor: ribbonColor,
                        )
                        dismiss()
                    }
                    .fontWeight(.bold)
                    .accessibilityIdentifier("bookmarkEditor.save")
                }
            }
            .onAppear {
                if let existing {
                    note = existing.note
                    ribbonColor = existing.ribbonColor
                }
            }
        }
        .shioriSheetStyle(appearance)
    }
}
