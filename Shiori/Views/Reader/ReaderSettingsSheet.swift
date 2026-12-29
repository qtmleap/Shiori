import ShioriCore
import SwiftUI

/// Values that were actually persisted by the sheet (reported to `ReaderView` so it can rebuild only what changed).
struct ReaderSettingsCommit {
    var previousSettings: ReaderSettings
    var settings: ReaderSettings
    var direction: ReadingDirection
    var singleCover: Bool
    var spreadShift: Bool
}

/// Reader settings editor.
///
/// All edits go to a local `draft`. Colour sliders push `onLiveColorAdjustmentChanged` straight to the UIKit page
/// layer (60 fps, no `SettingsStore` / `ReaderView` invalidation while dragging); everything is committed once the
/// user stops interacting (debounced), on "完了" and on disappear — and only fields that really changed are written.
struct ReaderSettingsSheet: View {
    let bookId: String
    var onLiveColorAdjustmentChanged: ((ColorAdjustment) -> Void)?
    let onCommitted: (ReaderSettingsCommit) -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var draft: ReaderSettings
    @State private var bookDirection: ReadingDirection
    @State private var singleCover: Bool
    @State private var spreadShift: Bool

    /// Last per-book values written (or loaded) so unchanged options are never re-persisted.
    @State private var committedDirection: ReadingDirection
    @State private var committedSingleCover: Bool
    @State private var committedSpreadShift: Bool

    @State private var isDraggingSlider = false
    @State private var commitTask: Task<Void, Never>?

    init(
        bookId: String,
        initialSettings: ReaderSettings,
        initialDirection: ReadingDirection,
        initialSingleCover: Bool,
        initialSpreadShift: Bool,
        onLiveColorAdjustmentChanged: ((ColorAdjustment) -> Void)? = nil,
        onCommitted: @escaping (ReaderSettingsCommit) -> Void,
    ) {
        self.bookId = bookId
        self.onLiveColorAdjustmentChanged = onLiveColorAdjustmentChanged
        self.onCommitted = onCommitted
        _draft = State(initialValue: initialSettings)
        _bookDirection = State(initialValue: initialDirection)
        _singleCover = State(initialValue: initialSingleCover)
        _spreadShift = State(initialValue: initialSpreadShift)
        _committedDirection = State(initialValue: initialDirection)
        _committedSingleCover = State(initialValue: initialSingleCover)
        _committedSpreadShift = State(initialValue: initialSpreadShift)
    }

    private var appearance: ShelfAppearance {
        draft.shelfAppearance
    }

    private func sliderEditing(_ editing: Bool) {
        isDraggingSlider = editing
        if !editing {
            scheduleCommit()
        }
    }

    private func scheduleCommit() {
        commitTask?.cancel()
        commitTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            commit()
        }
    }

    /// Persists only what changed. Safe to call repeatedly.
    private func commit() {
        commitTask?.cancel()
        commitTask = nil

        let settingsStore = libraryStore.settingsStore
        let previous = settingsStore.settings
        let settingsChanged = previous != draft
        let bookChanged = bookDirection != committedDirection
            || singleCover != committedSingleCover
            || spreadShift != committedSpreadShift
        guard settingsChanged || bookChanged else { return }

        if settingsChanged {
            settingsStore.settings = draft
            libraryStore.saveSettings()
        }
        if bookChanged {
            libraryStore.updatePerBookReaderOptions(
                bookId: bookId,
                direction: bookDirection,
                singleCover: singleCover,
                spreadShift: spreadShift,
            )
            committedDirection = bookDirection
            committedSingleCover = singleCover
            committedSpreadShift = spreadShift
        }
        onCommitted(
            ReaderSettingsCommit(
                previousSettings: previous,
                settings: draft,
                direction: bookDirection,
                singleCover: singleCover,
                spreadShift: spreadShift,
            ),
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                // 1. Frequent controls — fits cleanly inside .medium detent for live page preview
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("操作モード", selection: Binding(
                            get: { draft.interactionMode },
                            set: { newMode in
                                draft.interactionMode = newMode
                                draft.transitionStyle = newMode.recommendedTransition
                            },
                        )) {
                            ForEach(ReaderInteractionMode.allCases) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)

                        TapZoneMiniDiagram(mode: draft.interactionMode, direction: bookDirection)
                    }
                    .padding(.vertical, 2)
                    .shioriCardRow(appearance)

                    Picker("綴じ方向", selection: $bookDirection) {
                        ForEach(ReadingDirection.allCases) { dir in
                            Text(dir.label).tag(dir)
                        }
                    }
                    .pickerStyle(.segmented)
                    .shioriCardRow(appearance)

                    Picker("見開き", selection: $draft.spreadMode) {
                        ForEach(SpreadMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .shioriCardRow(appearance)

                    Toggle("余白カット", isOn: $draft.marginCropEnabled)
                        .shioriCardRow(appearance)

                    Toggle("ダーク背景", isOn: $draft.backgroundBrightnessDark)
                        .accessibilityIdentifier("readerSettings.darkBackground")
                        .shioriCardRow(appearance)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("色調")
                            .font(.subheadline)
                            .foregroundStyle(.primary)

                        HStack(spacing: 6) {
                            ForEach(ColorFilterPreset.allCases) { preset in
                                let selected = draft.colorAdjustment.preset == preset
                                Button {
                                    draft.colorAdjustment = preset.defaultAdjustment
                                } label: {
                                    Text(preset.shortLabel)
                                        .font(.caption2.weight(.semibold))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.85)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 8)
                                        .background(
                                            selected
                                                ? Color.accentColor
                                                : Color.secondary.opacity(0.15),
                                            in: Capsule(),
                                        )
                                        .foregroundStyle(selected ? .white : .primary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("色調 \(preset.shortLabel)")
                                .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                        }
                    }
                    .padding(.vertical, 2)
                    .shioriCardRow(appearance)
                }

                // 2. Text EPUB typography (writing direction / typeface / size)
                Section {
                    TextReadingStyleControls(style: $draft.textStyle, appearance: appearance)
                } header: {
                    Text("テキストEPUB")
                } footer: {
                    Text("小説などのテキスト主体のEPUBに適用されます。")
                }

                // 3. Detailed Layout & Transitions (visible on .large expansion)
                Section("ページ送り詳細") {
                    Picker("表示モード", selection: $draft.layoutMode) {
                        ForEach(ReaderLayoutMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .shioriCardRow(appearance)

                    if draft.layoutMode == .paged {
                        Picker("ページめくり", selection: $draft.transitionStyle) {
                            ForEach(PageTransitionStyle.allCases) { style in
                                Text(style.label).tag(style)
                            }
                        }
                        .shioriCardRow(appearance)

                        Toggle("表紙単独", isOn: $singleCover)
                            .shioriCardRow(appearance)
                        Toggle("見開きズレ補正", isOn: $spreadShift)
                            .shioriCardRow(appearance)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("ルーペ倍率")
                            Spacer()
                            Text(String(format: "%.1fx", draft.loupeMagnification))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $draft.loupeMagnification, in: 1.6 ... 4.0, step: 0.2, onEditingChanged: sliderEditing)
                    }
                    .shioriCardRow(appearance)

                    Toggle("タップでページ送り", isOn: $draft.tapZonesEnabled)
                        .shioriCardRow(appearance)
                    Toggle("ページ番号表示", isOn: $draft.showPageNumberOverlay)
                        .shioriCardRow(appearance)
                    Toggle("スリープ防止", isOn: $draft.keepScreenAwake)
                        .shioriCardRow(appearance)
                }

                // 4. Fine Color Adjustments
                Section("画質・色調微調整") {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label("明るさ", systemImage: "sun.max")
                            Spacer()
                            Text(String(format: "%+.0f%%", draft.colorAdjustment.brightness * 100))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $draft.colorAdjustment.brightness, in: -0.35 ... 0.35, onEditingChanged: sliderEditing)
                    }
                    .shioriCardRow(appearance)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label("コントラスト", systemImage: "circle.lefthalf.filled")
                            Spacer()
                            Text(String(format: "%.0f%%", draft.colorAdjustment.contrast * 100))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $draft.colorAdjustment.contrast, in: 0.7 ... 1.6, onEditingChanged: sliderEditing)
                    }
                    .shioriCardRow(appearance)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label("ブルーライトカット", systemImage: "eye")
                            Spacer()
                            Text(String(format: "%.0f%%", draft.colorAdjustment.warmth * 100))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $draft.colorAdjustment.warmth, in: 0.0 ... 0.7, onEditingChanged: sliderEditing)
                    }
                    .shioriCardRow(appearance)

                    Toggle("グレースケール", isOn: $draft.colorAdjustment.grayscale)
                        .shioriCardRow(appearance)
                    Toggle("色反転", isOn: $draft.colorAdjustment.invertColors)
                        .shioriCardRow(appearance)

                    if !draft.colorAdjustment.isDefault {
                        Button("リセット", role: .destructive) {
                            draft.colorAdjustment = ColorFilterPreset.normal.defaultAdjustment
                        }
                        .shioriCardRow(appearance)
                    }
                }
            }
            .contentMargins(.top, 8, for: .scrollContent)
            .navigationTitle("リーダー設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") {
                        commit()
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                }
            }
            // Live colour preview: straight to the UIKit layer, no store / ReaderView invalidation.
            .onChange(of: draft.colorAdjustment) { _, newValue in
                onLiveColorAdjustmentChanged?(newValue)
            }
            // Debounced commit for toggles / pickers (sliders commit when the finger lifts).
            .onChange(of: draft) { _, _ in
                if !isDraggingSlider {
                    scheduleCommit()
                }
            }
            .onChange(of: bookDirection) { _, _ in scheduleCommit() }
            .onChange(of: singleCover) { _, _ in scheduleCommit() }
            .onChange(of: spreadShift) { _, _ in scheduleCommit() }
            .onDisappear { commit() }
        }
        .shioriSheetStyle(appearance)
    }
}

/// Compact schematic diagram showing tap zones for iBunkoS / Kindle / Books without verbose text.
private struct TapZoneMiniDiagram: View {
    let mode: ReaderInteractionMode
    let direction: ReadingDirection

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            ZStack {
                switch mode {
                    case .kindle:
                        VStack(spacing: 2) {
                            zoneBox("メニュー", tint: .secondary.opacity(0.18), textColor: .secondary)
                                .frame(height: height * 0.34)
                            HStack(spacing: 2) {
                                if direction == .rtl {
                                    zoneBox("次へ", tint: Color.accentColor.opacity(0.22), textColor: Color.accentColor)
                                        .frame(width: width * 0.72)
                                    zoneBox("前へ", tint: .secondary.opacity(0.12), textColor: .secondary)
                                } else {
                                    zoneBox("前へ", tint: .secondary.opacity(0.12), textColor: .secondary)
                                        .frame(width: width * 0.28)
                                    zoneBox("次へ", tint: Color.accentColor.opacity(0.22), textColor: Color.accentColor)
                                }
                            }
                        }
                    case .iBunkoS, .books:
                        let edgeRatio: CGFloat = mode == .books ? 0.22 : 0.28
                        HStack(spacing: 2) {
                            zoneBox(
                                direction == .rtl ? "次へ" : "前へ",
                                tint: direction == .rtl ? Color.accentColor.opacity(0.22) : .secondary.opacity(0.12),
                                textColor: direction == .rtl ? Color.accentColor : .secondary,
                            )
                            .frame(width: width * edgeRatio)

                            zoneBox("メニュー", tint: .secondary.opacity(0.18), textColor: .secondary)

                            zoneBox(
                                direction == .rtl ? "前へ" : "次へ",
                                tint: direction == .ltr ? Color.accentColor.opacity(0.22) : .secondary.opacity(0.12),
                                textColor: direction == .ltr ? Color.accentColor : .secondary,
                            )
                            .frame(width: width * edgeRatio)
                        }
                }
            }
        }
        .frame(height: 44)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func zoneBox(_ title: LocalizedStringKey, tint: Color, textColor: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(tint)
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(textColor)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
