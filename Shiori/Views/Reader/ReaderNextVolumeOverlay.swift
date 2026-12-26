import ShioriCore
import SwiftUI

/// Floating pill offering the next volume on the last page. The reader decides when it is on screen.
struct ReaderNextVolumeOverlay: View {
    let nextVolume: MangaItem
    var darkBackground = true
    /// Distance from the bottom edge, to clear the HUD bar or the page number.
    var bottomPadding: CGFloat = 44
    let onOpen: (MangaItem) -> Void

    var body: some View {
        VStack {
            Spacer()
            Button {
                onOpen(nextVolume)
            } label: {
                HStack(spacing: 8) {
                    Text("次の巻へ: \(nextVolume.displayTitle)")
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "arrow.right")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 18)
                .frame(minHeight: 44)
                .contentShape(Capsule())
                .shioriGlassCapsule(darkBackground: darkBackground)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 24)
            .padding(.bottom, bottomPadding)
        }
    }
}
