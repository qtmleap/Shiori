@testable import ShioriCore
import XCTest

/// Answers that arrive after the login they were requested with has ended.
@MainActor
final class OutboxLateAnswerTests: MockDeviceTestCase {
    private let key = PendingRemoteMutationKey(serverId: "srv-1", userId: "user-1", bookId: "jf-1", field: .favorite)

    /// Sends a favorite, runs `change` while the server is still working on it, and returns once the answer was handled.
    private func answerLate(status: Int?, after change: (MockDevice) -> Void) async throws -> MockDevice {
        let server = makeServer(["1": .init()])
        let device = try await makeDevice(server, books: [MockDevice.book("1", server: server)])
        device.signIn()
        server.hold("FavoriteItems")
        device.store.toggleFavorite(bookId: "jf-1")
        try await waitUntil { server.writes.count == 1 }
        change(device)
        server.setStatus(status, itemId: "1")
        server.release()
        try await waitUntil { device.client.mutationTails.isEmpty }
        return device
    }

    func testAnswerForAnEndedSessionLeavesTheOutboxAlone() async throws {
        let changes: [(name: String, apply: (MockDevice) -> Void)] = [
            ("another account", { $0.signIn(userId: "user-2") }),
            ("signed out", { $0.client.signOut() }),
            ("same account, new login", { device in
                device.client.signOut()
                device.signIn()
            }),
        ]
        for change in changes {
            for status in [nil, 404, 400, 500] {
                let name = "\(change.name), HTTP \(status ?? 200)"
                let device = try await answerLate(status: status, after: change.apply)
                let store = device.store
                XCTAssertEqual(store.pendingRemoteMutations[key]?.favoriteValue, true, name)
                XCTAssertTrue(store.requiresRecencyCheckKeys.contains(key), name)
                XCTAssertTrue(store.rejectedMutations.isEmpty, name)
                XCTAssertNil(store.outboxBackoffTask, name)
                try await XCTUnwrap(store.writer).flush()
                XCTAssertEqual(device.persistedOutbox.map(\.key), [key], name)

                // Sent when its account is back.
                device.server.setStatus(nil, itemId: "1")
                device.client.signOut()
                device.signIn()
                let result = await store.flushPendingRemoteMutations()
                XCTAssertEqual(result, RemoteOutboxFlushResult(attempted: 1, succeeded: 1), name)
                XCTAssertEqual(device.server.item("1")?.isFavorite, true, name)
                XCTAssertTrue(store.pendingRemoteMutations.isEmpty, name)
            }
        }
    }

    func testAnswerForAnOlderEditLeavesTheNewerOneQueued() async throws {
        for status in [nil, 404, 400] {
            var newer: PendingRemoteMutation?
            let device = try await answerLate(status: status) { device in
                // Not sent by itself, so only the late answer could touch it.
                device.store.hasHydratedOutbox = false
                device.store.toggleFavorite(bookId: "jf-1")
                newer = device.store.pendingRemoteMutations[self.key]
                device.store.hasHydratedOutbox = true
            }
            XCTAssertEqual(newer?.generation, 2)
            XCTAssertEqual(device.store.pendingRemoteMutations[key], newer)
            XCTAssertTrue(device.store.rejectedMutations.isEmpty)
        }
    }
}
