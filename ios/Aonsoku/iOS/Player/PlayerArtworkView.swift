import AonsokuKit
import UIKit

/// A cover for the player's UIKit surfaces: the song's image (a note while
/// there is none), a station's colored square, or a note while nothing
/// plays. A Companion preview's cover carries its source's badge. The owner
/// clips it; it draws no corners of its own.
enum PlayerCoverContent: Equatable {
    case empty
    /// `previewId` is the song's ID when it is a Companion preview.
    case song(coverArtId: String?, previewId: String?)
    case radio(name: String)
}

final class PlayerCoverView: UIView {
    var content: PlayerCoverContent = .empty {
        didSet { if content != oldValue { reload() } }
    }

    private let loader: ArtworkLoader
    private let size: ArtworkSize
    private let fill = UIView()
    private let imageView = UIImageView()
    private let placeholder = UIImageView(image: UIImage(systemName: "music.note"))
    private let radioFill = CAGradientLayer()
    private let radioSymbol = UIImageView(image: UIImage(
        systemName: "dot.radiowaves.left.and.right",
        withConfiguration: UIImage.SymbolConfiguration(weight: .semibold)
    ))
    private let badge = CompanionPreviewBadgeView()
    private var request: ArtworkRequest?
    private var badgeRequest: ArtworkRequest?

    init(loader: ArtworkLoader, size: ArtworkSize) {
        self.loader = loader
        self.size = size
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        fill.backgroundColor = .tertiarySystemFill
        addSubview(fill)
        placeholder.tintColor = .tertiaryLabel
        placeholder.contentMode = .scaleAspectFit
        addSubview(placeholder)
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        addSubview(imageView)
        radioFill.startPoint = CGPoint(x: 1, y: 0)
        radioFill.endPoint = CGPoint(x: 0, y: 1)
        radioFill.isHidden = true
        layer.addSublayer(radioFill)
        radioSymbol.tintColor = .white
        radioSymbol.contentMode = .scaleAspectFit
        radioSymbol.isHidden = true
        addSubview(radioSymbol)
        badge.isHidden = true
        addSubview(badge)
        reload()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = bounds
        let side = min(bounds.width, bounds.height)
        fill.frame = bounds
        // A cover that is not square sits whole in the middle of the fill.
        let imageFrame = ArtworkFit.frame(of: imageView.image?.size ?? bounds.size, in: bounds)
        imageView.frame = imageFrame
        let imageCorner = ArtworkFit.cornerRadius(
            PlayerArtworkGeometry.cornerRadius(side: side), for: imageFrame
        )
        imageView.layer.animateMatchingView(imageView.layer, keyPath: "cornerRadius", to: imageCorner)
        imageView.layer.cornerCurve = .continuous
        let symbolSide = max(side * 0.3, 10)
        placeholder.frame = CGRect(
            x: bounds.midX - symbolSide / 2, y: bounds.midY - symbolSide / 2, width: symbolSide, height: symbolSide
        )
        radioFill.animateMatchingView(layer, keyPath: "bounds", to: bounds)
        radioFill.animateMatchingView(
            layer, keyPath: "position", to: CGPoint(x: bounds.midX, y: bounds.midY)
        )
        let radioSide = side * 0.32
        radioSymbol.frame = CGRect(
            x: bounds.midX - radioSide / 2, y: bounds.midY - radioSide / 2, width: radioSide, height: radioSide
        )
        let diameter = min(max(side * 0.24, 14), 32)
        let inset = min(max(side * 0.04, 2), 10)
        badge.frame = CGRect(
            x: bounds.maxX - inset - diameter, y: bounds.maxY - inset - diameter, width: diameter, height: diameter
        )
    }

    private func reload() {
        request?.cancel()
        request = nil
        badgeRequest?.cancel()
        badgeRequest = nil
        switch content {
        case .empty:
            show(image: nil, animated: false)
            setRadio(nil)
            badge.isHidden = true
        case let .radio(name):
            show(image: nil, animated: false)
            setRadio(name)
            badge.isHidden = true
        case let .song(coverArtId, previewId):
            setRadio(nil)
            badge.isHidden = previewId == nil
            badge.icon = nil
            if let provider = CompanionPreviewSong.provider(of: previewId) {
                badgeRequest = loader.load(
                    id: CompanionPreviewSong.providerIconId(provider), size: .small
                ) { [weak self] icon in
                    self?.badge.icon = icon
                }
            }
            var isFirst = true
            request = loader.load(id: coverArtId, size: size) { [weak self] image in
                self?.show(image: image, animated: !isFirst)
                isFirst = false
            }
            isFirst = false
        }
    }

    private func show(image: UIImage?, animated: Bool) {
        if image?.size != imageView.image?.size { setNeedsLayout() }
        let apply = {
            self.imageView.image = image
            self.imageView.alpha = image == nil ? 0 : 1
            self.placeholder.alpha = image == nil ? 1 : 0
        }
        if animated, image != nil {
            imageView.image = image
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: apply)
        } else {
            apply()
        }
    }

    private func setRadio(_ name: String?) {
        radioFill.isHidden = name == nil
        radioSymbol.isHidden = name == nil
        fill.isHidden = name != nil
        if name != nil { placeholder.alpha = 0 }
        guard let name else { return }
        let hue = GenreTile.hue(for: name)
        radioFill.colors = [
            UIColor(hue: hue, saturation: 0.55, brightness: 0.78, alpha: 1).cgColor,
            UIColor(hue: (hue + 0.06).truncatingRemainder(dividingBy: 1), saturation: 0.7, brightness: 0.48, alpha: 1)
                .cgColor,
        ]
    }
}

/// The icon of a preview's source in a circle at its cover's bottom-right
/// corner, or the Discovery symbol on the theme's primary color without one.
/// Its size follows the frame its cover gives it.
final class CompanionPreviewBadgeView: UIView {
    var icon: UIImage? {
        didSet {
            iconView.image = icon
            iconView.isHidden = icon == nil
            symbol.isHidden = icon != nil
        }
    }

    private let iconView = UIImageView()
    private let circle = UIView()
    private let symbol = UIImageView(image: UIImage(
        systemName: CompanionSymbols.discovery,
        withConfiguration: UIImage.SymbolConfiguration(weight: .semibold)
    ))

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        circle.backgroundColor = .theme(.primary)
        circle.layer.shadowColor = UIColor.black.cgColor
        circle.layer.shadowOpacity = 0.3
        addSubview(circle)
        symbol.tintColor = .theme(.primaryForeground)
        symbol.contentMode = .scaleAspectFit
        addSubview(symbol)
        iconView.backgroundColor = .white
        iconView.contentMode = .scaleAspectFill
        iconView.clipsToBounds = true
        iconView.layer.borderWidth = 1
        iconView.layer.borderColor = UIColor.white.withAlphaComponent(0.7).cgColor
        iconView.isHidden = true
        addSubview(iconView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let diameter = min(bounds.width, bounds.height)
        circle.frame = bounds
        circle.layer.cornerRadius = diameter / 2
        circle.layer.shadowRadius = diameter * 0.12
        circle.layer.shadowOffset = CGSize(width: 0, height: diameter * 0.04)
        circle.layer.shadowPath = UIBezierPath(ovalIn: circle.bounds).cgPath
        let side = diameter * 0.52
        symbol.frame = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        iconView.frame = bounds
        iconView.layer.cornerRadius = diameter / 2
    }
}

/// The one current-track image of the player. The presentation container
/// places it on the mini player, the iPad bar, the full player's cover, the
/// lyrics header or the queue's current row, and gives it the corner radius
/// and shadow of that place; it never takes touches. On iPad a pointer
/// hovering the collapsed cover dims it and shows the expansion symbol.
final class PlayerArtworkView: UIView {
    let cover: PlayerCoverView
    private let clip = UIView()
    private let hoverDim = UIView()
    private let hoverSymbol = UIImageView(image: UIImage(
        systemName: "arrow.up.left.and.arrow.down.right",
        withConfiguration: UIImage.SymbolConfiguration(weight: .semibold)
    ))
    private var cornerRadius: CGFloat = 0
    private var shadowRadius: CGFloat = 0

    private(set) var isHovered = false

    init(loader: ArtworkLoader) {
        cover = PlayerCoverView(loader: loader, size: .large)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0
        clip.clipsToBounds = true
        clip.layer.cornerCurve = .continuous
        addSubview(clip)
        clip.addSubview(cover)
        hoverDim.backgroundColor = UIColor.black.withAlphaComponent(0.3)
        hoverDim.alpha = 0
        clip.addSubview(hoverDim)
        hoverSymbol.tintColor = .white
        hoverSymbol.contentMode = .scaleAspectFit
        hoverSymbol.transform = CGAffineTransform(rotationAngle: .pi / 2)
        hoverDim.addSubview(hoverSymbol)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The image's frame, corner radius and shadow, all at once. Uses `bounds`
    /// and `center` so an active scale transform on the artwork never skews its
    /// internal layout.
    func place(_ frame: CGRect, cornerRadius: CGFloat, shadowRadius: CGFloat) {
        let size = CGSize(width: max(frame.width, 0), height: max(frame.height, 0))
        let targetBounds = CGRect(origin: .zero, size: size)
        let targetCenter = CGPoint(x: frame.midX, y: frame.midY)
        if bounds != targetBounds { bounds = targetBounds }
        if center != targetCenter { center = targetCenter }
        let radius = max(cornerRadius, 0)
        let shadow = max(shadowRadius, 0)
        let needsClipLayout = radius != self.cornerRadius || shadow != self.shadowRadius || clip.frame != bounds
        if needsClipLayout {
            self.cornerRadius = radius
            self.shadowRadius = shadow
            layoutClip()
        }
        if UIView.inheritedAnimationDuration > 0 {
            cover.layoutIfNeeded()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutClip()
    }

    private func layoutClip() {
        clip.frame = bounds
        clip.layer.animateMatchingView(layer, keyPath: "cornerRadius", to: cornerRadius)
        let opacity: Float = shadowRadius > 0 ? 0.35 : 0
        let offset = CGSize(width: 0, height: shadowRadius / 2)
        let path: CGPath? = shadowRadius > 0
            ? UIBezierPath(roundedRect: bounds, cornerRadius: cornerRadius).cgPath
            : nil
        layer.animateMatchingView(layer, keyPath: "shadowOpacity", to: opacity)
        layer.animateMatchingView(layer, keyPath: "shadowRadius", to: shadowRadius)
        layer.animateMatchingView(layer, keyPath: "shadowOffset", to: offset)
        layer.animateMatchingView(
            layer, keyPath: "shadowPath", to: path,
            fallbackFrom: UIBezierPath(roundedRect: bounds, cornerRadius: cornerRadius).cgPath
        )
        cover.frame = clip.bounds
        hoverDim.frame = clip.bounds
        let side = bounds.width * 0.45
        hoverSymbol.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        hoverSymbol.center = CGPoint(x: hoverDim.bounds.midX, y: hoverDim.bounds.midY)
    }

    func setHovered(_ hovered: Bool) {
        guard hovered != isHovered else { return }
        isHovered = hovered
        let duration = UIAccessibility.isReduceMotionEnabled ? 0.12 : 0.2
        UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
            self.hoverDim.alpha = hovered ? 1 : 0
        }
    }
}
