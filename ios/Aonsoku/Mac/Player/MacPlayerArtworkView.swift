import AonsokuKit
import AppKit
import QuartzCore

/// The player's one cover (`PlayerArtworkView` on iOS): the song's, a station's badge,
/// or a note while nothing plays. It is drawn once, above the floating bar
/// and the full player, and moves between their slots; the player places it
/// every frame. A Companion preview carries its badge. In the bar, the
/// pointer over it shows the expansion icon, and it dims and blurs with the
/// song while the progress line is a scrubber. It takes no clicks: they
/// reach the bar or the page beneath.
final class MacPlayerArtworkView: NSView {
    private let context: AppContext
    private let body = CALayer()
    private let clip = CALayer()
    private let image = CALayer()
    private let placeholder = CALayer()
    private let placeholderMask = CALayer()
    private var placeholderSymbolSize = CGSize.zero
    private var radioSymbolSize = CGSize.zero
    private let radio = CAGradientLayer()
    private let radioSymbol = CALayer()
    private let radioMask = CALayer()
    private let badge = CALayer()
    private let badgeSymbol = CALayer()
    private let badgeMask = CALayer()
    /// The source's icon, over the Discovery symbol once it has loaded.
    private let badgeIcon = CALayer()
    private var badgeRequest: ArtworkRequest?
    private var badgeIconId: String?
    private let hoverShade = CALayer()
    private let hoverSymbol = CALayer()
    private let hoverMask = CALayer()
    private var request: ArtworkRequest?
    private var loadedId: String?
    private var content: Content = .placeholder
    private var placement = CGRect.zero
    private var imageSize: CGSize?
    private var hover: PlayerBarHoverTarget = .none

    private enum Content: Equatable {
        /// `previewId` is the song's ID when it is a Companion preview.
        case song(coverId: String?, previewId: String?)
        case radio(name: String)
        case placeholder
    }

    init(context: AppContext) {
        self.context = context
        super.init(frame: .zero)
        wantsLayer = true
        layerUsesCoreImageFilters = true
        layer?.masksToBounds = false
        body.masksToBounds = false
        body.shadowColor = NSColor.black.cgColor
        // The scrubber's blur, always there at 0 rather than added for the
        // hover: adding or removing a filter changes how Core Animation
        // draws the cover, and the cover moved when it did.
        body.filters = [MacBarBlur.filter()]
        layer?.addSublayer(body)
        clip.masksToBounds = true
        clip.cornerCurve = .continuous
        clip.borderWidth = 0.5
        body.addSublayer(clip)
        image.contentsGravity = .resizeAspect
        image.masksToBounds = true
        image.cornerCurve = .continuous
        image.opacity = 0
        placeholder.mask = placeholderMask
        placeholderMask.contentsGravity = .resizeAspect
        radio.startPoint = CGPoint(x: 1, y: 0)
        radio.endPoint = CGPoint(x: 0, y: 1)
        radioSymbol.backgroundColor = NSColor.white.cgColor
        radioSymbol.mask = radioMask
        radioMask.contentsGravity = .resizeAspect
        radio.addSublayer(radioSymbol)
        badge.shadowColor = NSColor.black.cgColor
        badge.shadowOpacity = 0.3
        badge.masksToBounds = false
        badgeSymbol.mask = badgeMask
        badgeMask.contentsGravity = .resizeAspect
        badge.addSublayer(badgeSymbol)
        badgeIcon.backgroundColor = NSColor.white.cgColor
        badgeIcon.contentsGravity = .resizeAspectFill
        badgeIcon.minificationFilter = .trilinear
        badgeIcon.masksToBounds = true
        badgeIcon.borderWidth = 1
        badgeIcon.borderColor = NSColor.white.withAlphaComponent(0.7).cgColor
        badgeIcon.isHidden = true
        badge.addSublayer(badgeIcon)
        hoverShade.backgroundColor = NSColor.black.withAlphaComponent(0.3).cgColor
        hoverShade.opacity = 0
        hoverSymbol.backgroundColor = NSColor.white.cgColor
        hoverSymbol.mask = hoverMask
        hoverMask.contentsGravity = .resizeAspect
        hoverShade.addSublayer(hoverSymbol)
        for sublayer in [placeholder, radio, image, badge, hoverShade] { clip.addSublayer(sublayer) }
        setSymbols()
        applyColors()

        let player = context.player
        let trackCovers = context.trackCovers
        observe { [weak self] in
            let content: Content
            if let song = player.currentSong {
                content = .song(
                    coverId: song.coverArtId(trackCovers.policy),
                    previewId: song.isCompanionPreview ? song.id : nil
                )
            } else if player.isRadio {
                content = .radio(name: player.radio?.current?.name ?? "")
            } else {
                content = .placeholder
            }
            self?.show(content)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { [] }

    // MARK: Placement

    /// Puts the cover at `frame`, in this view's coordinates, with its corner
    /// and shadow, without animation: the player moves it every frame.
    func place(frame: CGRect, cornerRadius: CGFloat, shadowRadius: CGFloat) {
        let frame = CGRect(x: frame.minX, y: frame.minY, width: max(frame.width, 0), height: max(frame.height, 0))
        let sizeChanged = frame.size != placement.size
        placement = frame
        CALayer.performWithoutAnimation {
            body.frame = frame
            body.shadowRadius = max(shadowRadius, 0)
            // None at all without a radius (in the bar): a shadow there is
            // unseen, yet it has Core Animation draw the cover offscreen
            // while the scrubber's hover blurs it, a pixel lower.
            body.shadowOpacity = shadowRadius > 0 ? 0.35 : 0
            let down: CGFloat = body.contentsAreFlipped() ? 1 : -1
            body.shadowOffset = CGSize(width: 0, height: down * max(shadowRadius, 0) / 2)
            body.shadowPath = shadowRadius > 0
                ? CGPath(roundedRect: body.bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
                : nil
            clip.frame = body.bounds
            clip.cornerRadius = max(cornerRadius, 0)
            if sizeChanged { layoutContent() }
            layoutImage()
        }
    }

    /// Whether the cover shows at all: in the bar, or in an open player's slot.
    func setVisible(_ visible: Bool) {
        CALayer.performWithoutAnimation { body.isHidden = !visible }
    }

    /// The pointer over the bar: the expansion icon over the cover, or the
    /// scrubber, which dims and blurs it with the song.
    func setHover(_ target: PlayerBarHoverTarget, animated: Bool) {
        guard target != hover else { return }
        hover = target
        let fade = PlayerBarHoverTarget.timing(animated: animated)
        hoverShade.animate("opacity", to: Float(target == .artwork ? 1 : 0), fade)
        let blurred = target == .scrubber
        body.animate("opacity", to: MacBarBlur.opacity(blurred: blurred), fade)
        body.animate(MacBarBlur.keyPath, to: MacBarBlur.radius(blurred: blurred), fade)
    }

    /// A cover that is not square sits whole in the middle of the clip's fill.
    private func layoutImage() {
        let bounds = clip.bounds
        let frame = ArtworkFit.frame(of: imageSize ?? bounds.size, in: bounds)
        image.frame = frame
        image.cornerRadius = ArtworkFit.cornerRadius(clip.cornerRadius, for: frame)
    }

    private func layoutContent() {
        let bounds = clip.bounds
        let side = min(bounds.width, bounds.height)
        layoutImage()
        placeholder.frame = bounds
        // The symbols at a font size, as SwiftUI draws them; the note comes
        // out as large as the SwiftUI bar's.
        placeholderMask.frame = Self.symbolFrame(placeholderSymbolSize, pointSize: max(side * 0.4, 10), in: bounds)
        radio.frame = bounds
        radioSymbol.frame = bounds
        radioMask.frame = Self.symbolFrame(radioSymbolSize, pointSize: side * 0.32, in: bounds)
        hoverShade.frame = bounds
        hoverSymbol.frame = bounds
        // Rotated: placed by its center rather than its frame.
        hoverMask.bounds = CGRect(x: 0, y: 0, width: side * 0.45, height: side * 0.45)
        hoverMask.position = CGPoint(x: bounds.midX, y: bounds.midY)
        let diameter = min(max(side * 0.24, 14), 32)
        let padding = min(max(side * 0.04, 2), 10)
        badge.frame = CGRect(
            x: bounds.maxX - padding - diameter, y: bounds.maxY - padding - diameter,
            width: diameter, height: diameter
        )
        badge.cornerRadius = diameter / 2
        badge.shadowRadius = diameter * 0.12
        let down: CGFloat = badge.contentsAreFlipped() ? 1 : -1
        badge.shadowOffset = CGSize(width: 0, height: down * diameter * 0.04)
        badgeSymbol.frame = badge.bounds
        badgeMask.frame = Self.centered(diameter * 0.52, in: badge.bounds)
        badgeIcon.frame = badge.bounds
        badgeIcon.cornerRadius = diameter / 2
    }

    /// A square of `side` centered in `bounds`; the symbol in it keeps its
    /// aspect.
    /// Where a symbol mask drawn at `symbolSize` shows at `pointSize`.
    private static func symbolFrame(_ size: CGSize, pointSize: CGFloat, in bounds: CGRect) -> CGRect {
        let scale = pointSize / symbolSize
        let width = size.width * scale
        let height = size.height * scale
        return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }

    private static func centered(_ side: CGFloat, in bounds: CGRect) -> CGRect {
        CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
    }

    // MARK: Content

    private func show(_ content: Content) {
        guard content != self.content || (loadedId == nil && request == nil) else { return }
        self.content = content
        CALayer.performWithoutAnimation {
            placeholder.isHidden = true
            radio.isHidden = true
            badge.isHidden = true
            switch content {
            case let .song(_, previewId):
                placeholder.isHidden = false
                badge.isHidden = previewId == nil
            case let .radio(name):
                radio.isHidden = false
                let hue = GenreTile.hue(for: name)
                radio.colors = [
                    NSColor(hue: hue, saturation: 0.55, brightness: 0.78, alpha: 1).cgColor,
                    NSColor(
                        hue: (hue + 0.06).truncatingRemainder(dividingBy: 1), saturation: 0.7,
                        brightness: 0.48, alpha: 1
                    ).cgColor,
                ]
            case .placeholder:
                placeholder.isHidden = false
            }
        }
        loadBadgeIcon()
        guard case let .song(coverId, _) = content else {
            request?.cancel()
            request = nil
            loadedId = nil
            setImage(nil, animated: false)
            return
        }
        guard coverId != loadedId || request == nil else { return }
        loadedId = coverId
        request?.cancel()
        setImage(nil, animated: false)
        let loader = ArtworkLoader(artwork: context.artwork)
        var isFirst = true
        request = loader.load(id: coverId, size: .large) { [weak self] image in
            self?.setImage(image, animated: !isFirst)
            isFirst = false
        }
    }

    private func loadBadgeIcon() {
        var iconId: String?
        if case let .song(_, previewId) = content {
            iconId = CompanionPreviewSong.provider(of: previewId).map(CompanionPreviewSong.providerIconId)
        }
        guard iconId != badgeIconId else { return }
        badgeIconId = iconId
        badgeRequest?.cancel()
        badgeRequest = ArtworkLoader(artwork: context.artwork).load(id: iconId, size: .small) { [weak self] icon in
            guard let self else { return }
            let scale = window?.backingScaleFactor ?? 2
            CALayer.performWithoutAnimation {
                self.badgeIcon.isHidden = icon == nil
                self.badgeIcon.contents = icon.map {
                    $0.layerContents(forContentsScale: $0.recommendedLayerContentsScale(scale))
                }
            }
        }
    }

    private func setImage(_ platformImage: NSImage?, animated: Bool) {
        let scale = window?.backingScaleFactor ?? 2
        CALayer.performWithoutAnimation {
            if let platformImage {
                image.contents = platformImage.layerContents(forContentsScale: platformImage.recommendedLayerContentsScale(scale))
                image.contentsScale = platformImage.recommendedLayerContentsScale(scale)
            } else {
                image.contents = nil
            }
            imageSize = platformImage?.size
            layoutImage()
            // The note shows while the cover loads or when there is none.
            if case .song = content { placeholder.isHidden = platformImage != nil }
        }
        image.animate("opacity", to: Float(platformImage == nil ? 0 : 1), animated ? .easeOut(0.2) : .none)
    }

    private func setSymbols() {
        let note = Self.symbol("music.note", weight: .medium)
        let radio = Self.symbol("dot.radiowaves.left.and.right", weight: .semibold)
        placeholderMask.contents = note
        radioMask.contents = radio
        placeholderSymbolSize = note?.size ?? CGSize(width: Self.symbolSize, height: Self.symbolSize)
        radioSymbolSize = radio?.size ?? CGSize(width: Self.symbolSize, height: Self.symbolSize)
        // Drawn far smaller than made, thin strokes need the mipmaps.
        for mask in [placeholderMask, radioMask, badgeMask, hoverMask] {
            mask.minificationFilter = .trilinear
        }
        badgeMask.contents = Self.symbol(CompanionSymbols.discovery, weight: .semibold)
        hoverMask.contents = Self.symbol("arrow.up.left.and.arrow.down.right", weight: .semibold)
        // The diagonal arrows turned a quarter, as on iPadOS.
        hoverMask.setAffineTransform(CGAffineTransform(rotationAngle: .pi / 2))
    }

    private static let symbolSize: CGFloat = 128

    /// A symbol drawn large once, as a mask the layers scale.
    private static func symbol(_ name: String, weight: NSFont.Weight) -> NSImage? {
        MacSymbol.image(name, size: symbolSize, weight: weight)
    }

    private func applyColors() {
        CALayer.performWithoutAnimation {
            clip.backgroundColor = resolved(.tertiarySystemFill)
            clip.borderColor = resolved(.labelColor.withAlphaComponent(0.08))
            placeholder.backgroundColor = resolved(.tertiaryLabelColor)
            badge.backgroundColor = resolved(.theme(.primary))
            badgeSymbol.backgroundColor = resolved(.theme(.primaryForeground))
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        loadedId = nil
        request?.cancel()
        request = nil
        let content = content
        self.content = .placeholder
        show(content)
    }
}
