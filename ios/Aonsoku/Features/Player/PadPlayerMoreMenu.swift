#if os(iOS)
import AonsokuKit
import Perception
import SwiftUI

nonisolated enum PadPlayerMoreAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

/// Presented in the viewport above the bar, outside the player's surface mask.
struct PadPlayerMoreMenu: View {
    let viewportWidth: CGFloat
    let barTop: CGFloat
    let buttonCenterX: CGFloat
    let insets: EdgeInsets
    let dismiss: () -> Void

    @Environment(PlayerStore.self) private var player
    @Environment(Router.self) private var router
    @Environment(FavoritesStore.self) private var favorites
    @Environment(DownloadsStore.self) private var downloads
    @Environment(Localizer.self) private var t
    @Environment(\.layoutDirection) private var layoutDirection
    @AccessibilityFocusState private var isMenuFocused: Bool
    @State private var showsSleepTimer = false

    var body: some View {
        let leftInset = layoutDirection == .leftToRight ? insets.leading : insets.trailing
        let rightInset = layoutDirection == .leftToRight ? insets.trailing : insets.leading
        let left = leftInset + 8
        let right = viewportWidth - rightInset - 8
        let top = insets.top + 8
        let bottom = barTop - 8
        let width = min(272, right - left)
        let height = bottom - top

        ZStack {
            Button(action: dismiss) {
                Color.clear.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityHidden(true)

            if width > 0, height > 0 {
                let centerX = min(max(buttonCenterX, left + width / 2), right - width / 2)
                ViewThatFits(in: .vertical) {
                    items.fixedSize(horizontal: false, vertical: true)
                    ScrollView { items }
                }
                .id(showsSleepTimer)
                .frame(width: width)
                .appGlass(in: RoundedRectangle(cornerRadius: 22))
                .background {
                    Color.clear.contentShape(Rectangle()).onTapGesture {}
                }
                .accessibilityElement(children: .contain)
                .accessibilityFocused($isMenuFocused)
                .accessibilityAction(.escape, dismiss)
                .onAppear { isMenuFocused = true }
                .frame(height: height, alignment: .bottom)
                .position(x: centerX, y: bottom - height / 2)
            }
        }
    }

    private var items: some View {
        WithPerceptionTracking {
            VStack(spacing: 0) {
                if showsSleepTimer {
                    Button {
                        showsSleepTimer = false
                    } label: {
                        Label(t("player.sleepTimer.title"), systemImage: "chevron.backward")
                    }
                    .accessibilityLabel(t("navigation.back"))
                    Divider()
                    SleepTimerMenuItems(showsPresetTitle: false, dismiss: dismiss)
                } else {
                    if let song = player.currentSong {
                        let isFavorite = favorites.isFavorite(.song, id: song.id)
                        action(t(isFavorite ? "options.unlike" : "options.like"), isFavorite ? "heart.slash" : "heart") {
                            Task { await favorites.toggle(.song, id: song.id) }
                        }
                        action(t("options.playlist.add"), "text.badge.plus") {
                            router.present(.addToPlaylist([song]))
                        }
                        Divider()
                    }
                    Button {
                        showsSleepTimer = true
                    } label: {
                        HStack {
                            Label(t("player.sleepTimer.title"), systemImage: "moon.zzz")
                            Spacer()
                            Image(systemName: "chevron.forward")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let song = player.currentSong {
                        action(t("fullscreen.selectLyrics"), "quote.bubble") {
                            router.present(.lyricsSettings)
                        }
                        Divider()
                        songDetails(song)
                        Divider()
                        downloadAction(song)
                    }
                }
            }
            .buttonStyle(PadPlayerMoreMenuRowStyle())
            .padding(6)
        }
    }

    @ViewBuilder
    private func songDetails(_ song: Song) -> some View {
        if let albumId = song.albumId {
            action(t("options.goto.album"), "square.stack") {
                router.navigate(to: .album(id: albumId, preview: nil))
            }
        }
        if let artistId = song.artistId {
            action(t("options.goto.artist"), "music.mic") {
                router.navigate(to: .artist(id: artistId, name: song.artist))
            }
        }
        action(t("options.info"), "info.circle") {
            router.present(.songInfo(song))
        }
    }

    @ViewBuilder
    private func downloadAction(_ song: Song) -> some View {
        let _ = downloads.revision
        switch downloads.state(ofSong: song.id) {
        case .cached(.explicit, _), .downloading:
            action(t("options.removeDownload"), "trash", role: .destructive) {
                Task { await downloads.remove(songIds: [song.id]) }
            }
        default:
            action(t("options.download"), "arrow.down.circle") {
                Task { await downloads.download(songs: [song]) }
            }
        }
    }

    private func action(
        _ title: String, _ symbol: String, role: ButtonRole? = nil, perform: @escaping () -> Void
    ) -> some View {
        Button(role: role) {
            dismiss()
            perform()
        } label: {
            Label(title, systemImage: symbol)
        }
    }
}

private struct PadPlayerMoreMenuRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body)
            .foregroundStyle(configuration.role == .destructive ? Color.red : Color.primary)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(.primary.opacity(configuration.isPressed ? 0.1 : 0), in: .rect(cornerRadius: 12))
            .contentShape(.hoverEffect, .rect(cornerRadius: 12))
            .contentShape(.interaction, Rectangle())
            .hoverEffect(.highlight)
    }
}
#endif
