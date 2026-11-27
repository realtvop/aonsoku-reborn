import AVKit
import AonsokuKit
import SliderControl
import Perception
import SwiftUI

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
                    scrubber(position: displayedPosition, duration: player.clock.duration)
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
        let progress = duration > 0 ? min(max(position / duration, 0), 1) : 0
        return SliderControlView(
            value: Binding(
                get: { progress },
                set: { newValue in
                    // The control repeats its final value after editing
                    // ends. Ignore that event so the playback clock resumes.
                    if dragProgress != nil { dragProgress = newValue }
                }
            )
        ) { isEditing in
            if isEditing {
                dragProgress = progress
            } else {
                if let dragProgress, duration > 0 {
                    seek(to: dragProgress * duration)
                }
                dragProgress = nil
            }
        }
        .trackColor(.white.opacity(0.22))
        .progressColor(.white.opacity(0.8), enlarged: .white)
        .progressLabels(
            leading: Formatters.clock(position),
            trailing: "-\(Formatters.clock(max(duration - position, 0)))"
        ) {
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
        VStack(spacing: 6) {
            Capsule()
                .fill(.white.opacity(0.8))
                .frame(height: 7)
                .opacity(0.35)
                .frame(height: 24)
            HStack(spacing: 6) {
                Circle()
                    .fill(.red)
                    .frame(width: 7, height: 7)
                Text(t("radios.label"))
                    .textCase(.uppercase)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white.opacity(0.6))
        }
    }
}

// MARK: - Transport

/// Previous, Play/Pause and Next, as large symbols that light a circle
/// while pressed.
struct TransportControls: View {
    var scale: CGFloat = 1
    var showsModeButtons = false

    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 0) {
                if showsModeButtons { modeButton(.shuffle) }
                Spacer(minLength: 0)
                TransportButton(
                    symbol: "backward.fill",
                    size: 28 * scale,
                    label: t("player.tooltips.previous")
                ) {
                    player.previous()
                }
                Spacer(minLength: 0)
                TransportButton(
                    symbol: player.isPlaying ? "pause.fill" : "play.fill",
                    size: 42 * scale,
                    label: t(player.isPlaying ? "player.tooltips.pause" : "player.tooltips.play")
                ) {
                    player.togglePlayPause()
                }
                .overlay(alignment: .topTrailing) {
                    WithPerceptionTracking {
                        PlayerBufferingIndicator()
                            .offset(x: 6, y: -4)
                    }
                }
                Spacer(minLength: 0)
                TransportButton(
                    symbol: "forward.fill",
                    size: 28 * scale,
                    label: t("player.tooltips.next")
                ) {
                    player.next()
                }
                Spacer(minLength: 0)
                if showsModeButtons { modeButton(.repeat) }
            }
            .disabled(!player.hasMedia)
            .opacity(player.hasMedia ? 1 : 0.4)
        }
    }

    private func modeButton(_ mode: PlaybackModeButton.Mode) -> some View {
        PlaybackModeButton(mode: mode)
            .buttonStyle(TransportButtonStyle())
            .opacity(player.isRadio ? 0.35 : 1)
    }
}

/// Shuffle or Repeat: secondary while off, the primary color with a dot
/// beneath while on, as in the web player.
struct PlaybackModeButton: View {
    enum Mode { case shuffle, `repeat` }

    let mode: Mode
    var width: CGFloat = 44
    var symbolSize: CGFloat = 15
    var dotSize: CGFloat = 4
    var dotOffsetY: CGFloat = -6

    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t
    @Environment(\.themeContext) private var theme
    @State private var feedback = 0

    var body: some View {
        WithPerceptionTracking {
            Button {
                feedback += 1
                switch mode {
                case .shuffle: player.toggleShuffle()
                case .repeat: player.cycleRepeat()
                }
            } label: {
                Image(systemName: symbol)
                    .font(.system(size: symbolSize, weight: .semibold))
                    .foregroundStyle(isOn ? AnyShapeStyle(theme.palette.primary) : AnyShapeStyle(.secondary))
                    .appSymbolTransition()
                    .frame(width: width, height: 44)
                    .overlay(alignment: .bottom) {
                        Circle()
                            .fill(theme.palette.primary)
                            .frame(width: dotSize, height: dotSize)
                            .offset(y: dotOffsetY)
                            .opacity(isOn ? 1 : 0)
                    }
                    .contentShape([.interaction, .hoverEffect], Circle())
            }
            .hoverEffect(.highlight)
            .disabled(player.isRadio)
            .animation(.smooth(duration: 0.2), value: isOn)
            .haptic(.selection, trigger: feedback)
            .accessibilityLabel(t(mode == .shuffle ? "shortcuts.playback.shuffle" : "shortcuts.playback.repeat"))
            .accessibilityHint(t(hintKey))
            .accessibilityAddTraits(isOn ? .isSelected : [])
            .help(t(hintKey))
        }
    }

    private var isOn: Bool {
        switch mode {
        case .shuffle: player.isShuffleActive
        case .repeat: player.repeatMode != .off
        }
    }

    private var symbol: String {
        switch mode {
        case .shuffle: "shuffle"
        case .repeat: player.repeatMode == .one ? "repeat.1" : "repeat"
        }
    }

    private var hintKey: String {
        switch mode {
        case .shuffle:
            player.isShuffleActive ? "player.tooltips.shuffle.disable" : "player.tooltips.shuffle.enable"
        case .repeat:
            switch player.repeatMode {
            case .off: "player.tooltips.repeat.enable"
            case .all: "player.tooltips.repeat.enableOne"
            case .one: "player.tooltips.repeat.disable"
            }
        }
    }
}

private struct TransportButton: View {
    let symbol: String
    let size: CGFloat
    let label: String
    let action: () -> Void

    var body: some View {
        WithPerceptionTracking {
            Button {
                action()
            } label: {
                Image(systemName: symbol)
                    .font(.system(size: size))
                    .appSymbolTransition()
                    .frame(width: max(size * 1.9, 44), height: max(size * 1.9, 44))
                    .contentShape([.interaction, .hoverEffect], Circle())
            }
            .buttonStyle(TransportButtonStyle())
            .hoverEffect(.highlight)
            .accessibilityLabel(label)
        }
    }
}

private struct TransportButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        WithPerceptionTracking {
            configuration.label
                .foregroundStyle(.white)
                .background {
                    WithPerceptionTracking {
                        Circle()
                            .fill(.white.opacity(configuration.isPressed ? 0.16 : 0))
                    }
                }
                .scaleEffect(configuration.isPressed ? 0.86 : 1)
                .animation(.spring(duration: 0.25), value: configuration.isPressed)
        }
    }
}

// MARK: - Volume

/// The output volume, or the controlled device's.
struct VolumeSlider: View {
    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t

    @State private var dragValue: Double?
    @State private var isEditing = false
    @State private var lastSentValue: Double?

    var body: some View {
        WithPerceptionTracking {
            let value = dragValue ?? player.volume
            SliderControlView(
                value: Binding(
                    get: { value },
                    set: { newValue in
                        dragValue = newValue
                        // Keep inertia smooth without a remote command for
                        // every frame. A trailing update sends the exact value.
                        if abs(newValue - (lastSentValue ?? player.volume)) >= 0.01 {
                            sendVolume(newValue)
                        }
                    }
                )
            ) { editing in
                isEditing = editing
                if editing {
                    dragValue = value
                }
            }
            .trackColor(.white.opacity(0.22))
            .progressColor(.white.opacity(0.8), enlarged: .white)
            .volumeIcons()
            .playerSliderRegion(.volume)
            .task(id: isEditing ? nil : dragValue) {
                guard !isEditing, let dragValue else { return }
                do {
                    try await Task.sleep(for: .milliseconds(100))
                    if lastSentValue != dragValue {
                        sendVolume(dragValue)
                    }
                    // Retain the optimistic value through inertia and delayed
                    // system/remote echoes, then resume observing output volume.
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
                sendVolume(nextValue)
            }
        }
    }

    private func sendVolume(_ value: Double) {
        lastSentValue = value
        player.setVolume(value)
    }
}

// MARK: - AirPlay

/// The system AirPlay and Bluetooth route picker.
struct AudioRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = UIColor.white.withAlphaComponent(0.65)
        view.activeTintColor = .white
        view.prioritizesVideoDevices = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

// MARK: - Sleep timer

/// Pauses after a number of minutes or at the end of the song.
struct SleepTimerMenu<Label: View>: View {
    @ViewBuilder let label: Label

    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Menu {
                if player.sleepTimer.isActive {
                    Button(role: .destructive) {
                        player.cancelSleepTimer()
                    } label: {
                        SwiftUI.Label(t("player.sleepTimer.cancel"), systemImage: "xmark.circle")
                    }
                }
                Section(t("player.sleepTimer.title")) {
                    ForEach(SleepTimerState.presetMinutes, id: \.self) { minutes in
                        WithPerceptionTracking {
                            Button(t("player.sleepTimer.minutes", ["count": String(minutes)])) {
                                player.setSleepTimer(minutes: minutes)
                            }
                        }
                    }
                    Button {
                        player.setSleepTimerEndOfTrack()
                    } label: {
                        if player.sleepTimer == .endOfTrack {
                            SwiftUI.Label(t("player.sleepTimer.endOfTrack"), systemImage: "checkmark")
                        } else {
                            Text(t("player.sleepTimer.endOfTrack"))
                        }
                    }
                }
            } label: {
                label
            }
        }
    }
}

/// What the sleep timer will do: the time left, or the end of the song.
struct SleepTimerStatus: View {
    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            switch player.sleepTimer {
            case .off:
                EmptyView()
            case .endOfTrack:
                Text(t("player.sleepTimer.endOfTrack"))
            case let .countdown(endsAt):
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(t(
                        "player.sleepTimer.remaining",
                        ["time": Formatters.clock(max(endsAt.timeIntervalSince(context.date), 0))]
                    ))
                    .monospacedDigit()
                }
            }
        }
    }
}

/// Keep Pause available while showing only sustained local buffering.
struct PlayerBufferingIndicator: View {
    @Environment(PlayerStore.self) private var player
    @State private var isVisible = false

    private var isBuffering: Bool {
        player.remoteNowPlaying == nil && player.isPlaying && player.isBuffering
    }

    var body: some View {
        WithPerceptionTracking {
            ProgressView()
                .controlSize(.mini)
                .tint(.white)
                .opacity(isVisible && isBuffering ? 1 : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .task(id: isBuffering) {
                    isVisible = false
                    guard isBuffering else { return }
                    do {
                        try await Task.sleep(for: .milliseconds(800))
                        try Task.checkCancellation()
                        isVisible = true
                    } catch {
                        // Pausing, finishing the load or changing targets cancels it.
                    }
                }
        }
    }
}
