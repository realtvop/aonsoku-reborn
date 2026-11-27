import AonsokuKit
import Perception
import SwiftUI
import UIKit

extension Notification.Name {
    static let togglePadSidebar = Notification.Name("github.realtvop.aonsoku.togglePadSidebar")
}

/// Menu bar items and hardware keyboard shortcuts for iPadOS.
struct AppCommands: Commands {
    private static let volumeStep: Double = 0.05

    let app: AppModel
    let router: Router

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            WithPerceptionTracking {
                Button(t("menu.about")) {
                    router.openSettings(.about)
                }
                .disabled(!isSignedIn)
            }
        }

        CommandGroup(replacing: .appSettings) {
            WithPerceptionTracking {
                Button(t("settings.label")) {
                    router.openSettings()
                }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(!isSignedIn)
            }
        }

        CommandGroup(replacing: .newItem) {
            WithPerceptionTracking {
                Button(t("options.playlist.create")) {
                    router.present(.createPlaylist(songs: []))
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(!isSignedIn)
            }
        }

        CommandGroup(replacing: .sidebar) {
            WithPerceptionTracking {
                if UIDevice.current.userInterfaceIdiom == .pad {
                    Button(router.isSidebarShown ? t("sidebar.collapse") : t("sidebar.expand")) {
                        NotificationCenter.default.post(name: .togglePadSidebar, object: nil)
                    }
                    .keyboardShortcut("s", modifiers: [.command, .option])
                    .disabled(!isSignedIn)

                    Divider()
                }

                Button(t("sidebar.home")) {
                    router.select(.home)
                }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(!isSignedIn)

                Button(t("sidebar.library")) {
                    router.select(.library)
                }
                .keyboardShortcut("2", modifiers: .command)
                .disabled(!isSignedIn)

                Button(t("sidebar.miniSearch")) {
                    router.select(.search)
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(!isSignedIn)

                Divider()

                Button("Native Player Debug…") {
                    NotificationCenter.default.post(name: .openDebugPanel, object: nil)
                }
                .keyboardShortcut("d", modifiers: [.command, .option])
            }
        }

        CommandMenu(playbackMenuTitle) {
            WithPerceptionTracking {
                let player = app.player
                let hasMedia = isSignedIn && player.hasMedia
                let supportsQueueModes = hasMedia && !player.isRadio

                Button(player.isPlaying ? t("player.tooltips.pause") : t("player.tooltips.play")) {
                    player.togglePlayPause()
                }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(!hasMedia)

                Button(t("shortcuts.playback.previous")) {
                    player.previous()
                }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(!hasMedia)

                Button(t("shortcuts.playback.next")) {
                    player.next()
                }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(!hasMedia)

                Divider()

                Toggle(
                    t("shortcuts.playback.shuffle"),
                    isOn: Binding(
                        get: { player.isShuffleActive },
                        set: { _ in player.toggleShuffle() }
                    )
                )
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!supportsQueueModes)

                Button(repeatTitle(for: player.repeatMode)) {
                    player.cycleRepeat()
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!supportsQueueModes)

                Divider()

                Button(t("shortcuts.playback.raiseVolume")) {
                    player.setVolume(min(1, player.volume + Self.volumeStep))
                }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(!isSignedIn)

                Button(t("shortcuts.playback.lowerVolume")) {
                    player.setVolume(max(0, player.volume - Self.volumeStep))
                }
                .keyboardShortcut(.downArrow, modifiers: .command)
                .disabled(!isSignedIn)
            }
        }

        CommandGroup(replacing: .help) {
            Button("GitHub") {
                UIApplication.shared.open(AppInfo.repositoryURL)
            }
        }
    }

    private var isSignedIn: Bool {
        app.session.isSignedIn && !app.isAwaitingAccountDecision
    }

    private var playbackMenuTitle: String {
        withPerceptionTracking {
            app.localizer.t("shortcuts.playback.label")
        } onChange: {}
    }

    private func t(_ key: String) -> String {
        app.localizer.t(key)
    }

    private func repeatTitle(for mode: AudioRepeatMode) -> String {
        switch mode {
        case .off: t("player.tooltips.repeat.enable")
        case .all: t("player.tooltips.repeat.enableOne")
        case .one: t("player.tooltips.repeat.disable")
        }
    }
}
