import AonsokuKit
import Perception
import SwiftUI

extension View {
    /// Puts the app model, every store and the router in the environment.
    func appEnvironment(_ app: AppModel, router: Router) -> some View {
        environment(app)
            .environment(router)
            .environment(app.localizer)
            .environment(app.settings)
            .environment(app.session)
            .environment(app.network)
            .environment(app.toasts)
            .environment(app.sync)
            .environment(app.home)
            .environment(app.pinned)
            .environment(app.trackCovers)
            .environment(app.shuffleExclusions)
            .environment(app.favorites)
            .environment(app.playlists)
            .environment(app.radios)
            .environment(app.history)
            .environment(app.player)
            .environment(app.lyrics)
            .environment(app.downloads)
            .environment(app.coordination)
            .environment(app.desktopMigration)
            .environment(app.companion)
            .environment(app.companionStation)
            .environment(\.locale, app.localizer.locale)
    }
}

extension View {
    /// Plays `feedback` when `trigger` changes, if haptics are enabled.
    func haptic<T: Equatable>(_ feedback: AppFeedback, trigger: T) -> some View {
        modifier(HapticModifier(feedback: feedback, trigger: trigger))
    }
}

private struct HapticModifier<T: Equatable>: ViewModifier {
    @Environment(SettingsStore.self) private var settings
    let feedback: AppFeedback
    let trigger: T

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            content.appFeedback(trigger: trigger) { _, _ in
                settings.settings.playback.hapticFeedback ? feedback : nil
            }
        }
    }
}
