import AonsokuCoreGenerated
import AonsokuKit
import Perception
import SwiftUI

/// Something a sheet shows, for `.sheet(item:)` over a model that is not
/// `Identifiable`.
struct CompanionSheet<Value>: Identifiable {
    let id = UUID()
    let value: Value

    init(_ value: Value) { self.value = value }
}

enum CompanionSymbols {
    static let discovery = "sparkle.magnifyingglass"
}

extension CompanionLoad {
    /// The state `loadStates` shows over a list that is still empty.
    func phase(_ t: Localizer) -> LoadPhase {
        if let failure { return .failed(failure.message(t)) }
        if isLoading || value == nil { return .loading }
        return .loaded
    }
}

extension ToastCenter {
    /// Shows why a Companion call failed, in words a person can act on.
    func show(companion error: Error, _ t: Localizer) {
        let failure = CompanionFailure(error)
        guard !failure.isCancellation else { return }
        show(.text(failure.message(t)), style: .error)
    }
}

extension CompanionRunStatus {
    var titleKey: String { "companion.runs.status.\(rawValue)" }

    var tint: Color {
        switch self {
        case .completed: .green
        case .awaitingReview: .blue
        case .failed: .red
        case .cancelled, .expired: .secondary
        case .queued, .waitingService, .running, .importing: .orange
        }
    }
}

/// A run's status as a small capsule.
struct CompanionRunStatusBadge: View {
    let status: CompanionRunStatus
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Text(t(status.titleKey))
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .foregroundStyle(status.tint)
                .background(status.tint.opacity(0.14), in: Capsule())
                .lineLimit(1)
                .fixedSize()
        }
    }
}

/// Cover art the Companion Server serves, loaded over the app's network
/// route; a symbol while it loads or when there is none.
struct CompanionArtwork: View {
    let path: String?
    var size: CGFloat = 48
    var symbol = "music.note"
    /// Artists are round.
    var isRound = false

    @Environment(CompanionStore.self) private var companion
    @State private var image: PlatformImage?

    var body: some View {
        WithPerceptionTracking {
            ZStack {
                RoundedRectangle(cornerRadius: 6).themeFill(.muted)
                if let image {
                    Image(platformImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: size * 0.38))
                        .themeForeground(.mutedForeground)
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: isRound ? size / 2 : 6))
            .task(id: path) {
                image = nil
                guard let data = await companion.artworkData(path) else { return }
                image = PlatformImage(data: data)
            }
            .accessibilityHidden(true)
        }
    }
}

/// The previews a Companion page lists, which the main player plays as its
/// queue: a search's results, a section's items, a run's staged tracks or a
/// folder's audio files, as `CompanionPreviewSong` songs, or the library's
/// copies of those it has.
struct CompanionPreviewList: Equatable {
    var songs: [Song] = []
    /// The queue's source name: the search, the section, the workflow or the
    /// folder.
    var sourceName: String?

    /// Plays the list from `song`, with the standard replacement
    /// confirmation; on the song already current it pauses or resumes.
    @MainActor
    func play(_ song: Song, with player: PlayerStore) {
        guard let index = songs.firstIndex(where: { $0.id == song.id }) else { return }
        player.playCompanionPreviews(songs, startingAt: index, sourceName: sourceName)
    }
}

/// Plays a preview through the main player, with the standard replacement
/// confirmation: the whole list becomes the queue from this song, and next
/// and previous walk it. The button shows the main player's state; on the
/// song already current it pauses or resumes instead.
struct CompanionPreviewButton: View {
    let song: Song
    let list: CompanionPreviewList

    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let isPlaying = player.currentSong?.id == song.id && player.isPlaying
            Button {
                list.play(song, with: player)
            } label: {
                ZStack {
                    if isPlaying, player.isBuffering {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    }
                }
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(t(isPlaying ? "player.tooltips.pause" : "player.tooltips.play"))
        }
    }
}

/// Marks the cover of a song, album, artist or playlist that is not the
/// library's, on the Companion pages and wherever the player shows a preview:
/// the icon of the source it comes from, in a small circle at the bottom-right
/// corner. While it loads, and for a song without a source or a source
/// without an icon, the Discovery symbol stands in. It scales with the
/// cover, within limits that keep it legible on a queue row and small on the
/// full player, so it looks the same at every size.
struct CompanionPreviewBadge: View {
    let provider: String?

    @Environment(\.themeContext) private var theme
    @Environment(Localizer.self) private var t
    @Environment(CompanionStore.self) private var companion

    init(provider: String?) {
        self.provider = provider
    }

    init(songId: String) {
        self.init(provider: CompanionPreviewSong.provider(of: songId))
    }

    private var label: String {
        guard let provider else { return t("companion.preview.label") }
        let name = companion.capabilities?.providers.first { $0.id == provider }?.rpcName
        return t("companion.preview.from", ["name": name ?? provider])
    }

    var body: some View {
        WithPerceptionTracking {
            ArtworkReader(id: provider.map(CompanionPreviewSong.providerIconId), size: .small) { icon in
                WithPerceptionTracking {
                    GeometryReader { proxy in
                        let side = min(proxy.size.width, proxy.size.height)
                        let diameter = min(max(side * 0.24, 14), 32)
                        circle(icon, diameter: diameter)
                            .shadow(color: .black.opacity(0.3), radius: diameter * 0.12, y: diameter * 0.04)
                            // Clear of the cover's rounded corner at every size.
                            .padding(min(max(side * 0.04, 2), 10))
                            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottomTrailing)
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
        }
    }

    @ViewBuilder
    private func circle(_ icon: PlatformImage?, diameter: CGFloat) -> some View {
        if let icon {
            Image(platformImage: icon)
                .resizable()
                .scaledToFill()
                .frame(width: diameter, height: diameter)
                .background(Color.white)
                .clipShape(Circle())
                .overlay { Circle().strokeBorder(.white.opacity(0.7), lineWidth: 1) }
        } else {
            Image(systemName: CompanionSymbols.discovery)
                .font(.system(size: diameter * 0.52, weight: .semibold))
                .foregroundStyle(theme.palette.primaryForeground)
                .frame(width: diameter, height: diameter)
                .background(theme.palette.primary, in: Circle())
        }
    }
}

/// A count in a capsule, such as the plugin updates that wait. Nothing
/// while it is zero.
struct CompanionCountBadge: View {
    let count: Int
    var isSmall = false

    var body: some View {
        WithPerceptionTracking {
            if count > 0 {
                Text(count > 99 ? "99+" : String(count))
                    .font((isSmall ? Font.caption2 : .caption).weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, isSmall ? 5 : 7)
                    .padding(.vertical, isSmall ? 1 : 2)
                    .frame(minWidth: isSmall ? 18 : 22)
                    .background(Color.accentColor, in: Capsule())
                    .fixedSize()
            }
        }
    }
}

/// How many plugin updates wait, as a count in a capsule. Nothing while
/// there are none.
struct CompanionUpdateBadge: View {
    let count: Int
    var isSmall = false

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            CompanionCountBadge(count: count, isSmall: isSmall)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(t("companion.plugins.updatesFound", count: count))
        }
    }
}

/// The Companion Server row of the app's settings: it opens Discovery's
/// Settings page, where the server is managed, with how many plugin updates
/// wait; without a server, Discovery itself, which is then the form that
/// connects one.
struct CompanionSettingsRow: View {
    @Environment(CompanionStore.self) private var companion
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Button {
                router.openCompanion(companion.isConfigured ? .settings : .discover)
            } label: {
                HStack(spacing: 8) {
                    Label {
                        Text(t("companion.settings.title"))
                            .foregroundStyle(Color.primary)
                    } icon: {
                        SettingsIcon(systemImage: "externaldrive.connected.to.line.below")
                    }
                    Spacer(minLength: 0)
                    CompanionUpdateBadge(count: companion.pluginUpdateCount)
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .themeForeground(.mutedForeground, opacity: 0.7)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .accessibilityHint(t("companion.settings.open"))
        }
    }
}

/// Shown in place of Discovery's browse and search, Runs and Files while the
/// server is being checked or cannot be reached. Its settings are one page
/// away.
struct CompanionUnavailableView: View {
    @Environment(CompanionStore.self) private var companion
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            switch companion.status {
            case .notConfigured:
                EmptyStateView(
                    title: t("companion.notConfigured.title"), systemImage: CompanionSymbols.discovery,
                    description: t("companion.notConfigured.description")
                ) {
                    Button(t("companion.notConfigured.action")) { router.openCompanion(.discover) }
                        .appGlassButtonStyle(prominent: true)
                }
            case .checking:
                LoadingStateView()
            case let .failed(failure):
                EmptyStateView(
                    title: t("companion.settings.failed"), systemImage: "exclamationmark.triangle",
                    description: failure.message(t)
                ) {
                    HStack {
                        Button(t("native.generic.retry")) { Task { await companion.refresh() } }
                            .appGlassButtonStyle(prominent: true)
                        Button(t("companion.notConfigured.action")) { router.openCompanion(.settings) }
                            .appGlassButtonStyle()
                    }
                }
            case .connected:
                EmptyView()
            }
        }
    }
}

extension CompanionTrackMetadata {
    /// "Artist · Album", leaving out what is unknown.
    var subtitle: String? {
        let parts = [artist, album].compactMap { $0?.isEmpty == false ? $0 : nil }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension Int64 {
    /// A file size in the user's units.
    var fileSize: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}

extension String {
    /// A server timestamp as a relative time ("5 minutes ago").
    func companionRelativeTime(_ locale: Locale) -> String? {
        guard let date = CompanionDates.parse(self) else { return nil }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    /// A server timestamp as a date.
    func companionDate(_ locale: Locale) -> String? {
        guard let date = CompanionDates.parse(self) else { return nil }
        return date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(locale))
    }
}
