import Perception
import SwiftUI

/// One line of text that, when it does not fit, scrolls sideways after a
/// pause and starts over, like long titles in Apple Music's Now Playing.
/// The font and color come from the environment.
struct MarqueeText: View {
    let text: String
    /// Space between the end of the text and its repeat.
    var gap: CGFloat = 48
    /// Points per second.
    var speed: CGFloat = 32
    /// Seconds at rest before each pass.
    var pause: Double = 2.5
    /// Whether the system Reduce Motion setting disables scrolling.
    var respectsReduceMotion = true
    /// Inactive carousel pages stay at the beginning until they become current.
    var isActive = true
    /// The Mac text layer renders outside the surrounding foreground style.
    var layerColor: Color = .primary

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var textWidth: CGFloat = 0
    @State private var availableWidth: CGFloat = 0
    #if os(macOS)
    @Environment(\.playerMarqueeVisible) private var isVisible
    #else
    @State private var offset: CGFloat = 0
    #endif

    private let leadFade: CGFloat = 8
    private let trailFade: CGFloat = 20

    var body: some View {
        WithPerceptionTracking {
            let allowsScrolling = !respectsReduceMotion || !reduceMotion
            let scrolls = allowsScrolling
                && availableWidth > 0
                && textWidth > availableWidth + 0.5
            Text(text)
                .lineLimit(1)
                .hidden()
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { availableWidth = $0 }
                .overlay(alignment: .leading) {
                    WithPerceptionTracking {
                        marquee(scrolls: scrolls)
                    }
                }
                .background(alignment: .leading) {
                    WithPerceptionTracking {
                        Text(text)
                            .fixedSize()
                            .hidden()
                            .onGeometryChange(for: CGFloat.self, of: \.size.width) { textWidth = $0 }
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(text)
                #if !os(macOS)
                .task(id: ScrollKey(
                    text: text,
                    scrolls: scrolls,
                    width: textWidth,
                    isActive: isActive
                )) {
                    await run(scrolls: scrolls && isActive)
                }
                #endif
        }
    }

    @ViewBuilder
    private func marquee(scrolls: Bool) -> some View {
        #if os(macOS)
        if scrolls && isActive && isVisible {
            let lead = min(leadFade, availableWidth / 4)
            MacMarqueeLayer(
                text: text, color: layerColor, gap: gap, speed: speed, pause: pause,
                leadingFade: lead, trailingFade: min(trailFade, availableWidth / 4)
            )
            .frame(width: availableWidth + lead)
            .offset(x: -lead)
            .allowsHitTesting(false)
        } else {
            staticText
        }
        #else
        if scrolls {
            let lead = isActive && offset < 0 ? min(leadFade, availableWidth / 4) : 0
            let trail = min(trailFade, availableWidth / 4)
            HStack(spacing: gap) {
                Text(text).fixedSize()
                Text(text).fixedSize()
            }
            .offset(x: (isActive ? offset : 0) + lead)
            .frame(width: availableWidth + lead, alignment: .leading)
            .mask(alignment: .leading) {
                edgeFade(lead: lead, trail: trail)
                    .frame(width: availableWidth + lead)
            }
            .offset(x: -lead)
        } else {
            staticText
        }
        #endif
    }

    private var staticText: some View {
        Text(text)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    #if !os(macOS)
    private func run(scrolls: Bool) async {
        defer { reset() }
        guard !Task.isCancelled else { return }
        reset()
        guard scrolls else { return }
        let distance = textWidth + gap
        let duration = Double(distance / speed)
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(pause))
            guard !Task.isCancelled else { return }
            withAnimation(.linear(duration: duration)) {
                offset = -distance
            }
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            // The repeat now sits where the text started, so the jump back
            // is invisible.
            reset()
        }
    }

    private func reset() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            offset = 0
        }
    }

    /// Permanent leading and trailing edge fades. The leading fade sits in the
    /// overhang region to the left of the original text starting position, so
    /// stationary text is completely unmasked.
    private func edgeFade(lead: CGFloat, trail: CGFloat) -> some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                .frame(width: lead)
            Rectangle()
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: trail)
        }
    }
    #endif
}

#if os(macOS)
extension EnvironmentValues {
    @Entry var playerMarqueeVisible = true
}
#else
private struct ScrollKey: Equatable {
    let text: String
    let scrolls: Bool
    let width: CGFloat
    let isActive: Bool
}
#endif

extension View {
    @ViewBuilder
    func playerMarqueeVisible(_ isVisible: Bool) -> some View {
        #if os(macOS)
        transformEnvironment(\.playerMarqueeVisible) { $0 = $0 && isVisible }
        #else
        self
        #endif
    }
}
