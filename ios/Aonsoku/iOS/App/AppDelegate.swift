import AonsokuKit
import Intents
import UIKit

/// The process: it creates the app model and the router before the first
/// window, keeps the services informed of the app's phase, and owns the
/// process-level hooks (background URLSession relaunches, Siri intents,
/// termination, memory warnings, the menu bar and keyboard shortcuts).
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    static var shared: AppDelegate {
        // swiftlint:disable:next force_cast
        UIApplication.shared.delegate as! AppDelegate
    }

    private(set) var app: AppModel!
    let router = Router()
    /// The app's phase over all of its windows, as SwiftUI's app-level
    /// `scenePhase` was: active while any window is, in the background once
    /// every window is.
    private var phase = AppPhase.inactive
    let commands = AppCommandsState()

    private var services: AppServices { .shared }

    func application(
        _ application: UIApplication,
        willFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let services = AppServices.shared
        services.lifecycle.didFinishLaunching()
        let model = AppModel(services: services)
        SiriMediaIntentHandler.shared.app = model
        NowPlayingWidgetControl.app = model
        model.start()
        NowPlayingWidgetPublisher.shared.start(app: model)
        ThemeRuntime.shared.bind(to: model.settings)
        app = model
        commands.start(app: model, router: router)
        return true
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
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

    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {
        app.didReceiveMemoryWarning()
    }

    func applicationWillTerminate(_ application: UIApplication) {
        services.lifecycle.willTerminate()
    }

    // MARK: Phase

    private enum AppPhase {
        case background
        case inactive
        case active
    }

    /// A window changed its activation. The services hear of the app's
    /// phase, not of each window's.
    func sceneActivationDidChange() {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.session.role == .windowApplication }
        let next: AppPhase = if scenes.contains(where: { $0.activationState == .foregroundActive }) {
            .active
        } else if scenes.contains(where: { $0.activationState == .foregroundInactive }) {
            .inactive
        } else {
            .background
        }
        guard next != phase else { return }
        phase = next
        let lifecycle = services.lifecycle
        switch next {
        case .background:
            lifecycle.didEnterBackground()
        case .active:
            // Moves background -> foreground -> active; repeated
            // activations are ignored by the lifecycle gate.
            lifecycle.didBecomeActive()
            app.didBecomeActive()
        case .inactive:
            break
        }
    }

    // MARK: Menus and keyboard shortcuts

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .main else { return }
        builder.remove(menu: .format)
        commands.build(with: builder)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if let enabled = commands.isEnabled(action) { return enabled }
        return super.canPerformAction(action, withSender: sender)
    }

    override func validate(_ command: UICommand) {
        super.validate(command)
        commands.validate(command)
    }

    @objc func showAbout(_ sender: Any?) { commands.perform(#selector(showAbout(_:))) }
    @objc func showSettings(_ sender: Any?) { commands.perform(#selector(showSettings(_:))) }
    @objc func createPlaylist(_ sender: Any?) { commands.perform(#selector(createPlaylist(_:))) }
    @objc func togglePadSidebar(_ sender: Any?) { commands.perform(#selector(togglePadSidebar(_:))) }
    @objc func showHome(_ sender: Any?) { commands.perform(#selector(showHome(_:))) }
    @objc func showLibrary(_ sender: Any?) { commands.perform(#selector(showLibrary(_:))) }
    @objc func showSearch(_ sender: Any?) { commands.perform(#selector(showSearch(_:))) }
    @objc func showPlayerDebug(_ sender: Any?) { commands.perform(#selector(showPlayerDebug(_:))) }
    @objc func togglePlayPause(_ sender: Any?) { commands.perform(#selector(togglePlayPause(_:))) }
    @objc func playPrevious(_ sender: Any?) { commands.perform(#selector(playPrevious(_:))) }
    @objc func playNext(_ sender: Any?) { commands.perform(#selector(playNext(_:))) }
    @objc func toggleShuffle(_ sender: Any?) { commands.perform(#selector(toggleShuffle(_:))) }
    @objc func cycleRepeat(_ sender: Any?) { commands.perform(#selector(cycleRepeat(_:))) }
    @objc func raiseVolume(_ sender: Any?) { commands.perform(#selector(raiseVolume(_:))) }
    @objc func lowerVolume(_ sender: Any?) { commands.perform(#selector(lowerVolume(_:))) }
    @objc func openRepository(_ sender: Any?) { commands.perform(#selector(openRepository(_:))) }
}
