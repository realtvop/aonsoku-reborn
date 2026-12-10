import AonsokuKit
import Perception
import SwiftUI

/// Playback preferences: streaming estimation, ReplayGain, shuffle, and play
/// history size. Omits mobile haptic feedback.
struct MacPlaybackSettingsTab: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let replayGain = settings.settings.replayGain
            MacSettingsForm {
                Section {
                    MacSettingsToggle(
                        title: t("native.settings.estimateContentLength.label"),
                        info: t("native.settings.estimateContentLength.info"),
                        isOn: settings.binding(\.playback.estimateContentLength)
                    )
                }

                Section {
                    Toggle(
                        t("settings.audio.replayGain.enabled"),
                        isOn: settings.binding(\.replayGain.enabled)
                    )
                    if replayGain.enabled {
                        Picker(
                            t("settings.audio.replayGain.mode.label"),
                            selection: settings.binding(\.replayGain.mode)
                        ) {
                            Text(t("settings.audio.replayGain.mode.track"))
                                .tag(ReplayGainMode.track)
                            Text(t("settings.audio.replayGain.mode.album"))
                                .tag(ReplayGainMode.album)
                        }
                        MacDecibelStepper(
                            title: t("settings.audio.replayGain.preAmp"),
                            value: settings.binding(\.replayGain.preAmp),
                            range: ReplayGainSettings.preAmpRange
                        )
                        MacDecibelStepper(
                            title: t("settings.audio.replayGain.defaultGain.label"),
                            value: settings.binding(\.replayGain.defaultGain),
                            range: ReplayGainSettings.defaultGainRange
                        )
                    }
                } header: {
                    Text(t("settings.audio.replayGain.group"))
                } footer: {
                    Text(t(replayGain.enabled ? "settings.audio.replayGain.defaultGain.info" : "settings.audio.replayGain.description"))
                }

                Section {
                    Toggle(
                        t("settings.audio.shuffle.skipInPlaylists.label"),
                        isOn: settings.binding(\.playback.shuffleSkipInPlaylists)
                    )
                } header: {
                    Text(t("settings.audio.shuffle.group"))
                }

                Section {
                    LabeledContent(t("settings.audio.history.maxSize.label")) {
                        HStack(spacing: 8) {
                            Text(Formatters.number(settings.settings.history.maxSize, locale: t.locale))
                                .monospacedDigit()
                            Stepper(
                                t("settings.audio.history.maxSize.label"),
                                value: settings.binding(\.history.maxSize),
                                in: HistorySettings.range,
                                step: HistorySettings.step
                            )
                            .labelsHidden()
                        }
                    }
                } header: {
                    Text(t("settings.audio.history.group"))
                } footer: {
                    Text(t("settings.audio.history.maxSize.info"))
                }
            }
            .animation(.smooth, value: replayGain.enabled)
        }
    }
}

private struct MacDecibelStepper: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                Text(Formatters.decibels(value))
                    .monospacedDigit()
                Stepper(title, value: $value, in: range, step: 1)
                    .labelsHidden()
            }
        }
    }
}
