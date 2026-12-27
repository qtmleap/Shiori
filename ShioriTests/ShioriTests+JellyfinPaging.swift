@testable import Shiori
import ShioriCore
import XCTest

@MainActor
private final class PagingScript {
    var pages: [JellyfinBookPage]
    private(set) var requests: [(start: Int, limit: Int)] = []
    var onRequest: ((Int) -> Void)?
    var key: JellyfinSnapshotSessionKey? = JellyfinSnapshotSessionKey(serverURL: "http://s", userId: "u", token: "t")

    init(pages: [JellyfinBookPage]) {
        self.pages = pages
    }

    func fetch(_ start: Int, _ limit: Int) async throws -> JellyfinBookPage {
        requests.append((start, limit))
        let index = requests.count - 1
        onRequest?(index)
        guard index < pages.count else { return JellyfinBookPage(items: [], totalRecordCount: nil) }
        return pages[index]
    }
}

private func books(_ range: ClosedRange<Int>) -> [JellyfinBaseItem] {
    range.map { JellyfinBaseItem(id: "id\($0)", name: "Book \($0)", type: "Book") }
}

@MainActor
extension ShioriTests {
    private func runSnapshot(_ script: PagingScript, pageSize: Int = 2) async throws -> [JellyfinBaseItem] {
        try await JellyfinBookSnapshot.fetchAll(
            pageSize: pageSize,
            sessionKey: { script.key },
            fetchPage: { try await script.fetch($0, $1) },
        )
    }

    func testJellyfinSnapshotQueryIsRecursiveBookPagedWithTotalCount() {
        let query = Dictionary(
            JellyfinBookSnapshot.pageQuery(startIndex: 200, limit: 100).map { ($0.0, $0.1 ?? "") },
            uniquingKeysWith: { first, _ in first },
        )
        XCTAssertEqual(query["Recursive"], "true")
        XCTAssertEqual(query["IncludeItemTypes"], "Book")
        XCTAssertEqual(query["StartIndex"], "200")
        XCTAssertEqual(query["Limit"], "100")
        XCTAssertEqual(query["EnableTotalRecordCount"], "true")
    }

    func testJellyfinSnapshotCollectsAllPagesInOrder() async throws {
        let script = PagingScript(pages: [
            JellyfinBookPage(items: books(1 ... 2), totalRecordCount: 5),
            JellyfinBookPage(items: books(3 ... 4), totalRecordCount: 5),
            JellyfinBookPage(items: books(5 ... 5), totalRecordCount: 5),
        ])
        let result = try await runSnapshot(script)
        XCTAssertEqual(result.map(\.id), ["id1", "id2", "id3", "id4", "id5"])
        XCTAssertEqual(script.requests.map(\.start), [0, 2, 4])
        XCTAssertTrue(script.requests.allSatisfy { $0.limit == 2 })
    }

    func testJellyfinSnapshotAcceptsConfirmedZeroButRejectsMissingTotal() async throws {
        let empty = PagingScript(pages: [JellyfinBookPage(items: [], totalRecordCount: 0)])
        let emptyResult = try await runSnapshot(empty)
        XCTAssertTrue(emptyResult.isEmpty)

        let missing = PagingScript(pages: [JellyfinBookPage(items: [], totalRecordCount: nil)])
        await assertSnapshotError(missing, .missingTotalCount(startIndex: 0))
    }

    func testJellyfinSnapshotRejectsPartialStalledAndShrunkResults() async {
        let stalled = PagingScript(pages: [
            JellyfinBookPage(items: books(1 ... 2), totalRecordCount: 4),
            JellyfinBookPage(items: [], totalRecordCount: 4),
        ])
        await assertSnapshotError(stalled, .incompleteSnapshot(expected: 4, received: 2))

        let changed = PagingScript(pages: [
            JellyfinBookPage(items: books(1 ... 2), totalRecordCount: 4),
            JellyfinBookPage(items: books(3 ... 4), totalRecordCount: 5),
        ])
        await assertSnapshotError(changed, .totalCountChanged(expected: 4, actual: 5))

        let overshoot = PagingScript(pages: [
            JellyfinBookPage(items: books(1 ... 2), totalRecordCount: 3),
            JellyfinBookPage(items: books(3 ... 4), totalRecordCount: 3),
        ])
        await assertSnapshotError(overshoot, .totalCountChanged(expected: 3, actual: 4))
    }

    func testJellyfinSnapshotRejectsDuplicateInvalidAndOversizedItems() async {
        let duplicate = PagingScript(pages: [
            JellyfinBookPage(items: books(1 ... 2), totalRecordCount: 4),
            JellyfinBookPage(items: books(2 ... 3), totalRecordCount: 4),
        ])
        await assertSnapshotError(duplicate, .duplicateItemID("id2"))

        let blank = JellyfinBaseItem(id: "  ", name: "Blank")
        let invalid = PagingScript(pages: [JellyfinBookPage(items: [blank], totalRecordCount: 1)])
        await assertSnapshotError(invalid, .invalidItemID(startIndex: 0))

        let oversized = PagingScript(pages: [JellyfinBookPage(items: books(1 ... 3), totalRecordCount: 3)])
        await assertSnapshotError(oversized, .oversizedPage(limit: 2, actual: 3))

        let folder = JellyfinBaseItem(id: "f1", name: "Folder", type: "Folder", isFolder: true)
        let folderPage = PagingScript(pages: [JellyfinBookPage(items: [folder], totalRecordCount: 1)])
        await assertSnapshotError(folderPage, .nonBookItem(id: "f1"))

        let boxSet = JellyfinBaseItem(id: "b1", name: "Set", type: "BoxSet")
        let boxSetPage = PagingScript(pages: [JellyfinBookPage(items: [boxSet], totalRecordCount: 1)])
        await assertSnapshotError(boxSetPage, .nonBookItem(id: "b1"))

        let flaggedFolder = JellyfinBaseItem(id: "f2", name: "Flagged", type: "Book", isFolder: true)
        let flaggedPage = PagingScript(pages: [JellyfinBookPage(items: [flaggedFolder], totalRecordCount: 1)])
        await assertSnapshotError(flaggedPage, .nonBookItem(id: "f2"))

        let phantom = PagingScript(pages: [JellyfinBookPage(items: books(1 ... 1), totalRecordCount: 0)])
        await assertSnapshotError(phantom, .unexpectedItems(total: 0))
    }

    func testJellyfinSnapshotDetectsSessionChangeBetweenPages() async {
        let script = PagingScript(pages: [
            JellyfinBookPage(items: books(1 ... 2), totalRecordCount: 4),
            JellyfinBookPage(items: books(3 ... 4), totalRecordCount: 4),
        ])
        script.onRequest = { index in
            if index == 1 {
                script.key = JellyfinSnapshotSessionKey(serverURL: "http://s", userId: "other", token: "t")
            }
        }
        await assertSnapshotError(script, .sessionChanged)

        let signedOut = PagingScript(pages: [])
        signedOut.key = nil
        do {
            _ = try await runSnapshot(signedOut)
            XCTFail("expected notAuthenticated")
        } catch let error as JellyfinError {
            guard case .notAuthenticated = error else { return XCTFail("unexpected \(error)") }
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testJellyfinSnapshotHonorsCancellation() async {
        let script = PagingScript(pages: [
            JellyfinBookPage(items: books(1 ... 2), totalRecordCount: 4),
            JellyfinBookPage(items: books(3 ... 4), totalRecordCount: 4),
        ])
        let task = Task { @MainActor in
            try await JellyfinBookSnapshot.fetchAll(
                pageSize: 2,
                sessionKey: { script.key },
                fetchPage: { start, limit in
                    let page = try await script.fetch(start, limit)
                    if start == 0 {
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                    return page
                },
            )
        }
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch is CancellationError {
            XCTAssertEqual(script.requests.count, 1)
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testJellyfinSnapshotRejectsInvalidPageSize() async {
        let script = PagingScript(pages: [])
        do {
            _ = try await runSnapshot(script, pageSize: 0)
            XCTFail("expected invalidPageSize")
        } catch {
            XCTAssertEqual(error as? JellyfinSnapshotError, .invalidPageSize)
        }
    }

    private func assertSnapshotError(
        _ script: PagingScript,
        _ expected: JellyfinSnapshotError,
        file: StaticString = #filePath,
        line: UInt = #line,
    ) async {
        do {
            _ = try await runSnapshot(script)
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? JellyfinSnapshotError, expected, file: file, line: line)
        }
    }
}
