import AonsokuKit
import Perception
import SwiftUI

/// The account at the bottom of the sidebar, as on the iPad. Its menu says
/// who is signed in where, whether the server answers and how the library
/// sync stands, with Sync Now, Settings and Sign Out. The server is pinged
/// when the menu opens and when the connection changes, as the iOS account
/// sheet does.
struct MacAccountBar: View {
    @Environment(AppModel.self) private var app
    @Environment(SessionStore.self) private var session
    @Environment(NetworkMonitor.self) private var network
    @Environment(LibrarySyncStore.self) private var sync
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t

    @State private var isConfirmingSignOut = false
    @State private var checkRevision = 0

    var body: some View {
        WithPerceptionTracking {
            let username = session.account?.username ?? ""
            Menu {
                WithPerceptionTracking { items }
            } label: {
                HStack(spacing: 6) {
                    AvatarImage(username: username, size: Layout.sidebarArtworkSize)
                    Text(username)
                        .font(.body)
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(8)
                .contentShape(.rect)
            }
            .appButtonMenu()
            .buttonStyle(.plain)
            .padding(8)
            .help(summary)
            .accessibilityLabel(t("native.mac.account.menu"))
            .accessibilityValue(summary)
            .task(id: CheckIdentity(account: session.account, online: network.isOnline, revision: checkRevision)) {
                if network.isOnline { await session.checkServerConnection() }
            }
            .alert(t("logout.dialog.title"), isPresented: $isConfirmingSignOut) {
                Button(t("logout.dialog.confirm"), role: .destructive) {
                    app.signOut()
                }
                Button(t("logout.dialog.cancel"), role: .cancel) {}
            } message: {
                Text(t("logout.dialog.description"))
            }
        }
    }

    @ViewBuilder
    private var items: some View {
        Section(session.account?.username ?? "") {
            Text(serverLine)
            Text(connectionText)
            if let syncText = SyncPhaseText.text(sync.phase, t, operation: sync.operation) {
                Text(syncText)
            } else if let lastSyncedAt = sync.lastSyncedAt {
                Text("\(t("settings.storage.sync.lastSynced")): \(Formatters.relative(lastSyncedAt, locale: t.locale))")
            }
        }
        .onAppear { checkRevision += 1 }
        Section {
            Button(t("settings.storage.sync.syncNow")) {
                sync.syncNow()
            }
            .disabled(sync.isSyncing || !network.isOnline)
            if sync.isSyncing {
                Button(t("settings.storage.sync.cancel")) {
                    sync.cancel()
                }
            }
            Button(t("native.mac.account.refreshStatus")) {
                checkRevision += 1
            }
            .disabled(!network.isOnline)
        }
        Section {
            Button(t("native.mac.menu.settings")) {
                router.openSettings()
            }
            Button(t("native.mac.account.signOut"), role: .destructive) {
                isConfirmingSignOut = true
            }
        }
    }

    private var serverLine: String {
        guard let account = session.account else { return "" }
        let host = URL(string: account.activeUrl)?.host() ?? account.activeUrl
        return account.serverType.isEmpty ? host : "\(host) · \(account.serverType.capitalized)"
    }

    private var connectionText: String {
        if !network.isOnline { return t("offline.mode") }
        return switch session.serverConnection {
        case .unchecked: t("native.serverConnection.unchecked")
        case .checking: t("native.serverConnection.checking")
        case .available: t("native.serverConnection.available")
        case let .failed(message): "\(t("native.serverConnection.failed")): \(message)"
        }
    }

    private var summary: String {
        [session.account?.username, serverLine, connectionText]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private struct CheckIdentity: Hashable {
        let account: ServerAccount?
        let online: Bool
        let revision: Int
    }
}
