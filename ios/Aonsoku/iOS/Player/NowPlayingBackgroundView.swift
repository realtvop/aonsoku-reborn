import AonsokuKit
import UIKit

/// The full player's one opaque color (`NowPlayingFill`) for the playing
/// cover. Every page and pinned queue header paints it through a
/// `NowPlayingBackgroundView`; a new cover animates each fill's color,
/// never inserting or removing a layer.
@MainActor
final class NowPlayingFillSource: NSObject {
    private(set) var color: UIColor = .black
    private let context: AppContext
    private let views = NSHashTable<NowPlayingBackgroundView>.weakObjects()
    private var palette: ArtworkPalette?
    private var coverArtId: String?
    private var paletteTask: Task<Void, Never>?

    init(context: AppContext) {
        self.context = context
        super.init()
        color = currentColor()
        observe { [weak self] in self?.followCover() }
        observe { [weak self] in self?.followSettings() }
    }

    func register(_ view: NowPlayingBackgroundView) {
        views.add(view)
        view.setColor(color, animated: false)
    }

    private func followCover() {
        let id = context.player.currentSong?.coverArtId(context.trackCovers.policy)
        guard id != coverArtId else { return }
        coverArtId = id
        paletteTask?.cancel()
        guard let id else {
            setPalette(nil)
            return
        }
        let artwork = context.artwork
        paletteTask = Task { [weak self] in
            let extracted = await artwork.palette(for: id)
            guard !Task.isCancelled, let self, self.coverArtId == id else { return }
            self.setPalette(extracted)
        }
    }

    private func followSettings() {
        let appearance = context.settings.settings.appearance
        _ = (appearance.darkTheme, appearance.nowPlayingColorIntensity)
        update(animated: false)
    }

    private func setPalette(_ palette: ArtworkPalette?) {
        guard palette != self.palette else { return }
        self.palette = palette
        update(animated: true)
    }

    private func currentColor() -> UIColor {
        UIColor(peek { NowPlayingFill.color(palette: palette, appearance: context.settings.settings.appearance) })
    }

    private func update(animated: Bool) {
        let next = currentColor()
        guard next != color else { return }
        color = next
        for view in views.allObjects {
            view.setColor(next, animated: animated)
        }
    }
}

/// One surface painted with the full player's color.
final class NowPlayingBackgroundView: UIView {
    init(fill: NowPlayingFillSource) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        fill.register(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func setColor(_ color: UIColor, animated: Bool) {
        guard animated, window != nil else {
            UIView.performWithoutAnimation { backgroundColor = color }
            return
        }
        UIView.animatePlayer(NowPlayingFill.transition) { self.backgroundColor = color }
    }
}
