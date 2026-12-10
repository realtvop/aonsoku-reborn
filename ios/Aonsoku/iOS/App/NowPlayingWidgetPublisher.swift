import AonsokuKit
import AppIntents
import Foundation
import Perception
import SwiftUI
import UIKit
import WidgetKit

/// The app's side of the widget's play/pause button. `ToggleNowPlayingIntent`
/// runs in the app's process; on a cold start it can arrive before the app
/// model exists or before the core has restored the queue, so it waits a
/// little for both.
enum NowPlayingWidgetControl {
    static weak var app: AppModel?

    static func togglePlayback() async {
        var model = app
        for _ in 0..<50 where model == nil {
            try? await Task.sleep(nanoseconds: 100_000_000)
            model = app
        }
        guard let model, model.session.isSignedIn else { return }
        let player = model.player
        for _ in 0..<50 where !player.hasMedia {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        if player.isPlaying {
            player.pause()
            return
        }
        player.resume()
        // Keep the intent running until playback starts, so the system does
        // not suspend a background-launched app before audio begins.
        for _ in 0..<30 where !player.isPlaying {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }
}

/// Writes the song the widget shows into the App Group and reloads the
/// widget whenever the song, play state, account, language or player color
/// settings change. While something plays it also donates the widget's
/// intent so the Smart Stack learns when to bring the widget forward.
@MainActor
final class NowPlayingWidgetPublisher {
    static let shared = NowPlayingWidgetPublisher()

    private weak var app: AppModel?
    private var current: NowPlayingWidgetSnapshot?
    /// The cover whose image and colors are loading or loaded.
    private var coverKey: String?
    private var coverTask: Task<Void, Never>?
    private var coverPalette: ArtworkPalette?
    private var lastDonation: Date?
    private var wasPlaying = false

    func start(app: AppModel) {
        guard self.app == nil else { return }
        self.app = app
        current = NowPlayingWidgetSnapshot.load()
        observe()
    }

    private func observe() {
        guard let app else { return }
        withPerceptionTracking {
            update(app)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
    }

    private func update(_ app: AppModel) {
        let player = app.player
        var next = current ?? .empty
        next.strings = strings(app.localizer)

        if !app.session.isSignedIn {
            coverTask?.cancel()
            coverKey = nil
            coverPalette = nil
            if let url = NowPlayingWidgetShared.artworkURL {
                try? FileManager.default.removeItem(at: url)
            }
            let strings = next.strings
            next = .empty
            next.strings = strings
        } else if let song = player.currentSong {
            next.title = song.title
            next.artist = song.displayArtist ?? song.artist
            next.album = song.album
            next.isPlaying = player.isPlaying
            let coverArtId = song.coverArtId(app.trackCovers.policy)
            let coverChanged = next.artworkKey != coverArtId
            if coverChanged {
                next.artworkKey = coverArtId
                next.hasArtwork = false
            }
            if coverKey != coverArtId {
                loadCover(coverArtId, app: app)
            }
            // After a relaunch the saved color stays until the cover's
            // colors are loaded again.
            if coverChanged || coverPalette != nil || next.background == nil {
                next.background = background(app)
            }
        } else {
            // Radio or nothing loaded: keep the last song, paused.
            next.isPlaying = false
        }

        let isPlaying = next.isPlaying
        if isPlaying && !wasPlaying { donate() }
        wasPlaying = isPlaying
        commit(next)
    }

    private func commit(_ snapshot: NowPlayingWidgetSnapshot) {
        var next = snapshot
        next.updatedAt = current?.updatedAt ?? .distantPast
        guard next != current else { return }
        next.updatedAt = Date()
        current = next
        next.save()
        WidgetCenter.shared.reloadTimelines(ofKind: NowPlayingWidgetShared.kind)
        WidgetCenter.shared.reloadTimelines(ofKind: NowPlayingWidgetShared.legacyKind)
    }

    /// Loads the cover image for the widget and its colors for the
    /// background, then publishes both.
    private func loadCover(_ coverArtId: String?, app: AppModel) {
        coverTask?.cancel()
        coverKey = coverArtId
        coverPalette = nil
        guard let coverArtId, let url = NowPlayingWidgetShared.artworkURL else {
            coverTask = nil
            return
        }
        coverTask = Task { @MainActor [weak self, weak app] in
            guard let app,
                  let image = await app.artwork.image(for: coverArtId, size: .medium),
                  !Task.isCancelled else { return }
            let data = await Task.detached(priority: .utility) {
                image.jpegData(compressionQuality: 0.85)
            }.value
            let palette = await app.artwork.palette(for: coverArtId)
            guard let self, !Task.isCancelled,
                  self.coverKey == coverArtId,
                  var next = self.current,
                  next.artworkKey == coverArtId else { return }
            if let data, (try? data.write(to: url, options: .atomic)) != nil {
                next.hasArtwork = true
            }
            self.coverPalette = palette
            next.background = self.background(app)
            self.commit(next)
        }
    }

    /// The full-screen player's background (`NowPlayingBackgroundView`): the
    /// dark theme's background mixed with the cover's average color at the
    /// user's intensity.
    private func background(_ app: AppModel) -> NowPlayingWidgetColor? {
        let appearance = app.settings.settings.appearance
        let base = appearance.darkTheme.palette.background
        guard let palette = coverPalette,
              let rgb = palette.average ?? palette.colors.first else {
            return components(of: base)
        }
        let intensity = min(max(appearance.nowPlayingColorIntensity, 0), 1)
        return components(of: base.appMix(with: Color(rgb), by: intensity))
    }

    private func components(of color: Color) -> NowPlayingWidgetColor? {
        if #available(iOS 17.0, *) {
            let resolved = color.resolve(in: EnvironmentValues())
            return NowPlayingWidgetColor(
                red: Double(resolved.red),
                green: Double(resolved.green),
                blue: Double(resolved.blue)
            )
        }
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
            return nil
        }
        return NowPlayingWidgetColor(
            red: Double(red), green: Double(green), blue: Double(blue)
        )
    }

    private func donate() {
        guard #available(iOS 17.0, *) else { return }
        let now = Date()
        if let lastDonation, now.timeIntervalSince(lastDonation) < 10 * 60 {
            return
        }
        lastDonation = now
        IntentDonationManager.shared.donate(intent: NowPlayingWidgetIntent())
    }

    private func strings(_ localizer: Localizer) -> NowPlayingWidgetStrings {
        NowPlayingWidgetStrings(
            nowPlaying: localizer.t("native.widget.nowPlaying"),
            recentlyPlayed: localizer.t("native.widget.recentlyPlayed"),
            play: localizer.t("native.widget.play"),
            pause: localizer.t("native.widget.pause"),
            emptyTitle: "Aonsoku",
            emptyMessage: localizer.t("native.widget.emptyMessage"),
            widgetName: localizer.t("native.widget.name"),
            widgetDescription: localizer.t("native.widget.description")
        )
    }
}
