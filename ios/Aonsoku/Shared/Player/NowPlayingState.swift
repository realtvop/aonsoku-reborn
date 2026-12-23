import Foundation
import Perception

/// The full player's presentation, shared by the player, the menus and the
/// shell. `Router.isNowPlayingPresented` stays the authority on whether the
/// player is open; this holds which page it shows, whether it has finished
/// opening and where the collapsed player is.
@MainActor
@Perceptible
final class NowPlayingState {
    /// The side page; nil is the cover page. It is the single page
    /// selection, and the cover's place follows from it.
    var panel: NowPlayingPanel?
    /// The open state the player last animated to.
    var isExpanded = false
    /// The player is laid out in two columns.
    var usesWideLayout = false
    /// The player is laid out for a low, wide window.
    var usesLowLayout = false
    /// Where the collapsed player is, once the shell has placed it.
    var dock: PlayerDockLayout?

    /// Asks the queue to go back to what plays next before it shows, so its
    /// first frame is already there.
    @PerceptionIgnored var prepareQueueForPresentation: (() -> Void)?

    init() {}

    /// Lyrics or the queue beside the playback column.
    var isWidePanelOpen: Bool { usesWideLayout && panel != nil }

    var artworkSlot: NowPlayingArtworkSlot {
        .slot(panel: panel, usesWideLayout: usesWideLayout || usesLowLayout)
    }

    /// Shows `panel` (nil for the cover), preparing the queue first.
    func select(_ panel: NowPlayingPanel?) {
        if panel == .queue, self.panel != .queue { prepareQueueForPresentation?() }
        self.panel = panel
    }

    // MARK: Landscape panel

    /// Where the page a landscape player last showed is kept, so the first
    /// opening after launch in landscape shows it again.
    static let landscapePanelKey = "player.landscapePanel"

    @PerceptionIgnored private var hasOpened = false

    /// The first opening in landscape restores the saved page.
    func willOpen(isLandscape: Bool, isRadio: Bool) {
        guard !hasOpened else { return }
        hasOpened = true
        guard isLandscape, !isRadio, panel == nil else { return }
        let stored = UserDefaults.standard.string(forKey: Self.landscapePanelKey) ?? ""
        select(NowPlayingPanel(rawValue: stored))
    }

    /// Saves the page an open landscape player shows.
    func noteLandscapePanel(isLandscape: Bool, isRadio: Bool) {
        guard isLandscape, isExpanded, !isRadio else { return }
        UserDefaults.standard.set(panel?.rawValue ?? "", forKey: Self.landscapePanelKey)
    }
}
