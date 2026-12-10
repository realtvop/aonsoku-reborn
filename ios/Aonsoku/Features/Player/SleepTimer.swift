import AonsokuKit
import Perception
import SwiftUI

/// Pauses after a number of minutes or at the end of the song.
struct SleepTimerMenu<Label: View>: View {
    @ViewBuilder let label: Label

    var body: some View {
        Menu {
            SleepTimerMenuItems()
        } label: {
            label
        }
    }
}

struct SleepTimerMenuItems: View {
    var showsPresetTitle = true
    var dismiss: () -> Void = {}

    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            if player.sleepTimer.isActive {
                Button(role: .destructive) {
                    dismiss()
                    player.cancelSleepTimer()
                } label: {
                    Label(t("player.sleepTimer.cancel"), systemImage: "xmark.circle")
                }
            }
            Section {
                ForEach(SleepTimerState.presetMinutes, id: \.self) { minutes in
                    WithPerceptionTracking {
                        Button(t("player.sleepTimer.minutes", ["count": String(minutes)])) {
                            dismiss()
                            player.setSleepTimer(minutes: minutes)
                        }
                    }
                }
                Button {
                    dismiss()
                    player.setSleepTimerEndOfTrack()
                } label: {
                    if player.sleepTimer == .endOfTrack {
                        Label(t("player.sleepTimer.endOfTrack"), systemImage: "checkmark")
                    } else {
                        Text(t("player.sleepTimer.endOfTrack"))
                    }
                }
            } header: {
                if showsPresetTitle { Text(t("player.sleepTimer.title")) }
            }
        }
    }
}
