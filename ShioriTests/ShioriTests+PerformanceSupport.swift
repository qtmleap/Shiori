import Foundation
@testable import Shiori
import ShioriCore
import SwiftUI
import UIKit
import XCTest

/// Prints one greppable measurement line (`TELEMETRY name key=value …`).
func reportTelemetry(_ name: String, _ values: [(String, Double)]) {
    let fields = values.map { "\($0.0)=\(String(format: "%.2f", $0.1))" }.joined(separator: " ")
    print("TELEMETRY \(name) \(fields)")
}

func elapsedMilliseconds(_ work: () -> Void) -> Double {
    milliseconds(ContinuousClock().measure(work))
}

func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
}

func median(_ values: [Double]) -> Double {
    values.sorted()[values.count / 2]
}

/// Polls `condition` on the main actor; fails the test and throws when it never holds.
@MainActor
func waitUntil(
    _ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool,
) async throws {
    let deadline = ContinuousClock.now + .seconds(20)
    while !condition() {
        guard ContinuousClock.now < deadline else {
            XCTFail("Timed out waiting for \(what)", file: file, line: line)
            throw CancellationError()
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}

extension PageCurlContainer.Coordinator {
    /// Suspends until `condition` holds, woken by each finished pagination rather than by a timer.
    func awaitPagination(
        _ what: String, file: StaticString = #filePath, line: UInt = #line, until condition: () -> Bool,
    ) async throws {
        while !condition() {
            let finished = XCTestExpectation(description: what)
            let previous = onTextLayoutReady
            onTextLayoutReady = {
                previous?()
                finished.fulfill()
            }
            let result = await XCTWaiter().fulfillment(of: [finished], timeout: 60)
            onTextLayoutReady = previous
            guard result == .completed else {
                XCTFail("Timed out paginating: \(what)", file: file, line: line)
                throw CancellationError()
            }
        }
    }

    /// Until the chapter on screen knows its pages.
    func awaitDisplayedPagination(file: StaticString = #filePath, line: UInt = #line) async throws {
        try await awaitPagination("slot \(displayedSlotIndex)", file: file, line: line) {
            !awaitsViewport && !isPaginationPending(displayedSlotIndex)
        }
    }
}

/// Physical footprint of the test process, as Xcode's memory gauge reports it.
func footprintMegabytes() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
}

/// Pings the main queue from a background timer; a long gap between two pings is a main-thread stall.
final class MainStallProbe: @unchecked Sendable {
    private let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
    // Touched on the main queue only.
    private var last = DispatchTime.now().uptimeNanoseconds
    private(set) var samples = 0
    private(set) var maxGapMilliseconds = 0.0
    private(set) var stallsOver100 = 0

    func start() {
        last = DispatchTime.now().uptimeNanoseconds
        timer.schedule(deadline: .now(), repeating: .milliseconds(5))
        timer.setEventHandler { [weak self] in
            DispatchQueue.main.async { self?.tick() }
        }
        timer.resume()
    }

    func stop() {
        tick()
        timer.cancel()
    }

    private func tick() {
        let now = DispatchTime.now().uptimeNanoseconds
        let gap = Double(now - last) / 1_000_000
        last = now
        samples += 1
        maxGapMilliseconds = max(maxGapMilliseconds, gap)
        if gap > 100 {
            stallsOver100 += 1
        }
    }
}

/// 1,000 books in 300 series by 50 authors, fully deterministic and without any file or network source.
enum SyntheticShelf {
    static let bookCount = 1000
    static let seriesCount = 300
    static let authorCount = 50
    /// `i % 300 == 7` for i in 0 ..< 1000.
    static let booksInSeries007 = 4
    static let booksByAuthor07 = 20
    /// Every 10th book.
    static let favorites = 100
    /// Every 7th book.
    static let completed = 143

    static func books() -> [MangaItem] {
        let epoch = Date(timeIntervalSince1970: 1_700_000_000)
        return (0 ..< bookCount).map { index in
            let series = String(format: "シリーズ%03d", index % seriesCount)
            let volume = index / seriesCount + 1
            let completed = index % 7 == 0
            let reading = !completed && index % 4 == 1
            return MangaItem(
                id: String(format: "synthetic-%04d", index),
                title: "\(series) 第\(volume)巻",
                seriesName: series,
                volumeNumber: Double(volume),
                author: String(format: "作者%02d", index % authorCount),
                currentPage: reading ? 5 : 0,
                totalPages: 180,
                isCompleted: completed,
                isFavorite: index % 10 == 0,
                lastReadDate: completed || reading ? epoch.addingTimeInterval(Double(index)) : nil,
                dateAdded: epoch.addingTimeInterval(Double(index)),
                genres: [index.isMultiple(of: 2) ? "冒険" : "日常"],
            )
        }
    }
}

/// An in-memory library plus everything `BookshelfView` reads from the environment.
@MainActor
struct ShelfEnvironment {
    let jellyfin = JellyfinClient(restorePersistedSession: false)
    let downloads: DownloadManager
    let library: LibraryStore

    init() {
        downloads = DownloadManager(booksDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent("perf-shelf-books", isDirectory: true))
        library = LibraryStore(jellyfinClient: jellyfin, downloadManager: downloads, inMemoryStore: true)
    }

    func root(_ view: some View) -> AnyView {
        AnyView(view
            .environment(library)
            .environment(library.catalog)
            .environment(library.readingState)
            .environment(library.settingsStore)
            .environment(downloads)
            .environment(jellyfin)
            .environment(\.coverSourceResolver, CoverSourceResolver(downloadManager: downloads, jellyfinClient: jellyfin)))
    }
}

/// A phone-sized window in the host app's scene.
@MainActor
func makePerformanceWindow(size: CGSize = CGSize(width: 390, height: 844)) -> UIWindow {
    let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: .zero)
    window.frame = CGRect(origin: .zero, size: size)
    return window
}

extension UIView {
    func allSubviews<T: UIView>(of type: T.Type) -> [T] {
        subviews.compactMap { $0 as? T } + subviews.flatMap { $0.allSubviews(of: type) }
    }
}
