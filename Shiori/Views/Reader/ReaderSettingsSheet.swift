import ShioriCore
import SwiftUI

struct ReaderSettingsSheet: View {
    @Binding var settings: ReaderSettings
    @Binding var bookDirection: ReadingDirection
    @Binding var singleCover: Bool
    @Binding var spreadShift: Bool
    let onSettingsChanged: () -> Void

    @Environment(\.dismiss) private var dismiss

    private var appearance: ShelfAppearance {
        settings.shelfAppearance
    }

    var body: some View {
        NavigationStack {
            Form {
                // 1. Frequent controls — fits cleanly inside .medium detent for live page preview
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("操作モード", selection: Binding(
                            get: { settings.interactionMode },
                            set: { newMode in
                                settings.interactionMode = newMode
                                settings.transitionStyle = newMode.recommendedTransition
                            }
                        )) {
                            ForEach(ReaderInteractionMode.allCases) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)

                        TapZoneMiniDiagram(mode: settings.interactionMode, direction: bookDirection)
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

                    Picker("見開き", selection: $settings.spreadMode) {
                        ForEach(SpreadMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .shioriCardRow(appearance)

                    Toggle("余白カット", isOn: $settings.marginCropEnabled)
                        .shioriCardRow(appearance)

                    Toggle("ダーク背景", isOn: $settings.backgroundBrightnessDark)
                        .shioriCardRow(appearance)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("色調")
                            .font(.subheadline)
                            .foregroundStyle(.primary)

                        HStack(spacing: 6) {
                            ForEach(ColorFilterPreset.allCases) { preset in
                                let selected = settings.colorAdjustment.preset == preset
                                Button {
                                    settings.colorAdjustment = preset.defaultAdjustment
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
                                            in: Capsule()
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

                // 2. Detailed Layout & Transitions (visible on .large expansion)
                Section("ページ送り詳細") {
                    Picker("表示モード", selection: $settings.layoutMode) {
                        ForEach(ReaderLayoutMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .shioriCardRow(appearance)

                    if settings.layoutMode == .paged {
                        Picker("ページめくり", selection: $settings.transitionStyle) {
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
                            Text(String(format: "%.1fx", settings.loupeMagnification))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $settings.loupeMagnification, in: 1.6...4.0, step: 0.2)
                    }
                    .shioriCardRow(appearance)

                    Toggle("タップでページ送り", isOn: $settings.tapZonesEnabled)
                        .shioriCardRow(appearance)
                    Toggle("ページ番号表示", isOn: $settings.showPageNumberOverlay)
                        .shioriCardRow(appearance)
                    Toggle("スリープ防止", isOn: $settings.keepScreenAwake)
                        .shioriCardRow(appearance)
                }

                // 3. Fine Color Adjustments
                Section("画質・色調微調整") {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label("明るさ", systemImage: "sun.max")
                            Spacer()
                            Text(String(format: "%+.0f%%", settings.colorAdjustment.brightness * 100))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $settings.colorAdjustment.brightness, in: -0.35...0.35)
                    }
                    .shioriCardRow(appearance)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label("コントラスト", systemImage: "circle.lefthalf.filled")
                            Spacer()
                            Text(String(format: "%.0f%%", settings.colorAdjustment.contrast * 100))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $settings.colorAdjustment.contrast, in: 0.7...1.6)
                    }
                    .shioriCardRow(appearance)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label("ブルーライトカット", systemImage: "eye")
                            Spacer()
                            Text(String(format: "%.0f%%", settings.colorAdjustment.warmth * 100))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $settings.colorAdjustment.warmth, in: 0.0...0.7)
                    }
                    .shioriCardRow(appearance)

                    Toggle("グレースケール", isOn: $settings.colorAdjustment.grayscale)
                        .shioriCardRow(appearance)
                    Toggle("色反転", isOn: $settings.colorAdjustment.invertColors)
                        .shioriCardRow(appearance)

                    if !settings.colorAdjustment.isDefault {
                        Button("リセット", role: .destructive) {
                            settings.colorAdjustment = ColorFilterPreset.normal.defaultAdjustment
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
                        onSettingsChanged()
                        dismiss()
                    }
                }
            }
            .onChange(of: settings) { _, _ in onSettingsChanged() }
            .onChange(of: bookDirection) { _, _ in onSettingsChanged() }
            .onChange(of: singleCover) { _, _ in onSettingsChanged() }
            .onChange(of: spreadShift) { _, _ in onSettingsChanged() }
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
            let w = geo.size.width
            let h = geo.size.height
            ZStack {
                switch mode {
                case .kindle:
                    VStack(spacing: 2) {
                        zoneBox("メニュー", tint: .secondary.opacity(0.18), textColor: .secondary)
                            .frame(height: h * 0.34)
                        HStack(spacing: 2) {
                            if direction == .rtl {
                                zoneBox("次へ", tint: Color.accentColor.opacity(0.22), textColor: Color.accentColor)
                                    .frame(width: w * 0.72)
                                zoneBox("前へ", tint: .secondary.opacity(0.12), textColor: .secondary)
                            } else {
                                zoneBox("前へ", tint: .secondary.opacity(0.12), textColor: .secondary)
                                    .frame(width: w * 0.28)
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
                            textColor: direction == .rtl ? Color.accentColor : .secondary
                        )
                        .frame(width: w * edgeRatio)

                        zoneBox("メニュー", tint: .secondary.opacity(0.18), textColor: .secondary)

                        zoneBox(
                            direction == .rtl ? "前へ" : "次へ",
                            tint: direction == .ltr ? Color.accentColor.opacity(0.22) : .secondary.opacity(0.12),
                            textColor: direction == .ltr ? Color.accentColor : .secondary
                        )
                        .frame(width: w * edgeRatio)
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
