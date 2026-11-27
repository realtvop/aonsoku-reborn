import AonsokuKit
import Perception
import SwiftUI
import UIKit

/// The account sheet, opened from the avatar: who is signed in to which
/// server, the connection and library sync, every settings page, About and
/// Sign Out.
struct AccountView: View {
    @State private var isConfirmingSignOut = false

    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WithPerceptionTracking {
            @Perception.Bindable var router = router
            NavigationStack(path: $router.accountPath) {
                WithPerceptionTracking {
                    ThemedList {
                        WithPerceptionTracking {
                            Section {
                                AccountHeader()
                            }
                            Section {
                                row(.server, t("settings.options.server"), systemImage: "server.rack")
                                row(.appearance, t("settings.options.appearance"), systemImage: "paintbrush")
                                row(.language, t("settings.options.language"), systemImage: "globe")
                            }
                            Section {
                                row(.playback, t("settings.options.audio"), systemImage: "headphones")
                                row(.lyrics, t("settings.audio.lyrics.group"), systemImage: "quote.bubble")
                                row(.content, t("settings.options.content"), systemImage: "square.grid.2x2")
                            }
                            Section {
                                row(.storage, t("settings.options.storage"), systemImage: "internaldrive")
                                row(.crossDevice, t("settings.options.cross-device"), systemImage: "hifispeaker.and.homepod")
                                row(.privacy, t("settings.options.privacy"), systemImage: "hand.raised")
                            }
                            Section {
                                row(.about, t("menu.about"), systemImage: "info.circle")
                            }
                            Section {
                                Button(t("menu.serverLogout"), role: .destructive) {
                                    isConfirmingSignOut = true
                                }
                                .frame(maxWidth: .infinity)
                            }
                        }
                    }
                    .navigationTitle(t("settings.label"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarTrailing) {
                            WithPerceptionTracking {
                                AppCloseButton {
                                    dismiss()
                                }
                            }
                        }
                    }
                    .navigationDestination(for: SettingsPage.self) { page in
                        WithPerceptionTracking {
                            SettingsPageView(page: page)
                        }
                    }
                    .alert(t("logout.dialog.title"), isPresented: $isConfirmingSignOut) {
                        Button(t("logout.dialog.confirm"), role: .destructive) {
                            dismiss()
                            app.signOut()
                        }
                        Button(t("logout.dialog.cancel"), role: .cancel) {}
                    } message: {
                        Text(t("logout.dialog.description"))
                    }
                }
            }
            .globalPresentations(.account)
        }
    }

    private func row(_ page: SettingsPage, _ title: String, systemImage: String) -> some View {
        NavigationLink(value: page) {
            Label {
                Text(title)
            } icon: {
                SettingsIcon(systemImage: systemImage)
            }
        }
    }
}

/// The avatar, user and server, with the connection and library sync.
private struct AccountHeader: View {
    @Environment(SessionStore.self) private var session
    @Environment(NetworkMonitor.self) private var network
    @Environment(LibrarySyncStore.self) private var sync
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 14) {
                AvatarImage(username: session.account?.username ?? "", size: 60)
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.account?.username ?? "")
                        .displayFont(.section)
                        .lineLimit(1)
                    Text(serverLine)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    status
                        .font(.footnote.weight(.medium))
                }
            }
            .padding(.vertical, 4)
            .task(id: ConnectionCheckIdentity(account: session.account, online: network.isOnline)) {
                if network.isOnline { await session.checkServerConnection() }
            }
        }
    }

    private var serverLine: String {
        guard let account = session.account else { return "" }
        let host = URL(string: account.activeUrl)?.host() ?? account.activeUrl
        return account.serverType.isEmpty ? host : "\(host) · \(account.serverType.capitalized)"
    }

    @ViewBuilder
    private var status: some View {
        if !network.isOnline {
            Label(t("offline.mode"), systemImage: "wifi.slash")
                .foregroundStyle(.orange)
        } else {
            switch session.serverConnection {
            case .unchecked:
                Label(t("native.serverConnection.unchecked"), systemImage: "questionmark.circle")
                    .foregroundStyle(.secondary)
            case .checking:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(t("native.serverConnection.checking")).foregroundStyle(.secondary)
                }
            case .available:
                Label(t("native.serverConnection.available"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case let .failed(message):
                Label(t("native.serverConnection.failed"), systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .accessibilityHint(message)
                Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        if let text = SyncPhaseText.text(sync.phase, t, operation: sync.operation) {
            HStack(spacing: 6) {
                if sync.isSyncing {
                    ProgressView()
                        .controlSize(.mini)
                }
                Text(text)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private struct ConnectionCheckIdentity: Hashable {
        let account: ServerAccount?
        let online: Bool
    }
}

/// The library sync phase as the web describes it; nil while idle.
enum SyncPhaseText {
    static func text(_ phase: LibrarySyncPhase, _ t: Localizer, operation: String? = nil) -> String? {
        switch phase {
        case .idle:
            return nil
        case .waitingForConnection:
            return t("native.sync.waitingForConnection")
        case let .syncing(tier, processed, total):
            let label: String
            switch operation {
            case "genres": label = t("settings.storage.sync.phases.genres")
            case "playlists": label = t("settings.storage.sync.phases.playlists")
            case "favorites": label = t("settings.storage.sync.phases.favorites")
            case "artists": label = t("settings.storage.sync.phases.artists")
            case "albums": label = t("settings.storage.sync.phases.albums")
            case "songs": label = t("settings.storage.sync.phases.songs")
            default:
                label = switch tier {
                case "t1": t("settings.storage.sync.tier.t1.label")
                case "t2": t("settings.storage.sync.tier.t2.label")
                case "t3": t("settings.storage.sync.tier.t3.label")
                default: t("settings.storage.sync.phases.idle")
                }
            }
            return total > 0 ? "\(label) \(processed)/\(total)" : label
        case let .coverArt(processed, total):
            let label = t("settings.storage.sync.phases.coverArt")
            return total > 0 ? "\(label) \(processed)/\(total)" : label
        case .done:
            return t("settings.storage.sync.phases.done")
        case .cancelled:
            return t("settings.storage.sync.phases.cancelled")
        case .failed:
            return t("settings.storage.sync.phases.error")
        }
    }
}

/// The page for a settings route.
struct SettingsPageView: View {
    let page: SettingsPage

    var body: some View {
        WithPerceptionTracking {
            switch page {
            case .server: ServerSettingsView()
            case .appearance: AppearanceSettingsView()
            case .language: LanguageSettingsView()
            case .playback: PlaybackSettingsView()
            case .lyrics: LyricsPreferencesView()
            case .content: ContentSettingsView()
            case .storage: StorageSettingsView()
            case .cacheManager: CacheManagerView()
            case .crossDevice: CrossDeviceSettingsView()
            case .privacy: PrivacySettingsView()
            case .about: AboutView()
            }
        }
    }
}

extension View {
    /// The web's root page header, for Home and Library: the large title at
    /// the leading edge of the navigation bar, on the same row as the
    /// account avatar. It stays there when the page scrolls under the bar
    /// instead of moving to the middle, as the system's inline-large title
    /// would. Pages pushed on top set their own title display mode, since
    /// they would otherwise inherit this inline one.
    func rootPageHeader(_ title: String) -> some View {
        modifier(RootPageHeader(title: title))
    }
}

private struct RootPageHeader: ViewModifier {
    let title: String
    @Environment(PadNavigationChromeState.self) private var chrome: PadNavigationChromeState?

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let isPadRegular = chrome?.isPadRegular == true
            let isSidebarMode = isPadRegular && chrome?.isSidebarShown == true
            let showsLeadingTitle = !isPadRegular
            let showsAccountButton = !isSidebarMode
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if showsLeadingTitle {
                        ToolbarItem(placement: .navigationBarLeading) {
                            WithPerceptionTracking {
                                // At its ideal width, the bar can move the title to overflow.
                                Text(title)
                                    .displayFont(.largeTitle)
                                    .lineLimit(1)
                                    .fixedSize()
                                    .accessibilityAddTraits(.isHeader)
                            }
                        }
                        .appHideSharedBackground()
                    }
                    if showsAccountButton {
                        ToolbarItem(placement: .navigationBarTrailing) {
                            WithPerceptionTracking {
                                AccountButton()
                            }
                        }
                        .appHideSharedBackground()
                    }
                }
                .toolbar(isSidebarMode ? .hidden : .visible, for: .navigationBar)
                .modifier(RootTopScrollEdgeAnchor(isEnabled: isSidebarMode))
                .appSoftScrollEdgeEffect(for: .top, isEnabled: isPadRegular)
                .appHideNavigationBarBackground(isPadRegular)
                .appHideNavigationTitle(true)
        }
    }
}

private struct RootTopScrollEdgeAnchor: ViewModifier {
    let isEnabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26, *), isEnabled {
            content.safeAreaBar(edge: .top) {
                Color.clear
                    .frame(height: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        } else {
            content
        }
    }
}

/// The signed-in user's avatar, opening the account sheet.
struct AccountButton: View {
    @Environment(SessionStore.self) private var session
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Button {
                router.openSettings()
            } label: {
                AvatarImage(username: session.account?.username ?? "", size: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(t("settings.label"))
        }
    }
}

/// The signed-in user's avatar and name pinned to the bottom of the iPad sidebar.
struct SidebarAccountBar: View {
    @Environment(SessionStore.self) private var session
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let username = session.account?.username ?? ""
            Button {
                router.openSettings()
            } label: {
                HStack(spacing: 12) {
                    AvatarImage(username: username, size: 32)
                    if #available(iOS 26, *) {
                        SidebarAccountName(username: username)
                    } else {
                        Text(username)
                            .font(.body)
                            .foregroundStyle(Color.primary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .contentShape(.rect)
            }
            .buttonStyle(.touchFeedback)
            .hoverEffect(.highlight)
            .accessibilityLabel(t("settings.label"))
        }
    }
}

/// The sidebar's UIKit scroll edge effect uses the label as a foreground element.
private struct SidebarAccountName: UIViewRepresentable {
    let username: String

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.lineBreakMode = .byTruncatingTail
        label.textColor = .label
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        label.text = username
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        let size = uiView.sizeThatFits(.zero)
        return CGSize(width: min(proposal.width ?? size.width, size.width), height: size.height)
    }
}
