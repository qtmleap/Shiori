import os
@testable import Shiori
@testable import ShioriCore
import XCTest

/// How a batch optimization ended has to reach the progress sheet: only a batch that succeeded may be called complete.
@MainActor
extension ShioriTests {
    private static let completedTitle = "最適化完了"

    private func presentation(
        _ phase: BatchOptimizationPhase, processed: Int = 0, failed: Int = 0,
    ) -> OptimizationSheetPresentation {
        .make(phase: phase, processedCount: processed, failedCount: failed)
    }

    /// A store with one downloaded Jellyfin book per ID.
    private func makeOptimizationStore(bookIds: [String]) throws -> (store: LibraryStore, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("shiori-optimization-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let downloads = DownloadManager(booksDirectory: directory)
        let store = LibraryStore(
            jellyfinClient: JellyfinClient(restorePersistedSession: false),
            downloadManager: downloads,
            inMemoryStore: true,
        )
        store.books = try bookIds.map { id in
            let body = Data("original \(id)".utf8)
            try body.write(to: directory.appendingPathComponent("\(id).epub"))
            downloads.registerLocalFile(named: "\(id).epub", bookId: id, sizeBytes: Int64(body.count))
            return MangaItem(
                id: id, title: id, source: .jellyfin, jellyfinItemId: id,
                localFileName: "\(id).epub", fileSizeBytes: Int64(body.count),
            )
        }
        return (store, directory)
    }

    /// Reports every book as impossible to shrink, except for `failingIds`, which cannot be read.
    private func installCompressor(in store: LibraryStore, failingIds: Set<String> = []) {
        store.compressDownloadedBook = { input, _, _, _, _ in
            if failingIds.contains(input.deletingPathExtension().lastPathComponent) {
                throw EPUBParserError.unreadableArchive
            }
            return .init(originalBytes: 10, compressedBytes: 10, processedImageCount: 1, reencodedImageCount: 0)
        }
    }

    // MARK: Phase

    func testOptimizationPhaseReflectsHowTheBatchEnded() {
        XCTAssertEqual(BatchOptimizationPhase.resolve(isRunning: false, summary: nil), .idle)
        XCTAssertEqual(BatchOptimizationPhase.resolve(isRunning: true, summary: nil), .running)
        XCTAssertEqual(
            BatchOptimizationPhase.resolve(isRunning: true, summary: .init(wasCancelled: true)), .running,
            "the result of an earlier batch must not hide the running one",
        )
        XCTAssertEqual(BatchOptimizationPhase.resolve(isRunning: false, summary: .init(optimizedCount: 2)), .completed)
        XCTAssertEqual(BatchOptimizationPhase.resolve(isRunning: false, summary: .init(skippedCount: 2)), .completed)
        XCTAssertEqual(
            BatchOptimizationPhase.resolve(isRunning: false, summary: .init(optimizedCount: 2, failedCount: 1)), .failed,
        )
        XCTAssertEqual(
            BatchOptimizationPhase.resolve(isRunning: false, summary: .init(failedCount: 1, wasCancelled: true)), .cancelled,
        )
    }

    // MARK: Presentation

    func testOptimizationSheetNamesEveryPhaseDifferently() {
        let running = presentation(.running)
        XCTAssertEqual(running.navigationTitleKey, "最適化中")
        XCTAssertEqual(running.statusSummaryKey, "画像を最適化しています...")
        XCTAssertNil(running.statusSymbolName)
        XCTAssertEqual(running.dismissButtonKey, "閉じる")
        XCTAssertTrue(running.isRunning)

        let completed = presentation(.completed, processed: 3)
        XCTAssertEqual(completed.navigationTitleKey, Self.completedTitle)
        XCTAssertEqual(completed.statusSummaryKey, "最適化が完了しました")
        XCTAssertEqual(completed.statusSymbolName, "checkmark.circle.fill")
        XCTAssertEqual(completed.dismissButtonKey, "完了")

        let cancelled = presentation(.cancelled, processed: 1)
        XCTAssertEqual(cancelled.navigationTitleKey, "最適化を中止")
        XCTAssertEqual(cancelled.statusSummaryKey, "最適化を中止しました")
        XCTAssertEqual(cancelled.statusSymbolName, "xmark.circle.fill")
        XCTAssertEqual(cancelled.dismissButtonKey, "閉じる")

        let failed = presentation(.failed, processed: 2, failed: 2)
        XCTAssertEqual(failed.navigationTitleKey, "最適化に失敗")
        XCTAssertEqual(failed.statusSummaryKey, "最適化に失敗しました")
        XCTAssertEqual(failed.statusSymbolName, "exclamationmark.triangle.fill")
        XCTAssertEqual(failed.dismissButtonKey, "閉じる")

        let all = [running, completed, cancelled, failed]
        XCTAssertEqual(Set(all.map(\.navigationTitleKey)).count, all.count)
        XCTAssertEqual(all.filter(\.isRunning), [running])
    }

    func testCancelledOrFailedOptimizationIsNeverPresentedAsComplete() {
        for (processed, failed) in [(0, 0), (1, 0), (1, 1), (5, 2)] {
            for phase in [BatchOptimizationPhase.cancelled, .failed] {
                let result = presentation(phase, processed: processed, failed: failed)
                XCTAssertNotEqual(result.navigationTitleKey, Self.completedTitle)
                XCTAssertNotEqual(result.statusSummaryKey, "最適化が完了しました")
                XCTAssertNotEqual(result.dismissButtonKey, "完了")
                XCTAssertTrue(result.showsStatusSummary(hasSizeTotals: true), "hidden by the totals of earlier books")
                XCTAssertTrue(result.showsStatusSummary(hasSizeTotals: false))
            }
        }
        for phase in [BatchOptimizationPhase.running, .completed] {
            XCTAssertFalse(presentation(phase).showsStatusSummary(hasSizeTotals: true))
            XCTAssertTrue(presentation(phase).showsStatusSummary(hasSizeTotals: false))
        }
    }

    func testPartialOptimizationFailureIsToldApartFromATotalOne() {
        XCTAssertEqual(
            presentation(.failed, processed: 3, failed: 1).statusSummaryKey, "一部の書籍を最適化できませんでした",
        )
        XCTAssertEqual(presentation(.failed, processed: 3, failed: 3).statusSummaryKey, "最適化に失敗しました")
    }

    // MARK: Library store

    func testCancellingOptimizationStopsTheRowAndReportsCancellation() async throws {
        let (store, directory) = try makeOptimizationStore(bookIds: ["a", "b"])
        let compressed = OSAllocatedUnfairLock(initialState: [String]())
        let phaseWhileRunning = OSAllocatedUnfairLock<BatchOptimizationPhase?>(initialState: nil)
        store.compressDownloadedBook = { [weak store] input, _, _, _, report in
            compressed.withLock { $0.append(input.deletingPathExtension().lastPathComponent) }
            report(0.5)
            let phase = await store?.optimizationPhase
            phaseWhileRunning.withLock { $0 = phase }
            await store?.cancelDownloadOptimization()
            throw CancellationError()
        }

        let summary = await store.optimizeDownloadedBooks(quality: .high)

        XCTAssertTrue(summary.wasCancelled)
        XCTAssertEqual(summary.failedCount, 0, "a cancelled book is not a failed one")
        XCTAssertEqual(phaseWhileRunning.withLock { $0 }, .running)
        XCTAssertEqual(store.optimizationPhase, .cancelled)
        XCTAssertEqual(store.lastOptimizationSummary, summary)
        XCTAssertFalse(store.isOptimizingDownloads)
        XCTAssertEqual(compressed.withLock { $0.count }, 1, "the batch went on after it was cancelled")
        XCTAssertEqual(store.optimizationItems.map(\.status), [.pending, .pending], "a row kept its spinner")
        for id in ["a", "b"] {
            let file = directory.appendingPathComponent("\(id).epub")
            XCTAssertEqual(try Data(contentsOf: file), Data("original \(id)".utf8))
        }
        let sheet = presentation(store.optimizationPhase, processed: store.optimizationCompletedCount)
        XCTAssertEqual(sheet.navigationTitleKey, "最適化を中止")
    }

    func testNextOptimizationReplacesTheResultOfAFailedOne() async throws {
        let (store, _) = try makeOptimizationStore(bookIds: ["a", "b"])
        XCTAssertEqual(store.optimizationPhase, .idle)
        XCTAssertNil(store.lastOptimizationSummary)

        installCompressor(in: store, failingIds: ["a"])
        let first = await store.optimizeDownloadedBooks(quality: .high)
        XCTAssertEqual(first.failedCount, 1)
        XCTAssertEqual(store.optimizationPhase, .failed)
        XCTAssertEqual(store.lastOptimizationSummary, first)

        installCompressor(in: store)
        let second = await store.optimizeDownloadedBooks(quality: .high)
        XCTAssertEqual(second.unchangedCount, 2)
        XCTAssertEqual(store.optimizationPhase, .completed)
        XCTAssertEqual(store.lastOptimizationSummary, second)
    }

    func testOptimizationWithNothingToDoCompletesWithoutLeftoverRows() async throws {
        let (store, _) = try makeOptimizationStore(bookIds: ["a"])
        installCompressor(in: store, failingIds: ["a"])
        _ = await store.optimizeDownloadedBooks(quality: .high)
        XCTAssertEqual(store.optimizationItems.map(\.status), [.failed])

        store.books = []
        let summary = await store.optimizeDownloadedBooks(quality: .high)

        XCTAssertEqual(summary, .init())
        XCTAssertEqual(store.optimizationPhase, .completed)
        XCTAssertEqual(store.lastOptimizationSummary, summary)
        XCTAssertTrue(store.optimizationItems.isEmpty)
        XCTAssertEqual(store.optimizationTotalCount, 0)
        XCTAssertFalse(store.isOptimizingDownloads)
    }

    // MARK: Localization

    func testNewSettingsAndReaderMessagesHaveEnglishTranslations() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "en", ofType: "lproj"))
        let english = try XCTUnwrap(Bundle(path: path))
        let sheets = [
            presentation(.running), presentation(.completed), presentation(.cancelled),
            presentation(.failed, processed: 1, failed: 1), presentation(.failed, processed: 2, failed: 1),
        ]
        let signOutWarning = "「ログアウトしてリモート蔵書を削除」を選ぶと、このアカウントのダウンロード済み書籍、しおり・メモ、"
            + "読書履歴、未同期の変更がこの端末から完全に削除されます。この操作は取り消せません。"
        let keys = sheets.flatMap { [$0.navigationTitleKey, $0.statusSummaryKey, $0.dismissButtonKey] }
            + [signOutWarning, "ページの読み込みに失敗しました", "再読み込み"]
        for key in keys {
            XCTAssertNotEqual(english.localizedString(forKey: key, value: nil, table: nil), key, "untranslated: \(key)")
        }
        XCTAssertEqual(english.localizedString(forKey: "最適化を中止", value: nil, table: nil), "Optimization Cancelled")
    }
}
