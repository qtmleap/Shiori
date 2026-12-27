import Foundation
import os
@testable import ShioriCore
import SwiftData
import XCTest

/// In-memory Jellyfin server behind a `URLProtocol`. Every instance has its own host, so tests never share state.
final class MockJellyfinServer: Sendable {
    struct Item: Sendable {
        var fileExtension = "epub"
        var runTimeTicks: Int64 = 10_000_000
        var ticks: Int64 = 0
        var played = false
        var isFavorite = false
        var lastPlayedDate: String?

        /// Sent verbatim instead of the computed user data (malformed or unusual answers).
        var rawUserData: JellyfinUserData?

        /// Computed the way Jellyfin does.
        var userData: JellyfinUserData {
            rawUserData ?? JellyfinUserData(
                playbackPositionTicks: ticks,
                isFavorite: isFavorite,
                played: played,
                lastPlayedDate: lastPlayedDate,
                playedPercentage: ticks > 0 && runTimeTicks > 0 ? Double(ticks) / Double(runTimeTicks) * 100 : nil,
            )
        }
    }

    struct Call: Sendable {
        let method: String
        /// `Items` (listing), `UserData`, `FavoriteItems` or `PlayedItems`.
        let endpoint: String
        let itemId: String?
        let update: JellyfinUserDataUpdate?
    }

    private struct State {
        var items: [String: Item] = [:]
        var calls: [Call] = []
        var statusByItemId: [String: Int] = [:]
        var listingStatus: Int?
        var heldEndpoint: String?
        var held: [@Sendable () -> Void] = []
    }

    private static let servers = OSAllocatedUnfairLock(initialState: [String: MockJellyfinServer]())

    let host = "jf-\(UUID().uuidString.lowercased()).test"
    private let state = OSAllocatedUnfairLock(initialState: State())
    /// See `MockJellyfinServer+Authentication.swift`.
    let authentication = OSAllocatedUnfairLock(initialState: Authentication())

    var url: String {
        "http://\(host):8096"
    }

    init(items: [String: Item]) {
        state.withLock { $0.items = items }
        Self.servers.withLock { $0[host] = self }
    }

    func stop() {
        Self.servers.withLock { $0[host] = nil }
    }

    /// Routes every request to the mock server owning its host.
    static func sessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockJellyfinProtocol.self]
        return configuration
    }

    static func server(for request: URLRequest) -> MockJellyfinServer? {
        guard let host = request.url?.host else { return nil }
        return servers.withLock { $0[host] }
    }

    // MARK: Test Controls

    var calls: [Call] {
        state.withLock { $0.calls }
    }

    /// Everything that changes user data.
    var writes: [Call] {
        calls.filter { $0.method != "GET" }
    }

    var progressPosts: [Call] {
        calls.filter { $0.method == "POST" && $0.endpoint == "UserData" }
    }

    func item(_ id: String) -> Item? {
        state.withLock { $0.items[id] }
    }

    func update(_ id: String, _ change: @Sendable (inout Item) -> Void) {
        state.withLock { change(&$0.items[id, default: Item()]) }
    }

    func setStatus(_ status: Int?, itemId: String) {
        state.withLock { $0.statusByItemId[itemId] = status }
    }

    func setListingStatus(_ status: Int?) {
        state.withLock { $0.listingStatus = status }
    }

    /// Withholds responses of `endpoint` until `release()`. Reads are answered with the state at arrival, writes take
    /// effect on release (a slow server).
    func hold(_ endpoint: String) {
        state.withLock { $0.heldEndpoint = endpoint }
    }

    func release() {
        let held = state.withLock { state in
            defer { state.held = [] }
            state.heldEndpoint = nil
            return state.held
        }
        held.forEach { $0() }
    }

    // MARK: Handling

    func handle(_ request: URLRequest, respond: @escaping @Sendable (Int, Data) -> Void) {
        if let (status, body) = authenticationAnswer(to: request) {
            DispatchQueue.global().async { respond(status, body) }
            return
        }
        let parts = (request.url?.pathComponents ?? []).filter { $0 != "/" }
        let method = request.httpMethod ?? "GET"
        // Users/{user}/Items | Users/{user}/Items/{id}/UserData | Users/{user}/{FavoriteItems,PlayedItems}/{id}
        let endpoint = parts.count == 5 ? parts[4] : parts[2]
        let call = Call(
            method: method,
            endpoint: endpoint,
            itemId: parts.count > 3 ? parts[3] : nil,
            update: Self.body(of: request).flatMap { try? JSONDecoder().decode(JellyfinUserDataUpdate.self, from: $0) },
        )
        state.withLock { state in
            state.calls.append(call)
            let answer: @Sendable () -> Void
            if method == "GET" {
                let result = Self.read(call, state: state)
                answer = { respond(result.0, result.1) }
            } else {
                answer = { [self] in respond(write(call), Data()) }
            }
            if state.heldEndpoint == endpoint {
                state.held.append(answer)
            } else {
                DispatchQueue.global().async(execute: answer)
            }
        }
    }

    private static func read(_ call: Call, state: State) -> (Int, Data) {
        guard let id = call.itemId else {
            if let status = state.listingStatus {
                return (status, Data())
            }
            let items = state.items.sorted { $0.key < $1.key }.map { id, item in
                JellyfinBaseItem(
                    id: id,
                    name: "Book \(id)",
                    type: "Book",
                    seriesName: "Series \(id)",
                    path: "/library/Series \(id)/Book \(id).\(item.fileExtension)",
                    userData: item.userData,
                    runTimeTicks: item.runTimeTicks,
                )
            }
            let page = JellyfinItemsResponse(items: items, totalRecordCount: items.count)
            return (200, (try? JSONEncoder().encode(page)) ?? Data())
        }
        if let status = state.statusByItemId[id] {
            return (status, Data())
        }
        guard let item = state.items[id] else { return (404, Data()) }
        return (200, (try? JSONEncoder().encode(item.userData)) ?? Data())
    }

    private func write(_ call: Call) -> Int {
        state.withLock { state in
            guard let id = call.itemId else { return 400 }
            if let status = state.statusByItemId[id] {
                return status
            }
            guard var item = state.items[id] else { return 404 }
            switch (call.endpoint, call.method) {
                case ("UserData", "POST"):
                    item.ticks = call.update?.playbackPositionTicks ?? item.ticks
                    item.played = call.update?.played ?? item.played
                    item.lastPlayedDate = call.update?.lastPlayedDate ?? item.lastPlayedDate
                case ("FavoriteItems", _):
                    item.isFavorite = call.method == "POST"
                case ("PlayedItems", "DELETE"):
                    (item.ticks, item.played, item.lastPlayedDate) = (0, false, nil)
                default:
                    return 405
            }
            state.items[id] = item
            return 200
        }
    }

    /// `URLProtocol` receives bodies as a stream.
    static func body(of request: URLRequest) -> Data? {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
            data.append(contentsOf: buffer[..<count])
        }
        return data
    }
}

private final class MockJellyfinProtocol: URLProtocol {
    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func stopLoading() {}

    override func startLoading() {
        guard let server = MockJellyfinServer.server(for: request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        // `URLProtocol` is not `Sendable`, but each instance is answered exactly once.
        nonisolated(unsafe) let loader = self
        server.handle(request) { status, data in
            guard let url = loader.request.url,
                  let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
            else { return }
            loader.client?.urlProtocol(loader, didReceive: response, cacheStoragePolicy: .notAllowed)
            loader.client?.urlProtocol(loader, didLoad: data)
            loader.client?.urlProtocolDidFinishLoading(loader)
        }
    }
}

/// One device: a SwiftData container that survives `restart()`, a client that never touches UserDefaults / Keychain.
@MainActor
final class MockDevice {
    let server: MockJellyfinServer
    let container: ModelContainer
    private(set) var client: JellyfinClient
    private(set) var store: LibraryStore
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shiori-device-\(UUID().uuidString)")

    /// Launches signed out, with every remote book the server still lists downloaded: others are not offered without a
    /// session. `outbox` rows are on disk before the launch.
    init(server: MockJellyfinServer, books: [MangaItem] = [], outbox: [PendingRemoteMutation] = []) async throws {
        self.server = server
        container = try ShioriPersistenceSchema.makeContainer(inMemory: true)
        let writer = ShioriPersistenceWriter(container: container)
        writer.upsertBooks(books)
        writer.enqueue { batch in outbox.forEach { batch.upsertPendingMutation($0) } }
        try await writer.flush()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for book in books where book.source == .jellyfin && book.remoteMissingSince == nil {
            try Data("file".utf8).write(to: directory.appendingPathComponent("\(book.id).\(book.fileExtension)"))
        }
        (client, store) = Self.launch(container: container, directory: directory)
    }

    /// Relaunches from disk, signed out. The launch load is still running when this returns.
    func restart() {
        store.resetOutboxBackoff()
        (client, store) = Self.launch(container: container, directory: directory)
    }

    func signIn(userId: String = "user-1") {
        XCTAssertNoThrow(try client.saveSession(JellyfinServerSession(
            serverURL: server.url,
            serverName: "Mock",
            serverId: "srv-1",
            userId: userId,
            username: userId,
            deviceId: client.deviceId,
        ), token: "token-\(userId)"))
    }

    func tearDown() {
        store.resetOutboxBackoff()
        client.signOut()
        try? FileManager.default.removeItem(at: directory)
    }

    /// Reads through a fresh context (a shared one may cache stale objects).
    func persistedBook(_ id: String) -> MangaItem? {
        ShioriSwiftDataStore(container: container).fetchAllBooks().first { $0.id == id }
    }

    var persistedOutbox: [PendingRemoteMutation] {
        ShioriSwiftDataStore(container: container).fetchAllPendingRemoteMutations()
    }

    /// ID of a row that a sync created for `user-1`; seeded rows (`book(_:server:)`) have the older `jf-<item>` IDs.
    static func syncedBookId(_ itemId: String) -> String {
        JellyfinLibraryScope(serverId: "srv-1", userId: "user-1", serverURL: "").canonicalBookId(forItemId: itemId)
    }

    static func book(_ itemId: String, server: MockJellyfinServer, totalPages: Int = 100, ext: String = "epub") -> MangaItem {
        MangaItem(
            id: "jf-\(itemId)",
            title: "Book \(itemId)",
            seriesName: "Series \(itemId)",
            source: .jellyfin,
            jellyfinItemId: itemId,
            serverURL: server.url,
            fileExtension: ext,
            totalPages: totalPages,
            jellyfinServerId: "srv-1",
            jellyfinUserId: "user-1",
        )
    }

    private static func launch(container: ModelContainer, directory: URL) -> (JellyfinClient, LibraryStore) {
        let client = JellyfinClient(
            sessionConfiguration: MockJellyfinServer.sessionConfiguration(),
            restorePersistedSession: false,
        )
        let store = LibraryStore(
            jellyfinClient: client,
            downloadManager: DownloadManager(booksDirectory: directory),
            inMemoryStore: true,
            container: container,
        )
        return (client, store)
    }
}

@MainActor
class MockDeviceTestCase: XCTestCase {
    func makeServer(_ items: [String: MockJellyfinServer.Item]) -> MockJellyfinServer {
        let server = MockJellyfinServer(items: items)
        addTeardownBlock { server.stop() }
        return server
    }

    /// A loaded, signed-out device.
    func makeDevice(
        _ server: MockJellyfinServer,
        books: [MangaItem] = [],
        outbox: [PendingRemoteMutation] = [],
    ) async throws -> MockDevice {
        let device = try await MockDevice(server: server, books: books, outbox: outbox)
        addTeardownBlock { await device.tearDown() }
        await device.store.waitUntilLoaded()
        return device
    }
}
