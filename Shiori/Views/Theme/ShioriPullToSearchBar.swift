import ShioriCore
import SwiftUI

/// Apple Music-style pull-to-reveal capsule search bar matched to Shiori's active theme palette.
struct ShioriPullToSearchBar: View {
    let prompt: LocalizedStringKey
    let palette: ShioriPalette
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                TextField(prompt, text: $text)
                    .focused(isFocused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .font(.body)
                    .foregroundStyle(palette.primaryText)

                if !text.isEmpty {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("クリア")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(palette.surface, in: Capsule())

            Button("キャンセル", action: onCancel)
                .font(.subheadline)
                .foregroundStyle(Color("AccentColor"))
                .buttonStyle(.plain)
        }
    }
}

/// Coarse scroll position of the pull-to-search gesture. Only crossings between buckets reach SwiftUI, so
/// per-frame scroll offset changes never run the action closure.
private enum PullSearchBucket: Equatable {
    case pulledDown // overscrolled past the reveal threshold
    case neutral // between the thresholds
    case scrolledAway // scrolled past the collapse threshold
}

private struct ShioriPullToRevealSearchModifier: ViewModifier {
    @Binding var isRevealed: Bool
    let isFocused: Bool
    let searchText: String

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: PullSearchBucket.self) { geometry in
                let offset = geometry.contentOffset.y + geometry.contentInsets.top
                if offset < -24 {
                    return .pulledDown
                }
                if offset > 44 {
                    return .scrolledAway
                }
                return .neutral
            } action: { _, bucket in
                switch bucket {
                    case .pulledDown where !isRevealed:
                        withAnimation(.snappy(duration: 0.22)) { isRevealed = true }
                    case .scrolledAway where isRevealed && !isFocused && searchText.isEmpty:
                        withAnimation(.snappy(duration: 0.22)) { isRevealed = false }
                    default:
                        break
                }
            }
        } else {
            content
        }
    }
}

extension View {
    /// Reveals an inline search bar when pulling down from the top of a ScrollView,
    /// and collapses it again when scrolling down while empty and unfocused.
    func shioriPullToRevealSearch(
        isRevealed: Binding<Bool>,
        isFocused: Bool,
        searchText: String,
    ) -> some View {
        modifier(
            ShioriPullToRevealSearchModifier(
                isRevealed: isRevealed,
                isFocused: isFocused,
                searchText: searchText,
            ),
        )
    }
}
