import SwiftUI

nonisolated struct PlayerViewport {
    let size: CGSize
    let insets: EdgeInsets
    var usesWindowGeometry = false

    var contentSize: CGSize {
        CGSize(
            width: max(0, size.width - insets.leading - insets.trailing),
            height: max(0, size.height - insets.top - insets.bottom)
        )
    }
}

/// Both columns are measured for the split state even while the player is centered.
nonisolated struct WideNowPlayingLayout {
    let playbackWidth: CGFloat
    let panelWidth: CGFloat
    let centeredPlaybackLeading: CGFloat
    let panelCenterX: CGFloat
    /// Space between the window's sides and the split columns' outer edges.
    let outerMargin: CGFloat
    private let splitPlaybackOffset: CGFloat

    init(width: CGFloat) {
        let margin: CGFloat = 40
        let gap: CGFloat = 32
        let available = max(0, width - 2 * margin - gap)
        playbackWidth = min(500, available * 0.44)
        panelWidth = min(620, available - playbackWidth)
        centeredPlaybackLeading = (width - playbackWidth) / 2
        panelCenterX = (width + playbackWidth + gap) / 2
        splitPlaybackOffset = -(panelWidth + gap) / 2
        outerMargin = max(0, (width - playbackWidth - gap - panelWidth) / 2)
    }

    func playbackOffset(isSplit: Bool) -> CGFloat {
        isSplit ? splitPlaybackOffset : 0
    }

    static func slideAnimation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .spring(duration: 0.38, bounce: 0)
    }
}

private struct WidePlaybackOffsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

private extension EnvironmentValues {
    var widePlaybackOffset: CGFloat {
        get { self[WidePlaybackOffsetKey.self] }
        set { self[WidePlaybackOffsetKey.self] = newValue }
    }
}

/// Interpolate once at the presentation host so artwork and controls receive
/// the same offset on each render pass.
struct WidePlaybackMotion: AnimatableModifier {
    var offset: CGFloat

    var animatableData: CGFloat {
        get { offset }
        set { offset = newValue }
    }

    func body(content: Content) -> some View {
        content.environment(\.widePlaybackOffset, offset)
    }
}

struct WidePlaybackSlide: ViewModifier {
    var fraction: CGFloat = 1
    @Environment(\.widePlaybackOffset) private var offset

    func body(content: Content) -> some View {
        content.offset(x: offset * fraction)
    }
}
