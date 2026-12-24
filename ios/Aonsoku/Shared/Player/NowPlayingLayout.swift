import CoreGraphics

// The full player's layouts, without UIKit or AppKit: which page shows, where
// the one cover goes, and the wide and compact layouts' geometry.

/// The full player's side page. Nil is the cover page.
nonisolated enum NowPlayingPanel: String, Hashable, Sendable {
    case lyrics
    case queue
}

/// Where the player's one cover sits while the full player is open.
nonisolated enum NowPlayingArtworkSlot: Hashable, Sendable {
    /// The compact layout's cover page.
    case cover
    /// The wide layout's playback column, or the low layout's left side, on
    /// every page.
    case wideCover
    /// The compact header beside the metadata, over lyrics.
    case header
    /// The queue's current-song row.
    case queue

    /// The slot for a page in a layout.
    static func slot(panel: NowPlayingPanel?, usesWideLayout: Bool) -> NowPlayingArtworkSlot {
        if usesWideLayout { return .wideCover }
        guard let panel else { return .cover }
        return panel == .queue ? .queue : .header
    }
}

/// The full player's fixed measures.
nonisolated enum NowPlayingMetrics {
    static let grabberHeight: CGFloat = 44
    static let wideFooterHeight: CGFloat = 56
    /// Leading and trailing space of the playback column's title and controls.
    static let playbackInset: CGFloat = 30
    /// Leading and trailing space of the wide queue inside its panel.
    static let widePanelInset: CGFloat = 12
    /// The compact layout is at most this wide on standard screens, centered.
    static let compactMaxWidth: CGFloat = 600
    /// Extra-wide portrait windows (e.g. 13-inch iPads) scale up gently.
    static func compactWidth(for availableWidth: CGFloat) -> CGFloat {
        let cap = availableWidth >= wideMinimumWidth ? min(availableWidth * 0.66, 680) : compactMaxWidth
        return min(availableWidth, cap)
    }
    /// Landscape windows at least this wide take the wide layout.
    static let wideMinimumWidth: CGFloat = 900
    static let headerArtworkSide: CGFloat = 64
    static let coverShadow: CGFloat = 26
    static let headerShadow: CGFloat = 10
    /// The compact transport's size against the iPhone's.
    static let transportScale: CGFloat = 0.85
    /// The vertical padding around the compact transport.
    static let transportPadding: CGFloat = 6

    /// Whether a player of `size` takes the wide layout: a regular-width
    /// landscape window at least 900 points wide.
    static func usesWideLayout(size: CGSize, isRegularWidth: Bool = true) -> Bool {
        isRegularWidth && size.width > size.height && size.width >= wideMinimumWidth
    }

    /// Whether a window of `size` is wide but too low for the other layouts,
    /// as an iPhone on its side or a flat iPad window is: the cover stays on
    /// the left and the pages change beside it. It goes before the wide
    /// layout.
    static func usesLowLayout(size: CGSize) -> Bool {
        size.height < 600 && size.width >= 560 && size.width >= size.height * 1.3
    }
}

/// The low layout: the cover at the window's height on the left, and beside
/// it one column whose title row, controls and pages change. It spans the
/// whole window; only the cover and the column keep clear of the safe area.
nonisolated struct NowPlayingLowLayout: Equatable {
    static let grabberHeight: CGFloat = 24
    static let barButtonSide: CGFloat = 44

    /// The cover on every page, before it shrinks while paused.
    let cover: CGRect
    /// The title row, controls, lyrics and queue, above the page buttons.
    let column: CGRect
    /// The top of the page buttons.
    let barTop: CGFloat

    /// The insets are the safe area's, in the window's coordinates.
    init(size: CGSize, top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat) {
        let margin = max(24, top + 8)
        let side = max(min(size.height - margin * 2, size.width * 0.42), 0)
        cover = CGRect(x: max(24, left + 8), y: (size.height - side) / 2, width: side, height: side)
        barTop = size.height - max(bottom - 6, 10) - Self.barButtonSide
        let leading = cover.maxX + NowPlayingMetrics.playbackInset
        let trailing = size.width - max(NowPlayingMetrics.playbackInset, right + 8)
        let columnTop = top + Self.grabberHeight
        column = CGRect(
            x: leading, y: columnTop, width: max(trailing - leading, 0), height: max(barTop - columnTop, 0)
        )
    }

    /// The cover page's title row and controls between `top` and the page
    /// buttons: the volume rests just above the buttons, and the transport
    /// takes the room between the scrubber and the volume.
    struct Controls: Equatable {
        let titleTop: CGFloat
        let top: CGFloat
        /// Above and below the transport.
        let transportPadding: CGFloat
        /// A window too low for everything goes without the volume.
        let showsVolume: Bool
    }

    /// `playbackHeight` is the scrubber's and the transport's.
    func controls(
        top: CGFloat, titleHeight: CGFloat, playbackHeight: CGFloat, volumeHeight: CGFloat
    ) -> Controls {
        let volumeGap: CGFloat = 8
        let room = barTop - top - titleHeight - playbackHeight
        let showsVolume = room >= volumeHeight + volumeGap
        let slack = max(showsVolume ? room - volumeHeight - volumeGap : room, 0)
        let titleTop = top + slack * 0.28
        let titleGap = min(slack * 0.16, 20)
        return Controls(
            titleTop: titleTop, top: titleTop + titleHeight + titleGap,
            transportPadding: (slack - (titleTop - top) - titleGap) / 2, showsVolume: showsVolume
        )
    }
}

/// The wide layout's columns: the playback column, centered or moved left
/// beside the lyrics or queue panel. Both columns are measured for the split
/// state even while the player is centered.
nonisolated struct NowPlayingColumns: Equatable {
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

    /// The playback column's horizontal offset from its centered place.
    func playbackOffset(isSplit: Bool) -> CGFloat {
        isSplit ? splitPlaybackOffset : 0
    }
}

/// The compact layout's content area between the grabber and the controls:
/// the cover page's cover, the header's cover and metadata over lyrics and
/// the queue, and the panels below. Both metadata places and both cover
/// places stay where they are while their content comes and goes.
nonisolated struct NowPlayingCompactLayout: Equatable {
    struct ControlSpacing: Equatable, Sendable {
        let transportPadding: CGFloat
        let titleGap: CGFloat
        let barTop: CGFloat
        let barBottom: CGFloat

        static let standard = Self(
            transportPadding: NowPlayingMetrics.transportPadding,
            titleGap: 14,
            barTop: 18,
            barBottom: 10
        )

        /// Expands the control gaps on tall regular-width or wide portrait
        /// windows so the footer breathes like Apple Music on iPad instead of
        /// crowding at the bottom beneath empty space.
        static func compact(
            contentSize: CGSize,
            isRegularWidth: Bool,
            coverWidth: CGFloat,
            baseFooterHeight: CGFloat,
            topInset: CGFloat
        ) -> Self {
            guard isRegularWidth || (contentSize.width >= 500 && contentSize.height >= 850),
                  contentSize.height > contentSize.width else {
                return .standard
            }
            let slack = max(contentSize.height - topInset - (coverWidth + 48) - baseFooterHeight, 0)
            guard slack > 16 else { return .standard }
            return Self(
                transportPadding: NowPlayingMetrics.transportPadding + min(slack * 0.16, 26),
                titleGap: 14 + min(slack * 0.08, 14),
                barTop: 18 + min(slack * 0.10, 16),
                barBottom: 10 + min(slack * 0.04, 6)
            )
        }
    }

    /// The cover page's cover, before it shrinks while paused.
    let cover: CGRect
    /// The header's 64-point cover.
    let headerArtwork: CGRect
    /// The header's metadata, beside its cover.
    let headerMetadata: CGRect
    /// The header row's height, at least the cover's.
    let headerHeight: CGFloat
    /// Lyrics and the queue fill the whole area.
    let panels: CGRect

    /// `titleHeight` is the cover page's title row's, which the cover leaves
    /// room for; `headerMetadataHeight` the compact metadata's.
    init(bounds: CGRect, titleHeight: CGFloat, headerMetadataHeight: CGFloat) {
        let inset = NowPlayingMetrics.playbackInset
        let side = NowPlayingMetrics.headerArtworkSide
        headerHeight = max(side, headerMetadataHeight)
        let coverHeight = max(bounds.height - titleHeight - 24, 0)
        let coverSide = max(min(bounds.width - inset * 2, coverHeight), 0)
        cover = CGRect(
            x: bounds.midX - coverSide / 2,
            y: bounds.minY + 12 + (coverHeight - coverSide) / 2,
            width: coverSide, height: coverSide
        )
        headerArtwork = CGRect(
            x: bounds.minX + inset,
            y: bounds.minY + 8 + (headerHeight - side) / 2,
            width: side, height: side
        )
        headerMetadata = CGRect(
            x: bounds.minX + inset + side + 14,
            y: bounds.minY + 8 + (headerHeight - headerMetadataHeight) / 2,
            width: max(bounds.width - (inset + side + 14) - inset, 0),
            height: headerMetadataHeight
        )
        panels = bounds
    }
}

/// The cover's shape at a size: one rule for every cover. A thumbnail is as
/// round as a 48-point row's (5 points); a large cover keeps at least the 6
/// points of a 160-point tile and grows with it.
nonisolated enum PlayerArtworkGeometry {
    static func cornerRadius(side: CGFloat) -> CGFloat {
        min(side * 5 / 48, max(6, side * 6 / 160))
    }

    /// `rect` shrunk about its center while paused.
    static func paused(_ rect: CGRect, isPaused: Bool) -> CGRect {
        guard isPaused else { return rect }
        let scale = PlayerMotion.pausedCoverScale
        return rect.insetBy(dx: rect.width * (1 - scale) / 2, dy: rect.height * (1 - scale) / 2)
    }
}
