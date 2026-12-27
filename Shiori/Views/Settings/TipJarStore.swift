import Foundation
import Observation
import StoreKit

/// The tips on sale, from smallest to largest.
enum TipProductID: String, CaseIterable, Sendable {
    case coffee = "jp.qleap.shiori.tip.coffee"
    case book = "jp.qleap.shiori.tip.book"
    case shelf = "jp.qleap.shiori.tip.shelf"

    static var allIDs: [String] { allCases.map(\.rawValue) }

    var icon: String {
        switch self {
            case .coffee: "cup.and.saucer.fill"
            case .book: "book.closed.fill"
            case .shelf: "books.vertical.fill"
        }
    }
}

/// What the screen shows of an App Store product.
struct TipProduct: Identifiable, Equatable, Sendable {
    let id: TipProductID
    let name: String
    let price: String
}

enum TipPurchaseOutcome: Equatable, Sendable {
    case purchased
    /// Waits for approval (Ask to Buy) or for a payment step outside the app.
    case pending
    case cancelled
    /// The App Store's signature could not be verified, so the transaction stays open.
    case unverified
}

/// The App Store behind the tip jar, replaceable in tests.
@MainActor
protocol TipStoreService: AnyObject {
    func products() async throws -> [TipProduct]
    func purchase(_ id: TipProductID) async throws -> TipPurchaseOutcome
    /// Whether the account owns a tip after syncing. `nil` when the user cancelled signing in.
    func restore() async throws -> Bool?
}

@MainActor
final class AppStoreTipService: TipStoreService {
    private var loaded: [TipProductID: Product] = [:]

    func products() async throws -> [TipProduct] {
        for product in try await Product.products(for: TipProductID.allIDs) {
            guard let id = TipProductID(rawValue: product.id) else { continue }
            loaded[id] = product
        }
        return loaded.map { TipProduct(id: $0.key, name: $0.value.displayName, price: $0.value.displayPrice) }
    }

    func purchase(_ id: TipProductID) async throws -> TipPurchaseOutcome {
        guard let product = loaded[id] else { throw StoreKitError.notAvailableInStorefront }
        switch try await product.purchase() {
            case let .success(.verified(transaction)):
                await transaction.finish()
                return .purchased
            case .success(.unverified):
                return .unverified
            case .pending:
                return .pending
            case .userCancelled:
                return .cancelled
            @unknown default:
                return .cancelled
        }
    }

    func restore() async throws -> Bool? {
        do {
            try await AppStore.sync()
        } catch StoreKitError.userCancelled {
            return nil
        }
        for await entitlement in Transaction.currentEntitlements {
            if case let .verified(transaction) = entitlement, TipProductID(rawValue: transaction.productID) != nil {
                return true
            }
        }
        return false
    }

    /// Finishes tips that complete outside the purchase sheet: approved later, or interrupted by a crash. Runs for the
    /// lifetime of the app, otherwise the App Store delivers them again on every launch.
    static func finishTransactionUpdates() async {
        for await update in Transaction.updates {
            guard case let .verified(transaction) = update, TipProductID(rawValue: transaction.productID) != nil else {
                continue
            }
            await transaction.finish()
        }
    }
}

/// State of the tip jar screen.
@MainActor
@Observable
final class TipJarStore {
    enum Catalog: Equatable {
        case loading
        /// Never empty.
        case available([TipProduct])
        /// Offline, or the products are not on sale yet.
        case unavailable
    }

    struct Message: Equatable {
        let text: String
        var isError = false
    }

    private(set) var catalog: Catalog = .loading
    private(set) var purchasing: TipProductID?
    private(set) var isRestoring = false

    @ObservationIgnored private let service: any TipStoreService

    var isBusy: Bool { purchasing != nil || isRestoring }

    /// `service` defaults to the App Store; resolved here because default arguments are evaluated off the main actor.
    init(service: (any TipStoreService)? = nil) {
        self.service = service ?? AppStoreTipService()
    }

    func load() async {
        // Reopening the screen must not replace the products with a spinner.
        if case .available = catalog { return }
        catalog = .loading
        let products = await (try? service.products()) ?? []
        // Leaving the screen cancels the request, which says nothing about the products.
        guard !Task.isCancelled else { return }
        let order = TipProductID.allCases
        let sorted = products.sorted { (order.firstIndex(of: $0.id) ?? 0) < (order.firstIndex(of: $1.id) ?? 0) }
        catalog = sorted.isEmpty ? .unavailable : .available(sorted)
    }

    /// Returns what to tell the user; `nil` when they cancelled.
    func purchase(_ id: TipProductID) async -> Message? {
        guard !isBusy else { return nil }
        purchasing = id
        defer { purchasing = nil }
        do {
            return switch try await service.purchase(id) {
                case .purchased: Message(text: String(localized: "応援ありがとうございます！"))
                case .pending: Message(text: String(localized: "購入は承認待ちです"))
                case .unverified: Message(text: String(localized: "購入を確認できませんでした"), isError: true)
                case .cancelled: nil
            }
        } catch {
            return Message(text: error.localizedDescription, isError: true)
        }
    }

    /// Returns what to tell the user; `nil` when they cancelled.
    func restore() async -> Message? {
        guard !isBusy else { return nil }
        isRestoring = true
        defer { isRestoring = false }
        do {
            guard let hasPurchases = try await service.restore() else { return nil }
            return Message(
                text: hasPurchases
                    ? String(localized: "購入を復元しました")
                    : String(localized: "復元できる購入はありません"),
            )
        } catch {
            return Message(text: error.localizedDescription, isError: true)
        }
    }
}
