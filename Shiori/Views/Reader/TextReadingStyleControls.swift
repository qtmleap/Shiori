import ShioriCore
import SwiftUI

/// Rows that edit `TextReadingStyle` (writing direction, typeface, size, live preview).
///
/// Meant to be dropped inside a `Section` of a `Form` — used by both the in-reader settings sheet and the app
/// Settings screen so the two always stay in sync. Every row writes straight into the bound style; persistence is
/// the host's job (sheet's debounced `commit()` / `SettingsStore`'s own saving). Line spacing and margins are kept
/// per device in `UserDefaults` and are saved here.
struct TextReadingStyleControls: View {
    @Binding var style: TextReadingStyle
    let appearance: ShelfAppearance

    @AppStorage(TextLineSpacingPreset.storageKey) private var lineSpacing: TextLineSpacingPreset = .standard
    @AppStorage(TextMarginPreset.storageKey) private var margin: TextMarginPreset = .standard

    var body: some View {
        Picker("書字方向", selection: $style.vertical) {
            Text("縦書き").tag(true)
            Text("横書き").tag(false)
        }
        .pickerStyle(.segmented)
        .shioriCardRow(appearance)

        Picker("書体", selection: $style.font) {
            ForEach(TextReadingStyle.Font.allCases) { font in
                Text(font.label)
                    .font(font.previewFont(size: 13))
                    .tag(font)
            }
        }
        .pickerStyle(.segmented)
        .shioriCardRow(appearance)

        sizeRow
            .shioriCardRow(appearance)

        presetRow("行間", selection: $lineSpacing, label: \.label)
        presetRow("余白", selection: $margin, label: \.label)

        TextReadingStylePreview(style: style, lineSpacing: lineSpacing)
            .shioriCardRow(appearance)
    }

    /// A segmented picker hides its own title, and both rows offer similar choices.
    private func presetRow<Preset: CaseIterable & Identifiable & Hashable>(
        _ title: LocalizedStringKey, selection: Binding<Preset>, label: @escaping (Preset) -> String,
    ) -> some View where Preset.AllCases: RandomAccessCollection {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline)
                .accessibilityHidden(true)
            Picker(title, selection: selection) {
                ForEach(Preset.allCases) { preset in
                    Text(verbatim: label(preset)).tag(preset)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        .padding(.vertical, 2)
        .shioriCardRow(appearance)
    }

    private var sizeRow: some View {
        HStack(spacing: 12) {
            Text("文字サイズ")
            Spacer(minLength: 8)
            Button {
                style.size -= 1
            } label: {
                Text("A−")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 44, height: 32)
                    .background(Color.secondary.opacity(0.15), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!style.canDecreaseSize)
            .accessibilityLabel("文字を小さく")

            Text(verbatim: "\(style.size)")
                .font(.body.monospacedDigit())
                .frame(minWidth: 28)
                .accessibilityLabel("文字サイズ")
                .accessibilityValue(Text(verbatim: "\(style.size)"))

            Button {
                style.size += 1
            } label: {
                Text("A+")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 32)
                    .background(Color.secondary.opacity(0.15), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!style.canIncreaseSize)
            .accessibilityLabel("文字を大きく")
        }
    }
}

/// Small card rendering a sample passage with the chosen direction / typeface / size / line spacing.
private struct TextReadingStylePreview: View {
    let style: TextReadingStyle
    let lineSpacing: TextLineSpacingPreset

    /// Room between two lines, relative to the standard preset.
    private var extraSpacing: CGFloat {
        CGFloat(style.size) * (lineSpacing.lineHeightMultiple - TextPageTypography.lineHeightMultiple)
    }

    private static let columns = ["吾輩は猫である", "名前はまだ無い"]

    var body: some View {
        let font = style.font.previewFont(size: CGFloat(style.size))
        Group {
            if style.vertical {
                // 縦書き: columns flow right → left, glyphs top → bottom.
                HStack(alignment: .top, spacing: CGFloat(style.size) * 0.6 + extraSpacing) {
                    ForEach(Array(Self.columns.reversed().enumerated()), id: \.offset) { _, column in
                        VStack(spacing: 0) {
                            ForEach(Array(column.enumerated()), id: \.offset) { _, char in
                                Text(String(char))
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .center)
            } else {
                VStack(alignment: .leading, spacing: CGFloat(style.size) * 0.4 + extraSpacing) {
                    ForEach(Self.columns, id: \.self) { Text($0) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(font)
        .foregroundStyle(.primary)
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .padding(.vertical, 6)
        .frame(minHeight: 60)
        .animation(.easeOut(duration: 0.15), value: style)
        .animation(.easeOut(duration: 0.15), value: lineSpacing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("プレビュー")
        .accessibilityValue(Text(verbatim: Self.columns.joined(separator: " ")))
    }
}

extension TextReadingStyle.Font {
    /// Hiragino faces shipped with iOS; SwiftUI falls back to the system font if a face is unavailable.
    func previewFont(size: CGFloat) -> SwiftUI.Font {
        switch self {
            case .mincho: .custom("HiraMinProN-W3", fixedSize: size)
            case .gothic: .custom("HiraginoSans-W3", fixedSize: size)
            case .rounded: .custom("HiraMaruProN-W4", fixedSize: size)
        }
    }
}
