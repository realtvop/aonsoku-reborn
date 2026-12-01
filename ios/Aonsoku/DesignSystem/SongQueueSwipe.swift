#if os(iOS)
import AonsokuKit
import Perception
import SwiftUI
import UIKit

extension EnvironmentValues {
    @Entry var supportsSongQueueSwipe = false
}

struct SongQueueSwipe: ViewModifier {
    let song: Song

    @Environment(PadNavigationChromeState.self) private var chrome: PadNavigationChromeState?
    @Environment(\.supportsSongQueueSwipe) private var supportsSongQueueSwipe

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            if #available(iOS 26, *), supportsSongQueueSwipe, let chrome, chrome.hasDockedSidebar {
                content.modifier(DockedSongQueueSwipe(song: song, chrome: chrome))
            } else {
                content.swipeActions(edge: .leading) {
                    EnqueueSwipeActions(songs: [song])
                }
            }
        }
    }
}

@available(iOS 26, *)
private struct DockedSongQueueSwipe: ViewModifier {
    let song: Song
    let chrome: PadNavigationChromeState

    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rowID = UUID()
    @State private var actionsWidth: CGFloat = 0
    @State private var dragDistance: CGFloat?
    @State private var startedOpen = false

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let isOpen = chrome.revealedSongQueueActions == rowID
            let revealWidth = actionsWidth + 8
            let distance = min(max(dragDistance ?? (isOpen ? revealWidth : 0), 0), revealWidth)
            let direction: CGFloat = layoutDirection == .leftToRight ? 1 : -1

            content
                .overlay {
                    if isOpen {
                        Color.clear
                            .contentShape(.rect)
                            .onTapGesture { settle(open: false) }
                            .accessibilityHidden(true)
                    }
                }
                .offset(x: direction * distance)
                .background(alignment: .leading) {
                    HStack(spacing: 10) {
                        EnqueueSwipeActions(songs: [song]) { settle(open: false) }
                    }
                    .buttonStyle(SongQueueActionButtonStyle())
                    .fixedSize(horizontal: true, vertical: false)
                    .onGeometryChange(for: CGFloat.self, of: \.size.width) { actionsWidth = $0 }
                    .mask(alignment: .leading) { Rectangle().frame(width: distance) }
                    .allowsHitTesting(isOpen && dragDistance == nil)
                    .accessibilityHidden(!isOpen)
                }
                .contentShape(.rect)
                .gesture(SongQueuePan(direction: direction, isOpen: isOpen) { pan in
                    let translation = direction * pan.translation(in: pan.view?.window).x
                    switch pan.state {
                    case .began:
                        startedOpen = isOpen
                        if !isOpen { chrome.revealedSongQueueActions = nil }
                        dragDistance = (isOpen ? revealWidth : 0) + translation
                    case .changed:
                        dragDistance = (startedOpen ? revealWidth : 0) + translation
                    case .ended:
                        let velocity = direction * pan.velocity(in: pan.view?.window).x
                        let projectedDistance = (startedOpen ? revealWidth : 0) + translation + velocity * 0.12
                        settle(open: projectedDistance >= revealWidth / 2)
                    case .cancelled, .failed:
                        settle(open: startedOpen)
                    default:
                        break
                    }
                })
                .onDisappear(perform: reset)
                .onChange(of: song.id) { reset() }
        }
    }

    private func settle(open: Bool) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
            if open { chrome.revealedSongQueueActions = rowID }
            else if chrome.revealedSongQueueActions == rowID { chrome.revealedSongQueueActions = nil }
            dragDistance = nil
        }
    }

    private func reset() {
        if chrome.revealedSongQueueActions == rowID { chrome.revealedSongQueueActions = nil }
        dragDistance = nil
    }
}

private struct SongQueueActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.titleAndIcon)
            .font(.footnote)
            .foregroundStyle(Color.white)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(.tint, in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

@available(iOS 26, *)
private struct SongQueuePan: UIGestureRecognizerRepresentable {
    let direction: CGFloat
    let isOpen: Bool
    let handle: (UIPanGestureRecognizer) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        pan.maximumNumberOfTouches = 1
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.direction = direction
        context.coordinator.isOpen = isOpen
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        handle(recognizer)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var direction: CGFloat = 1
        var isOpen = false

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view?.window)
            return abs(velocity.x) > abs(velocity.y) && (isOpen || direction * velocity.x > 0)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            (other.view as? UIScrollView)?.panGestureRecognizer === other
        }
    }
}
#endif
