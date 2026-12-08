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
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .task(id: path) {
                image = nil
                guard let data = await companion.artworkData(path) else { return }
                image = PlatformImage(data: data)
            }
            .accessibilityHidden(true)
        }
    }
}

/// A play/stop button for one preview.
struct CompanionPreviewButton: View {
    let item: CompanionPreviewPlayer.Item
    let path: String?

    @Environment(CompanionStore.self) private var companion
    @Environment(CompanionPreviewPlayer.self) private var preview
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let isCurrent = preview.item?.id == item.id && !preview.didFail
            Button {
                if isCurrent {
                    preview.stop()
                } else if let url = companion.mediaURL(path) {
                    preview.play(item, url: url)
                }
            } label: {
                ZStack {
                    if isCurrent, preview.isLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: isCurrent ? "stop.fill" : "play.fill")
                    }
                }
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(path == nil)
            .accessibilityLabel(isCurrent ? t("companion.preview.close") : t("companion.discover.preview"))
        }
    }
}

/// The preview that is playing, above the page's content, with what it is
/// and a way to stop it. A preview stops when main playback starts again.
struct CompanionPreviewBar: View {
    @Environment(CompanionPreviewPlayer.self) private var preview
    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            if let item = preview.item {
                HStack(spacing: 12) {
                    Button {
                        preview.toggle()
                    } label: {
                        Image(systemName: preview.isPlaying ? "pause.fill" : "play.fill")
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.borderless)
                    .disabled(preview.didFail)
                    .accessibilityLabel(t("companion.preview.label"))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Text(preview.didFail ? t("companion.preview.error") : (item.subtitle ?? t("companion.preview.notice")))
                            .font(.caption)
                            .foregroundStyle(preview.didFail ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if let duration = preview.duration, duration > 0 {
                        Text(Formatters.clock(preview.elapsed))
                            .font(.caption.monospacedDigit())
                            .themeForeground(.mutedForeground)
                    }
                    Button {
                        preview.stop()
                    } label: {
                        Image(systemName: "xmark")
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(t("companion.preview.close"))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .cardSurface()
                .pageMargins()
                .padding(.vertical, 6)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .appOnChange(of: player.isPlaying) { _, isPlaying in
            if isPlaying, !player.target.isRemote { preview.stop() }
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
            if count > 0 {
                Text(count > 99 ? "99+" : String(count))
                    .font((isSmall ? Font.caption2 : .caption).weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, isSmall ? 5 : 7)
                    .padding(.vertical, isSmall ? 1 : 2)
                    .frame(minWidth: isSmall ? 18 : 22)
                    .background(Color.accentColor, in: Capsule())
                    .fixedSize()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(t("companion.plugins.updatesFound", count: count))
            }
        }
    }
}

/// The Companion Server row of the app's settings: it opens Discovery's
/// Settings page, where the server is set up and managed, with how many
/// plugin updates wait.
struct CompanionSettingsRow: View {
    @Environment(CompanionStore.self) private var companion
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Button {
                router.openCompanion(.settings)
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

/// Shown in place of Discovery's Search, Runs and Files while the server is
/// being checked or cannot be reached. Its settings are one page away.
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
                    Button(t("companion.notConfigured.action")) { router.companionPage = .settings }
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
                        Button(t("companion.notConfigured.action")) { router.companionPage = .settings }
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
