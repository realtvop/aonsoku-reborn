import AVFoundation
import Foundation
import Perception

/// Plays Companion previews (search results, staged tracks, library files)
/// on an `AVPlayer` of its own, like radio stays native. It is apart from
/// main playback: nothing enters the queue or history, nothing is scrobbled
/// or sent to coordination, and the system's Now Playing and remote commands
/// are never touched. Starting a preview pauses local main playback; the
/// preview stops on error, at its end and when its screen goes away. It plays
/// at `outputVolume`, which `AppModel` supplies.
@MainActor
@Perceptible
public final class CompanionPreviewPlayer {
    public struct Item: Equatable, Sendable {
        public let id: String
        public let title: String
        public let subtitle: String?

        public init(id: String, title: String, subtitle: String?) {
            self.id = id
            self.title = title
            self.subtitle = subtitle
        }
    }

    public private(set) var item: Item?
    public private(set) var isPlaying = false
    public private(set) var isLoading = false
    /// The last preview could not play.
    public private(set) var didFail = false
    public private(set) var elapsed: Double = 0
    public private(set) var duration: Double?

    /// Pauses local main playback (never a device this one controls).
    @PerceptionIgnored var pauseMainPlayback: @MainActor () -> Void = {}
    /// The player's volume, 0...1: what an untagged song would play at.
    @PerceptionIgnored var outputVolume: @MainActor () -> Float = { 1 }
    @PerceptionIgnored private var player: AVPlayer?
    @PerceptionIgnored private var observations: [NSKeyValueObservation] = []
    @PerceptionIgnored private var notifications: [NSObjectProtocol] = []
    @PerceptionIgnored private var timeObserver: Any?
    @PerceptionIgnored private var preparation: Task<Void, Never>?

    public init() {}

    /// Plays `url` (a Companion media URL) as `item`, replacing any preview.
    public func play(_ item: Item, url: URL) {
        stop()
        self.item = item
        didFail = false
        isLoading = true
        pauseMainPlayback()
        preparation = Task { [weak self] in
            // A server reached over Tailscale needs the app's own loader.
            let tailnet = (try? await NetworkService.prepareConnection(for: url)) ?? false
            guard let self, !Task.isCancelled, self.item == item else { return }
            let playerItem = tailnet ? StreamingResourceLoader.makePlayerItem(for: url) : AVPlayerItem(url: url)
            guard let playerItem else {
                self.fail()
                return
            }
            self.start(playerItem)
        }
    }

    public func toggle() {
        guard let player else { return }
        if player.timeControlStatus == .paused {
            pauseMainPlayback()
            player.play()
        } else {
            player.pause()
        }
    }

    /// Applies `outputVolume` again after the volume or ReplayGain changed.
    func applyOutputVolume() {
        player?.volume = outputVolume()
    }

    public func stop() {
        preparation?.cancel()
        preparation = nil
        teardown()
        item = nil
        isPlaying = false
        isLoading = false
        elapsed = 0
        duration = nil
    }

    private func start(_ playerItem: AVPlayerItem) {
        let player = AVPlayer(playerItem: playerItem)
        player.automaticallyWaitsToMinimizeStalling = true
        player.volume = outputVolume()
        self.player = player
        observations = [
            playerItem.observe(\.status) { [weak self] item, _ in
                let failed = item.status == .failed
                let seconds = item.duration.seconds
                Task { @MainActor [weak self] in
                    guard let self, self.player?.currentItem === item else { return }
                    if failed { self.fail() }
                    if seconds.isFinite, seconds > 0 { self.duration = seconds }
                }
            },
            player.observe(\.timeControlStatus) { [weak self] player, _ in
                let status = player.timeControlStatus
                Task { @MainActor [weak self] in
                    guard let self, self.player === player else { return }
                    self.isPlaying = status == .playing
                    self.isLoading = status == .waitingToPlayAtSpecifiedRate
                }
            },
        ]
        let center = NotificationCenter.default
        notifications = [
            center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: playerItem, queue: .main) {
                [weak self] _ in Task { @MainActor [weak self] in self?.stop() }
            },
            center.addObserver(
                forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: playerItem, queue: .main
            ) { [weak self] _ in Task { @MainActor [weak self] in self?.fail() } },
        ]
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            let seconds = time.seconds
            Task { @MainActor [weak self] in
                if seconds.isFinite { self?.elapsed = seconds }
            }
        }
        player.play()
    }

    private func fail() {
        let failed = item
        stop()
        item = failed
        didFail = true
    }

    private func teardown() {
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        observations.forEach { $0.invalidate() }
        observations = []
        notifications.forEach { NotificationCenter.default.removeObserver($0) }
        notifications = []
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }
}
