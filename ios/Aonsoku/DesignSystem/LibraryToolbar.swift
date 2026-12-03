import AonsokuKit
import Perception
import SwiftUI

// MARK: - Toolbar

extension View {
    /// The bar of a library page: a menu with its layout and order, perhaps a
    /// link beside it and, in a wide window, Play and Shuffle for everything
    /// it lists. A phone has those above the list.
    func libraryToolbar<Items: View>(
        playback: LibraryPlayback? = nil,
        link: LibraryLink? = nil,
        isFiltered: Bool = false,
        @ViewBuilder menu: @escaping () -> Items
    ) -> some View {
        modifier(LibraryToolbar(playback: playback, link: link, isFiltered: isFiltered, menu: menu))
    }
}

private struct LibraryToolbar<Items: View>: ViewModifier {
    let playback: LibraryPlayback?
    let link: LibraryLink?
    let isFiltered: Bool
    @ViewBuilder let menu: () -> Items

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(Localizer.self) private var t

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let shownPlayback = sizeClass == .regular ? playback : nil
            content.appPageToolbar {
                if let shownPlayback {
                    ToolbarItem(placement: .appTrailing) {
                        playButton(shownPlayback)
                            .tint(nil)
                    }
                    if #available(iOS 26, macOS 26, *) {
                        ToolbarSpacer(.fixed, placement: .appTrailing)
                    }
                    ToolbarItem(placement: .appTrailing) {
                        shuffleButton(shownPlayback)
                            .tint(nil)
                    }
                    if #available(iOS 26, macOS 26, *) {
                        ToolbarSpacer(.fixed, placement: .appTrailing)
                    }
                }
                if let link {
                    ToolbarItem(placement: .appTrailing) {
                        LibraryLinkButton(link: link)
                            .tint(nil)
                    }
                }
                ToolbarItem(placement: .appTrailing) {
                    LibraryMenu(isFiltered: isFiltered, items: menu)
                        .tint(nil)
                }
            } macItems: {
                HStack(spacing: 8) {
                    if let shownPlayback {
                        playButton(shownPlayback)
                        shuffleButton(shownPlayback)
                    }
                    if let link { LibraryLinkButton(link: link) }
                    LibraryMenu(isFiltered: isFiltered, items: menu)
                }
            }
        }
    }

    private func playButton(_ playback: LibraryPlayback) -> some View {
        LibraryBarButton(
            title: t("options.play"), systemImage: "play.fill",
            isEnabled: playback.isEnabled, action: playback.play
        )
    }

    private func shuffleButton(_ playback: LibraryPlayback) -> some View {
        LibraryBarButton(
            title: t("shortcuts.playback.shuffle"), systemImage: "shuffle",
            isEnabled: playback.isEnabled, action: playback.shuffle
        )
    }
}

/// Another page about what a library page lists.
struct LibraryLink {
    let title: String
    let systemImage: String
    let route: AppRoute
}

private struct LibraryLinkButton: View {
    let link: LibraryLink

    var body: some View {
        WithPerceptionTracking {
            AppNavigationLink(route: link.route) {
                Label(link.title, systemImage: link.systemImage)
            }
            .help(link.title)
        }
    }
}

private struct LibraryBarButton: View {
    let title: String
    let systemImage: String
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        WithPerceptionTracking {
            Button(action: action) {
                Label(title, systemImage: systemImage)
            }
            .disabled(!isEnabled)
            .help(title)
        }
    }
}

private struct LibraryMenu<Items: View>: View {
    let isFiltered: Bool
    @ViewBuilder let items: () -> Items

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Menu {
                WithPerceptionTracking {
                    items()
                }
            } label: {
                label
            }
            .help(t("native.sort.label"))
        }
    }

    @ViewBuilder
    private var label: some View {
        let label = Label(
            t("native.sort.label"),
            systemImage: isFiltered
                ? "line.3.horizontal.decrease.circle.fill"
                : "line.3.horizontal.decrease"
        )
        #if os(macOS)
        // An explicit .primary would keep the glyph dark when the window is
        // inactive, unlike the other toolbar items, so only the filter tints it.
        if isFiltered {
            label.foregroundStyle(.tint)
        } else {
            label
        }
        #else
        label.foregroundStyle(isFiltered ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        #endif
    }
}

// MARK: - Menu

/// Toggles whether a library list is filtered to starred items.
struct FavoritesFilterMenuItem: View {
    @Binding var isOn: Bool

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Toggle(isOn: $isOn) {
                Label(t("album.list.filter.favorites"), systemImage: isOn ? "heart.fill" : "heart")
            }
        }
    }
}

/// An order in a library page's menu. The current one says which way it runs,
/// and choosing it again turns it round.
struct SortMenuItem: View {
    let title: String
    let isSelected: Bool
    /// Which way the order runs, such as "A–Z"; nil for an order with one way.
    var direction: String?
    let choose: () -> Void

    var body: some View {
        WithPerceptionTracking {
            Toggle(isOn: Binding(get: { isSelected }, set: { _ in choose() })) {
                Text(title)
                if isSelected, let direction {
                    Text(direction)
                }
            }
        }
    }
}

/// How a library page shows its items.
enum CollectionLayout: String, CaseIterable, Identifiable {
    case grid
    case list

    var id: String { rawValue }

    var labelKey: String {
        switch self {
        case .grid: "native.library.grid"
        case .list: "generic.viewMode.modes.list"
        }
    }

    var symbol: String {
        switch self {
        case .grid: "square.grid.2x2"
        case .list: "list.bullet"
        }
    }
}

/// Grid or list, at the top of a library page's menu.
struct CollectionLayoutPicker: View {
    @Binding var layout: CollectionLayout

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Picker(t("native.library.layout"), selection: $layout) {
                ForEach(CollectionLayout.allCases) { layout in
                    WithPerceptionTracking {
                        Label(t(layout.labelKey), systemImage: layout.symbol)
                            .tag(layout)
                    }
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
    }
}

// MARK: - Playback

/// Starts everything a library page lists.
struct LibraryPlayback {
    /// False while there is nothing to play.
    let isEnabled: Bool
    let play: () -> Void
    let shuffle: () -> Void
}

/// Equal-width playback actions that scroll with a compact library collection.
struct LibraryPlaybackRow: View {
    let playback: LibraryPlayback

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 10) {
                button(t("options.play"), systemImage: "play.fill", action: playback.play)
                button(t("shortcuts.playback.shuffle"), systemImage: "shuffle", action: playback.shuffle)
            }
            .disabled(!playback.isEnabled)
        }
    }

    private func button(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(.titleAndIcon)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .themeForeground(.primary)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background { Capsule().themeFill(.primary, opacity: 0.14) }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

extension PlayerStore {
    /// The most songs of a list that go into the queue. A library can hold
    /// tens of thousands.
    static let listQueueLimit = 500

    /// Plays a list from the song at `index`. The queue of a long list gets
    /// the songs from there on, and some of those before for Previous.
    func playList(
        _ songs: [Song],
        startingAt index: Int = 0,
        source: QueueSource? = nil,
        sourceName: String? = nil
    ) {
        let start = songs.count > Self.listQueueLimit ? max(0, index - 100) : 0
        let end = min(songs.count, start + Self.listQueueLimit)
        guard start < end else { return }
        play(
            Array(songs[start..<end]),
            startingAt: index - start,
            source: source,
            sourceName: sourceName
        )
    }

    /// Shuffles a list. Of a long one, the queue gets songs from all over it.
    func shuffleList(
        _ songs: [Song],
        source: QueueSource? = nil,
        sourceName: String? = nil
    ) {
        let positions = songs.indices.shuffled().prefix(Self.listQueueLimit).sorted()
        play(
            positions.map { songs[$0] },
            shuffle: true,
            source: source,
            sourceName: sourceName
        )
    }
}
