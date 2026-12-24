import AonsokuKit
import QuartzCore

/// What the players show in the place of the current song's heart. Only a
/// song of the library can be a favorite: a preview of a source's song has
/// Add to Library there, and the heart of the library's own copy once that
/// has arrived.
@MainActor
enum PlayerHeartSlot {
    case favorite(songId: String, isOn: Bool)
    case add(CompanionAddAction, CompanionAddState)

    /// Nil without a song, and for a file of a run or of the music folder.
    init?(_ song: Song?, context: AppContext) {
        guard let song else { return nil }
        var songId = song.id
        if song.isCompanionPreview {
            guard let action = CompanionAddAction.preview(song, context: context) else { return nil }
            guard let copy = context.companion.librarySong(for: action.item) else {
                self = .add(action, action.state)
                return
            }
            songId = copy.id
        }
        self = .favorite(songId: songId, isOn: context.favorites.isFavorite(.song, id: songId))
    }

    var isFavorite: Bool {
        if case let .favorite(_, isOn) = self { return isOn }
        return false
    }

    /// Nil while a ring shows the progress.
    var symbol: String? {
        switch self {
        case let .favorite(_, isOn): isOn ? "heart.fill" : "heart"
        case let .add(_, state):
            switch state {
            case .add: "plus"
            case .working: nil
            case .ready: "checkmark"
            case .attention: "exclamationmark.triangle"
            case .failed: "arrow.clockwise"
            }
        }
    }

    /// Nil for the color of the buttons beside it.
    var tint: PlatformColor? {
        switch self {
        case let .favorite(_, isOn): isOn ? .systemRed : nil
        case let .add(_, state):
            switch state {
            case .add, .working: nil
            case .ready: .systemGreen
            case .attention: .systemOrange
            case .failed: .systemRed
            }
        }
    }

    /// The server cannot add; a press says why.
    var isDimmed: Bool {
        guard case let .add(action, state) = self else { return false }
        return state == .add && !action.companion.canAddToLibrary
    }

    /// The part that is done, 0 while it is not known; nil without a ring.
    var progress: Double? {
        guard case let .add(_, .working(progress)) = self else { return nil }
        return progress ?? 0
    }

    /// Stops adding, which a press offers in a menu; nil when nothing is
    /// under way.
    var stop: (() -> Void)? {
        guard case let .add(action, .working) = self else { return nil }
        return { action.stop() }
    }

    func label(_ t: Localizer) -> String {
        switch self {
        case let .favorite(_, isOn): t(isOn ? "options.unlike" : "options.like")
        case let .add(action, state): action.label(state)
        }
    }

    func press(_ context: AppContext) {
        switch self {
        case let .favorite(songId, _):
            let favorites = context.favorites
            Task { await favorites.toggle(.song, id: songId) }
        case let .add(action, _):
            action.perform()
        }
    }
}

/// The ring of Add to Library in the players; it turns while the progress is
/// not known, so that it looks alive.
final class PlayerProgressRing: CALayer {
    private let track = CAShapeLayer()
    private let arc = CAShapeLayer()

    override init() {
        super.init()
        isHidden = true
        for shape in [track, arc] {
            shape.fillColor = nil
            shape.lineWidth = 2
            shape.lineCap = .round
            addSublayer(shape)
        }
        track.opacity = 0.25
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Nil hides it.
    func show(_ progress: Double?, color: CGColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        isHidden = progress == nil
        track.strokeColor = color
        arc.strokeColor = color
        let known = progress.flatMap { $0 > 0.05 && $0 < 1 ? $0 : nil }
        arc.strokeEnd = known ?? 0.25
        CATransaction.commit()
        guard progress != nil, known == nil else { return arc.removeAnimation(forKey: "turn") }
        guard arc.animation(forKey: "turn") == nil else { return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = 2 * Double.pi
        turn.duration = 1
        turn.repeatCount = .infinity
        turn.isRemovedOnCompletion = false
        arc.add(turn, forKey: "turn")
    }

    /// Places it around `center`.
    func place(at center: CGPoint, diameter: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
        let path = CGMutablePath()
        path.addArc(
            center: CGPoint(x: diameter / 2, y: diameter / 2), radius: diameter / 2 - 1,
            startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: false
        )
        for shape in [track, arc] {
            shape.frame = bounds
            shape.path = path
        }
        CATransaction.commit()
    }
}
