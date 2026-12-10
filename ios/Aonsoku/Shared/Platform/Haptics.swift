import AonsokuKit

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The feedback the app plays. SwiftUI plays it through the `haptic`
/// modifier, UIKit through `Haptics`.
enum AppFeedback {
    case selection, lightImpact, success, error

    /// Plays the feedback whatever the settings say.
    @MainActor func play() {
        #if canImport(UIKit)
        switch self {
        case .selection: UISelectionFeedbackGenerator().selectionChanged()
        case .lightImpact: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .success: UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .error: UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
        #else
        // The trackpad's Taptic Engine; other pointing devices ignore it.
        let pattern: NSHapticFeedbackManager.FeedbackPattern = switch self {
        case .selection: .alignment
        case .lightImpact: .generic
        case .success, .error: .levelChange
        }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .default)
        #endif
    }
}

/// Haptics for UIKit controls, as the SwiftUI `haptic` modifier plays them:
/// only when the playback haptics setting is on. A Mac plays none.
@MainActor
enum Haptics {
    static func play(_ feedback: AppFeedback, settings: SettingsStore) {
        #if canImport(UIKit)
        guard peek({ settings.settings.playback.hapticFeedback }) else { return }
        feedback.play()
        #endif
    }
}

extension AppContext {
    /// Plays `feedback` if haptics are on.
    func haptic(_ feedback: AppFeedback) {
        Haptics.play(feedback, settings: settings)
    }
}
