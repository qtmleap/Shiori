import ShioriCore
import SwiftUI

/// Rounded-square mask approximating the iOS app-icon continuous corner (≈22.37 % of the side).
struct AppIconShape: Shape {
    func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: rect.width * 0.2237, style: .continuous).path(in: rect)
    }
}

struct AppIconPreview: View {
    let option: AppIconOption

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                Image(option.previewAssetName)
                    .resizable()
                    .scaledToFill()
            }
            .clipShape(AppIconShape())
            .overlay {
                AppIconShape().stroke(.primary.opacity(0.12), lineWidth: 0.5)
            }
            .accessibilityHidden(true)
    }
}

/// Settings > Appearance > App Icon: adaptive grid of all icon options.
struct AppIconSettingsView: View {
    let controller: AppIconController
    let appearance: ShelfAppearance

    private let columns = [GridItem(.adaptive(minimum: 88, maximum: 120), spacing: 16, alignment: .top)]

    private var palette: ShioriPalette {
        ShioriPalette(appearance: appearance)
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 22) {
                ForEach(AppIconOption.allCases) { option in
                    cell(for: option)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)

            if !controller.isSupported {
                Text("この環境ではアプリアイコンを変更できません。")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryText)
                    .padding(20)
            }
        }
        .shioriReadableScrollWidth(maxWidth: ShioriLayout.readableMaxWidth)
        .navigationTitle("アプリアイコン")
        .navigationBarTitleDisplayMode(.inline)
        .shioriScreenStyle(appearance)
        .onAppear { controller.refresh() }
        .alert(
            "アイコンを変更できませんでした",
            isPresented: Binding(
                get: { controller.failure != nil },
                set: {
                    if !$0 {
                        controller.failure = nil
                    }
                },
            ),
            presenting: controller.failure,
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { failure in
            Text(failure.message)
        }
    }

    private func cell(for option: AppIconOption) -> some View {
        let isCurrent = controller.current == option
        let isPending = controller.pending == option
        return Button {
            Task { await controller.select(option) }
        } label: {
            VStack(spacing: 8) {
                AppIconPreview(option: option)
                    .overlay {
                        if isCurrent {
                            AppIconShape()
                                .stroke(Color.accentColor, lineWidth: 3)
                        }
                    }
                    .overlay {
                        if isPending {
                            AppIconShape().fill(.black.opacity(0.35))
                            ProgressView().tint(.white)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if isCurrent {
                            Image(systemName: "checkmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.accentColor)
                                .font(.title3)
                                .padding(4)
                        }
                    }
                VStack(spacing: 2) {
                    Text(option.displayName)
                        .font(.caption)
                        .fontWeight(isCurrent ? .semibold : .regular)
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                    if option.isDefault {
                        Text("デフォルト")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!controller.isSupported || (controller.isChanging && !isPending))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityName(for: option))
        .accessibilityValue(isCurrent ? Text("使用中") : Text(verbatim: ""))
        .accessibilityHint(isCurrent ? Text(verbatim: "") : Text("このアイコンに変更します"))
        .accessibilityAddTraits(isCurrent ? AccessibilityTraits([.isButton, .isSelected]) : AccessibilityTraits.isButton)
    }

    private func accessibilityName(for option: AppIconOption) -> Text {
        let name = String(localized: option.displayName)
        return option.isDefault ? Text("\(name)（標準）") : Text(name)
    }
}

/// Settings row: shows the currently applied icon and pushes the picker.
struct AppIconSettingsRow<Label: View>: View {
    let controller: AppIconController
    let appearance: ShelfAppearance
    @ViewBuilder let label: () -> Label

    var body: some View {
        NavigationLink {
            AppIconSettingsView(controller: controller, appearance: appearance)
        } label: {
            LabeledContent {
                HStack(spacing: 8) {
                    Text(controller.current.displayName)
                        .foregroundStyle(ShioriPalette(appearance: appearance).secondaryText)
                        .lineLimit(1)
                    AppIconPreview(option: controller.current)
                        .frame(width: 29, height: 29)
                }
            } label: {
                label()
            }
        }
        .accessibilityElement(children: .combine)
    }
}
