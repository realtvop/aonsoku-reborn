import Foundation
import MediaPlayer

// The system's media surface: what Control Center, the Lock Screen, a Mac's
// Now Playing menu and the media keys show and send.
//
// `AudioService` describes the song with `SystemNowPlayingInfo`, reports the
// state with `SystemPlaybackState` and receives `SystemMediaCommand`s; it
// never touches `MPNowPlayingInfoCenter` or `MPRemoteCommandCenter` itself.
// The real implementation lives at the end of this file, and tests substitute
// a recording one, so neither platform's behavior depends on the machine the
// tests run on.

/// A transport command that comes from outside the app: a media key, Control
/// Center, the Lock Screen, headphones or a car.
enum SystemMediaCommand: Equatable, Sendable {
    case play
    case pause
    case stop
    case togglePlayPause
    case nextTrack
    case previousTrack
    /// The scrubber of the system's Now Playing surface, in seconds.
    case changePlaybackPosition(TimeInterval)
    case toggleLike
}

/// Whether the app took a command. The system may show a failure to the user.
enum SystemMediaCommandResult: Equatable, Sendable {
    case success
    case failed
}

/// Receives the system's commands. May run on any thread.
typealias SystemMediaCommandHandler =
    @Sendable (SystemMediaCommand) -> SystemMediaCommandResult

/// The state the system shows for the app, and routes the media keys by.
enum SystemPlaybackState: Equatable, Sendable {
    case playing
    case paused
    /// Nothing is loaded, so the app is not what the media keys control.
    case stopped
}

/// The song as the system's Now Playing surface shows it.
///
/// This is all the system is ever told: there is no URL in it, so credentials
/// cannot reach the system. Artwork is the decoded image.
struct SystemNowPlayingInfo {
    var title: String?
    var artist: String?
    var album: String?
    /// Seconds; nil or zero when unknown.
    var duration: TimeInterval?
    /// The position at the moment of publication. The system keeps counting
    /// from it while `rate` is not zero, so it has to be published again after
    /// a seek or a pause, and after anything that republishes the entry.
    var elapsed: TimeInterval
    /// 1 while audio is coming out, 0 while paused or still buffering.
    var rate: Double
    var artwork: PlatformImage?
    /// Immersive artwork, where the system shows any.
    var animatedArtwork: [SystemAnimatedArtwork.Shape: SystemAnimatedArtwork] = [:]
}

/// Immersive artwork: a still preview and the looping video the system asks for.
struct SystemAnimatedArtwork {
    enum Shape: Hashable, Sendable, CaseIterable {
        case tall
        case square
    }

    let id: String
    let preview: PlatformImage
    let onPreviewRequest: (CGSize) -> Void
    let requestVideo: (CGSize, @escaping (URL?) -> Void) -> Void
}

/// What `AudioService` needs from the system's media surface.
protocol SystemMediaSession: AnyObject {
    /// Shows `info` and reports `state`. A nil `info` withdraws the entry.
    /// Called on the main thread.
    func publish(_ info: SystemNowPlayingInfo?, state: SystemPlaybackState)

    /// Starts delivering the system's media commands to `handler` until the
    /// returned token is cancelled or released. A second call does not stop
    /// the first; the caller owns the token.
    func startReceivingCommands(
        _ handler: @escaping SystemMediaCommandHandler
    ) -> ObservationToken

    func startReceivingCoreCommands(_ handler: @escaping SystemMediaCommandHandler) -> ObservationToken
    func setTransportAvailability(play: Bool, pause: Bool, next: Bool, previous: Bool, seek: Bool)

    /// Whether the Like command shows the current song as liked. Called on the
    /// main thread.
    func setLikeActive(_ active: Bool)

    /// The shapes of immersive artwork the system shows on this device.
    var supportedAnimatedArtwork: [SystemAnimatedArtwork.Shape] { get }
}

extension SystemMediaSession {
    var supportedAnimatedArtwork: [SystemAnimatedArtwork.Shape] { [] }

    func startReceivingCoreCommands(_ handler: @escaping SystemMediaCommandHandler) -> ObservationToken {
        startReceivingCommands(handler)
    }

    func setTransportAvailability(play: Bool, pause: Bool, next: Bool, previous: Bool, seek: Bool) {}
}

enum PlatformSystemMedia {
    /// - Parameter isTestProcess: a Mac test host must not claim the Now
    ///   Playing slot or the media keys from whatever the person is listening
    ///   to, so it gets a session that shows and receives nothing. The iOS
    ///   Simulator has a media center of its own, which tests may use.
    static func makeSession(
        isTestProcess: Bool = PlatformStorage.isRunningUnderXCTest,
        isCore: Bool = false,
        overridesPlayback: Bool = false
    ) -> SystemMediaSession {
        #if os(macOS)
        if isTestProcess { return DetachedSystemMedia() }
        // A Mac has no audio session to tell the system what plays, so the
        // state is reported explicitly, `.stopped` included.
        return MediaPlayerSystemMedia(reportsStoppedState: true, isCore: isCore, overridesPlayback: overridesPlayback)
        #else
        return MediaPlayerSystemMedia(reportsStoppedState: false, isCore: isCore, overridesPlayback: overridesPlayback)
        #endif
    }

    /// Whether the platform has a surface for immersive artwork at all, as a
    /// Mac does not. `SystemMediaSession.supportedAnimatedArtwork` says what
    /// the system of this device shows there.
    static var offersImmersiveArtwork: Bool {
        #if os(macOS)
        false
        #else
        true
        #endif
    }
}

/// A session that shows nothing and receives nothing.
final class DetachedSystemMedia: SystemMediaSession {
    func publish(_ info: SystemNowPlayingInfo?, state: SystemPlaybackState) {}

    func startReceivingCommands(
        _ handler: @escaping SystemMediaCommandHandler
    ) -> ObservationToken {
        ObservationToken {}
    }

    func setLikeActive(_ active: Bool) {}
}

/// `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter`, on iOS and macOS.
final class MediaPlayerSystemMedia: SystemMediaSession, @unchecked Sendable {
    private let id = UUID()
    private let reportsStoppedState: Bool
    private let isCore: Bool
    private let overridesPlayback: Bool
    /// The system object for the artwork last published, so republishing the
    /// entry (every seek and pause does) does not hand it a new image.
    private var publishedArtwork: (image: PlatformImage, item: MPMediaItemArtwork)?
    private var publishedAnimatedArtwork: [SystemAnimatedArtwork.Shape: (id: String, item: Any)] = [:]

    /// - Parameter reportsStoppedState: whether withdrawing the entry also
    ///   sets `playbackState` to `.stopped`. A Mac needs it, since the state
    ///   is what makes the system stop sending media keys to the app. iOS
    ///   follows its audio session, and keeps the state it always published.
    init(reportsStoppedState: Bool, isCore: Bool = false, overridesPlayback: Bool = false) {
        self.reportsStoppedState = reportsStoppedState
        self.isCore = isCore
        self.overridesPlayback = overridesPlayback
    }

    deinit { RemoteMediaCoordinator.shared.remove(id, reportsStoppedState: reportsStoppedState) }

    func publish(_ info: SystemNowPlayingInfo?, state: SystemPlaybackState) {
        guard let info else {
            publishedArtwork = nil
            publishedAnimatedArtwork.removeAll()
            RemoteMediaCoordinator.shared.clear(id, reportsStoppedState: reportsStoppedState)
            return
        }
        var entry = Self.dictionary(for: info, artwork: artwork(for: info.artwork))
        addAnimatedArtwork(info.animatedArtwork, to: &entry)
        RemoteMediaCoordinator.shared.publish(id, info: entry, state: state, overridesPlayback: overridesPlayback)
    }

    func setLikeActive(_ active: Bool) {
        RemoteMediaCoordinator.shared.setLikeActive(id, active: active)
    }

    func startReceivingCommands(_ handler: @escaping SystemMediaCommandHandler) -> ObservationToken {
        RemoteMediaCoordinator.shared.register(id, isCore: isCore, handler: handler)
    }

    func startReceivingCoreCommands(_ handler: @escaping SystemMediaCommandHandler) -> ObservationToken {
        RemoteMediaCoordinator.shared.register(id, isCore: true, handler: handler)
    }

    func setTransportAvailability(play: Bool, pause: Bool, next: Bool, previous: Bool, seek: Bool) {
        RemoteMediaCoordinator.shared.setAvailability(
            id, .init(play: play, pause: pause, next: next, previous: previous, seek: seek)
        )
    }

    // MARK: Translation

    static func playbackState(for state: SystemPlaybackState) -> MPNowPlayingPlaybackState {
        switch state {
        case .playing: .playing
        case .paused: .paused
        case .stopped: .stopped
        }
    }

    /// The entry in the form the system takes. Empty text, an unknown
    /// duration and positions that are not numbers are left out or clamped;
    /// the system logs errors for them and may drop the whole entry.
    static func dictionary(
        for info: SystemNowPlayingInfo,
        artwork: MPMediaItemArtwork?
    ) -> [String: Any] {
        var entry: [String: Any] = [:]
        if let title = info.title, !title.isEmpty {
            entry[MPMediaItemPropertyTitle] = title
        }
        if let artist = info.artist, !artist.isEmpty {
            entry[MPMediaItemPropertyArtist] = artist
        }
        if let album = info.album, !album.isEmpty {
            entry[MPMediaItemPropertyAlbumTitle] = album
        }
        if let duration = info.duration, duration.isFinite, duration > 0 {
            entry[MPMediaItemPropertyPlaybackDuration] = duration
        }
        // Typed first: assigned straight into `[String: Any]`, the fallback 0
        // would be stored as an Int.
        let elapsed: Double = info.elapsed.isFinite ? max(0, info.elapsed) : 0
        let rate: Double = info.rate.isFinite ? max(0, info.rate) : 0
        entry[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        entry[MPNowPlayingInfoPropertyPlaybackRate] = rate
        entry[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0 as Double
        if let artwork {
            entry[MPMediaItemPropertyArtwork] = artwork
        }
        return entry
    }

    var supportedAnimatedArtwork: [SystemAnimatedArtwork.Shape] { Self.supportedShapes }

    static var supportedShapes: [SystemAnimatedArtwork.Shape] {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            let keys = MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys
            return SystemAnimatedArtwork.Shape.allCases.filter { keys.contains(key(for: $0)) }
        }
        #endif
        return []
    }

    #if compiler(>=6.2)
    @available(iOS 26.0, macOS 26.0, *)
    private static func key(for shape: SystemAnimatedArtwork.Shape) -> String {
        switch shape {
        case .tall: MPNowPlayingInfoProperty3x4AnimatedArtwork
        case .square: MPNowPlayingInfoProperty1x1AnimatedArtwork
        }
    }
    #endif

    private func addAnimatedArtwork(
        _ artwork: [SystemAnimatedArtwork.Shape: SystemAnimatedArtwork],
        to entry: inout [String: Any]
    ) {
        #if compiler(>=6.2)
        guard #available(iOS 26.0, macOS 26.0, *) else { return }
        for shape in SystemAnimatedArtwork.Shape.allCases {
            guard let value = artwork[shape] else {
                publishedAnimatedArtwork[shape] = nil
                continue
            }
            if let published = publishedAnimatedArtwork[shape], published.id == value.id {
                entry[Self.key(for: shape)] = published.item
                continue
            }
            let item = MPMediaItemAnimatedArtwork(
                artworkID: value.id,
                previewImageRequestHandler: { size, completion in
                    value.onPreviewRequest(size)
                    completion(value.preview)
                },
                videoAssetFileURLRequestHandler: { size, completion in
                    value.requestVideo(size) { completion($0) }
                }
            )
            publishedAnimatedArtwork[shape] = (value.id, item)
            entry[Self.key(for: shape)] = item
        }
        #endif
    }

    private func artwork(for image: PlatformImage?) -> MPMediaItemArtwork? {
        guard let image else {
            publishedArtwork = nil
            return nil
        }
        if let publishedArtwork, publishedArtwork.image === image {
            return publishedArtwork.item
        }
        let item = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        publishedArtwork = (image, item)
        return item
    }
}


/// The process has one set of MediaPlayer targets. A command subscription only
/// becomes eligible for core playback when that session owns Now Playing.
private final class RemoteMediaCoordinator: @unchecked Sendable {
    struct Availability {
        var play = true
        var pause = true
        var next = true
        var previous = true
        var seek = true
    }

    private struct Registration {
        let token: UUID
        let isCore: Bool
        let handler: SystemMediaCommandHandler
    }

    private struct Publication {
        let info: [String: Any]
        let state: SystemPlaybackState
        let overridesPlayback: Bool
    }

    static let shared = RemoteMediaCoordinator()
    private let lock = NSLock()
    private var owner: UUID?
    private var registrations: [UUID: Registration] = [:]
    private var publications: [UUID: Publication] = [:]
    private var availability: [UUID: Availability] = [:]
    private var likes: [UUID: Bool] = [:]
    private var installed = false
    private var commandsWereEnabled = false

    func register(_ id: UUID, isCore: Bool, handler: @escaping SystemMediaCommandHandler) -> ObservationToken {
        let token = UUID()
        lock.withLock {
            registrations[id] = Registration(token: token, isCore: isCore, handler: handler)
            updateCommands()
        }
        return ObservationToken {
            self.lock.withLock {
                guard self.registrations[id]?.token == token else { return }
                self.registrations[id] = nil
                self.updateCommands()
            }
        }
    }

    func publish(_ id: UUID, info: [String: Any], state: SystemPlaybackState, overridesPlayback: Bool) {
        lock.withLock {
            let beganPlaying = state == .playing && publications[id]?.state != .playing
            publications[id] = Publication(info: info, state: state, overridesPlayback: overridesPlayback)
            if !overridesPlayback, owner == nil || beganPlaying { owner = id }
            guard presentationOwner == id else { return }
            updateNowPlaying(reportsStoppedState: false)
            updateCommands()
        }
    }

    func clear(_ id: UUID, reportsStoppedState: Bool) {
        lock.withLock { clearPublication(id, reportsStoppedState: reportsStoppedState) }
    }

    func remove(_ id: UUID, reportsStoppedState: Bool) {
        lock.withLock {
            registrations[id] = nil
            availability[id] = nil
            likes[id] = nil
            clearPublication(id, reportsStoppedState: reportsStoppedState)
            updateCommands()
        }
    }

    func setLikeActive(_ id: UUID, active: Bool) {
        lock.withLock {
            likes[id] = active
            updateCommands()
        }
    }

    func setAvailability(_ id: UUID, _ commands: Availability) {
        lock.withLock {
            availability[id] = commands
            updateCommands()
        }
    }

    private func clearPublication(_ id: UUID, reportsStoppedState: Bool) {
        let wasPresented = presentationOwner == id
        publications[id] = nil
        if owner == id {
            let local = publications.filter { !$0.value.overridesPlayback }
            owner = local.first(where: { $0.value.state == .playing })?.key ?? local.keys.first
        }
        guard wasPresented else { return }
        updateNowPlaying(reportsStoppedState: reportsStoppedState)
        updateCommands()
    }

    private func updateNowPlaying(reportsStoppedState: Bool) {
        let center = MPNowPlayingInfoCenter.default()
        if let presentationOwner, let publication = publications[presentationOwner] {
            center.nowPlayingInfo = publication.info
            center.playbackState = MediaPlayerSystemMedia.playbackState(for: publication.state)
        } else {
            center.nowPlayingInfo = nil
            if reportsStoppedState { center.playbackState = .stopped }
        }
    }

    private var presentationOwner: UUID? {
        publications.first(where: { $0.value.overridesPlayback })?.key ?? owner
    }

    private var commandOwner: UUID? {
        if let presentationOwner { return registrations[presentationOwner] == nil ? nil : presentationOwner }
        return registrations.first(where: { !$0.value.isCore })?.key
    }

    private func updateCommands() {
        let activeID = commandOwner
        guard activeID != nil || commandsWereEnabled else { return }
        if !installed { installTargets() }
        commandsWereEnabled = activeID != nil
        let registration = activeID.flatMap { registrations[$0] }
        let enabled = activeID.map { availability[$0] ?? Availability() }
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = enabled?.play == true
        center.pauseCommand.isEnabled = enabled?.pause == true
        center.togglePlayPauseCommand.isEnabled = enabled?.play == true || enabled?.pause == true
        center.nextTrackCommand.isEnabled = enabled?.next == true
        center.previousTrackCommand.isEnabled = enabled?.previous == true
        center.changePlaybackPositionCommand.isEnabled = enabled?.seek == true
        center.stopCommand.isEnabled = registration?.isCore == true
            && activeID.flatMap { publications[$0]?.overridesPlayback } != true
        center.likeCommand.isEnabled = registration?.isCore == false
        center.likeCommand.isActive = activeID.flatMap { likes[$0] } == true
    }

    private func installTargets() {
        let center = MPRemoteCommandCenter.shared()
        func add(_ command: MPRemoteCommand, _ translate: @escaping (MPRemoteCommandEvent) -> SystemMediaCommand?) {
            command.addTarget { [weak self] event in
                guard let self, let translated = translate(event) else { return .commandFailed }
                let handler = self.lock.withLock { self.commandOwner.flatMap { self.registrations[$0]?.handler } }
                return handler?(translated) == .success ? .success : .commandFailed
            }
        }
        add(center.playCommand) { _ in .play }
        add(center.pauseCommand) { _ in .pause }
        add(center.togglePlayPauseCommand) { _ in .togglePlayPause }
        add(center.nextTrackCommand) { _ in .nextTrack }
        add(center.previousTrackCommand) { _ in .previousTrack }
        add(center.changePlaybackPositionCommand) { event in
            (event as? MPChangePlaybackPositionCommandEvent).map { .changePlaybackPosition($0.positionTime) }
        }
        add(center.stopCommand) { _ in .stop }
        add(center.likeCommand) { _ in .toggleLike }
        installed = true
    }
}
