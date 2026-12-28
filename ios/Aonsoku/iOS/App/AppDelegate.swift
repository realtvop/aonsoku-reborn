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
    /// The lyrics in Picture in Picture: one window for the whole app.
    private(set) lazy var floatingLyrics = FloatingLyricsController(context: AppContext(app: app, router: router))

    private var services: AppServices { .shared }

    func application(
        _ application: UIApplication,
        willFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let services = AppServices.shared
        services.lifecycle.didFinishLaunching()
        let model = AppModel(services: services)
        model.appleHandoff.onRestored = { [weak self] in
            self?.router.presentNowPlaying()
        }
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

    /// An iPhone stays upright, except while the full player covers its
    /// window. This answer replaces the target's orientations, which stay
    /// portrait so that the app also launches upright.
    func application(
        _ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return .all }
        let scene = window?.windowScene?.delegate as? SceneDelegate
        return scene?.allowsLandscape == true ? .allButUpsideDown : .portrait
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

    @objc func showAbout(_ sender: Any?) { commands.perform(#selector(showAbout(_:)), sender: sender) }
    @objc func showSettings(_ sender: Any?) { commands.perform(#selector(showSettings(_:)), sender: sender) }
    @objc func createPlaylist(_ sender: Any?) { commands.perform(#selector(createPlaylist(_:)), sender: sender) }
    @objc func togglePadSidebar(_ sender: Any?) { commands.perform(#selector(togglePadSidebar(_:)), sender: sender) }
    @objc func showHome(_ sender: Any?) { commands.perform(#selector(showHome(_:)), sender: sender) }
    @objc func showLibrary(_ sender: Any?) { commands.perform(#selector(showLibrary(_:)), sender: sender) }
    @objc func showSearch(_ sender: Any?) { commands.perform(#selector(showSearch(_:)), sender: sender) }
    @objc func goBack(_ sender: Any?) { commands.perform(#selector(goBack(_:)), sender: sender) }
    @objc func showPlayerDebug(_ sender: Any?) { commands.perform(#selector(showPlayerDebug(_:)), sender: sender) }
    @objc func toggleFloatingLyrics(_ sender: Any?) { commands.perform(#selector(toggleFloatingLyrics(_:)), sender: sender) }
    @objc func togglePlayPause(_ sender: Any?) { commands.perform(#selector(togglePlayPause(_:)), sender: sender) }
    @objc func playPrevious(_ sender: Any?) { commands.perform(#selector(playPrevious(_:)), sender: sender) }
    @objc func playNext(_ sender: Any?) { commands.perform(#selector(playNext(_:)), sender: sender) }
    @objc func seekForward(_ sender: Any?) { commands.perform(#selector(seekForward(_:)), sender: sender) }
    @objc func seekBackward(_ sender: Any?) { commands.perform(#selector(seekBackward(_:)), sender: sender) }
    @objc func toggleShuffle(_ sender: Any?) { commands.perform(#selector(toggleShuffle(_:)), sender: sender) }
    @objc func cycleRepeat(_ sender: Any?) { commands.perform(#selector(cycleRepeat(_:)), sender: sender) }
    @objc func setRepeatMode(_ sender: Any?) { commands.perform(#selector(setRepeatMode(_:)), sender: sender) }
    @objc func raiseVolume(_ sender: Any?) { commands.perform(#selector(raiseVolume(_:)), sender: sender) }
    @objc func lowerVolume(_ sender: Any?) { commands.perform(#selector(lowerVolume(_:)), sender: sender) }
    @objc func goToCurrentSong(_ sender: Any?) { commands.perform(#selector(goToCurrentSong(_:)), sender: sender) }
    @objc func toggleLike(_ sender: Any?) { commands.perform(#selector(toggleLike(_:)), sender: sender) }
    @objc func setSleepTimer(_ sender: Any?) { commands.perform(#selector(setSleepTimer(_:)), sender: sender) }
    @objc func toggleSleepTimerEndOfSong(_ sender: Any?) { commands.perform(#selector(toggleSleepTimerEndOfSong(_:)), sender: sender) }
    @objc func cancelSleepTimer(_ sender: Any?) { commands.perform(#selector(cancelSleepTimer(_:)), sender: sender) }
    @objc func syncNow(_ sender: Any?) { commands.perform(#selector(syncNow(_:)), sender: sender) }
    @objc func cancelSync(_ sender: Any?) { commands.perform(#selector(cancelSync(_:)), sender: sender) }
    @objc func openRepository(_ sender: Any?) { commands.perform(#selector(openRepository(_:)), sender: sender) }
}
