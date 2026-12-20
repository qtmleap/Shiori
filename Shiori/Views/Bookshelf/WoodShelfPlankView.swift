import ShioriCore
import SwiftUI

/// Procedural wood-grain bookshelf plank inspired by iBunkoHD / iBunkoS.
struct WoodShelfPlankView: View {
    let isDarkWood: Bool

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: isDarkWood
                    ? [Color(red: 0.37, green: 0.24, blue: 0.14), Color(red: 0.25, green: 0.15, blue: 0.08)]
                    : [Color(red: 0.86, green: 0.72, blue: 0.54), Color(red: 0.74, green: 0.58, blue: 0.39)],
                startPoint: .top,
                endPoint: .bottom,
            )
            .frame(height: 9)
            .overlay(
                Rectangle()
                    .fill(.white.opacity(isDarkWood ? 0.10 : 0.26))
                    .frame(height: 1),
                alignment: .top,
            )

            ZStack {
                LinearGradient(
                    colors: isDarkWood
                        ? [Color(red: 0.23, green: 0.14, blue: 0.08), Color(red: 0.16, green: 0.09, blue: 0.05)]
                        : [Color(red: 0.72, green: 0.55, blue: 0.36), Color(red: 0.62, green: 0.45, blue: 0.28)],
                    startPoint: .top,
                    endPoint: .bottom,
                )

                VStack(spacing: 3) {
                    Rectangle().fill(.black.opacity(0.08)).frame(height: 1)
                    Rectangle().fill(.white.opacity(0.05)).frame(height: 1)
                    Rectangle().fill(.black.opacity(0.10)).frame(height: 1)
                }
            }
            .frame(height: 13)

            LinearGradient(
                colors: [.black.opacity(isDarkWood ? 0.40 : 0.18), .clear],
                startPoint: .top,
                endPoint: .bottom,
            )
            .frame(height: 10)
        }
    }
}

struct WoodShelfBackdrop: View {
    let appearance: ShelfAppearance

    var body: some View {
        ShioriPalette(appearance: appearance).backgroundGradient
            .ignoresSafeArea()
    }
}
