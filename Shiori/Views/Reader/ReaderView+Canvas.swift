import ShioriCore
import SwiftUI
import UIKit

extension ReaderView {
    // MARK: - Reader Canvas

    @ViewBuilder
    func readerCanvas(document: EPUBDocument) -> some View {
        let config = settings
        ZStack {
            if config.layoutMode == .webtoon {
                WebtoonReaderView(
                    document: document,
                    currentPage: $currentPage,
                    marginCropEnabled: config.marginCropEnabled,
                    colorAdjustment: config.colorAdjustment,
                    darkBackground: config.backgroundBrightnessDark,
                    textStyle: config.textStyle,
                    textLayoutOptions: textLayoutOptions,
                    textProgressStore: textProgressStore,
                    onToggleHUD: {
                        guard !showingSettingsSheet else { return }
                        withAnimation(.easeInOut(duration: 0.2)) { showHUD.toggle() }
                    },
                    onUserScroll: {
                        hideHUDIfVisible()
                    },
                    onTextProgressChanged: { noteUserProgress() },
                    onMaxVisiblePageChanged: { page in
                        maxVisiblePage = max(maxVisiblePage, page)
                        noteUserProgress()
                    },
                    jumpRequest: jumpRequest,
                )
            } else {
                // Pure UIKit page container for curl / slide / fade: bitmaps are drawn straight by image views
                // (crop = layer rect, colour = GPU overlay), so there is no per-turn CPU compositing.
                PageCurlContainer(
                    document: document,
                    slots: slots,
                    slotsRevision: slotsRevision,
                    currentSlotIndex: $currentSlotIndex,
                    direction: direction,
                    transitionStyle: config.transitionStyle,
                    darkBackground: config.backgroundBrightnessDark,
                    hidesSystemBars: !showHUD,
                    canSwipeDownToDismiss: !loupeModeActive && !showingSettingsSheet && !isScrubbing,
                    marginCropEnabled: config.marginCropEnabled,
                    colorAdjustment: config.colorAdjustment,
                    tapZonesEnabled: config.tapZonesEnabled,
                    interactionMode: config.interactionMode,
                    textStyle: config.textStyle,
                    textLayoutOptions: textLayoutOptions,
                    textProgressStore: textProgressStore,
                    viewportSize: containerSize,
                    onTextPageTurned: {
                        hideHUDIfVisible()
                        noteUserProgress()
                    },
                    onTapAction: { action in handleTap(action: action) },
                    onLongPressChanged: { point, size, image in
                        loupe.update(point: point, size: size, image: image)
                    },
                    onLongPressEnded: {
                        loupe.end()
                    },
                    onSlotChanged: { _ in
                        hideHUDIfVisible()
                        noteUserProgress()
                    },
                    onSwipeDownDismiss: { closeReader() },
                    onControllerReady: { controller in
                        controllerBox.controller = controller
                        // The chapter's page count arrives later, or a rebuilt container already knows it.
                        controller.onTextLayoutReady = { refreshDisplayedChapterProgress() }
                    },
                )
                // Recreate UIPageViewController only when transition style or single/double-page mode changes
                // (prevents UIKit .pageCurl from retaining a stale 2-page spread across iPad rotation).
                .id("pvc-\(config.transitionStyle.rawValue)-\(isDoublePageActive)")
                .ignoresSafeArea()
            }

            if loupeModeActive, isLoupeAvailable {
                GeometryReader { canvas in
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    let snapshot = loupe.snapshotImage ?? controllerBox.controller?.snapshotCurrentSlot()
                                    loupe.update(point: value.location, size: canvas.size, image: snapshot)
                                }
                                .onEnded { _ in
                                    loupe.end()
                                },
                        )
                }
            }
        }
    }

    @ViewBuilder
    func quietReadingFooter(document doc: EPUBDocument) -> some View {
        let darkBackground = settings.backgroundBrightnessDark
        let label = currentSlot?.label(totalPages: doc.pageCount) ?? "\(currentPage + 1) / \(doc.pageCount)"
        let progressRatio = displayedProgressRatio(document: doc)
        let percent = ReadingProgressMath.displayPercent(progress: progressRatio, isCompleted: progressRatio >= 1)
        let fg: Color = darkBackground ? .white.opacity(0.65) : .secondary

        switch settings.interactionMode {
            case .kindle:
                // Kindle-style minimal bottom footer: page left, percent right, hairline progress bar
                VStack(spacing: 4) {
                    Spacer()
                    HStack {
                        Text("P.\(label)")
                        Spacer()
                        Text("\(percent)%")
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(fg)
                    .padding(.horizontal, 18)

                    GeometryReader { barGeo in
                        ZStack(alignment: direction == .rtl ? .trailing : .leading) {
                            Capsule()
                                .fill(fg.opacity(0.22))
                            Capsule()
                                .fill(fg.opacity(0.72))
                                .frame(width: max(4, barGeo.size.width * progressRatio))
                        }
                    }
                    .frame(height: 2)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 6)
                }
            case .books:
                // Apple Books-style centered subtle page number with translucent pill backing so it stays readable over
                // full-bleed manga pages
                VStack {
                    Spacer()
                    Text(label)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(darkBackground ? Color.white.opacity(0.88) : Color.primary.opacity(0.78))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .background(
                            darkBackground
                                ? Color.black.opacity(0.55)
                                : Color(uiColor: .systemBackground).opacity(0.82),
                            in: Capsule(),
                        )
                        .padding(.bottom, 8)
                }
                .frame(maxWidth: .infinity)
            case .iBunkoS:
                // Classic iBunkoS compact corner pill
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Text(label)
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.55), in: Capsule())
                            .padding(.trailing, 14)
                            .padding(.bottom, 10)
                    }
                }
        }
    }

    func errorView(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(.yellow)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.primary)
            Button("本棚へ戻る") { dismiss() }
                .buttonStyle(.borderedProminent)
        }
    }
}
