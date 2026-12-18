import ShioriCore
import SwiftUI

/// Clean fallback view when an EPUB chapter contains reflowable text rather than fixed-layout manga images.
struct ReflowableTextView: View {
    let title: String?
    let text: String
    let darkBackground: Bool
    let warmth: Double
    let onCenterTap: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let title, !title.isEmpty {
                    Text(title)
                        .font(.title2.weight(.bold))
                        .padding(.bottom, 6)
                }
                Text(text)
                    .font(.system(size: 18, weight: .regular, design: .serif))
                    .lineSpacing(10)
            }
            .padding(24)
            .frame(maxWidth: 700, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(backgroundColor)
        .foregroundStyle(darkBackground ? Color(white: 0.90) : Color(red: 0.14, green: 0.12, blue: 0.10))
        .onTapGesture {
            onCenterTap()
        }
    }

    private var backgroundColor: Color {
        if darkBackground {
            return Color(red: 0.08, green: 0.08, blue: 0.09)
        }
        if warmth > 0.15 {
            return Color(red: 0.96, green: 0.92, blue: 0.84)
        }
        return Color(red: 0.98, green: 0.98, blue: 0.97)
    }
}
