import AonsokuCoreGenerated
import AonsokuKit
import Perception
import SwiftUI

// MARK: - Header

/// A section's title, as Home's, with its subtitle under it. With a route,
/// the title and its chevron link to the whole list; only they take the tap.
struct CompanionSectionHeader: View {
    let title: String
    var subtitle: String?
    var route: AppRoute?

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            VStack(alignment: .leading, spacing: 2) {
                Group {
                    if let route {
                        AppNavigationLink(route: route) {
                            TitleDisclosureLabel {
                                heading
                            }
                            .displayFont(.section)
                            .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.touchFeedback)
                        .hoverEffect(.highlight)
                        .appLinkPointer()
                        .help(t("companion.explore.seeAll"))
                        .accessibilityHint(t("companion.explore.seeAll"))
                    } else {
                        heading
                            .displayFont(.section)
                    }
                }
                .accessibilityAddTraits(.isHeader)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .themeForeground(.mutedForeground)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var heading: some View {
        Text(title)
            .foregroundStyle(Color.primary)
            .lineLimit(1)
    }
}

// MARK: - Sections

/// A section of Discovery's landing, a feed or a provider page, by its
/// layout: a shelf of tiles, a grid of tiles, a chart in columns of numbered
/// rows, or rows. Its previews play as one queue, under its title.
struct CompanionSectionView: View {
    let section: CompanionSection
    /// The queue name of its previews; the section's title by default.
    var sourceName: String?
    var showsHeader = true
    /// Links the title to the section's feed, and keeps a list to its first
    /// rows while that link shows the rest.
    var showsMore = true

    /// The rows a list shows when its feed has the rest.
    static let listLimit = 6

    var body: some View {
        WithPerceptionTracking {
            let previews = CompanionPreviewList(
                songs: section.items.compactMap(\.previewSong), sourceName: sourceName ?? section.title
            )
            let more = showsMore ? section.more : nil
            VStack(alignment: .leading, spacing: 12) {
                if showsHeader {
                    CompanionSectionHeader(title: section.title, subtitle: section.subtitle, route: more?.route)
                        .pageMargins()
                }
                switch section.layout {
                case .shelf:
                    CompanionShelf(entries: section.items.entries, previews: previews)
                case .grid:
                    CompanionTileGrid(entries: section.items.entries, previews: previews)
                case .chart:
                    CompanionChart(entries: section.items.entries, previews: previews)
                case .list:
                    let entries = section.items.entries
                    CompanionRowGrid(
                        entries: more == nil ? entries : Array(entries.prefix(Self.listLimit)),
                        previews: previews
                    )
                }
            }
        }
    }
}

/// A snapping row of tiles, Home's width each, with paging buttons on a Mac.
struct CompanionShelf: View {
    let entries: [CompanionEntry]
    let previews: CompanionPreviewList

    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        WithPerceptionTracking {
            Shelf(items: entries, tileWidth: Layout.shelfTileWidth(sizeClass)) { entry in
                WithPerceptionTracking {
                    CompanionTile(result: entry.result, previews: previews)
                }
            }
        }
    }
}

/// Tiles in an adaptive grid with the page margins.
struct CompanionTileGrid: View {
    let entries: [CompanionEntry]
    let previews: CompanionPreviewList
    /// Called as each tile appears, to load more near the end.
    var onAppear: ((CompanionEntry) -> Void)?

    var body: some View {
        WithPerceptionTracking {
            TileGrid {
                ForEach(entries) { entry in
                    WithPerceptionTracking {
                        CompanionTile(result: entry.result, previews: previews)
                            .onAppear { onAppear?(entry) }
                    }
                }
            }
        }
    }
}

/// A chart: columns of four numbered rows that scroll sideways and snap
/// to a column, as an artist's top songs.
struct CompanionChart: View {
    let entries: [CompanionEntry]
    let previews: CompanionPreviewList

    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        WithPerceptionTracking {
            let rows = max(1, min(4, entries.count))
            let isRegular = sizeClass == .regular
            ScrollView(.horizontal) {
                LazyHGrid(
                    rows: Array(repeating: GridItem(.fixed(Self.rowHeight), spacing: 0), count: rows),
                    spacing: Layout.shelfSpacing
                ) {
                    ForEach(entries) { entry in
                        WithPerceptionTracking {
                            CompanionResultRow(
                                result: entry.result, previews: previews, leading: .ranked(entry.index + 1)
                            )
                            .frame(maxHeight: .infinity)
                            .appContainerRelativeFrame(
                                .horizontal,
                                count: isRegular ? 7 : 10,
                                span: isRegular ? 3 : 9,
                                spacing: Layout.shelfSpacing
                            )
                        }
                    }
                }
                .appScrollTargetLayout()
            }
            .appShelfSnapping()
            .scrollIndicators(.hidden)
            .appHorizontalScrollMargins(Layout.margin(sizeClass))
            .appShelfPaging()
        }
    }

    private static var rowHeight: CGFloat {
        AppMetrics.rowArtwork() + 12
    }
}

/// Rows of a list section outside a `List`: one column on a phone, as many
/// as fit in a wider window.
struct CompanionRowGrid: View {
    let entries: [CompanionEntry]
    let previews: CompanionPreviewList
    /// Chart positions before the covers.
    var ranked = false
    var onAppear: ((CompanionEntry) -> Void)?

    var body: some View {
        WithPerceptionTracking {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 320), spacing: 24, alignment: .top)],
                alignment: .leading,
                spacing: 4
            ) {
                ForEach(entries) { entry in
                    WithPerceptionTracking {
                        CompanionResultRow(
                            result: entry.result,
                            previews: previews,
                            leading: ranked ? .ranked(entry.index + 1) : .artwork
                        )
                        .onAppear { onAppear?(entry) }
                    }
                }
            }
            .pageMargins()
        }
    }
}

// MARK: - Stations

/// The providers' stations as a shelf of large cards; a card starts its
/// station, and the one on air shows the equalizer.
struct CompanionStationsSection: View {
    let stations: [CompanionDiscoveryResult]

    @Environment(Localizer.self) private var t
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        WithPerceptionTracking {
            VStack(alignment: .leading, spacing: 12) {
                CompanionSectionHeader(title: t("companion.explore.stations"))
                    .pageMargins()
                Shelf(items: stations.entries, tileWidth: Layout.shelfTileWidth(sizeClass) * 1.6) { entry in
                    WithPerceptionTracking {
                        CompanionStationCard(station: entry.result)
                    }
                }
            }
        }
    }
}

private struct CompanionStationCard: View {
    let station: CompanionDiscoveryResult

    @Environment(CompanionStationStore.self) private var stationStore
    @Environment(PlayerStore.self) private var player
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t
    @State private var isStarting = false

    var body: some View {
        WithPerceptionTracking {
            let isOnAir = stationStore.name == station.title
            Button(action: start) {
                ZStack(alignment: .bottomLeading) {
                    RadioBadge(name: station.title)
                    if let coverId = station.coverId {
                        ArtworkBackdrop(id: coverId, size: .medium)
                    }
                    LinearGradient(
                        colors: [.black.opacity(0), .black.opacity(0.6)],
                        startPoint: .center,
                        endPoint: .bottom
                    )
                    HStack(alignment: .bottom, spacing: 12) {
                        Text(station.title)
                            .font(.headline)
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        glyph(isOnAir: isOnAir)
                    }
                    .padding(12)
                }
                .aspectRatio(16 / 10, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(.primary.opacity(0.08), lineWidth: 0.5)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.pressable)
            .disabled(stationStore.isStarting)
            .accessibilityLabel(station.title)
            .accessibilityAddTraits(isOnAir ? .isSelected : [])
            #if os(macOS)
            .help(station.title)
            #endif
        }
    }

    private func glyph(isOnAir: Bool) -> some View {
        ZStack {
            if isStarting {
                ProgressView()
                    .controlSize(.small)
            } else if isOnAir {
                NowPlayingIndicator(isPlaying: player.isPlaying, size: 16)
            } else {
                Image(systemName: "play.fill")
                    .font(.system(size: 14, weight: .bold))
            }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .frame(width: 36, height: 36)
        .background(.ultraThinMaterial, in: Circle())
    }

    private func start() {
        let ref = CompanionStationRef(externalId: station.externalId, provider: station.provider)
        let name = station.title
        isStarting = true
        Task {
            defer { isStarting = false }
            do {
                try await stationStore.start(ref, name: name)
            } catch CompanionStationStore.StartError.nothingToPlay {
                toasts.show(.key("companion.explore.stationEmpty"))
            } catch {
                let message = (error as? CompanionFailure)?.message(t) ?? error.localizedDescription
                toasts.show(.key("companion.explore.stationFailed", ["message": message]), style: .error)
            }
        }
    }
}

// MARK: - Loading

/// Stands in for shelves or rows while they load, in the theme's colors.
struct CompanionSkeleton: View {
    enum Kind {
        case shelves(Int)
        case rows(Int)
    }

    let kind: Kind

    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        WithPerceptionTracking {
            Group {
                switch kind {
                case let .shelves(count):
                    VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                        ForEach(0..<count, id: \.self) { _ in shelf }
                    }
                case let .rows(count):
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(0..<count, id: \.self) { _ in row }
                    }
                    .pageMargins()
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private var shelf: some View {
        let width = Layout.shelfTileWidth(sizeClass)
        return VStack(alignment: .leading, spacing: 12) {
            block.frame(width: 160, height: 24)
                .pageMargins()
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: Layout.shelfSpacing) {
                    ForEach(0..<5, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 8) {
                            block.frame(height: width)
                            block.frame(height: 14)
                            block.frame(width: width * 0.6, height: 12)
                        }
                        .frame(width: width)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollDisabled(true)
            .appHorizontalScrollMargins(Layout.margin(sizeClass))
        }
    }

    private var row: some View {
        let side = AppMetrics.rowArtwork()
        return HStack(spacing: 12) {
            block.frame(width: side, height: side)
            VStack(alignment: .leading, spacing: 6) {
                block.frame(width: 180, height: 13)
                block.frame(width: 120, height: 11)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: AppMetrics.rowHeight)
        .padding(.vertical, 4)
    }

    private var block: some View {
        ArtworkShape()
            .themeFill(.muted)
    }
}
