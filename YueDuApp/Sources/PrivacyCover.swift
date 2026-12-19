import SwiftUI
import UIKit

/// Hides the app's content from the app-switcher snapshot when the app lock is on.
///
/// Locking on `.background` alone leaked: iOS takes the snapshot right around that transition,
/// before SwiftUI has re-rendered with `AppLockView` -- and even when it had, a root-view overlay
/// can't cover a presented `.sheet`, which lives above the root view. So the cover goes up earlier
/// (`.inactive`, which always precedes `.background`) in its own `UIWindow` above every other
/// window, sheets included, and comes down again on `.active`. The actual lock still only engages
/// on `.background`, so pulling down Control Center doesn't demand a Face ID unlock.
@MainActor
enum PrivacyCover {
    private static var window: UIWindow?

    static func show() {
        guard window == nil,
              let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState != .unattached }) else { return }
        let cover = UIWindow(windowScene: scene)
        cover.windowLevel = .alert + 1
        let host = UIHostingController(rootView: PrivacyCoverView())
        host.view.backgroundColor = .systemBackground
        cover.rootViewController = host
        cover.isHidden = false
        window = cover
    }

    static func hide() {
        window?.isHidden = true
        window = nil
    }
}

private struct PrivacyCoverView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.fill")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text("拾光")
                .font(.headline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
        .ignoresSafeArea()
    }
}
