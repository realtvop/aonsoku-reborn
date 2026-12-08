import AonsokuKit
import Perception
import SwiftUI

/// The tabs of the macOS Settings window (⌘,). Account-scoped tabs are shown
/// only while the user is signed in.
enum MacSettingsTab: String, Hashable, CaseIterable {
    case general
    case appearance
    case playback
    case lyrics
    case server
    case storage
    case crossDevice
    case companion

    var requiresAccount: Bool {
        switch self {
        case .server, .storage, .crossDevice, .companion: true
        case .general, .appearance, .playback, .lyrics: false
        }
    }
}

/// The macOS Settings window (⌘,): a native toolbar-tabbed `Settings` window
/// using system-styled grouped forms. Shared pages that call
/// `Router.openSettings(_:)` select the matching tab (or open the cache
/// manager sheet when `.cacheManager` is requested).
struct MacSettingsView: View {
    @Environment(Router.self) private var router
    @Environment(SessionStore.self) private var session
    @Environment(Localizer.self) private var t

    /// The last pane the user chose, kept across launches like System Settings.
    @AppStorage("mac.settings.tab") private var selectedTab: MacSettingsTab = .general
    @State private var isShowingCacheManager = false

    var body: some View {
        WithPerceptionTracking {
            TabView(selection: $selectedTab) {
                Tab(t("settings.desktop.general.group"), systemImage: "gearshape", value: MacSettingsTab.general) {
                    MacGeneralSettingsTab()
                }
                Tab(t("settings.options.appearance"), systemImage: "paintbrush", value: MacSettingsTab.appearance) {
                    MacAppearanceSettingsTab()
                }
                Tab(t("shortcuts.playback.label"), systemImage: "play.circle", value: MacSettingsTab.playback) {
                    MacPlaybackSettingsTab()
                }
                Tab(t("settings.audio.lyrics.group"), systemImage: "quote.bubble", value: MacSettingsTab.lyrics) {
                    MacLyricsSettingsTab()
                }
                if session.isSignedIn {
                    Tab(t("settings.options.server"), systemImage: "server.rack", value: MacSettingsTab.server) {
                        MacServerSettingsTab()
                    }
                    Tab(t("native.mac.settings.storage"), systemImage: "internaldrive", value: MacSettingsTab.storage) {
                        MacStorageSettingsTab(isShowingCacheManager: $isShowingCacheManager)
                    }
                    Tab(t("settings.options.cross-device"), systemImage: "hifispeaker.and.homepod", value: MacSettingsTab.crossDevice) {
                        MacCrossDeviceSettingsTab()
                    }
                    Tab(t("companion.settings.title"), systemImage: "externaldrive.connected.to.line.below", value: MacSettingsTab.companion) {
                        // Server settings and plugins open as pages within the tab.
                        NavigationStack { CompanionSettingsView() }
                    }
                }
            }
            .frame(minWidth: 600, idealWidth: 640, maxWidth: 760, minHeight: 460, idealHeight: 560)
            .appOnChange(of: router.settingsNavigationID, initial: true) { _, _ in
                applyRequestedPage()
            }
            .appOnChange(of: session.isSignedIn, initial: true) { _, isSignedIn in
                if !isSignedIn, selectedTab.requiresAccount {
                    selectedTab = .general
                    isShowingCacheManager = false
                }
            }
        }
    }

    private func applyRequestedPage() {
        guard let page = router.settingsPage else { return }
        let target: MacSettingsTab = switch page {
        case .general, .language, .about: .general
        case .appearance: .appearance
        case .playback: .playback
        case .lyrics: .lyrics
        case .server: .server
        case .storage, .cacheManager: .storage
        case .crossDevice: .crossDevice
        case .companion: .companion
        }
        selectedTab = (target.requiresAccount && !session.isSignedIn) ? .general : target
        if page == .cacheManager, session.isSignedIn {
            isShowingCacheManager = true
        }
        router.settingsPage = nil
    }
}

/// Native macOS grouped settings form without web-theme background overrides.
struct MacSettingsForm<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        WithPerceptionTracking {
            Form {
                content
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// A native grouped-form toggle with an optional explanatory subtitle.
struct MacSettingsToggle: View {
    let title: String
    var info: String?
    @Binding var isOn: Bool

    var body: some View {
        WithPerceptionTracking {
            Toggle(isOn: $isOn) {
                Text(title)
                if let info {
                    Text(info)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
