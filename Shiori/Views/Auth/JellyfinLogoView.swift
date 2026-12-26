import SwiftUI

/// Renders the official Jellyfin SVG icon from `jellyfin/jellyfin-ux` (`icon-transparent.svg`).
struct JellyfinLogoView: View {
    var size: CGFloat = 52

    var body: some View {
        Image("JellyfinIcon")
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
    }
}
