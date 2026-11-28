import AonsokuKit
import Intents
import UIKit

/// Owns the process-level hooks that SwiftUI does not expose: background
/// task registration, background URLSession relaunches, termination and
/// the navigation bar typeface.
final class AppDelegate: UIResponder, UIApplicationDelegate {
    private var services: AppServices { .shared }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .main else { return }
        builder.remove(menu: .format)
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        SyncScheduler.register()
        BrandFont.applyToNavigationBars()
        if INPreferences.siriAuthorizationStatus() == .notDetermined {
            INPreferences.requestSiriAuthorization { _ in }
        }
        return true
    }

    func application(_ application: UIApplication, handlerFor intent: INIntent) -> Any? {
        if intent is INPlayMediaIntent || intent is INUpdateMediaAffinityIntent {
            return SiriMediaIntentHandler.shared
        }
        return nil
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        if !services.lifecycle.handleEventsForBackgroundURLSession(
            identifier: identifier,
            completionHandler: completionHandler
        ) {
            completionHandler()
        }
    }

    func applicationWillTerminate(_ application: UIApplication) {
        services.lifecycle.willTerminate()
    }
}
