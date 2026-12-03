import AonsokuKit
import Perception
import SwiftUI

/// General preferences: interface language, sidebar visibility, and general
/// player behavior.
struct MacGeneralSettingsTab: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            MacSettingsForm {
                Section(t("settings.options.language")) {
                    Picker(t("menu.language"), selection: languageBinding) {
                        Text(t("theme.modeSystem"))
                            .tag(String?.none)
                        Divider()
                        ForEach(AppLanguage.all) { language in
                            Text(languageLabel(language))
                                .tag(Optional(language.code))
                        }
                    }
                }

                Section {
                    Toggle(
                        t("settings.content.sidebar.radios.section"),
                        isOn: settings.binding(\.content.hideRadiosSection)
                    )
                } header: {
                    Text(t("settings.content.sidebar.group"))
                } footer: {
                    Text(t("settings.content.sidebar.description"))
                }

                Section(t("settings.appearance.general.group")) {
                    MacSettingsToggle(
                        title: t("native.settings.autoOpenNowPlaying.label"),
                        info: t("native.settings.autoOpenNowPlaying.info"),
                        isOn: settings.binding(\.playback.autoOpenNowPlaying)
                    )
                    MacSettingsToggle(
                        title: t("settings.appearance.general.albumCoverForSongs.label"),
                        info: t("settings.appearance.general.albumCoverForSongs.info"),
                        isOn: settings.binding(\.playback.useAlbumCoverForSongs)
                    )
                }
            }
        }
    }

    private var languageBinding: Binding<String?> {
        Binding(
            get: { settings.settings.languageCode },
            set: { code in settings.update { $0.languageCode = code } }
        )
    }

    private func languageLabel(_ language: AppLanguage) -> String {
        if let localized = t.locale.localizedString(forIdentifier: language.code),
           localized != language.nativeName {
            return "\(language.nativeName) (\(localized))"
        }
        return language.nativeName
    }
}
