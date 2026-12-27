import Observation
import ShioriCore
import SwiftUI
import UIKit

/// What has to cover the app's content right now.
enum AppLockCoverage: Equatable {
    case none
    /// Blur that keeps the content out of the app switcher while the app lock is on.
    case privacy
    case locked

    static func resolve(isInactive: Bool, isLockEnabled: Bool, isLocked: Bool, isAuthenticating: Bool) -> AppLockCoverage {
        if isLocked {
            return .locked
        }
        // The Face ID prompt itself deactivates the scene, so never blur while authenticating.
        if isInactive && isLockEnabled && !isAuthenticating {
            return .privacy
        }
        return .none
    }
}

@Observable
@MainActor
private final class AppLockCoverModel {
    var coverage: AppLockCoverage = .none
}

/// Shows the lock screen / privacy blur in its own window above the scene's content.
///
/// A view inside `RootView` cannot do this: `fullScreenCover`, sheets and alerts are presented above the whole root
/// hierarchy. A separate window also leaves those presentations (and the open reader page) untouched.
@MainActor
final class AppLockWindowPresenter {
    /// Marks the cover window among the scene's windows.
    static let windowIdentifier = "applock.window"

    /// `true` between `.inactive` / `.background` and the next `.active`; call `refresh()` after changing it.
    var isInactive = false

    private(set) var window: UIWindow?
    private let model = AppLockCoverModel()
    private weak var scene: UIWindowScene?
    private weak var previousKeyWindow: UIWindow?
    private var lockManager: AppLockManager?
    private var settingsStore: SettingsStore?
    private var onEmergencyReset: (@MainActor () async throws -> Void)?
    /// Only the newest observation may trigger a refresh, so manual refreshes never pile up observers.
    private var observationGeneration = 0

    /// - Parameter onEmergencyReset: Erases the whole library. Offered on the lock screen while the device has no means
    ///   to authenticate; the lock is only turned off when it returns without throwing.
    func attach(
        to scene: UIWindowScene,
        lockManager: AppLockManager,
        settingsStore: SettingsStore,
        onEmergencyReset: (@MainActor () async throws -> Void)? = nil,
    ) {
        self.scene = scene
        self.lockManager = lockManager
        self.settingsStore = settingsStore
        self.onEmergencyReset = onEmergencyReset
        refresh()
    }

    /// Applies the current coverage immediately and keeps following the lock manager afterwards, independently of
    /// whether SwiftUI still updates the (covered) root view.
    func refresh() {
        guard let lockManager else { return }
        observationGeneration += 1
        let generation = observationGeneration
        let coverage = withObservationTracking {
            AppLockCoverage.resolve(
                isInactive: isInactive,
                isLockEnabled: lockManager.isLockEnabled,
                isLocked: lockManager.isLocked,
                isAuthenticating: lockManager.isAuthenticating,
            )
        } onChange: { [weak self] in
            // Called before the value changes; read it on the next main-actor turn.
            Task { @MainActor in
                guard let self, self.observationGeneration == generation else { return }
                self.refresh()
            }
        }
        apply(coverage)
    }

    /// Removes the cover and stops following the lock manager; `attach` starts over.
    /// Never call this just because a view left the screen: full-screen presentations do that to the root view.
    func detach() {
        observationGeneration += 1
        hideWindow()
        scene = nil
        previousKeyWindow = nil
        lockManager = nil
        settingsStore = nil
        onEmergencyReset = nil
    }

    private func apply(_ coverage: AppLockCoverage) {
        guard coverage != .none else {
            hideWindow()
            return
        }
        guard let window = window ?? makeWindow() else { return }
        let engagesLock = coverage == .locked && model.coverage != .locked
        model.coverage = coverage
        self.window = window
        window.isHidden = false
        if engagesLock {
            takeInput(with: window)
        }
    }

    private func makeWindow() -> UIWindow? {
        guard let scene, let lockManager, let settingsStore else { return nil }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.accessibilityIdentifier = Self.windowIdentifier
        window.accessibilityViewIsModal = true
        if let accent = UIColor(named: "AccentColor") {
            window.tintColor = accent
        }
        let cover = AppLockCoverView(model: model, onEmergencyReset: onEmergencyReset)
            .environment(lockManager)
            .environment(settingsStore)
        let host = UIHostingController(rootView: cover)
        host.view.backgroundColor = .clear
        window.rootViewController = host
        return window
    }

    /// The keyboard sits above every app window, so it has to be dismissed explicitly.
    private func takeInput(with window: UIWindow) {
        for other in scene?.windows ?? [] where other !== window {
            if other.isKeyWindow {
                previousKeyWindow = other
            }
            other.endEditing(true)
        }
        window.makeKey()
    }

    private func hideWindow() {
        model.coverage = .none
        guard let window else { return }
        let wasKey = window.isKeyWindow
        window.isHidden = true
        window.rootViewController = nil
        self.window = nil
        if wasKey {
            previousKeyWindow?.makeKey()
        }
    }
}

private struct AppLockCoverView: View {
    let model: AppLockCoverModel
    let onEmergencyReset: (@MainActor () async throws -> Void)?
    @Environment(SettingsStore.self) private var settingsStore

    var body: some View {
        Group {
            switch model.coverage {
                case .locked:
                    AppLockOverlayView(onEmergencyReset: onEmergencyReset)
                case .privacy:
                    Rectangle()
                        .fill(.ultraThinMaterial)
                        .ignoresSafeArea()
                        .overlay(
                            Image(systemName: "lock.shield.fill")
                                .font(.system(size: 48))
                                .foregroundStyle(Color.accentColor),
                        )
                case .none:
                    EmptyView()
            }
        }
        .preferredColorScheme(ShioriPalette(appearance: settingsStore.shelfAppearance).preferredColorScheme)
        .tint(.accentColor)
    }
}

/// Reports the window scene the surrounding view hierarchy belongs to (the app supports multiple scenes).
struct WindowSceneReader: UIViewRepresentable {
    let onResolve: (UIWindowScene) -> Void

    final class Probe: UIView {
        var onResolve: ((UIWindowScene) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let scene = window?.windowScene, let onResolve else { return }
            // `didMoveToWindow` runs inside a SwiftUI update; act after it.
            Task { @MainActor in onResolve(scene) }
        }
    }

    func makeUIView(context _: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        probe.onResolve = onResolve
        return probe
    }

    func updateUIView(_ probe: Probe, context _: Context) {
        probe.onResolve = onResolve
    }
}
