import AonsokuKit
import Perception
import SwiftUI

/// The thin progress line and its expanded, interactive scrubber.
struct MacMiniPlayerProgress: View {
    let isExpanded: Bool
    @Binding var isScrubbing: Bool

    @Environment(PlayerStore.self) private var player
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t
    @GestureState private var dragProgress: Double?
    @State private var pendingSeek: (position: TimeInterval, at: Date)?

    var body: some View {
        let clock = player.clock
        let duration = clock.duration
        let paused = clock.rate == 0 || dragProgress != nil || router.isNowPlayingPresented
        let spaceBelowArtwork = (PadPlayerBarLayout.height - PadPlayerBarLayout.artworkSide) / 2
        let trackAreaHeight = isExpanded ? 24 : spaceBelowArtwork
        TimelineView(.animation(minimumInterval: 0.1, paused: paused)) { _ in
            let position = dragProgress.map { $0 * duration } ?? pendingSeek?.position ?? clock.position()
            let progress = duration > 0 ? min(max(position / duration, 0), 1) : 0
            VStack(spacing: 0) {
                HStack {
                    Text(Formatters.clock(position))
                    Spacer(minLength: 4)
                    Text("−\(Formatters.clock(max(duration - position, 0)))")
                }
                .font(.caption.weight(.medium))
                .monospacedDigit()
                .lineLimit(1)
                .opacity(isExpanded ? 1 : 0)
                .allowsHitTesting(false)

                GeometryReader { proxy in
                    let width = proxy.size.width
                    Capsule()
                        .fill(.primary.opacity(isExpanded ? 0.22 : 0.16))
                        .overlay(alignment: .leading) {
                            Rectangle()
                                .fill(.primary.opacity(isExpanded ? 0.9 : 0.65))
                                .frame(width: width * progress)
                        }
                        .clipShape(.capsule)
                        .frame(height: isExpanded ? 8 : 2)
                        .frame(maxHeight: .infinity)
                        .contentShape(.rect)
                        .gesture(scrubGesture(width: width, duration: duration))
                }
                .frame(height: trackAreaHeight)
                .allowsHitTesting(isExpanded)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(t("player.tooltips.progress"))
            .accessibilityValue("\(Formatters.clock(position)) / \(Formatters.clock(duration))")
            .accessibilityAdjustableAction { direction in
                guard duration > 0 else { return }
                let step: TimeInterval = direction == .increment ? 10 : -10
                seek(to: min(max(position + step, 0), duration))
            }
        }
        .onChange(of: dragProgress != nil) { _, isActive in isScrubbing = isActive }
        .onChange(of: clock) {
            if let pendingSeek, abs(clock.position() - pendingSeek.position) < 1 {
                self.pendingSeek = nil
            }
        }
        .task(id: pendingSeek?.at) {
            guard pendingSeek != nil else { return }
            do {
                try await Task.sleep(for: .seconds(1.5))
                try Task.checkCancellation()
                pendingSeek = nil
            } catch {}
        }
        .onDisappear { isScrubbing = false }
    }

    private func scrubGesture(width: CGFloat, duration: TimeInterval) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($dragProgress) { gesture, progress, _ in
                progress = min(max(gesture.location.x / max(width, 1), 0), 1)
            }
            .onEnded { gesture in
                guard duration > 0 else { return }
                let progress = min(max(gesture.location.x / max(width, 1), 0), 1)
                seek(to: progress * duration)
            }
    }

    private func seek(to position: TimeInterval) {
        pendingSeek = (position, .now)
        player.seek(to: position)
    }
}

// The full player's bars on a Mac, with the look and the rules of the iPad's
// `PlaybackSliders.swift`: they widen under the pointer instead of under a
// finger.

// MARK: - Scrubber

/// The position in the song: a bar to drag, the time played and the time
/// left, and the audio quality between them. Radio shows that it is live.
struct PlaybackScrubber: View {
    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t

    /// 0...1 while dragging.
    @State private var dragProgress: Double?
    /// The position just sought to, shown until playback reports it.
    @State private var pendingSeek: (position: TimeInterval, at: Date)?

    var body: some View {
        WithPerceptionTracking {
            if player.isRadio {
                live
            } else {
                TimelineView(.animation(minimumInterval: 0.1, paused: player.clock.rate == 0 || dragProgress != nil)) { _ in
                    WithPerceptionTracking {
                        scrubber(position: displayedPosition, duration: player.clock.duration)
                    }
                }
            }
        }
    }

    private var displayedPosition: TimeInterval {
        let duration = player.clock.duration
        if let dragProgress {
            return dragProgress * duration
        }
        let position = player.clock.position()
        if let pendingSeek, Date.now.timeIntervalSince(pendingSeek.at) < 1.5,
           abs(position - pendingSeek.position) > 1 {
            return pendingSeek.position
        }
        return position
    }

    private func scrubber(position: TimeInterval, duration: TimeInterval) -> some View {
        VStack(spacing: 0) {
            PlayerCapsuleSlider(value: duration > 0 ? position / duration : 0, showsBuffering: true) { progress in
                dragProgress = progress
            } onEnd: {
                if let dragProgress, duration > 0 {
                    seek(to: dragProgress * duration)
                }
                dragProgress = nil
            }
            ZStack {
                HStack {
                    Text(Formatters.clock(position))
                    Spacer()
                    Text("-\(Formatters.clock(max(duration - position, 0)))")
                }
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.6))
                if let quality = player.currentSong.flatMap({ Formatters.quality(of: $0) }) {
                    Text(quality)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.6))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.white.opacity(0.12), in: .capsule)
                        .lineLimit(1)
                }
            }
            .frame(height: 20)
        }
        .disabled(duration <= 0)
        .playerSliderRegion(.progress)
        .accessibilityElement()
        .accessibilityLabel(t("player.tooltips.progress"))
        .accessibilityValue("\(Formatters.clock(position)) / \(Formatters.clock(duration))")
        .accessibilityAdjustableAction { direction in
            guard duration > 0 else { return }
            let step: TimeInterval = direction == .increment ? 10 : -10
            seek(to: min(max(position + step, 0), duration))
        }
    }

    private func seek(to position: TimeInterval) {
        pendingSeek = (position, .now)
        player.seek(to: position)
    }

    /// Radio has no position: a full bar and the station.
    private var live: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(.white.opacity(0.28))
                .frame(height: PlayerCapsuleSlider.thickness)
                .frame(height: PlayerCapsuleSlider.height)
            HStack(spacing: 6) {
                Circle()
                    .fill(.red)
                    .frame(width: 7, height: 7)
                Text(t("radios.label"))
                    .textCase(.uppercase)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white.opacity(0.6))
            .frame(height: 20)
        }
    }
}

// MARK: - Volume

/// The app's volume, or the controlled device's.
struct VolumeSlider: View {
    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t

    @State private var dragValue: Double?
    @State private var isEditing = false
    @State private var lastSentValue: Double?

    var body: some View {
        WithPerceptionTracking {
            let value = dragValue ?? player.volume
            HStack(spacing: 12) {
                Image(systemName: "speaker.fill")
                PlayerCapsuleSlider(value: value) { newValue in
                    isEditing = true
                    dragValue = newValue
                    // Keep a drag smooth without a remote command for every
                    // movement. A trailing update sends the exact value.
                    if abs(newValue - (lastSentValue ?? player.volume)) >= 0.01 {
                        send(newValue)
                    }
                } onEnd: {
                    isEditing = false
                }
                Image(systemName: "speaker.wave.3.fill")
            }
            .font(.footnote)
            .foregroundStyle(.white.opacity(0.6))
            .playerSliderRegion(.volume)
            .task(id: isEditing ? nil : dragValue) {
                guard !isEditing, let dragValue else { return }
                do {
                    try await Task.sleep(for: .milliseconds(100))
                    if lastSentValue != dragValue {
                        send(dragValue)
                    }
                    // Keep the chosen value through a remote device's delayed
                    // echo, then follow the reported volume again.
                    try await Task.sleep(for: .seconds(1.5))
                    self.dragValue = nil
                    lastSentValue = nil
                } catch {}
            }
            .accessibilityElement()
            .accessibilityLabel(t("native.player.volume"))
            .accessibilityValue(value.formatted(.percent.precision(.fractionLength(0))))
            .accessibilityAdjustableAction { direction in
                let step = direction == .increment ? 0.1 : -0.1
                let nextValue = min(max(value + step, 0), 1)
                dragValue = nextValue
                send(nextValue)
            }
        }
    }

    private func send(_ value: Double) {
        lastSentValue = value
        player.setVolume(value)
    }
}

// MARK: - Bar

/// The bar under both: filled up to `value`, thicker and brighter under the
/// pointer. A click moves it there, a drag follows.
private struct PlayerCapsuleSlider: View {
    static let height: CGFloat = 24
    static let thickness: CGFloat = 7
    private static let enlargedThickness: CGFloat = 11

    /// 0...1.
    let value: Double
    /// Whether the part still to play shows the stripes of buffering.
    let showsBuffering: Bool
    let onChange: (Double) -> Void
    let onEnd: () -> Void

    init(
        value: Double,
        showsBuffering: Bool = false,
        onChange: @escaping (Double) -> Void,
        onEnd: @escaping () -> Void
    ) {
        self.value = min(max(value, 0), 1)
        self.showsBuffering = showsBuffering
        self.onChange = onChange
        self.onEnd = onEnd
    }

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false
    @State private var isDragging = false

    var body: some View {
        WithPerceptionTracking {
            GeometryReader { proxy in
                WithPerceptionTracking {
                    let width = max(proxy.size.width, 1)
                    let isLarge = isEnabled && (isHovered || isDragging)
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(.white.opacity(0.22))
                        if showsBuffering {
                            // Inside the track, so it grows with it.
                            BufferingTrackStripes(progress: value)
                        }
                        Rectangle()
                            .fill(.white.opacity(isLarge ? 1 : 0.8))
                            .frame(width: width * value)
                    }
                    .frame(height: isLarge ? Self.enlargedThickness : Self.thickness)
                    .clipShape(.capsule)
                    .frame(maxHeight: .infinity)
                    .contentShape(.rect)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { gesture in
                                isDragging = true
                                onChange(min(max(gesture.location.x / width, 0), 1))
                            }
                            .onEnded { _ in
                                isDragging = false
                                onEnd()
                            }
                    )
                }
            }
            .frame(height: Self.height)
            .onHover { isHovered = $0 }
            .animation(.smooth(duration: 0.2), value: isHovered)
            .animation(.smooth(duration: 0.2), value: isDragging)
        }
    }
}

// MARK: - AirPlay

/// The system AirPlay and output picker, in the full player's colors.
struct AudioRoutePicker: View {
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            MacRoutePicker(label: t("native.mac.player.airPlay"))
                .help(t("native.mac.player.airPlay"))
        }
    }
}
