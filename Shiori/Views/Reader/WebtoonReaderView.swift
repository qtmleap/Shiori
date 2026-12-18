import ShioriCore
import SwiftUI

/// Seamless vertical scroll (Webtoon) reader mode inspired by Kotatsu.
struct WebtoonReaderView: View {
    let document: EPUBDocument
    @Binding var currentPage: Int
    let marginCropEnabled: Bool
    let colorAdjustment: ColorAdjustment
    let darkBackground: Bool
    let onToggleHUD: () -> Void

    @State private var scrollTargetId: Int? = nil

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 0) {
                    ForEach(0..<document.pageCount, id: \.self) { index in
                        WebtoonPageCell(
                            document: document,
                            pageIndex: index,
                            marginCropEnabled: marginCropEnabled,
                            colorAdjustment: colorAdjustment,
                            darkBackground: darkBackground,
                            onToggleHUD: onToggleHUD
                        )
                        .id(index)
                        .onAppear {
                            currentPage = index
                        }
                    }
                }
            }
            .background(darkBackground ? Color.black : Color.white)
            .onAppear {
                proxy.scrollTo(currentPage, anchor: .top)
            }
            .onChange(of: scrollTargetId) { _, target in
                if let target {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo(target, anchor: .top)
                    }
                }
            }
        }
    }
}

private struct WebtoonPageCell: View {
    let document: EPUBDocument
    let pageIndex: Int
    let marginCropEnabled: Bool
    let colorAdjustment: ColorAdjustment
    let darkBackground: Bool
    let onToggleHUD: () -> Void

    @State private var renderedImage: UIImage?

    var body: some View {
        Group {
            if document.pages.indices.contains(pageIndex),
               case .text(let title, let text) = document.pages[pageIndex].content {
                ReflowableTextView(
                    title: title,
                    text: text,
                    darkBackground: darkBackground,
                    warmth: colorAdjustment.warmth,
                    onCenterTap: onToggleHUD
                )
                .frame(minHeight: 420)
            } else if let renderedImage {
                Image(uiImage: renderedImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onToggleHUD()
                    }
            } else {
                Rectangle()
                    .fill(darkBackground ? Color(white: 0.1) : Color(white: 0.94))
                    .frame(height: 520)
                    .overlay(ProgressView())
            }
        }
        .task(id: "\(pageIndex)-\(marginCropEnabled)-\(colorAdjustment.hashValue)") {
            let doc = document
            let idx = pageIndex
            let crop = marginCropEnabled
            let adj = colorAdjustment
            let processed: UIImage? = await Task.detached(priority: .userInitiated) {
                guard var img = doc.pageImage(at: idx) else { return nil }
                if crop {
                    img = ImageProcessor.shared.cropMargins(of: img, cacheKey: "\(doc.url.lastPathComponent)-\(idx)")
                }
                if !adj.isDefault {
                    img = ImageProcessor.shared.apply(adjustment: adj, to: img)
                }
                return img
            }.value
            self.renderedImage = processed
        }
    }
}
