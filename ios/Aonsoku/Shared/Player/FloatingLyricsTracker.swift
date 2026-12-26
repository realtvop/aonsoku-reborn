import AonsokuKit
import Foundation

/// What a floating lyrics window says now: the line being sung over the
/// song and its artist, or the song over its artist while there is no line,
/// as in the web's mini player.
nonisolated struct FloatingLyricsText: Equatable, Sendable {
    /// The line, or the song's title.
    var primary: String
    /// The song and its artist under a line, the artist under the title.
    var caption: String
    /// The line's translation, when lyrics show translations.
    var translation: String?
    /// The line after this one.
    var next: String?
    /// The line's time in the song; nil while the title shows.
    var span: ClosedRange<TimeInterval>?

    var isLyric: Bool { span != nil }

    static let empty = FloatingLyricsText(primary: "", caption: "")
}

/// Follows the playing song for a floating lyrics window, which shows while
/// the player may be closed: it loads the song's lyrics, finds the line at
/// the playback position and the player's fill color, and reports changes.
/// Between lines it waits on one timer rather than drawing frames.
@MainActor
final class FloatingLyricsTracker {
    private(set) var text = FloatingLyricsText.empty
    /// The full player's background for the playing cover.
    private(set) var fill: RGBColor

    var onTextChange: ((FloatingLyricsText) -> Void)?
    var onFillChange: ((RGBColor) -> Void)?

    private let context: AppContext
    /// Whether another device's playback shows its lines too. An iPhone in
    /// the background is suspended while it only controls another device, and
    /// a line would stand still there.
    private let followsRemotePlayback: Bool
    private var tokens: Set<ObservationToken> = []
    private var timer: Timer?
    private var lyricsTask: Task<Void, Never>?
    /// The song asked for: `.some(nil)` when nothing plays.
    private var requestedSong: String??
    private var palette: ArtworkPalette?
    private var paletteTask: Task<Void, Never>?
    private var coverArtId: String?

    init(context: AppContext, followsRemotePlayback: Bool) {
        self.context = context
        self.followsRemotePlayback = followsRemotePlayback
        fill = peek { NowPlayingFill.color(palette: nil, appearance: context.settings.settings.appearance) }
    }

    deinit {
        MainActor.assumeIsolated {
            timer?.invalidate()
            lyricsTask?.cancel()
            paletteTask?.cancel()
        }
    }

    /// Whether the window shows; nothing runs otherwise.
    var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            isActive ? start() : stop()
        }
    }

    private func start() {
        observe { [weak self] in self?.followSong() }.store(in: &tokens)
        observe { [weak self] in self?.followText() }.store(in: &tokens)
        observe { [weak self] in self?.followCover() }.store(in: &tokens)
        observe { [weak self] in self?.followAppearance() }.store(in: &tokens)
    }

    private func stop() {
        tokens.forEach { $0.cancel() }
        tokens.removeAll()
        timer?.invalidate()
        timer = nil
        lyricsTask?.cancel()
        requestedSong = nil
        paletteTask?.cancel()
        coverArtId = nil
    }

    // MARK: Lyrics

    private func followSong() {
        let song = context.player.currentSong
        guard requestedSong != .some(song?.id) else { return }
        requestedSong = .some(song?.id)
        lyricsTask?.cancel()
        let lyrics = context.lyrics
        lyricsTask = Task { await lyrics.load(for: song) }
    }

    /// Reads all the line depends on, then waits for the next one.
    private func followText() {
        let player = context.player
        let clock = player.clock
        let position = clock.position()
        let (next, change) = currentText(at: position)
        timer?.invalidate()
        timer = nil
        if clock.rate > 0, let change {
            // A moment past the change, so that the line has begun.
            let delay = max((change - position) / clock.rate, 0) + 0.01
            let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { peek { self?.followText() } }
            }
            // Also while a menu or a drag tracks the mouse.
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        guard next != text else { return }
        text = next
        onTextChange?(next)
    }

    /// The text at `position` and when it changes next, in song time.
    private func currentText(at position: TimeInterval) -> (FloatingLyricsText, TimeInterval?) {
        let player = context.player
        let t = context.t
        let lyrics = context.lyrics
        let showsTranslation = context.settings.settings.lyrics.showTranslation
        let title = PlayerTitles.title(player, t)
        guard let song = player.currentSong else {
            return (FloatingLyricsText(primary: title, caption: PlayerTitles.subtitle(player, t) ?? ""), nil)
        }
        let heading = FloatingLyricsText(primary: title, caption: song.artistLine)
        guard followsRemotePlayback || !player.target.isRemote,
              lyrics.songId == song.id, let shown = lyrics.state.lyrics, shown.isSynced else { return (heading, nil) }
        let offset = lyrics.selection.offset
        let index = shown.lineIndex(at: position + offset)
        let following = index.map { $0 + 1 } ?? 0
        let change = shown.lines.indices.contains(following) ? shown.lines[following].start - offset : nil
        // An empty line marks an instrumental passage.
        guard let index, let words = Self.words(shown.lines[index].text) else { return (heading, change) }
        let line = shown.lines[index]
        let start = line.start - offset
        return (FloatingLyricsText(
            primary: words,
            caption: [title, song.artistLine].filter { !$0.isEmpty }.joined(separator: " · "),
            translation: showsTranslation ? line.translation.flatMap(Self.words) : nil,
            next: change.flatMap { _ in Self.words(shown.lines[following].text) },
            span: start...max(change ?? line.end - offset, start)
        ), change)
    }

    /// `text` on one line; nil when there is nothing in it.
    private static func words(_ text: String) -> String? {
        let words = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return words.isEmpty ? nil : words
    }

    // MARK: Color

    private func followCover() {
        let id = context.player.currentSong?.coverArtId(context.trackCovers.policy)
        guard id != coverArtId else { return }
        coverArtId = id
        paletteTask?.cancel()
        guard let id else {
            palette = nil
            return updateFill()
        }
        let artwork = context.artwork
        paletteTask = Task { [weak self] in
            let palette = await artwork.palette(for: id)
            guard !Task.isCancelled, let self else { return }
            self.palette = palette
            self.updateFill()
        }
    }

    private func followAppearance() {
        _ = context.settings.settings.appearance
        updateFill()
    }

    private func updateFill() {
        let next = peek { NowPlayingFill.color(palette: palette, appearance: context.settings.settings.appearance) }
        guard next != fill else { return }
        fill = next
        onFillChange?(next)
    }
}
