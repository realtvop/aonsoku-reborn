import AonsokuKit
import Perception
import SwiftUI

/// Account summary, server URLs, and library scan management.
struct MacServerSettingsTab: View {
    @State private var primaryUrl = ""
    @State private var fallbackUrl = ""
    @State private var didPrefill = false
    @State private var isSaving = false
    @State private var scanStatus: ScanStatus?
    @State private var isLoadingScan = false
    @State private var isConfirmingSignOut = false

    @Environment(AppModel.self) private var app
    @Environment(SessionStore.self) private var session
    @Environment(NetworkMonitor.self) private var network
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WithPerceptionTracking {
            MacSettingsForm {
                accountSection
                urlsSection
                managementSection
            }
            .disabled(isSaving)
            .onAppear(perform: prefill)
            .task(id: ConnectionCheckIdentity(account: session.account, online: network.isOnline)) {
                if network.isOnline {
                    await session.checkServerConnection()
                }
            }
            .task {
                await loadScanStatus()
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

    // MARK: - Account

    private var accountSection: some View {
        Section(t("menu.account")) {
            HStack(spacing: 14) {
                AvatarImage(username: session.account?.username ?? "", size: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.account?.username ?? "")
                        .font(.headline)
                        .lineLimit(1)
                    if !serverLine.isEmpty {
                        Text(serverLine)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    connectionStatus
                        .font(.caption.weight(.medium))
                }
                Spacer(minLength: 12)
                Button(t("menu.serverLogout"), role: .destructive) {
                    isConfirmingSignOut = true
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var serverLine: String {
        guard let account = session.account else { return "" }
        let host = URL(string: account.activeUrl)?.host() ?? account.activeUrl
        return account.serverType.isEmpty ? host : "\(host) · \(account.serverType.capitalized)"
    }

    @ViewBuilder
    private var connectionStatus: some View {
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
                    Text(t("native.serverConnection.checking"))
                        .foregroundStyle(.secondary)
                }
            case .available:
                Label(t("native.serverConnection.available"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case let .failed(message):
                Label(t("native.serverConnection.failed"), systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .help(message)
            }
        }
    }

    // MARK: - Server URLs

    private var urlsSection: some View {
        Section {
            TextField(
                t("settings.server.primaryUrl.label"),
                text: $primaryUrl,
                prompt: Text(t("settings.server.primaryUrl.placeholder"))
            )
            .autocorrectionDisabled()
            TextField(
                t("settings.server.fallbackUrl.label"),
                text: $fallbackUrl,
                prompt: Text(t("settings.server.fallbackUrl.placeholder"))
            )
            .autocorrectionDisabled()
            LabeledContent(t("settings.server.activeUrl.label")) {
                HStack(spacing: 8) {
                    Text(session.account?.activeUrl ?? t("settings.server.activeUrl.empty"))
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if session.account != nil {
                        Text(activeType)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.quaternary.opacity(0.6), in: .capsule)
                    }
                }
            }
            HStack {
                Spacer()
                if isSaving {
                    ProgressView()
                        .controlSize(.small)
                }
                Button(t(isSaving ? "settings.server.saving" : "settings.server.save"), action: save)
                    .buttonStyle(.borderedProminent)
                    .disabled(isSaving || !network.isOnline || !hasUrlChanges)
            }
        } header: {
            Text(t("settings.server.group"))
        } footer: {
            Text(t("settings.server.activeType.info"))
        }
    }

    private var activeType: String {
        guard session.account != nil else { return t("settings.server.activeType.none") }
        return t(session.isUsingFallback ? "settings.server.activeType.fallback" : "settings.server.activeType.primary")
    }

    private var hasUrlChanges: Bool {
        guard let account = session.account else { return false }
        let savedPrimary = account.primaryUrl.isEmpty ? account.activeUrl : account.primaryUrl
        let savedFallback = account.fallbackUrl ?? ""
        return ServerAddress.normalize(primaryUrl) != ServerAddress.normalize(savedPrimary)
            || ServerAddress.normalize(fallbackUrl) != ServerAddress.normalize(savedFallback)
    }

    private func prefill() {
        guard !didPrefill, let account = session.account else { return }
        didPrefill = true
        primaryUrl = account.primaryUrl.isEmpty ? account.activeUrl : account.primaryUrl
        fallbackUrl = account.fallbackUrl ?? ""
    }

    private func save() {
        let primary = ServerAddress.normalize(primaryUrl)
        let fallback = ServerAddress.normalize(fallbackUrl)
        guard ServerAddress.isValid(primary) else {
            toasts.show(.key("settings.server.validation.primaryUrl"), style: .error)
            return
        }
        if !fallback.isEmpty, !ServerAddress.isValid(fallback) {
            toasts.show(.key("settings.server.validation.fallbackUrl"), style: .error)
            return
        }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await app.updateServerUrls(
                    primaryUrl: primary,
                    fallbackUrl: fallback.isEmpty ? nil : fallback
                )
                primaryUrl = primary
                fallbackUrl = fallback
                toasts.success("settings.server.toast.success")
            } catch {
                toasts.show(.key("settings.server.toast.error"), style: .error)
            }
        }
    }

    // MARK: - Management

    private var isLMS: Bool {
        session.account?.isLMS ?? false
    }

    private var managementSection: some View {
        Section(t("server.management")) {
            if let scanStatus, !isLMS {
                if let count = scanStatus.count {
                    Text(t("server.songCount", count: count))
                }
                if let folders = scanStatus.folderCount {
                    Text(t("server.folderCount", count: folders))
                }
                if let lastScan = scanStatus.lastScan {
                    Text(t("server.lastScan", ["date": Formatters.dateTime(lastScan, locale: locale)]))
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                if isLoadingScan || scanStatus?.scanning == true {
                    ProgressView()
                        .controlSize(.small)
                }
                Button(t("server.buttons.refresh")) {
                    Task { await loadScanStatus() }
                }
                .disabled(isLoadingScan || !network.isOnline)
                Button(t("server.buttons.startScan")) {
                    Task { await startScan() }
                }
                .disabled(isLoadingScan || scanStatus?.scanning == true || !network.isOnline)
            }
        }
    }

    private func loadScanStatus() async {
        guard network.isOnline else { return }
        isLoadingScan = true
        defer { isLoadingScan = false }
        do {
            scanStatus = try await app.repository.scanStatus()
        } catch {
            toasts.show(error: error)
        }
    }

    private func startScan() async {
        isLoadingScan = true
        defer { isLoadingScan = false }
        do {
            scanStatus = try await app.repository.startScan()
        } catch {
            toasts.show(error: error)
        }
    }

    private struct ConnectionCheckIdentity: Hashable {
        let account: ServerAccount?
        let online: Bool
    }
}
