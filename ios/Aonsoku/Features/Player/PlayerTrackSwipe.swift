import AonsokuKit
import Perception
import SwiftUI

/// Pages through neighboring songs while the player's cover and controls stay in place.
struct PlayerTrackSwipe: DynamicProperty {
    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t

    @State private var swipeContext: PlayerTrackSwipeContext?
    @State private var swipeOffset: CGFloat = 0
    @State private var titlesWidth: CGFloat = 0
    @State private var armedSwipe: PlayerTrackSwipeDirection?
    @State private var swipeHapticTrigger = 0
    @State private var settleTask: Task<Void, Never>?

    private let trackSpacing: CGFloat = 32

    func attach<Content: View>(to content: Content) -> some View {
        content
            .simultaneousGesture(trackSwipeGesture)
            .haptic(.selection, trigger: swipeHapticTrigger)
            .onDisappear {
                settleTask?.cancel()
                settleTask = nil
                resetSwipe(animated: false)
            }
            .appOnChange(of: player.currentSong?.id) {
                guard settleTask == nil, swipeContext != nil else { return }
                resetSwipe(animated: false)
            }
    }

    func titles<Metadata: View>(
        height: CGFloat,
        leadingOverflow: CGFloat = 0,
        @ViewBuilder metadata: @escaping (PlayerTrackMetadata, Bool) -> Metadata
    ) -> some View {
        let context = swipeContext ?? makeSwipeContext()
        return GeometryReader { proxy in
            WithPerceptionTracking {
                let viewportWidth = max(proxy.size.width, 1)
                let pageStride = viewportWidth + trackSpacing
                ZStack(alignment: .leading) {
                    metadata(context.current, swipeContext == nil)
                        .frame(width: viewportWidth, alignment: .leading)
                        .offset(x: swipeOffset)
                    if let previous = context.previous {
                        metadata(previous.metadata, false)
                            .frame(width: viewportWidth, alignment: .leading)
                            .offset(x: swipeOffset - pageStride)
                            .accessibilityHidden(true)
                    }
                    if let next = context.next {
                        metadata(next.metadata, false)
                            .frame(width: viewportWidth, alignment: .leading)
                            .offset(x: swipeOffset + pageStride)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: height)
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { titlesWidth = $0 }
        .mask(alignment: .trailing) {
            Rectangle()
                .frame(width: titlesWidth + leadingOverflow)
        }
        .layoutPriority(1)
    }

    private func makeSwipeContext() -> PlayerTrackSwipeContext {
        let queue = player.queue
        let currentSubtitle: PlayerTrackMetadata.Subtitle? =
            if case let .remote(_, deviceName) = player.target {
                .device(deviceName)
            } else if let subtitle = NowPlayingText.subtitle(player, t) {
                .text(subtitle)
            } else {
                nil
            }
        let previous = queue.history.last.map(destination)
        let nextEntry = queue.userQueue.first
            ?? queue.upNext.first
            ?? repeatAllEntry(in: queue)
        return PlayerTrackSwipeContext(
            current: PlayerTrackMetadata(
                title: NowPlayingText.title(player, t),
                subtitle: currentSubtitle
            ),
            previous: previous,
            next: nextEntry.map(destination)
        )
    }

    private func destination(_ entry: QueueEntry) -> PlayerTrackSwipeDestination {
        PlayerTrackSwipeDestination(
            entry: entry,
            metadata: PlayerTrackMetadata(
                title: entry.song.title,
                subtitle: .text(NowPlayingText.subtitle(of: entry.song))
            )
        )
    }

    private func repeatAllEntry(in queue: PlayerQueue) -> QueueEntry? {
        guard player.repeatMode == .all, !player.isShuffleActive else { return nil }
        return queue.history.first
    }

    private var trackSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard settleTask == nil,
                      abs(value.translation.width) > abs(value.translation.height)
                else { return }
                let context = swipeContext ?? makeSwipeContext()
                swipeContext = context
                let direction = PlayerTrackSwipeDirection(translation: value.translation.width)
                let width = max(titlesWidth, 1) + trackSpacing
                let limited = min(max(value.translation.width, -width), width)
                swipeOffset = context.destination(in: direction) == nil
                    ? limited * 0.12
                    : limited
                updateSwipeHaptic(
                    direction: direction,
                    translation: value.translation.width,
                    context: context
                )
            }
            .onEnded { value in
                guard settleTask == nil, let context = swipeContext,
                      abs(value.translation.width) > abs(value.translation.height)
                else {
                    resetSwipe(animated: true)
                    return
                }
                let direction = PlayerTrackSwipeDirection(translation: value.translation.width)
                guard let destination = context.destination(in: direction) else {
                    resetSwipe(animated: true)
                    return
                }
                let distance = abs(value.translation.width)
                let projectedDistance = abs(value.predictedEndTranslation.width)
                let commits = distance >= swipeThreshold
                    || (distance >= 12 && projectedDistance >= max(titlesWidth * 0.65, 60))
                guard commits else {
                    resetSwipe(animated: true)
                    return
                }
                if armedSwipe != direction {
                    swipeHapticTrigger += 1
                }
                armedSwipe = nil
                settle(on: destination, direction: direction)
            }
    }

    private var swipeThreshold: CGFloat {
        min(max(titlesWidth * 0.24, 36), 72)
    }

    private func updateSwipeHaptic(
        direction: PlayerTrackSwipeDirection,
        translation: CGFloat,
        context: PlayerTrackSwipeContext
    ) {
        let crossed = abs(translation) >= swipeThreshold
            && context.destination(in: direction) != nil
        guard crossed else {
            armedSwipe = nil
            return
        }
        guard armedSwipe != direction else { return }
        armedSwipe = direction
        swipeHapticTrigger += 1
    }

    private func settle(
        on destination: PlayerTrackSwipeDestination,
        direction: PlayerTrackSwipeDirection
    ) {
        let width = max(titlesWidth, 1) + trackSpacing
        withAnimation(.spring(duration: 0.24, bounce: 0.05)) {
            swipeOffset = direction == .next ? -width : width
        }
        let targetSongID = destination.entry.song.id
        settleTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(0.24))
                if player.currentSong?.id != targetSongID {
                    try await Task.sleep(for: .seconds(0.6))
                }
            } catch {
                return
            }
            resetSwipe(animated: false)
            settleTask = nil
        }
        if direction == .next {
            player.next()
        } else {
            player.play(entry: destination.entry)
        }
    }

    private func resetSwipe(animated: Bool) {
        armedSwipe = nil
        if animated {
            withAnimation(.spring(duration: 0.22, bounce: 0.08)) {
                swipeOffset = 0
            }
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                swipeOffset = 0
            }
        }
        swipeContext = nil
    }
}

private enum PlayerTrackSwipeDirection {
    case previous
    case next

    init(translation: CGFloat) {
        self = translation < 0 ? .next : .previous
    }
}

struct PlayerTrackMetadata {
    enum Subtitle {
        case device(String)
        case text(String)
    }

    let title: String
    let subtitle: Subtitle?
}

private struct PlayerTrackSwipeDestination {
    let entry: QueueEntry
    let metadata: PlayerTrackMetadata
}

private struct PlayerTrackSwipeContext {
    let current: PlayerTrackMetadata
    let previous: PlayerTrackSwipeDestination?
    let next: PlayerTrackSwipeDestination?

    func destination(in direction: PlayerTrackSwipeDirection) -> PlayerTrackSwipeDestination? {
        switch direction {
        case .previous: previous
        case .next: next
        }
    }
}
