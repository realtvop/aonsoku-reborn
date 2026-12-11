#if canImport(UIKit)

import AVFoundation
import Perception
import SwiftUI
import UIKit

// MARK: - Root

struct DebugRootView: View {
    let model: DebugViewModel
    let localizer: Localizer
    let onShareText: (String) -> Void
    let onResumeAutoRefresh: () -> Void

    var body: some View {
        WithPerceptionTracking {
            @Perception.Bindable var bindableModel = model
            VStack(spacing: 0) {
                tabHeader
                if model.isAutoRefreshPaused {
                    pausedBanner
                }
                Group {
                    switch model.selectedTab {
                    case .playback:
                        DebugPlaybackTab(model: model, t: localizer)
                    case .info:
                        DebugInfoTab(model: model, t: localizer)
                    case .artwork:
                        DebugArtworkTab(model: model, t: localizer)
                    case .logs:
                        DebugLogsTab(model: model, t: localizer, onShareText: onShareText)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .overlay(alignment: .bottom) {
                if model.copiedBannerVisible {
                    copiedToast
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .padding(.bottom, 16)
                }
            }
            .sheet(isPresented: $bindableModel.showingDepthPreview) {
                DebugArtworkDepthSheet(image: model.artworkDepthPreview, t: localizer)
            }
        }
    }

    private var tabHeader: some View {
        WithPerceptionTracking {
            @Perception.Bindable var bindableModel = model
            Picker("", selection: $bindableModel.selectedTab) {
                Text(localizer.t("native.debug.tabs.playback")).tag(DebugViewModel.Tab.playback)
                Text(localizer.t("native.debug.tabs.info")).tag(DebugViewModel.Tab.info)
                Text(localizer.t("native.debug.tabs.artwork")).tag(DebugViewModel.Tab.artwork)
                Text(logsTabTitle).tag(DebugViewModel.Tab.logs)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color(uiColor: .systemGroupedBackground))
        }
    }

    private var logsTabTitle: String {
        let errorCount = model.levelCounts[.error, default: 0]
        let base = localizer.t("native.debug.tabs.logs")
        return errorCount > 0 ? "\(base) (\(errorCount))" : base
    }

    private var pausedBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "pause.circle.fill")
                .foregroundStyle(.orange)
            Text(localizer.t("native.debug.banner.paused"))
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
            Spacer()
            Button(localizer.t("native.debug.banner.resume")) {
                onResumeAutoRefresh()
            }
            .font(.footnote.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .tint(.orange)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
    }

    private var copiedToast: some View {
        Label(localizer.t("native.debug.toast.copied"), systemImage: "checkmark.circle.fill")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Color.black.opacity(0.82), in: Capsule())
            .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
    }
}

// MARK: - Playback Tab

private struct DebugPlaybackTab: View {
    let model: DebugViewModel
    let t: Localizer

    var body: some View {
        WithPerceptionTracking {
            let snap = model.audioSnapshot
            List {
                Section {
                    nowPlayingCard(snap)
                    if snap?.title != nil {
                        modeRows(snap)
                        transportControls(snap)
                    }
                } header: {
                    Text(t.t("native.debug.playback.nowPlaying"))
                } footer: {
                    Text(t.t("native.debug.playback.nowPlayingFooter"))
                }

                if let userQueue = snap?.userQueue, !userQueue.isEmpty {
                    let userQueueTitle = t.t("native.debug.playback.userQueue")
                    Section {
                        ForEach(Array(userQueue.enumerated()), id: \.offset) { index, item in
                            queueRow(index: index + 1, item: item)
                        }
                    } header: {
                        Text("\(userQueueTitle) (\(userQueue.count))")
                    } footer: {
                        Text(t.t("native.debug.playback.userQueueFooter"))
                    }
                }

                Section {
                    let items = snap?.queue ?? []
                    if items.isEmpty {
                        DebugEmptyRow(
                            systemImage: "music.note.list",
                            message: t.t("native.debug.playback.queueEmpty")
                        )
                    } else {
                        ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                            queueRow(index: index + 1, item: item)
                        }
                    }
                } header: {
                    Text(contextQueueHeader(snap))
                } footer: {
                    Text(t.t("native.debug.playback.contextQueueFooter"))
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    @ViewBuilder
    private func nowPlayingCard(_ snap: AudioDebugSnapshot?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                DebugStatusPill(
                    text: playbackStatusLabel(snap),
                    systemImage: playbackStatusSymbol(snap),
                    color: playbackStatusColor(snap)
                )
                if let sourceLabel = playbackSourceLabel(snap) {
                    DebugStatusPill(
                        text: sourceLabel,
                        systemImage: playbackSourceSymbol(snap),
                        color: .secondary
                    )
                }
                Spacer(minLength: 0)
            }

            if let title = snap?.title, !title.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                    let subtitle = [snap?.artist, snap?.album]
                        .compactMap { $0 }
                        .filter { !$0.isEmpty }
                        .joined(separator: " · ")
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                progressBarView(snap)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(t.t("native.debug.playback.idleTitle"))
                        .font(.subheadline.weight(.semibold))
                    Text(t.t("native.debug.playback.idleSubtitle"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
        }
        .padding(.vertical, 6)
    }

    private func progressBarView(_ snap: AudioDebugSnapshot?) -> some View {
        let current = max(snap?.currentTime ?? 0, 0)
        let duration = max(snap?.duration ?? 0, 0)
        let buffered = max(snap?.bufferedTime ?? 0, 0)
        let ahead = max(buffered - current, 0)
        let playedRatio = duration > 0 ? min(max(current / duration, 0), 1) : 0
        let bufferedRatio = duration > 0 ? min(max(buffered / duration, 0), 1) : 0

        return VStack(spacing: 6) {
            GeometryReader { geo in
                let width = geo.size.width
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.18))
                    if bufferedRatio > 0 {
                        Capsule()
                            .fill(Color.green.opacity(0.35))
                            .frame(width: max(width * bufferedRatio, 4))
                    }
                    if playedRatio > 0 {
                        Capsule()
                            .fill(Color.accentColor)
                            .frame(width: max(width * playedRatio, 4))
                    }
                }
            }
            .frame(height: 6)

            HStack {
                Text(DebugViewModel.formatClock(current))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                Spacer()
                if ahead > 0.5 || buffered > 0 {
                    Text(t.t("native.debug.playback.bufferedAhead", ["duration": DebugViewModel.formatClock(ahead)]))
                        .monospacedDigit()
                        .foregroundStyle(ahead >= 5 ? .green : .orange)
                }
                Spacer()
                Text(duration > 0 ? DebugViewModel.formatClock(duration) : "--:--")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.caption.weight(.medium))
        }
        .padding(.top, 2)
    }

    @ViewBuilder
    private func modeRows(_ snap: AudioDebugSnapshot?) -> some View {
        LabeledContent(t.t("native.debug.playback.repeat")) {
            Text(repeatLabel(snap?.repeatMode))
                .foregroundStyle(.secondary)
        }
        LabeledContent(t.t("native.debug.playback.shuffle")) {
            Text(t.t(snap?.shuffleEnabled == true ? "native.debug.common.on" : "native.debug.common.off"))
                .foregroundStyle(snap?.shuffleEnabled == true ? Color.accentColor : .secondary)
        }
        if let sourceName = snap?.sourceName, !sourceName.isEmpty {
            LabeledContent(t.t("native.debug.playback.queueSource")) {
                Text(sourceName)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func transportControls(_ snap: AudioDebugSnapshot?) -> some View {
        let isPlaying = snap?.isPlaying == true
        return HStack(spacing: 28) {
            Spacer()
            Button {
                model.skipPrevious()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.title3)
                    .frame(width: 44, height: 38)
            }
            .buttonStyle(.bordered)
            .clipShape(Capsule())

            Button {
                model.togglePlayPause()
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.title2)
                    .frame(width: 60, height: 42)
            }
            .buttonStyle(.borderedProminent)
            .clipShape(Capsule())

            Button {
                model.skipNext()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.title3)
                    .frame(width: 44, height: 38)
            }
            .buttonStyle(.bordered)
            .clipShape(Capsule())
            Spacer()
        }
        .padding(.vertical, 6)
    }

    private func queueRow(index: Int, item: QueueItemInfo) -> some View {
        HStack(spacing: 12) {
            Group {
                if item.isCurrent {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                } else {
                    Text("\(index)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 24, alignment: .center)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.subheadline.weight(item.isCurrent ? .semibold : .regular))
                    .foregroundStyle(item.isCurrent ? Color.accentColor : .primary)
                    .lineLimit(1)
                if !item.artist.isEmpty {
                    Text(item.artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Text(DebugViewModel.formatClock(item.duration))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func contextQueueHeader(_ snap: AudioDebugSnapshot?) -> String {
        let base = t.t("native.debug.playback.contextQueue")
        let count = snap?.queueItemCount ?? 0
        guard count > 0 else { return base }
        let position = min((snap?.queueIndex ?? 0) + 1, count)
        return "\(base) (\(position)/\(count))"
    }

    private func playbackStatusLabel(_ snap: AudioDebugSnapshot?) -> String {
        switch snap?.status {
        case "playing": return t.t("native.debug.playback.status.playing")
        case "buffering", "loading": return t.t("native.debug.playback.status.buffering")
        case "paused": return t.t("native.debug.playback.status.paused")
        case "failed": return t.t("native.debug.playback.status.failed")
        default: return t.t("native.debug.playback.status.idle")
        }
    }

    private func playbackStatusSymbol(_ snap: AudioDebugSnapshot?) -> String {
        switch snap?.status {
        case "playing": return "play.fill"
        case "buffering", "loading": return "hourglass"
        case "paused": return "pause.fill"
        case "failed": return "exclamationmark.triangle.fill"
        default: return "stop.fill"
        }
    }

    private func playbackStatusColor(_ snap: AudioDebugSnapshot?) -> Color {
        switch snap?.status {
        case "playing": return .green
        case "buffering", "loading": return .orange
        case "failed": return .red
        default: return .secondary
        }
    }

    private func playbackSourceLabel(_ snap: AudioDebugSnapshot?) -> String? {
        guard let snap, snap.title != nil else { return nil }
        if snap.isRemote {
            return t.t("native.debug.playback.source.remote", [
                "device": snap.remoteDeviceName ?? "Device",
            ])
        }
        if snap.isRadio { return t.t("native.debug.playback.source.radio") }
        switch snap.sourceKind {
        case "native-file": return t.t("native.debug.playback.source.local")
        case "stream": return t.t("native.debug.playback.source.stream")
        default: return snap.sourceKind
        }
    }

    private func playbackSourceSymbol(_ snap: AudioDebugSnapshot?) -> String {
        guard let snap else { return "music.note" }
        if snap.isRemote { return "hifispeaker.2" }
        if snap.isRadio { return "dot.radiowaves.left.and.right" }
        return snap.sourceKind == "native-file" ? "internaldrive" : "icloud.and.arrow.down"
    }

    private func repeatLabel(_ mode: String?) -> String {
        switch mode {
        case "all": return t.t("native.debug.playback.repeat.all")
        case "one": return t.t("native.debug.playback.repeat.one")
        default: return t.t("native.debug.playback.repeat.off")
        }
    }
}

// MARK: - Diagnostics / Info Tab

private struct DebugInfoTab: View {
    let model: DebugViewModel
    let t: Localizer

    var body: some View {
        WithPerceptionTracking {
            List {
                bufferSection
                audioSessionSection
                connectionSection
                systemSection
            }
            .listStyle(.insetGrouped)
        }
    }

    private var bufferSection: some View {
        let snap = model.audioSnapshot
        let hasMedia = snap?.title != nil
        let current = max(snap?.currentTime ?? 0, 0)
        let bufferedEnd = max(snap?.bufferedTime ?? 0, 0)
        let ahead = max(bufferedEnd - current, 0)
        let health = bufferHealth(snap, hasMedia: hasMedia)
        let recovery = recoverySummary(snap?.recoveryState)

        return Section {
            DebugMetricRow(
                title: t.t("native.debug.info.buffer.playerState"),
                value: playerStateLabel(snap?.status),
                dotColor: playerStateColor(snap?.status)
            )
            DebugMetricRow(
                title: t.t("native.debug.info.buffer.health"),
                value: health.label,
                dotColor: health.color
            )
            DebugMetricRow(
                title: t.t("native.debug.info.buffer.bufferedTime"),
                value: t.t("native.debug.info.buffer.bufferedDetail", [
                    "ahead": DebugViewModel.formatClock(ahead),
                    "end": DebugViewModel.formatClock(bufferedEnd),
                ])
            )
            DebugMetricRow(
                title: t.t("native.debug.info.buffer.sourceMode"),
                value: sourceModeLabel(snap)
            )
            DebugMetricRow(
                title: t.t("native.debug.info.buffer.recovery"),
                value: recovery.label,
                dotColor: recovery.color
            )
        } header: {
            Text(t.t("native.debug.info.buffer.section"))
        } footer: {
            Text(t.t("native.debug.info.buffer.footer"))
        }
    }

    private var audioSessionSection: some View {
        let session = model.sessionSnapshot
        let routes = session?.outputRoutes ?? []
        let routeText = routes.isEmpty
            ? t.t("native.debug.info.audio.noRoute")
            : routes.map { "\(friendlyPortType($0.portType)) · \($0.name)" }.joined(separator: ", ")

        return Section {
            DebugMetricRow(
                title: t.t("native.debug.info.audio.outputRoute"),
                value: routeText
            )
            DebugMetricRow(
                title: t.t("native.debug.info.audio.categoryMode"),
                value: friendlySessionPolicy(session)
            )
            DebugMetricRow(
                title: t.t("native.debug.info.audio.volume"),
                value: session.map { String(format: "%.0f%%", $0.outputVolume * 100) } ?? "—"
            )
            DebugMetricRow(
                title: t.t("native.debug.info.audio.sampleRate"),
                value: session.map { "\(Int($0.sampleRate)) Hz" } ?? "—"
            )
            DebugMetricRow(
                title: t.t("native.debug.info.audio.latency"),
                value: session.map { String(format: "%.1f ms", $0.outputLatency * 1000) } ?? "—"
            )
            DebugMetricRow(
                title: t.t("native.debug.info.audio.ioBuffer"),
                value: session.map { String(format: "%.1f ms", $0.ioBufferDuration * 1000) } ?? "—"
            )
            DebugMetricRow(
                title: t.t("native.debug.info.audio.otherAudio"),
                value: t.t(session?.isOtherAudioPlaying == true ? "native.debug.common.yes" : "native.debug.common.no")
            )
        } header: {
            Text(t.t("native.debug.info.audio.section"))
        } footer: {
            Text(t.t("native.debug.info.audio.footer"))
        }
    }

    private var connectionSection: some View {
        Section {
            if let conn = model.connectionSnapshot {
                DebugMetricRow(
                    title: t.t("native.debug.info.connection.server"),
                    value: conn.serverUrl,
                    copyTitle: t.t("native.debug.common.copy"),
                    copyable: { model.copyToClipboard(conn.serverUrl) }
                )
                DebugMetricRow(
                    title: t.t("native.debug.info.connection.user"),
                    value: conn.username
                )
                DebugMetricRow(
                    title: t.t("native.debug.info.connection.serverType"),
                    value: conn.serverType.isEmpty ? "Subsonic" : conn.serverType.capitalized
                )
                DebugMetricRow(
                    title: t.t("native.debug.info.connection.auth"),
                    value: "\(conn.authType) · API \(conn.protocolVersion)"
                )
                if let fallback = conn.fallbackUrl, !fallback.isEmpty {
                    DebugMetricRow(
                        title: t.t("native.debug.info.connection.fallback"),
                        value: fallback,
                        copyTitle: t.t("native.debug.common.copy"),
                        copyable: { model.copyToClipboard(fallback) }
                    )
                }
            } else {
                Text(t.t("native.debug.info.connection.notSignedIn"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if let ts = model.tailscaleSnapshot {
                let tsSummary = tailscaleSummary(ts)
                DebugMetricRow(
                    title: t.t("native.debug.info.connection.tailscale"),
                    value: tsSummary.label,
                    dotColor: tsSummary.color
                )
            }
        } header: {
            Text(t.t("native.debug.info.connection.section"))
        } footer: {
            Text(t.t("native.debug.info.connection.footer"))
        }
    }

    private var systemSection: some View {
        let sys = model.systemSnapshot
        let thermal = thermalSummary(sys?.thermalState ?? .nominal)

        return Section {
            DebugMetricRow(
                title: t.t("native.debug.info.system.appVersion"),
                value: sys.map { "\($0.appVersion) (\($0.buildNumber))" } ?? "—"
            )
            DebugMetricRow(
                title: t.t("native.debug.info.system.osVersion"),
                value: sys.map { "\($0.osName) \($0.osVersion) · \($0.deviceModel)" } ?? "—"
            )
            DebugMetricRow(
                title: t.t("native.debug.info.system.memory"),
                value: sys.map {
                    t.t("native.debug.info.system.memoryDetail", [
                        "used": String(format: "%.1f", $0.memoryUsageMB),
                        "total": "\($0.physicalMemoryMB)",
                    ])
                } ?? "—"
            )
            DebugMetricRow(
                title: t.t("native.debug.info.system.thermal"),
                value: thermal.label,
                dotColor: thermal.color
            )
            DebugMetricRow(
                title: t.t("native.debug.info.system.lowPower"),
                value: t.t(sys?.isLowPowerModeEnabled == true ? "native.debug.common.on" : "native.debug.common.off"),
                dotColor: sys?.isLowPowerModeEnabled == true ? .orange : .green
            )
        } header: {
            Text(t.t("native.debug.info.system.section"))
        } footer: {
            Text(t.t("native.debug.info.system.footer"))
        }
    }

    private func playerStateLabel(_ status: String?) -> String {
        switch status {
        case "playing": return t.t("native.debug.playback.status.playing")
        case "buffering", "loading": return t.t("native.debug.playback.status.buffering")
        case "paused": return t.t("native.debug.playback.status.paused")
        case "failed": return t.t("native.debug.playback.status.failed")
        default: return t.t("native.debug.playback.status.idle")
        }
    }

    private func playerStateColor(_ status: String?) -> Color {
        switch status {
        case "playing": return .green
        case "buffering", "loading": return .orange
        case "failed": return .red
        default: return .secondary
        }
    }

    private func bufferHealth(_ snap: AudioDebugSnapshot?, hasMedia: Bool) -> (label: String, color: Color) {
        guard hasMedia, let snap else {
            return (t.t("native.debug.info.buffer.health.idle"), .secondary)
        }
        if snap.sourceKind == "native-file" {
            return (t.t("native.debug.info.buffer.health.healthy"), .green)
        }
        if snap.bufferEmpty {
            return (t.t("native.debug.info.buffer.health.empty"), .red)
        }
        if snap.likelyToKeepUp {
            return (t.t("native.debug.info.buffer.health.healthy"), .green)
        }
        return (t.t("native.debug.info.buffer.health.low"), .orange)
    }

    private func sourceModeLabel(_ snap: AudioDebugSnapshot?) -> String {
        guard let snap, snap.title != nil else { return "—" }
        if snap.isRadio { return t.t("native.debug.playback.source.radio") }
        switch snap.sourceKind {
        case "native-file": return t.t("native.debug.playback.source.local")
        case "stream": return t.t("native.debug.playback.source.stream")
        default: return snap.sourceKind ?? "—"
        }
    }

    private func recoverySummary(_ raw: String?) -> (label: String, color: Color) {
        let state = raw ?? "idle"
        if state == "idle" {
            return (t.t("native.debug.info.buffer.recovery.idle"), .green)
        }
        if state == "gaveUp" {
            return (t.t("native.debug.info.buffer.recovery.gaveUp"), .red)
        }
        if state == "retrying stream" {
            return (t.t("native.debug.info.buffer.recovery.retrying"), .orange)
        }
        if state.hasPrefix("level1"), let count = extractAttempt(state) {
            return (t.t("native.debug.info.buffer.recovery.level1", ["count": count]), .orange)
        }
        if state.hasPrefix("level2"), let count = extractAttempt(state) {
            return (t.t("native.debug.info.buffer.recovery.level2", ["count": count]), .orange)
        }
        return (state, .orange)
    }

    private func extractAttempt(_ text: String) -> String? {
        let digits = text.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
        return digits.isEmpty ? nil : digits
    }

    private func friendlyPortType(_ raw: String) -> String {
        switch raw {
        case AVAudioSession.Port.builtInSpeaker.rawValue: return t.t("native.debug.info.audio.port.speaker")
        case AVAudioSession.Port.builtInReceiver.rawValue: return t.t("native.debug.info.audio.port.receiver")
        case AVAudioSession.Port.headphones.rawValue: return t.t("native.debug.info.audio.port.headphones")
        case AVAudioSession.Port.bluetoothA2DP.rawValue: return t.t("native.debug.info.audio.port.bluetooth")
        case AVAudioSession.Port.bluetoothHFP.rawValue: return t.t("native.debug.info.audio.port.bluetoothHfp")
        case AVAudioSession.Port.bluetoothLE.rawValue: return t.t("native.debug.info.audio.port.bluetoothLe")
        case AVAudioSession.Port.airPlay.rawValue: return "AirPlay"
        case AVAudioSession.Port.carAudio.rawValue: return "CarPlay"
        case AVAudioSession.Port.usbAudio.rawValue: return "USB"
        case AVAudioSession.Port.HDMI.rawValue: return "HDMI"
        default:
            return raw.replacingOccurrences(of: "AVAudioSessionPort", with: "")
        }
    }

    private func friendlySessionPolicy(_ session: AudioSessionSnapshot?) -> String {
        guard let session else { return "—" }
        let category = session.category.replacingOccurrences(of: "AVAudioSessionCategory", with: "")
        let mode = session.mode.replacingOccurrences(of: "AVAudioSessionMode", with: "")
        return "\(category) · \(mode)"
    }

    private func tailscaleSummary(_ ts: TailscaleDebugSnapshot) -> (label: String, color: Color) {
        if !ts.isSupported {
            return (t.t("native.debug.info.connection.tailscale.unavailable"), .secondary)
        }
        if !ts.isEnabled {
            return (t.t("native.debug.info.connection.tailscale.disabled"), .secondary)
        }
        let subnetNote = t.t(
            ts.acceptSubnetRoutes
                ? "native.debug.info.connection.tailscale.subnetsOn"
                : "native.debug.info.connection.tailscale.subnetsOff"
        )
        let state = ts.status?.state ?? .disconnected
        let stateText: String
        let color: Color
        switch state {
        case .connected:
            stateText = t.t("native.tailscale.connected")
            color = .green
        case .connecting:
            stateText = t.t("native.tailscale.connecting")
            color = .orange
        case .needsLogin:
            stateText = t.t("native.tailscale.needsLogin")
            color = .orange
        case .needsApproval:
            stateText = t.t("native.tailscale.needsApproval")
            color = .orange
        case .failed:
            stateText = t.t("native.tailscale.failed")
            color = .red
        case .disconnected:
            stateText = t.t("native.tailscale.disconnected")
            color = .secondary
        }
        let host = ts.status?.hostname ?? ""
        let prefix = host.isEmpty ? stateText : "\(stateText) (\(host))"
        return ("\(prefix) · \(subnetNote)", color)
    }

    private func thermalSummary(_ state: ProcessInfo.ThermalState) -> (label: String, color: Color) {
        switch state {
        case .nominal: return (t.t("native.debug.info.system.thermal.nominal"), .green)
        case .fair: return (t.t("native.debug.info.system.thermal.fair"), .yellow)
        case .serious: return (t.t("native.debug.info.system.thermal.serious"), .orange)
        case .critical: return (t.t("native.debug.info.system.thermal.critical"), .red)
        @unknown default: return ("—", .secondary)
        }
    }
}

// MARK: - Artwork Tab

private struct DebugArtworkTab: View {
    let model: DebugViewModel
    let t: Localizer

    var body: some View {
        WithPerceptionTracking {
            List {
                overviewSection
                depthPreviewSection
                modelsSection
                pipelineSections
                phasesSection
            }
            .listStyle(.insetGrouped)
        }
    }

    private var overviewSection: some View {
        let options = model.artworkOptions
        let effective = model.artworkEffectiveTier?.uppercased() ?? t.t("native.debug.artwork.effectivePaused")
        let policy = artworkPolicySummary(model.artworkGenerationReason)

        return Section {
            DebugMetricRow(
                title: t.t("native.debug.artwork.immersive"),
                value: t.t(options.immersiveEnabled ? "native.debug.common.enabled" : "native.debug.common.disabled"),
                dotColor: options.immersiveEnabled ? .green : .secondary
            )
            DebugMetricRow(
                title: t.t("native.debug.artwork.dynamic"),
                value: t.t(options.dynamicEnabled ? "native.debug.common.enabled" : "native.debug.common.disabled"),
                dotColor: options.dynamicEnabled ? .green : .secondary
            )
            DebugMetricRow(
                title: t.t("native.debug.artwork.quality"),
                value: t.t("native.debug.artwork.qualityDetail", [
                    "requested": options.quality.uppercased(),
                    "effective": effective,
                ])
            )
            DebugMetricRow(
                title: t.t("native.debug.artwork.policy"),
                value: policy.label,
                dotColor: policy.color
            )
            DebugMetricRow(
                title: t.t("native.debug.artwork.protection"),
                value: t.t(options.resourceProtectionEnabled
                    ? "native.debug.artwork.protection.on"
                    : "native.debug.artwork.protection.off"),
                dotColor: options.resourceProtectionEnabled ? .green : .orange
            )
            DebugMetricRow(
                title: t.t("native.debug.artwork.motionParams"),
                value: t.t("native.debug.artwork.motionDetail", [
                    "amp": String(format: "%g", options.motionAmplitude),
                    "speed": String(format: "%g", options.motionSpeed),
                    "duration": String(format: "%.1f", options.motionParameters.duration),
                ])
            )
            DebugMetricRow(
                title: t.t("native.debug.artwork.renderer"),
                value: model.artworkRendererState
            )
        } header: {
            Text(t.t("native.debug.artwork.overview.section"))
        } footer: {
            Text(t.t("native.debug.artwork.overview.footer"))
        }
    }

    private var depthPreviewSection: some View {
        Section {
            if let depth = model.artworkDepthPreview {
                Button {
                    model.showingDepthPreview = true
                } label: {
                    HStack(spacing: 12) {
                        Image(uiImage: UIImage(cgImage: depth))
                            .resizable()
                            .scaledToFill()
                            .frame(width: 52, height: 52)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 0.5)
                            )
                        VStack(alignment: .leading, spacing: 3) {
                            let availableText = t.t("native.debug.artwork.depth.available")
                            Text(t.t("native.debug.artwork.depth.inspect"))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Text("\(depth.width)×\(depth.height) · \(availableText)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 2)
                }
            } else {
                DebugEmptyRow(
                    systemImage: "square.3.layers.3d.down.left",
                    message: t.t("native.debug.artwork.depth.empty")
                )
            }
        } header: {
            Text(t.t("native.debug.artwork.depth.section"))
        } footer: {
            Text(t.t("native.debug.artwork.depth.footer"))
        }
    }

    private var modelsSection: some View {
        Section {
            ForEach(model.artworkModelStates, id: \.tier) { state in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.tier.rawValue.uppercased())
                            .font(.subheadline.weight(.semibold))
                        Text(modelDescription(state.tier))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    DebugStatusPill(
                        text: t.t(state.ready ? "native.debug.artwork.models.ready" : "native.debug.artwork.models.notReady"),
                        systemImage: state.ready ? "checkmark.circle.fill" : "arrow.down.circle",
                        color: state.ready ? .green : .secondary
                    )
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text(t.t("native.debug.artwork.models.section"))
        } footer: {
            Text(t.t("native.debug.artwork.models.footer"))
        }
    }

    @ViewBuilder
    private var pipelineSections: some View {
        if model.artworkVariants.isEmpty {
            Section {
                DebugEmptyRow(
                    systemImage: "photo.stack",
                    message: t.t("native.debug.artwork.pipeline.empty")
                )
            } header: {
                Text(t.t("native.debug.artwork.pipeline.section", ["format": "1:1 / 3:4"]))
            } footer: {
                Text(t.t("native.debug.artwork.pipeline.footer"))
            }
        } else {
            ForEach(model.artworkVariants) { variant in
                Section {
                    ForEach(variant.rows, id: \.key) { row in
                        DebugMetricRow(title: row.label, value: row.value)
                    }
                } header: {
                    Text(t.t("native.debug.artwork.pipeline.section", ["format": variant.title]))
                } footer: {
                    if variant.id == model.artworkVariants.last?.id {
                        Text(t.t("native.debug.artwork.pipeline.footer"))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var phasesSection: some View {
        if !model.artworkPhases.isEmpty {
            Section {
                ForEach(model.artworkPhases) { phase in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(phase.phase)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text(phase.elapsed)
                                .font(.caption.monospacedDigit().weight(.medium))
                                .foregroundStyle(Color.accentColor)
                        }
                        Text(phase.memory)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        if !phase.detail.isEmpty {
                            Text(phase.detail)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text(t.t("native.debug.artwork.phases.section"))
            } footer: {
                Text(t.t("native.debug.artwork.phases.footer"))
            }
        }
    }

    private func artworkPolicySummary(_ reason: String) -> (label: String, color: Color) {
        switch reason {
        case "ready": return (t.t("native.debug.artwork.policy.ready"), .green)
        case "background": return (t.t("native.debug.artwork.policy.background"), .secondary)
        case "thermal": return (t.t("native.debug.artwork.policy.thermal"), .red)
        case "lowPower": return (t.t("native.debug.artwork.policy.lowPower"), .orange)
        case "reduceMotion": return (t.t("native.debug.artwork.policy.reduceMotion"), .orange)
        case "memoryPressure": return (t.t("native.debug.artwork.policy.memoryPressure"), .red)
        default: return (reason, .secondary)
        }
    }

    private func modelDescription(_ tier: LockScreenArtworkTier) -> String {
        switch tier {
        case .fp16: return t.t("native.debug.artwork.models.fp16Desc")
        case .p8: return t.t("native.debug.artwork.models.p8Desc")
        case .p6: return t.t("native.debug.artwork.models.p6Desc")
        }
    }
}

private struct DebugArtworkDepthSheet: View {
    let image: CGImage?
    let t: Localizer
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if let image {
                    Image(uiImage: UIImage(cgImage: image))
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
                        .padding(.horizontal, 16)
                    Text("\(image.width) × \(image.height) px")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(t.t("native.debug.artwork.depth.sheetHint"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                } else {
                    Text(t.t("native.debug.artwork.depth.empty"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle(t.t("native.debug.artwork.depth.sheetTitle"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(t.t("native.debug.logs.done")) { dismiss() }
                }
            }
        }
    }
}

// MARK: - Logs Tab

private struct DebugLogsTab: View {
    let model: DebugViewModel
    let t: Localizer
    let onShareText: (String) -> Void

    var body: some View {
        WithPerceptionTracking {
            @Perception.Bindable var bindableModel = model
            VStack(spacing: 0) {
                filterBar
                Divider()
                if model.filteredLogEntries.isEmpty {
                    Spacer()
                    VStack(spacing: 10) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text(t.t("native.debug.logs.emptyTitle"))
                            .font(.headline)
                        Text(t.t("native.debug.logs.emptySubtitle"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                    Spacer()
                } else {
                    List {
                        Section {
                            ForEach(model.filteredLogEntries) { item in
                                logRow(item)
                            }
                        } footer: {
                            Text(t.t("native.debug.logs.tapHint"))
                        }
                    }
                    .listStyle(.insetGrouped)
                    .scrollDismissesKeyboard(.interactively)
                }
                if model.isSelectingLogs {
                    selectionToolbar
                }
            }
            .confirmationDialog(
                t.t("native.debug.logs.clearConfirmTitle"),
                isPresented: $bindableModel.showingClearLogsConfirmation,
                titleVisibility: .visible
            ) {
                Button(t.t("native.debug.logs.clear"), role: .destructive) {
                    model.clearLogs()
                }
                Button(t.t("generic.cancel"), role: .cancel) {}
            } message: {
                Text(t.t("native.debug.logs.clearConfirmMessage"))
            }
        }
    }

    private var filterBar: some View {
        WithPerceptionTracking {
            @Perception.Bindable var bindableModel = model
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                            .font(.subheadline)
                        TextField(
                            t.t("native.debug.logs.searchPlaceholder"),
                            text: $bindableModel.logSearchText
                        )
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.subheadline)
                        if !model.logSearchText.isEmpty {
                            Button {
                                model.logSearchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .padding(.horizontal, 16)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(NativeLogger.Entry.Level.allCases, id: \.self) { level in
                            let isActive = model.activeLogLevels.contains(level)
                            let count = model.levelCounts[level, default: 0]
                            Button {
                                model.toggleLevel(level)
                            } label: {
                                HStack(spacing: 4) {
                                    Circle()
                                        .fill(levelColor(level))
                                        .frame(width: 7, height: 7)
                                    Text("\(level.rawValue.uppercased()) (\(count))")
                                        .font(.caption.weight(.semibold))
                                        .monospacedDigit()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    isActive
                                        ? levelColor(level).opacity(0.16)
                                        : Color(uiColor: .secondarySystemGroupedBackground),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule().strokeBorder(
                                        isActive ? levelColor(level).opacity(0.45) : Color.secondary.opacity(0.2),
                                        lineWidth: 0.75
                                    )
                                )
                                .foregroundStyle(isActive ? .primary : .secondary)
                            }
                            .buttonStyle(.plain)
                        }

                        if !model.allLogSources.isEmpty {
                            Menu {
                                Button {
                                    model.toggleAllSources()
                                } label: {
                                    if model.areAllSourcesSelected {
                                        Label(t.t("native.debug.logs.unselectAll"), systemImage: "xmark.circle")
                                    } else {
                                        Label(t.t("native.debug.logs.selectAll"), systemImage: "checkmark.circle")
                                    }
                                }
                                Divider()
                                ForEach(model.allLogSources, id: \.self) { source in
                                    Button {
                                        model.toggleSource(source)
                                    } label: {
                                        let selected = model.activeLogSources.contains(source)
                                        if selected {
                                            Label(source, systemImage: "checkmark")
                                        } else {
                                            Text(source)
                                        }
                                    }
                                }
                            } label: {
                                let allSelected = model.activeLogSources.count == model.allLogSources.count
                                let sourcesLabel = t.t("native.debug.logs.sourcesMenu")
                                HStack(spacing: 4) {
                                    Image(systemName: "line.3.horizontal.decrease.circle")
                                    Text(allSelected
                                        ? t.t("native.debug.logs.allSources")
                                        : "\(sourcesLabel) (\(model.activeLogSources.count)/\(model.allLogSources.count))")
                                }
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    allSelected
                                        ? Color(uiColor: .secondarySystemGroupedBackground)
                                        : Color.accentColor.opacity(0.16),
                                    in: Capsule()
                                )
                                .foregroundStyle(allSelected ? .primary : Color.accentColor)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }

                HStack(spacing: 12) {
                    Text(t.t("native.debug.logs.countSummary", [
                        "shown": "\(model.filteredLogEntries.count)",
                        "total": "\(model.allLogEntries.count)",
                    ]))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                    Spacer()

                    if !model.filteredLogEntries.isEmpty {
                        Button(t.t(model.isSelectingLogs ? "native.debug.logs.done" : "native.debug.logs.select")) {
                            if model.isSelectingLogs {
                                model.exitSelectionMode()
                            } else {
                                model.enterSelectionMode()
                            }
                        }
                        .font(.caption.weight(.medium))

                        if !model.isSelectingLogs {
                            Button(t.t("native.debug.logs.copyAll")) {
                                model.copyToClipboard(model.formattedFilteredLogs())
                            }
                            .font(.caption.weight(.medium))

                            Button {
                                onShareText(model.formattedFilteredLogs())
                            } label: {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.caption)
                            }
                        }
                    }

                    if !model.allLogEntries.isEmpty && !model.isSelectingLogs {
                        Button(t.t("native.debug.logs.clear"), role: .destructive) {
                            model.showingClearLogsConfirmation = true
                        }
                        .font(.caption.weight(.medium))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
            }
            .padding(.top, 4)
            .background(Color(uiColor: .systemGroupedBackground))
        }
    }

    private func logRow(_ item: DebugViewModel.IndexedLogEntry) -> some View {
        let entry = item.entry
        let isExpanded = model.expandedLogIDs.contains(item.id)
        let isSelected = model.selectedLogIDs.contains(item.id)

        return Button {
            if model.isSelectingLogs {
                model.toggleLogSelection(item.id)
            } else {
                withAnimation(.easeInOut(duration: 0.15)) {
                    model.toggleLogExpansion(item.id)
                }
            }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                if model.isSelectingLogs {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                        .font(.body)
                        .padding(.top, 2)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(entry.level.rawValue.uppercased())
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(levelColor(entry.level))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(levelColor(entry.level).opacity(0.14), in: Capsule())

                        if !entry.source.isEmpty {
                            Text(entry.source)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.12), in: Capsule())
                        }

                        Spacer()

                        Text(DebugViewModel.displayTimeFormatter.string(from: entry.timestamp))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }

                    Text(entry.message)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(isExpanded ? nil : 3)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                model.copyToClipboard(model.formatLogEntry(entry))
            } label: {
                Label(t.t("native.debug.common.copy"), systemImage: "doc.on.doc")
            }
            if !model.isSelectingLogs {
                Button {
                    model.enterSelectionMode(initialID: item.id)
                } label: {
                    Label(t.t("native.debug.logs.select"), systemImage: "checkmark.circle")
                }
            }
        }
    }

    private var selectionToolbar: some View {
        HStack {
            Button(t.t(model.areAllFilteredLogsSelected ? "native.debug.logs.unselectAll" : "native.debug.logs.selectAll")) {
                model.toggleSelectAllFilteredLogs()
            }
            .font(.subheadline)
            Spacer()
            Button(t.t("native.debug.logs.copySelected", ["count": "\(model.selectedLogIDs.count)"])) {
                model.copyToClipboard(model.formattedSelectedLogs())
                model.exitSelectionMode()
            }
            .font(.subheadline.weight(.semibold))
            .disabled(model.selectedLogIDs.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .overlay(alignment: .top) { Divider() }
    }

    private func levelColor(_ level: NativeLogger.Entry.Level) -> Color {
        switch level {
        case .error: return .red
        case .warn: return .orange
        case .info: return .blue
        case .debug: return .secondary
        }
    }
}

// MARK: - Shared Components

private struct DebugStatusPill: View {
    let text: String
    let systemImage: String
    let color: Color

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(color.opacity(0.14), in: Capsule())
    }
}

private struct DebugMetricRow: View {
    let title: String
    let value: String
    var dotColor: Color?
    var copyTitle: String = "Copy"
    var copyable: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 7, height: 7)
                }
                Text(value)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.trailing)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 1)
        .contextMenu {
            if let copyable {
                Button {
                    copyable()
                } label: {
                    Label(copyTitle, systemImage: "doc.on.doc")
                }
            }
        }
    }
}

private struct DebugEmptyRow: View {
    let systemImage: String
    let message: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
    }
}

#endif
