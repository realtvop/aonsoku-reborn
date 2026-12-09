import AonsokuKit
import Perception
import SwiftUI

/// The Companion Server pane, the counterpart of the account sheet's row.
/// The server is set up and managed on Discovery's Settings page in the
/// main window, which this pane opens.
struct MacCompanionSettingsTab: View {
    @Environment(Router.self) private var router
    @Environment(CompanionStore.self) private var companion
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            MacSettingsForm {
                Section {
                    LabeledContent {
                        Button(t("companion.settings.open"), action: openDiscoverySettings)
                    } label: {
                        Text(t("companion.settings.title"))
                        Text(t("companion.settings.description"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if companion.pluginUpdateCount > 0 {
                            Text(t("companion.plugins.updatesFound", count: companion.pluginUpdateCount))
                                .font(.subheadline)
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
            }
        }
    }

    private func openDiscoverySettings() {
        router.openCompanion(.settings)
        // A main window that was closed restores its saved section as it
        // opens, which must be the one just selected.
        UserDefaults.standard.set(router.section.storageKey, forKey: MacShellController.sectionStorageKey)
        MacAppDelegate.shared.showMainWindow()
    }
}
