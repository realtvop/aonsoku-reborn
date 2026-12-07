import Foundation

enum AppLifecyclePhase: Equatable {
    case launching
    case active
    case background
    case foreground
    case terminated
}

struct AppLifecycleTransitionGate {
    private(set) var phase: AppLifecyclePhase = .launching

    mutating func transition(to next: AppLifecyclePhase) -> Bool {
        let isAllowed = switch (phase, next) {
        case (.launching, .active),
             (.active, .background),
             (.foreground, .background),
             (.background, .foreground),
             (.foreground, .active):
            true
        case (_, .terminated) where phase != .terminated:
            true
        default:
            false
        }
        guard isAllowed else { return false }
        phase = next
        return true
    }
}

struct AudioLifecycleActions {
    let start: () -> Void
    let didEnterBackground: () -> Void
    let willEnterForeground: () -> Void
    let willTerminate: () -> Void
    let handleBackgroundSession: (String, @escaping () -> Void) -> Bool
    let connectionMayHaveChanged: () -> Void

    init(
        start: @escaping () -> Void,
        didEnterBackground: @escaping () -> Void,
        willEnterForeground: @escaping () -> Void,
        willTerminate: @escaping () -> Void,
        handleBackgroundSession: @escaping (
            String,
            @escaping () -> Void
        ) -> Bool,
        connectionMayHaveChanged: @escaping () -> Void = {}
    ) {
        self.start = start
        self.didEnterBackground = didEnterBackground
        self.willEnterForeground = willEnterForeground
        self.willTerminate = willTerminate
        self.handleBackgroundSession = handleBackgroundSession
        self.connectionMayHaveChanged = connectionMayHaveChanged
    }

    init(audio: AudioService) {
        start = { audio.start() }
        connectionMayHaveChanged = { audio.connectionMayHaveChanged() }
        didEnterBackground = { audio.applicationDidEnterBackground() }
        willEnterForeground = { audio.applicationWillEnterForeground() }
        willTerminate = { audio.applicationWillTerminate() }
        handleBackgroundSession = { identifier, completion in
            audio.handleEventsForBackgroundURLSession(
                identifier: identifier,
                completionHandler: completion
            )
        }
    }
}

public final class AppLifecycleService: @unchecked Sendable {
    private let audio: AudioLifecycleActions
    private let lock = NSLock()
    private var transitions = AppLifecycleTransitionGate()

    init(audio: AudioService) {
        self.audio = AudioLifecycleActions(audio: audio)
    }

    init(audio: AudioLifecycleActions) {
        self.audio = audio
    }

    public func didFinishLaunching() {
        guard transition(to: .active) else { return }
        audio.start()
    }

    public func didEnterBackground() {
        guard transition(to: .background) else { return }
        audio.didEnterBackground()
    }

    public func willEnterForeground() {
        guard transition(to: .foreground) else { return }
        audio.willEnterForeground()
    }

    /// The machine woke or the network path changed, so the connections
    /// opened before may be dead without the system having said so: the
    /// current stream is recovered at once instead of after its backoff. Safe to call repeatedly; ignored outside the active
    /// and foreground phases, where the lifecycle transitions already do this.
    public func connectionMayHaveChanged() {
        guard phase == .active || phase == .foreground else { return }
        audio.connectionMayHaveChanged()
    }

    public func didBecomeActive() {
        let current = phase
        if current == .background {
            willEnterForeground()
        }
        _ = transition(to: .active)
    }

    public func willTerminate() {
        guard transition(to: .terminated) else { return }
        audio.willTerminate()
    }

    @discardableResult
    public func handleEventsForBackgroundURLSession(
        identifier: String,
        completionHandler: @escaping () -> Void
    ) -> Bool {
        audio.handleBackgroundSession(identifier, completionHandler)
    }

    var phase: AppLifecyclePhase {
        lock.lock()
        defer { lock.unlock() }
        return transitions.phase
    }

    private func transition(to phase: AppLifecyclePhase) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return transitions.transition(to: phase)
    }
}
