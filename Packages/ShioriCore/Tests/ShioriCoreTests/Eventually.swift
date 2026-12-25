import XCTest

@MainActor
extension XCTestCase {
    /// Waits for a condition that nothing announces (file system, delegate queues, server calls). Prefer awaiting a task
    /// or an expectation where there is one.
    func waitUntil(
        timeout: TimeInterval = 60,
        _ condition: () throws -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line,
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while try !condition() {
            guard Date() < deadline else { return XCTFail("timed out", file: file, line: line) }
            await withCheckedContinuation { continuation in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.005) { continuation.resume() }
            }
        }
    }
}
