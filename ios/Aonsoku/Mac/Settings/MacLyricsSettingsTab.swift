import AonsokuKit
import Perception
import SwiftUI

/// Lyrics preferences: display options, inline source priority ordering,
/// LRCLIB privacy toggle, and optional custom lyrics server configuration.
struct MacLyricsSettingsTab: View {
    @State private var serverUrl = ""
    @State private var serverPassword = ""
    @State private var didPrefill = false

    @Environment(SettingsStore.self) private var settings
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let lyrics = settings.settings.lyrics
            let privacy = settings.settings.privacy
            MacSettingsForm {
                Section {
                    MacSettingsToggle(
                        title: t("settings.audio.lyrics.preferSynced.label"),
                        info: t("settings.audio.lyrics.preferSynced.info"),
                        isOn: settings.binding(\.lyrics.preferSyncedLyrics)
                    )
                    MacSettingsToggle(
                        title: t("settings.audio.lyrics.showTranslation.label"),
                        info: t("settings.audio.lyrics.showTranslation.info"),
                        isOn: settings.binding(\.lyrics.showTranslation)
                    )
                } header: {
                    Text(t("settings.audio.lyrics.group"))
                } footer: {
                    Text(t("settings.audio.lyrics.description"))
                }

                Section {
                    let priority = lyrics.sourcePriority
                    ForEach(Array(priority.enumerated()), id: \.element) { index, source in
                        sourcePriorityRow(
                            source: source,
                            index: index,
                            count: priority.count,
                            isInactive: isSourceInactive(source, lyrics: lyrics, privacy: privacy)
                        )
                    }
                } header: {
                    Text(t("settings.audio.lyrics.source.label"))
                } footer: {
                    Text(t("settings.audio.lyrics.source.info"))
                }

                Section {
                    MacSettingsToggle(
                        title: t("settings.privacy.services.lrclib.label"),
                        info: t("settings.privacy.services.lrclib.info"),
                        isOn: settings.binding(\.privacy.lrcLibEnabled)
                    )
                } header: {
                    Text(t("settings.privacy.services.group"))
                } footer: {
                    Text(t("settings.privacy.services.description"))
                }

                Section {
                    MacSettingsToggle(
                        title: t("settings.audio.lyrics.customServer.enabled.label"),
                        info: t("settings.audio.lyrics.customServer.enabled.info"),
                        isOn: settings.binding(\.lyrics.customServerEnabled)
                    )
                    if lyrics.customServerEnabled {
                        TextField(
                            t("settings.audio.lyrics.customServer.url.label"),
                            text: $serverUrl,
                            prompt: Text(t("settings.audio.lyrics.customServer.url.placeholder"))
                        )
                        .autocorrectionDisabled()
                        SecureField(
                            t("settings.audio.lyrics.customServer.password.label"),
                            text: $serverPassword,
                            prompt: Text(t("settings.audio.lyrics.customServer.password.placeholder"))
                        )
                        .textContentType(.password)
                        HStack {
                            Spacer()
                            Button(t("settings.audio.lyrics.customServer.save"), action: saveServer)
                                .buttonStyle(.borderedProminent)
                                .disabled(!hasServerChanges)
                        }
                    }
                } footer: {
                    if lyrics.customServerEnabled {
                        Text("\(t("settings.audio.lyrics.customServer.url.info")) \(t("settings.audio.lyrics.customServer.password.info"))")
                    }
                }
            }
            .animation(.smooth, value: lyrics.customServerEnabled)
            .onAppear {
                guard !didPrefill else { return }
                didPrefill = true
                serverUrl = lyrics.customServerUrl
                serverPassword = lyrics.customServerPassword
            }
        }
    }

    private func sourcePriorityRow(
        source: LyricsSource,
        index: Int,
        count: Int,
        isInactive: Bool
    ) -> some View {
        let name = t("settings.audio.lyrics.source.\(source.rawValue)")
        return HStack(spacing: 10) {
            Text(verbatim: "\(index + 1)")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 18, alignment: .center)
            Text(name)
            if isInactive {
                Text(t("native.mac.settings.inactive"))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary.opacity(0.6), in: .capsule)
            }
            Spacer()
            HStack(spacing: 4) {
                Button {
                    moveSource(at: index, offset: -1)
                } label: {
                    Image(systemName: "chevron.up")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .disabled(index == 0)
                .help(t("native.mac.settings.moveUp"))
                .accessibilityLabel("\(t("native.mac.settings.moveUp")): \(name)")

                Button {
                    moveSource(at: index, offset: 1)
                } label: {
                    Image(systemName: "chevron.down")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .disabled(index >= count - 1)
                .help(t("native.mac.settings.moveDown"))
                .accessibilityLabel("\(t("native.mac.settings.moveDown")): \(name)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(t(
            "settings.audio.lyrics.source.priority",
            ["priority": String(index + 1), "source": name]
        ))
    }

    private func isSourceInactive(
        _ source: LyricsSource,
        lyrics: LyricsSettings,
        privacy: PrivacySettings
    ) -> Bool {
        switch source {
        case .navidrome: false
        case .lrclib: !privacy.lrcLibEnabled
        case .custom: !lyrics.customServerEnabled
        }
    }

    private func moveSource(at index: Int, offset: Int) {
        let target = index + offset
        settings.update { state in
            guard state.lyrics.sourcePriority.indices.contains(index),
                  state.lyrics.sourcePriority.indices.contains(target)
            else { return }
            state.lyrics.sourcePriority.swapAt(index, target)
        }
    }

    private var hasServerChanges: Bool {
        let lyrics = settings.settings.lyrics
        return serverUrl.trimmingCharacters(in: .whitespaces) != lyrics.customServerUrl
            || serverPassword != lyrics.customServerPassword
    }

    private func saveServer() {
        let url = serverUrl.trimmingCharacters(in: .whitespaces)
        if !url.isEmpty, !ServerAddress.isValid(url) {
            toasts.show(.key("settings.audio.lyrics.customServer.url.invalid"), style: .error)
            return
        }
        settings.update {
            $0.lyrics.customServerUrl = url
            $0.lyrics.customServerPassword = serverPassword
        }
        serverUrl = url
        toasts.success("settings.audio.lyrics.customServer.saved")
    }
}
