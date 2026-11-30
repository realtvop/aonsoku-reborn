import AonsokuKit
import AppKit
import Perception
import SwiftUI

/// Compact native macOS About window opened via Aonsoku ▸ About Aonsoku.
struct MacAboutView: View {
    @State private var serverInfo: ServerInfo?
    @State private var isLoadingServer = false

    @Environment(SessionStore.self) private var session
    @Environment(NetworkMonitor.self) private var network
    @Environment(Localizer.self) private var t
    @Environment(\.locale) private var locale

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 16) {
                header
                detailsCard
                Link(destination: AppInfo.repositoryURL) {
                    Label("GitHub", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(.link)
                .font(.subheadline)
                .contextMenu {
                    ShareLink(item: AppInfo.repositoryURL)
                }
            }
            .padding(24)
            .frame(width: 340)
            .task(id: InfoLoadIdentity(signedIn: session.isSignedIn, online: network.isOnline)) {
                await loadServerInfo()
            }
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            if let icon = NSApp.applicationIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 80, height: 80)
                    .accessibilityHidden(true)
            }
            Text(verbatim: AppInfo.name)
                .font(.title2.bold())
            Text(verbatim: versionLine)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .textSelection(.enabled)
            Text(AppInfo.buildDate.map { Formatters.dateTime($0, locale: locale) } ?? "dev")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }

    private var detailsCard: some View {
        VStack(spacing: 0) {
            if session.isSignedIn {
                if isLoadingServer, serverInfo == nil {
                    infoRow(t("about.server")) {
                        ProgressView().controlSize(.small)
                    }
                } else {
                    infoRow(t("about.type")) {
                        Text(serverType)
                    }
                    if let version = serverInfo?.serverVersion, !version.isEmpty {
                        Divider()
                        infoRow(t("about.version")) {
                            Text(version)
                        }
                    }
                    Divider()
                    infoRow(t("about.apiVersion")) {
                        Text(apiVersion)
                    }
                }
            } else {
                infoRow(t("about.client")) {
                    Text(verbatim: AppInfo.version)
                        .monospacedDigit()
                }
            }
        }
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(.primary.opacity(0.08), lineWidth: 1)
        }
    }

    private func infoRow<Value: View>(_ title: String, @ViewBuilder value: () -> Value) -> some View {
        HStack {
            Text(title)
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            value()
                .lineLimit(1)
        }
        .font(.subheadline)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var versionLine: String {
        [
            "\(AppInfo.version) (\(AppInfo.build))",
            AppInfo.buildHash,
        ]
        .compactMap(\.self)
        .joined(separator: " · ")
    }

    private var serverType: String {
        let type = serverInfo?.type ?? session.account?.serverType ?? ""
        return type.isEmpty ? "—" : type
    }

    private var apiVersion: String {
        let version = serverInfo?.protocolVersion ?? session.account?.protocolVersion ?? ""
        guard !version.isEmpty else { return "—" }
        return serverInfo?.isOpenSubsonic == true ? "\(version) · OpenSubsonic" : version
    }

    private func loadServerInfo() async {
        guard session.isSignedIn, network.isOnline else { return }
        isLoadingServer = true
        defer { isLoadingServer = false }
        if let info = await session.serverInfo() {
            serverInfo = info
        }
    }

    private struct InfoLoadIdentity: Hashable {
        let signedIn: Bool
        let online: Bool
    }
}
