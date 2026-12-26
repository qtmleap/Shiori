import SwiftUI
import UIKit

/// The one transient notification of the app. A newer message replaces the one on screen.
@Observable
@MainActor
final class AppToastCenter {
    struct Toast: Equatable {
        let id = UUID()
        let message: String
        let isError: Bool
    }

    private(set) var toast: Toast?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?

    func show(_ message: String, isError: Bool = false) {
        dismissTask?.cancel()
        let next = Toast(message: message, isError: isError)
        toast = next
        // VoiceOver never reaches a view that does not take focus.
        UIAccessibility.post(notification: .announcement, argument: message)
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(isError ? 3.5 : 2.2))
            guard !Task.isCancelled, self?.toast == next else { return }
            self?.toast = nil
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        toast = nil
    }
}

/// Floats above the content without moving it and lets touches through.
struct AppToastOverlay: View {
    let center: AppToastCenter
    /// Distance from the bottom safe area, to clear a tab bar.
    var bottomPadding: CGFloat = 16

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.clear
            if let toast = center.toast {
                HStack(spacing: 8) {
                    Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(toast.isError ? Color.orange : Color.green)
                    Text(toast.message)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                .padding(.horizontal, 20)
                .padding(.bottom, bottomPadding)
                .id(toast.id)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: center.toast)
        .allowsHitTesting(false)
    }
}

extension View {
    /// Attach once, at the root, above the tab view and sheets' presenting content.
    func appToastOverlay(_ center: AppToastCenter, bottomPadding: CGFloat = 16) -> some View {
        overlay { AppToastOverlay(center: center, bottomPadding: bottomPadding) }
    }
}
