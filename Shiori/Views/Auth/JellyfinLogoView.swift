import SwiftUI

/// Renders the official Jellyfin SVG branding assets from `jellyfin/jellyfin-ux`
/// (`icon-transparent.svg`, `banner-light.svg`, `banner-dark.svg`).
struct JellyfinLogoView: View {
    var size: CGFloat = 52
    var showWordmark: Bool = false

    var body: some View {
        if showWordmark {
            Image("JellyfinBanner")
                .resizable()
                .scaledToFit()
                .frame(height: size)
        } else {
            Image("JellyfinIcon")
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
        }
    }
}
