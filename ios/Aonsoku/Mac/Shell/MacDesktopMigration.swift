import AonsokuKit
import AppKit
import Perception
import SwiftUI

/// Asks whether to take over the Electron app's data and shows how that
/// goes, as a sheet over the sign-in screen and the main one that replaces
/// it. Esc closes it except while the data is copied.
final class MacDesktopMigrationSheetController: NSHostingController<HostedRoot<MacDesktopMigrationSheet>> {
    private let migration: DesktopMigrationStore

    init(context: AppContext) {
        migration = context.desktopMigration
        super.init(rootView: HostedRoot(content: MacDesktopMigrationSheet(), context: context))
        sizingOptions = [.preferredContentSize]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func cancelOperation(_ sender: Any?) {
        if migration.phase != .copying { migration.close() }
    }
}

struct MacDesktopMigrationSheet: View {
    @Environment(DesktopMigrationStore.self) private var migration
    @Environment(DownloadsStore.self) private var downloads
    @Environment(Localizer.self) private var t
    @Environment(\.themeContext) private var theme

    var body: some View {
        WithPerceptionTracking {
            page
                .padding(EdgeInsets(top: 28, leading: 28, bottom: 20, trailing: 28))
                .frame(width: 460)
                .background {
                    theme.palette.page.ignoresSafeArea()
                }
                .interactiveDismissDisabled(migration.phase == .copying)
        }
    }

    @ViewBuilder
    private var page: some View {
        switch migration.phase {
        case .offer: offer
        case .copying: copying
        case .importingDownloads: importingDownloads
        case let .failed(error): failed(error)
        case let .finished(summary): finished(summary)
        }
    }

    // MARK: - Pages

    private var offer: some View {
        VStack(spacing: 20) {
            heading(
                t("native.mac.desktopMigration.title"),
                message: t("native.mac.desktopMigration.message")
            )
            VStack(alignment: .leading, spacing: 12) {
                row("person.crop.circle", t("native.mac.desktopMigration.account"))
                row("slider.horizontal.3", t("native.mac.desktopMigration.settings"))
                row("music.note.list", t("native.mac.desktopMigration.playback"))
                row("arrow.down.circle", t("native.mac.desktopMigration.downloads"))
            }
            .migrationCard()
            if migration.asksForKeychain {
                note("key", t("native.mac.desktopMigration.keychain"))
            }
            buttons {
                Button(t("native.mac.desktopMigration.notNow")) { migration.close() }
                    .keyboardShortcut(.cancelAction)
                    .appGlassButtonStyle()
                migrateButton(t("native.mac.desktopMigration.migrate"))
            }
        }
    }

    private var copying: some View {
        VStack(spacing: 20) {
            heading(t("native.mac.desktopMigration.copying"), message: nil)
            ProgressView()
                .controlSize(.small)
            if migration.asksForKeychain {
                note("key", t("native.mac.desktopMigration.keychain"))
            }
        }
        .padding(.bottom, 8)
    }

    private var importingDownloads: some View {
        VStack(spacing: 20) {
            heading(
                t("native.mac.desktopMigration.copyingDownloads"),
                message: t("native.mac.desktopMigration.copyingDownloadsMessage")
            )
            downloadProgress
            buttons {
                Button(t("native.mac.desktopMigration.continueInBackground")) { migration.close() }
                    .keyboardShortcut(.cancelAction)
                    .appGlassButtonStyle()
            }
        }
    }

    @ViewBuilder
    private var downloadProgress: some View {
        if case let .importing(progress) = downloads.desktopImport {
            VStack(spacing: 8) {
                if progress.total > 0 {
                    ProgressView(value: progress.fraction)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(t.desktopImportProgress(progress))
                    .font(.footnote)
                    .monospacedDigit()
                    .themeForeground(.mutedForeground)
            }
        } else {
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(t("native.mac.desktopImport.scanning"))
                    .font(.footnote)
                    .themeForeground(.mutedForeground)
            }
        }
    }

    private func failed(_ error: DesktopMigrationError) -> some View {
        VStack(spacing: 20) {
            heading(
                t("native.mac.desktopMigration.failed"),
                message: failureText(error),
                symbol: "exclamationmark.triangle"
            )
            buttons {
                Button(t("native.mac.desktopMigration.signInManually")) { migration.close() }
                    .keyboardShortcut(.cancelAction)
                    .appGlassButtonStyle()
                migrateButton(t("native.mac.desktopImport.tryAgain"))
            }
        }
    }

    private func finished(_ summary: DesktopMigrationSummary) -> some View {
        VStack(spacing: 20) {
            heading(
                t("native.mac.desktopMigration.finished"),
                message: nil,
                symbol: "checkmark.circle"
            )
            VStack(alignment: .leading, spacing: 12) {
                row("person.crop.circle", t("native.mac.desktopMigration.result.account", [
                    "username": summary.username,
                    "server": Formatters.server(summary.serverUrl),
                ]))
                if summary.queuedSongs > 0 {
                    row("music.note.list", t(
                        "native.mac.desktopMigration.result.queue", count: summary.queuedSongs
                    ))
                }
                if summary.playedSongs > 0 {
                    row("clock", t(
                        "native.mac.desktopMigration.result.history", count: summary.playedSongs
                    ))
                }
                if summary.pinnedItems > 0 {
                    row("pin", t(
                        "native.mac.desktopMigration.result.pinned", count: summary.pinnedItems
                    ))
                }
                downloadsResult
            }
            .migrationCard()
            buttons {
                Button(t("native.mac.desktopMigration.done")) { migration.close() }
                    .keyboardShortcut(.defaultAction)
                    .appGlassButtonStyle(prominent: true)
            }
        }
    }

    /// Nothing for a desktop app without downloads.
    @ViewBuilder
    private var downloadsResult: some View {
        switch downloads.desktopImport {
        case let .finished(result):
            row("arrow.down.circle", t.desktopImportResult(result))
        case let .failed(error):
            row("arrow.down.circle", [
                t.desktopImportFailure(error),
                t("native.mac.desktopMigration.result.downloadsLater", [
                    "page": t("native.mac.settings.storage"),
                ]),
            ].joined(separator: " "))
        default:
            EmptyView()
        }
    }

    // MARK: - Pieces

    private func heading(
        _ title: String,
        message: String?,
        symbol: String? = nil
    ) -> some View {
        VStack(spacing: 10) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 44, weight: .light))
                    .themeForeground(.primary)
                    .frame(height: 64)
                    .accessibilityHidden(true)
            } else {
                AonsokuMark()
                    .frame(width: 64, height: 64)
            }
            Text(title)
                .displayFont(.title)
                .accessibilityAddTraits(.isHeader)
            if let message {
                Text(message)
                    .font(.body)
                    .themeForeground(.mutedForeground)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
    }

    private func row(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol)
                .themeForeground(.primary)
                .frame(width: 20)
                .accessibilityHidden(true)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.body)
    }

    private func note(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .accessibilityHidden(true)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.footnote)
        .themeForeground(.mutedForeground)
    }

    private func buttons<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Spacer(minLength: 0)
            content()
        }
        .controlSize(.large)
    }

    private func migrateButton(_ title: String) -> some View {
        Button(title) {
            Task { await migration.migrate() }
        }
        .keyboardShortcut(.defaultAction)
        .appGlassButtonStyle(prominent: true)
    }

    private func failureText(_ error: DesktopMigrationError) -> String {
        switch error {
        case .keychainDenied: t("native.mac.desktopMigration.error.keychain")
        case .unreadable: t("native.mac.desktopMigration.error.unreadable")
        case .storageFailed: t("native.mac.desktopMigration.error.storage")
        }
    }
}

private extension View {
    func migrationCard() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface()
    }
}
