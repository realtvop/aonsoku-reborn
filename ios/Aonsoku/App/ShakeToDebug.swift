import AonsokuKit
import Perception
import SwiftUI
import UIKit

extension Notification.Name {
    static let deviceDidShake = Notification.Name("github.realtvop.aonsoku.deviceDidShake")
    static let openDebugPanel = Notification.Name("github.realtvop.aonsoku.openDebugPanel")
}

extension UIWindow {
    override open func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake {
            NotificationCenter.default.post(name: .deviceDidShake, object: nil)
        }
        super.motionEnded(motion, with: event)
    }
}

/// Presents the native player debug panel (Playback / Info / Logs) when the
/// device is shaken or triggered from the menu bar, matching the previous
/// host's developer entry point.
private struct ShakeToDebugModifier: ViewModifier {
    @State private var isPresented = false
    let app: AppModel

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            content
                .onReceive(NotificationCenter.default.publisher(for: .deviceDidShake)) { _ in
                    isPresented = true
                }
                .onReceive(NotificationCenter.default.publisher(for: .openDebugPanel)) { _ in
                    isPresented = true
                }
                .sheet(isPresented: $isPresented) {
                    WithPerceptionTracking {
                        DebugPanel(app: app)
                            .ignoresSafeArea()
                    }
                }
        }
    }
}

private struct DebugPanel: UIViewControllerRepresentable {
    let app: AppModel

    func makeUIViewController(context: Context) -> UINavigationController {
        UINavigationController(rootViewController: DebugViewController(
            audioService: app.player.audio, player: app.player, session: app.session
        ))
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {}
}

extension View {
    func shakeToOpenDebugPanel(app: AppModel) -> some View {
        modifier(ShakeToDebugModifier(app: app))
    }
}
