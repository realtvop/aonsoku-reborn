import AppIntents
import SwiftUI
import UIKit
import WidgetKit

/// The extension's copy of the play/pause hook. `ToggleNowPlayingIntent` is
/// an audio playback intent, so the system performs it in the app's process
/// and this version is never called.
enum NowPlayingWidgetControl {
    static func togglePlayback() async {}
}

struct NowPlayingEntry: TimelineEntry {
    let date: Date
    let snapshot: NowPlayingWidgetSnapshot
    let artwork: UIImage?
    let relevance: TimelineEntryRelevance?

    /// Shown while the widget gallery or the system lays the widget out.
    static var placeholder: NowPlayingEntry {
        var snapshot = NowPlayingWidgetSnapshot.load() ?? .empty
        snapshot.title = snapshot.title ?? "Aonsoku"
        snapshot.artist = snapshot.artist ?? " "
        return NowPlayingEntry(
            date: Date(), snapshot: snapshot, artwork: nil, relevance: nil
        )
    }
}

enum NowPlayingTimeline {
    /// How long a paused song keeps some relevance in the Smart Stack.
    private static let pausedRelevance: TimeInterval = 15 * 60
    /// How long a playing song stays most relevant without a new reload.
    private static let playingRelevance: TimeInterval = 60 * 60

    static func currentEntry() -> NowPlayingEntry {
        entry(at: Date(), snapshot: loadSnapshot(), relevance: nil)
    }

    /// One entry for now, plus one that drops relevance once a paused song
    /// has been paused long enough. The app reloads the timeline on every
    /// change, so the timeline never asks to be reloaded itself.
    static func timeline() -> Timeline<NowPlayingEntry> {
        let now = Date()
        let snapshot = loadSnapshot()
        guard snapshot.hasSong else {
            let entry = entry(
                at: now, snapshot: snapshot,
                relevance: TimelineEntryRelevance(score: 0)
            )
            return Timeline(entries: [entry], policy: .never)
        }
        if snapshot.isPlaying {
            let entry = entry(
                at: now, snapshot: snapshot,
                relevance: TimelineEntryRelevance(
                    score: 1, duration: playingRelevance
                )
            )
            return Timeline(entries: [entry], policy: .never)
        }
        let fadeAt = snapshot.updatedAt.addingTimeInterval(pausedRelevance)
        guard fadeAt > now else {
            let entry = entry(
                at: now, snapshot: snapshot,
                relevance: TimelineEntryRelevance(score: 0)
            )
            return Timeline(entries: [entry], policy: .never)
        }
        let artwork = loadArtwork(for: snapshot)
        let entries = [
            NowPlayingEntry(
                date: now, snapshot: snapshot, artwork: artwork,
                relevance: TimelineEntryRelevance(
                    score: 0.4, duration: fadeAt.timeIntervalSince(now)
                )
            ),
            NowPlayingEntry(
                date: fadeAt, snapshot: snapshot, artwork: artwork,
                relevance: TimelineEntryRelevance(score: 0)
            ),
        ]
        return Timeline(entries: entries, policy: .never)
    }

    private static func entry(
        at date: Date,
        snapshot: NowPlayingWidgetSnapshot,
        relevance: TimelineEntryRelevance?
    ) -> NowPlayingEntry {
        NowPlayingEntry(
            date: date,
            snapshot: snapshot,
            artwork: loadArtwork(for: snapshot),
            relevance: relevance
        )
    }

    private static func loadSnapshot() -> NowPlayingWidgetSnapshot {
        NowPlayingWidgetSnapshot.load() ?? .empty
    }

    private static func loadArtwork(
        for snapshot: NowPlayingWidgetSnapshot
    ) -> UIImage? {
        guard snapshot.hasSong, snapshot.hasArtwork,
              let url = NowPlayingWidgetShared.artworkURL else { return nil }
        return UIImage(contentsOfFile: url.path)
    }
}

/// iOS 16: the information-only widget.
struct NowPlayingLegacyProvider: TimelineProvider {
    func placeholder(in context: Context) -> NowPlayingEntry { .placeholder }

    func getSnapshot(
        in context: Context,
        completion: @escaping (NowPlayingEntry) -> Void
    ) {
        completion(NowPlayingTimeline.currentEntry())
    }

    func getTimeline(
        in context: Context,
        completion: @escaping (Timeline<NowPlayingEntry>) -> Void
    ) {
        completion(NowPlayingTimeline.timeline())
    }
}

/// iOS 17+: the interactive widget. Its configuration intent is what the app
/// donates, which lets the Smart Stack match those donations to it.
@available(iOS 17.0, *)
struct NowPlayingProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> NowPlayingEntry { .placeholder }

    func snapshot(
        for configuration: NowPlayingWidgetIntent,
        in context: Context
    ) async -> NowPlayingEntry {
        NowPlayingTimeline.currentEntry()
    }

    func timeline(
        for configuration: NowPlayingWidgetIntent,
        in context: Context
    ) async -> Timeline<NowPlayingEntry> {
        NowPlayingTimeline.timeline()
    }
}
