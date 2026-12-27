import AonsokuKit
import AVFoundation
import AVKit
import Perception
import UIKit

/// Floating lyrics on iOS: a strip with the line being sung in the system's
/// Picture in Picture window, over other apps too. The window's own controls
/// drive the player: Play/Pause, the skips and the progress bar; its restore
/// button opens Now Playing. The strip is a video of drawn frames
/// (`FloatingLyricsRenderer`) from a layer that lies unseen behind the app.
@MainActor
@Perceptible
final class FloatingLyricsController: NSObject {
    /// iPhone simulators have no Picture in Picture.
    static var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    /// Whether the window shows, or is about to.
    private(set) var isOpen = false

    @PerceptionIgnored private let context: AppContext
    @PerceptionIgnored private let tracker: FloatingLyricsTracker
    @PerceptionIgnored private let renderer = FloatingLyricsRenderer()
    @PerceptionIgnored private var host: FloatingLyricsHostView?
    @PerceptionIgnored private var pictureInPicture: AVPictureInPictureController?
    @PerceptionIgnored private var timebase: CMTimebase?
    @PerceptionIgnored private var startTask: Task<Void, Never>?
    @PerceptionIgnored private var playerObservation: ObservationToken?
    @PerceptionIgnored private var foregroundObserver: NSObjectProtocol?
    /// Core Animation's display links stop in the background; timers run as
    /// long as the app plays.
    @PerceptionIgnored private var frameTimer: Timer?
    @PerceptionIgnored private var transitionStart: TimeInterval?
    @PerceptionIgnored private var isStopping = false
    /// What the window's button asked for, shown until the player follows.
    @PerceptionIgnored private var requestedPlaying: (value: Bool, at: Date)?
    /// What the window was last told about playback.
    @PerceptionIgnored private var reported: (isPlaying: Bool, duration: TimeInterval)?

    private static let frameInterval: TimeInterval = 1 / 30
    private static let idleInterval: TimeInterval = 1
    /// A tenth of a second apart.
    private static let startAttempts = 30

    init(context: AppContext) {
        self.context = context
        tracker = FloatingLyricsTracker(context: context, followsRemotePlayback: false)
        super.init()
        tracker.onTextChange = { [weak self] text in self?.show(text) }
        tracker.onFillChange = { [weak self] _ in self?.drawFrame() }
    }

    func toggle() {
        isOpen ? close() : open()
    }

    // MARK: Opening

    /// Opens the window over the app's active window. It can only start from
    /// a tap, while the app is in front.
    func open() {
        guard !isOpen, peek({ context.player.hasMedia }) else { return }
        guard Self.isSupported, let window = Self.activeWindow else { return fail() }
        isOpen = true
        isStopping = false
        let host = FloatingLyricsHostView()
        // The window grows out of the layer, from the bottom of the screen.
        let size = FloatingLyricsRenderer.size
        let width = min(size.width, window.bounds.width - 32)
        let height = width * size.height / size.width
        host.frame = CGRect(
            x: (window.bounds.width - width) / 2,
            y: window.bounds.height - window.safeAreaInsets.bottom - height - 16,
            width: width, height: height
        )
        host.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin]
        window.insertSubview(host, at: 0)
        self.host = host
        makeTimebase(for: host.displayLayer)

        tracker.isActive = true
        renderer.setContent(tracker.text)
        transitionStart = nil
        playerObservation = ObservationToken.start { [weak self] in self?.followPlayer() }
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.drawFrame() }
        }
        drawFrame()

        let controller = AVPictureInPictureController(contentSource: .init(
            sampleBufferDisplayLayer: host.displayLayer, playbackDelegate: self
        ))
        controller.delegate = self
        pictureInPicture = controller
        startTask = Task { [weak self] in await self?.start() }
    }

    /// Asks for the window until it is on its way. The controller says that
    /// it is possible while the system still connects, drops a start made
    /// then without a word, and reports no change once it is ready, so one
    /// start on that property would be lost. A start too many does nothing.
    private func start() async {
        for _ in 0..<Self.startAttempts {
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled, let pictureInPicture else { return }
            if pictureInPicture.isPictureInPicturePossible { pictureInPicture.startPictureInPicture() }
        }
        guard !Task.isCancelled else { return }
        NativeLogger.shared.debug("Picture in Picture did not start", source: "FloatingLyrics")
        tearDown()
        fail()
    }

    func close() {
        guard let pictureInPicture, pictureInPicture.isPictureInPictureActive else { return tearDown() }
        isStopping = true
        pictureInPicture.stopPictureInPicture()
    }

    private func fail() {
        context.toasts.show(.key("native.floatingLyrics.failed"), style: .error)
    }

    private func tearDown() {
        isOpen = false
        isStopping = false
        tracker.isActive = false
        startTask?.cancel()
        startTask = nil
        playerObservation?.cancel()
        playerObservation = nil
        if let foregroundObserver { NotificationCenter.default.removeObserver(foregroundObserver) }
        foregroundObserver = nil
        frameTimer?.invalidate()
        frameTimer = nil
        pictureInPicture?.delegate = nil
        pictureInPicture = nil
        timebase = nil
        requestedPlaying = nil
        reported = nil
        host?.removeFromSuperview()
        host = nil
    }

    private static var activeWindow: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return (scene?.delegate as? SceneDelegate)?.window
    }

    // MARK: Playback

    private func makeTimebase(for layer: AVSampleBufferDisplayLayer) {
        var timebase: CMTimebase?
        CMTimebaseCreateWithSourceClock(
            allocator: nil, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &timebase
        )
        self.timebase = timebase
        layer.controlTimebase = timebase
        syncTimebase()
    }

    /// The window's progress bar runs on the layer's timebase.
    private func syncTimebase() {
        guard let timebase else { return }
        let clock = peek { context.player.clock }
        let position = clock.position()
        if abs(CMTimebaseGetTime(timebase).seconds - position) > 0.25 {
            setTimebase(to: position)
        }
        if CMTimebaseGetRate(timebase) != clock.rate {
            CMTimebaseSetRate(timebase, rate: clock.rate)
        }
    }

    private func setTimebase(to position: TimeInterval) {
        guard let timebase else { return }
        CMTimebaseSetTime(timebase, time: CMTime(seconds: position, preferredTimescale: 600))
    }

    private func followPlayer() {
        let player = context.player
        let hasMedia = player.hasMedia
        let isPlaying = player.isPlaying
        let duration = player.clock.duration
        guard hasMedia else {
            // Signing out or clearing the queue leaves nothing to show.
            DispatchQueue.main.async { [weak self] in self?.close() }
            return
        }
        if requestedPlaying?.value == isPlaying { requestedPlaying = nil }
        syncTimebase()
        if reported?.isPlaying != isPlaying || reported?.duration != duration {
            reported = (isPlaying, duration)
            pictureInPicture?.invalidatePlaybackState()
        }
        drawFrame()
    }

    // MARK: Frames

    private func show(_ text: FloatingLyricsText) {
        renderer.setContent(text)
        transitionStart = ProcessInfo.processInfo.systemUptime
        drawFrame()
    }

    /// Draws the strip as it is now and plans the next frame: at once while
    /// something moves, now and then while the song plays, and none while it
    /// is paused.
    private func drawFrame() {
        frameTimer?.invalidate()
        frameTimer = nil
        guard let layer = host?.displayLayer else { return }
        let clock = peek { context.player.clock }
        let position = clock.position()
        var transition = 1.0
        if let transitionStart {
            let elapsed = ProcessInfo.processInfo.systemUptime - transitionStart
            transition = min(elapsed / FloatingLyricsRenderer.transitionDuration, 1)
            if transition >= 1 { self.transitionStart = nil }
        }
        if layer.status == .failed || layer.requiresFlushToResumeDecoding { layer.flush() }
        if let frame = renderer.frame(
            position: position, transition: transition, fill: UIColor(tracker.fill),
            reduceMotion: UIAccessibility.isReduceMotionEnabled
        ) {
            layer.enqueue(frame)
        }
        let isMoving = transition < 1 || (clock.rate > 0 && renderer.slides(at: position))
        guard isMoving || clock.rate > 0 else { return }
        let timer = Timer(
            timeInterval: isMoving ? Self.frameInterval : Self.idleInterval, repeats: false
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.drawFrame() }
        }
        RunLoop.main.add(timer, forMode: .common)
        frameTimer = timer
    }
}

// MARK: - Window

extension FloatingLyricsController: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        startTask?.cancel()
        startTask = nil
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        drawFrame()
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error
    ) {
        NativeLogger.shared.debug("Picture in Picture failed: \(error.localizedDescription)", source: "FloatingLyrics")
        tearDown()
        fail()
    }

    func pictureInPictureControllerWillStopPictureInPicture(_ controller: AVPictureInPictureController) {
        isStopping = true
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        tearDown()
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        if peek({ context.player.hasMedia }) { context.router.presentNowPlaying() }
        completionHandler(true)
    }
}

// MARK: - Controls

extension FloatingLyricsController: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        requestedPlaying = (playing, .now)
        guard !playing else { return context.player.resume() }
        // A video pauses as its window closes, but closing the lyrics must
        // not stop the song: wait to see whether the window is closing.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, self.isOpen, !self.isStopping, self.requestedPlaying?.value == false else { return }
            self.context.player.pause()
        }
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        let duration = peek { context.player.clock.duration }
        // Radio is live.
        guard duration > 0 else { return CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity) }
        return CMTimeRange(start: .zero, duration: CMTime(seconds: duration, preferredTimescale: 600))
    }

    func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        if let requestedPlaying, -requestedPlaying.at.timeIntervalSinceNow < 2 { return !requestedPlaying.value }
        return !peek { context.player.isPlaying }
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {
        drawFrame()
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        let player = context.player
        let clock = peek { player.clock }
        if clock.duration > 0, skipInterval.seconds.isFinite {
            let target = min(max(clock.position() + skipInterval.seconds, 0), clock.duration)
            player.seek(to: target)
            setTimebase(to: target)
        }
        completionHandler()
    }
}

/// Shows the strip's frames for Picture in Picture to take.
private final class FloatingLyricsHostView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }

    var displayLayer: AVSampleBufferDisplayLayer {
        // swiftlint:disable:next force_cast
        layer as! AVSampleBufferDisplayLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        displayLayer.videoGravity = .resizeAspect
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}
