import Observation
import UIKit

/// Abstraction over `UIApplication` alternate-icon APIs so selection logic is unit-testable.
@MainActor
protocol AppIconApplying {
    var supportsAlternateIcons: Bool { get }
    var alternateIconName: String? { get }
    func setAlternateIconName(_ name: String?) async throws
}

@MainActor
struct SystemAppIconApplier: AppIconApplying {
    var supportsAlternateIcons: Bool {
        UIApplication.shared.supportsAlternateIcons
    }

    var alternateIconName: String? {
        UIApplication.shared.alternateIconName
    }

    func setAlternateIconName(_ name: String?) async throws {
        try await UIApplication.shared.setAlternateIconName(name)
    }
}

enum AppIconFailure: Equatable {
    case unsupported
    case system(String)

    var message: String {
        switch self {
            case .unsupported:
                String(localized: "この環境ではアプリアイコンを変更できません。")
            case let .system(description):
                description
        }
    }
}

/// Source of truth for the displayed app icon. `current` always mirrors the native state
/// (`UIApplication.alternateIconName`); it is re-read on foreground and after every change attempt.
@MainActor
@Observable
final class AppIconController {
    private(set) var current: AppIconOption
    /// Option currently being applied; non-nil while a change is in flight.
    private(set) var pending: AppIconOption?
    var failure: AppIconFailure?

    @ObservationIgnored private let applier: any AppIconApplying

    var isSupported: Bool {
        applier.supportsAlternateIcons
    }

    var isChanging: Bool {
        pending != nil
    }

    /// `applier` defaults to the system implementation; resolved inside the main-actor init body because default
    /// argument expressions are evaluated in the (nonisolated) caller context.
    init(applier: (any AppIconApplying)? = nil) {
        let resolved = applier ?? SystemAppIconApplier()
        self.applier = resolved
        current = AppIconOption(alternateIconName: resolved.alternateIconName)
    }

    /// Re-reads the native icon state (call on foreground / appear).
    func refresh() {
        current = AppIconOption(alternateIconName: applier.alternateIconName)
    }

    /// Applies `option`. Taps while another change is in flight and selecting the already-active icon are no-ops.
    func select(_ option: AppIconOption) async {
        guard !isChanging else { return }
        refresh()
        guard option != current else { return }
        guard isSupported else {
            failure = .unsupported
            return
        }
        pending = option
        defer { pending = nil }
        do {
            try await applier.setAlternateIconName(option.alternateIconName)
        } catch {
            failure = .system(error.localizedDescription)
        }
        refresh()
    }
}
