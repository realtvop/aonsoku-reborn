#if canImport(UIKit)

import AVFoundation
import Perception
import SwiftUI
import UIKit

/// Hosts the native player debug panel (`Playback`, `Diagnostics`, `Artwork`, `Logs`)
/// over `DebugDataProvider` and `NativeLogger`.
public final class DebugViewController: UIViewController {
    private let model: DebugViewModel
    private var hostingController: UIHostingController<DebugRootView>?
    private var refreshTimer: Timer?
    private var copiedDismissTask: Task<Void, Never>?

    private lazy var autoRefreshButton = UIBarButtonItem(
        image: UIImage(systemName: "pause.circle"),
        style: .plain,
        target: self,
        action: #selector(toggleAutoRefreshTapped)
    )
    private lazy var refreshButton = UIBarButtonItem(
        barButtonSystemItem: .refresh,
        target: self,
        action: #selector(refreshTapped)
    )
    private lazy var exportButton = UIBarButtonItem(
        image: UIImage(systemName: "ellipsis.circle"),
        menu: nil
    )

    public init(
        audioService: AudioService = AppServices.shared.audio,
        player: PlayerStore? = nil,
        session: SessionStore? = nil,
        localizer: Localizer? = nil
    ) {
        let dataProvider = DebugDataProvider(
            audioService: audioService,
            player: player,
            session: session
        )
        self.model = DebugViewModel(
            dataProvider: dataProvider,
            localizer: localizer ?? Localizer()
        )
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        let dataProvider = DebugDataProvider(audioService: AppServices.shared.audio)
        self.model = DebugViewModel(dataProvider: dataProvider, localizer: Localizer())
        super.init(coder: coder)
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = model.t("native.debug.title")
        view.backgroundColor = .systemGroupedBackground

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .close,
            target: self,
            action: #selector(closeTapped)
        )
        configureNavigationButtons()

        let rootView = DebugRootView(
            model: model,
            localizer: model.localizer,
            onShareText: { [weak self] text in
                self?.presentShareSheet(for: text)
            },
            onResumeAutoRefresh: { [weak self] in
                guard let self, self.model.isAutoRefreshPaused else { return }
                self.toggleAutoRefreshTapped()
            }
        )
        let host = UIHostingController(rootView: rootView)
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.backgroundColor = .clear
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
        hostingController = host

        model.refresh()
        startAutoRefresh()
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if isViewLoaded, !model.isAutoRefreshPaused, refreshTimer == nil {
            model.refresh()
            startAutoRefresh()
        }
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopAutoRefresh()
    }

    private func configureNavigationButtons() {
        updateAutoRefreshButton()
        exportButton.menu = UIMenu(children: [
            UIAction(
                title: model.t("native.debug.actions.copyReport"),
                image: UIImage(systemName: "doc.on.doc")
            ) { [weak self] _ in
                guard let self else { return }
                self.model.copyToClipboard(self.model.buildDiagnosticReport())
            },
            UIAction(
                title: model.t("native.debug.actions.shareReport"),
                image: UIImage(systemName: "square.and.arrow.up")
            ) { [weak self] _ in
                guard let self else { return }
                self.presentShareSheet(for: self.model.buildDiagnosticReport())
            },
        ])
        navigationItem.rightBarButtonItems = [exportButton, refreshButton, autoRefreshButton]
    }

    private func updateAutoRefreshButton() {
        let paused = model.isAutoRefreshPaused
        autoRefreshButton.image = UIImage(systemName: paused ? "play.circle" : "pause.circle")
        autoRefreshButton.tintColor = paused ? .systemOrange : nil
        autoRefreshButton.accessibilityLabel = model.t(
            paused ? "native.debug.actions.resumeRefresh" : "native.debug.actions.pauseRefresh"
        )
        refreshButton.accessibilityLabel = model.t("native.debug.actions.refresh")
    }

    private func startAutoRefresh() {
        guard !model.isAutoRefreshPaused else { return }
        stopAutoRefresh()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.model.refresh()
            }
        }
    }

    private func stopAutoRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }

    @objc private func refreshTapped() {
        model.refresh()
    }

    @objc private func toggleAutoRefreshTapped() {
        model.setAutoRefreshPaused(!model.isAutoRefreshPaused)
        if model.isAutoRefreshPaused {
            stopAutoRefresh()
        } else {
            model.refresh()
            startAutoRefresh()
        }
        updateAutoRefreshButton()
    }

    private func presentShareSheet(for text: String) {
        let activity = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        activity.popoverPresentationController?.barButtonItem = exportButton
        present(activity, animated: true)
    }
}

// MARK: - View Model

@MainActor
@Perceptible
final class DebugViewModel {
    enum Tab: Int, CaseIterable, Identifiable {
        case playback, info, artwork, logs
        var id: Int { rawValue }
    }

    struct IndexedLogEntry: Identifiable, Hashable {
        let id: String
        let entry: NativeLogger.Entry

        static func == (lhs: IndexedLogEntry, rhs: IndexedLogEntry) -> Bool {
            lhs.id == rhs.id
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(id)
        }
    }

    struct ArtworkSectionData: Identifiable {
        let id: String
        let title: String
        let rows: [(key: String, label: String, value: String)]
    }

    struct ArtworkPhaseData: Identifiable {
        let id: String
        let phase: String
        let elapsed: String
        let memory: String
        let detail: String
    }

    var selectedTab: Tab = .playback
    var isAutoRefreshPaused = false
    var showingDepthPreview = false
    var showingClearLogsConfirmation = false
    var copiedBannerVisible = false

    // Snapshots
    var audioSnapshot: AudioDebugSnapshot?
    var connectionSnapshot: ConnectionDebugSnapshot?
    var sessionSnapshot: AudioSessionSnapshot?
    var systemSnapshot: SystemDebugSnapshot?
    var tailscaleSnapshot: TailscaleDebugSnapshot?

    // Artwork diagnostics
    var artworkOptions = LockScreenArtworkOptions()
    var artworkEffectiveTier: String?
    var artworkGenerationReason = "ready"
    var artworkAllowsPlayback = true
    var artworkRendererState = ""
    var artworkPhysicalMemoryMB: UInt64 = 0
    var artworkModelStates: [(tier: LockScreenArtworkTier, ready: Bool)] = []
    var artworkVariants: [ArtworkSectionData] = []
    var artworkPhases: [ArtworkPhaseData] = []
    var artworkDepthPreview: CGImage?

    // Logs
    var allLogEntries: [IndexedLogEntry] = []
    var filteredLogEntries: [IndexedLogEntry] = []
    var logSearchText = "" {
        didSet { applyLogFilter() }
    }
    var activeLogLevels: Set<NativeLogger.Entry.Level> = Set(NativeLogger.Entry.Level.allCases) {
        didSet { applyLogFilter() }
    }
    var activeLogSources: Set<String> = [] {
        didSet { applyLogFilter() }
    }
    var allLogSources: [String] = []
    var isSelectingLogs = false
    var selectedLogIDs: Set<String> = []
    var expandedLogIDs: Set<String> = []
    var levelCounts: [NativeLogger.Entry.Level: Int] = [:]

    @PerceptionIgnored private var hasInitializedLogSources = false
    @PerceptionIgnored let dataProvider: DebugDataProvider
    @PerceptionIgnored let localizer: Localizer
    @PerceptionIgnored private var copiedTask: Task<Void, Never>?
    @PerceptionIgnored private var tailscaleTask: Task<Void, Never>?

    init(dataProvider: DebugDataProvider, localizer: Localizer) {
        self.dataProvider = dataProvider
        self.localizer = localizer
    }

    func t(_ key: String, _ args: [String: String] = [:]) -> String {
        localizer.t(key, args)
    }

    func setAutoRefreshPaused(_ paused: Bool) {
        isAutoRefreshPaused = paused
    }

    func refresh() {
        audioSnapshot = dataProvider.audioSnapshot()
        connectionSnapshot = dataProvider.connectionSnapshot()
        sessionSnapshot = dataProvider.audioSessionSnapshot()
        systemSnapshot = dataProvider.systemSnapshot()
        refreshArtwork()
        refreshLogs()

        tailscaleTask?.cancel()
        tailscaleTask = Task { [weak self] in
            guard let self else { return }
            let snapshot = await dataProvider.tailscaleSnapshot()
            guard !Task.isCancelled else { return }
            self.tailscaleSnapshot = snapshot
        }
    }

    func skipPrevious() {
        dataProvider.skipPrevious()
        refreshSoon()
    }

    func togglePlayPause() {
        dataProvider.playPause()
        refreshSoon()
    }

    func skipNext() {
        dataProvider.skipNext()
        refreshSoon()
    }

    private func refreshSoon() {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            self?.refresh()
        }
    }

    // MARK: - Artwork

    private func refreshArtwork() {
        let options = LockScreenArtworkSettings.shared.value
        let policy = LockScreenArtworkMotionPolicy.shared
        let manager = LockScreenArtworkModelManager.shared
        let snapshot = LockScreenArtworkDiagnostics.shared.snapshot()

        artworkOptions = options
        artworkEffectiveTier = policy.effectiveTier?.rawValue
        artworkGenerationReason = policy.generationReason
        artworkAllowsPlayback = policy.allowsPlayback
        artworkRendererState = LockScreenArtworkDiagnostics.shared.rendererState()
        artworkPhysicalMemoryMB = ProcessInfo.processInfo.physicalMemory / 1_048_576
        artworkModelStates = LockScreenArtworkTier.allCases.map {
            ($0, manager.modelURL($0) != nil)
        }
        artworkDepthPreview = LockScreenArtworkDiagnostics.shared.depthPreview()

        artworkVariants = snapshot.variants.keys.sorted().map { format in
            let fields = snapshot.variants[format] ?? [:]
            let rows = Self.orderedPipelineKeys(from: fields).map { key in
                (key: key, label: pipelineFieldLabel(key), value: fields[key] ?? "")
            }
            return ArtworkSectionData(id: format, title: format, rows: rows)
        }

        artworkPhases = snapshot.phases.keys.sorted().map { phase in
            let fields = snapshot.phases[phase] ?? [:]
            return ArtworkPhaseData(
                id: phase,
                phase: phase,
                elapsed: fields["elapsed"] ?? "—",
                memory: fields["memory"] ?? "—",
                detail: fields["detail"] ?? ""
            )
        }
    }

    private static let preferredPipelineOrder = [
        "state", "cache", "mode", "reason",
        "sourceQuality", "sourcePixels", "decodedPixels",
        "targetOrigin", "targetPixels", "outputPixels", "resolutionReason", "algorithm",
        "backend", "targetTier", "selectedTier", "policy",
        "publishedRevision", "publishedBackend", "publishedMode", "publishedReason",
        "motionAmplitude", "motionSpeed", "loopDuration", "textRegions",
        "systemVideo", "systemBackend", "bytes", "requestMs",
        "previewRequestedPixels", "videoRequestedPixels", "display", "asset",
    ]

    private static func orderedPipelineKeys(from fields: [String: String]) -> [String] {
        let known = preferredPipelineOrder.filter { fields[$0] != nil }
        let extra = fields.keys.filter { !preferredPipelineOrder.contains($0) }.sorted()
        return known + extra
    }

    func pipelineFieldLabel(_ key: String) -> String {
        switch key {
        case "state": return t("native.debug.artwork.field.state")
        case "cache": return t("native.debug.artwork.field.cache")
        case "mode": return t("native.debug.artwork.field.mode")
        case "reason": return t("native.debug.artwork.field.reason")
        case "sourceQuality": return t("native.debug.artwork.field.sourceQuality")
        case "sourcePixels": return t("native.debug.artwork.field.sourcePixels")
        case "decodedPixels": return t("native.debug.artwork.field.decodedPixels")
        case "targetOrigin": return t("native.debug.artwork.field.targetOrigin")
        case "targetPixels": return t("native.debug.artwork.field.targetPixels")
        case "outputPixels": return t("native.debug.artwork.field.outputPixels")
        case "resolutionReason": return t("native.debug.artwork.field.resolutionReason")
        case "algorithm": return t("native.debug.artwork.field.algorithm")
        case "backend": return t("native.debug.artwork.field.backend")
        case "targetTier": return t("native.debug.artwork.field.targetTier")
        case "selectedTier": return t("native.debug.artwork.field.selectedTier")
        case "policy": return t("native.debug.artwork.field.policy")
        case "publishedRevision": return t("native.debug.artwork.field.publishedRevision")
        case "publishedBackend": return t("native.debug.artwork.field.publishedBackend")
        case "publishedMode": return t("native.debug.artwork.field.publishedMode")
        case "publishedReason": return t("native.debug.artwork.field.publishedReason")
        case "motionAmplitude": return t("native.debug.artwork.field.motionAmplitude")
        case "motionSpeed": return t("native.debug.artwork.field.motionSpeed")
        case "loopDuration": return t("native.debug.artwork.field.loopDuration")
        case "textRegions": return t("native.debug.artwork.field.textRegions")
        case "systemVideo": return t("native.debug.artwork.field.systemVideo")
        case "systemBackend": return t("native.debug.artwork.field.systemBackend")
        case "bytes": return t("native.debug.artwork.field.bytes")
        case "requestMs": return t("native.debug.artwork.field.requestMs")
        case "previewRequestedPixels": return t("native.debug.artwork.field.previewRequestedPixels")
        case "videoRequestedPixels": return t("native.debug.artwork.field.videoRequestedPixels")
        case "display": return t("native.debug.artwork.field.display")
        case "asset": return t("native.debug.artwork.field.asset")
        default: return key
        }
    }

    // MARK: - Logs

    private func refreshLogs() {
        let raw = NativeLogger.shared.getEntries().reversed()
        var counts: [NativeLogger.Entry.Level: Int] = [:]
        var seenIDs: [String: Int] = [:]
        var indexed: [IndexedLogEntry] = []
        var sourcesSet = Set<String>()

        for entry in raw {
            counts[entry.level, default: 0] += 1
            if !entry.source.isEmpty {
                sourcesSet.insert(entry.source)
            }
            let base = "\(entry.timestamp.timeIntervalSince1970)-\(entry.level.rawValue)-\(entry.source)-\(entry.message.hashValue)"
            let occurrence = seenIDs[base, default: 0]
            seenIDs[base] = occurrence + 1
            indexed.append(IndexedLogEntry(id: "\(base)-\(occurrence)", entry: entry))
        }

        levelCounts = counts
        allLogEntries = indexed
        let sortedSources = sourcesSet.sorted()
        if !hasInitializedLogSources {
            hasInitializedLogSources = !sortedSources.isEmpty
            allLogSources = sortedSources
            activeLogSources = sourcesSet
        } else if sortedSources != allLogSources {
            let previousAll = Set(allLogSources)
            let wasSelectingAll = activeLogSources == previousAll
            allLogSources = sortedSources
            if wasSelectingAll {
                activeLogSources = sourcesSet
            } else {
                activeLogSources = activeLogSources.intersection(sourcesSet)
            }
        }
        applyLogFilter()
    }

    func applyLogFilter() {
        let needle = logSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filterBySource = !allLogSources.isEmpty && activeLogSources.count < allLogSources.count
        filteredLogEntries = allLogEntries.filter { item in
            let entry = item.entry
            guard activeLogLevels.contains(entry.level) else { return false }
            if filterBySource {
                if activeLogSources.isEmpty {
                    return false
                }
                if !entry.source.isEmpty && !activeLogSources.contains(entry.source) {
                    return false
                }
            }
            if !needle.isEmpty {
                let matchesMessage = entry.message.lowercased().contains(needle)
                let matchesSource = entry.source.lowercased().contains(needle)
                if !matchesMessage && !matchesSource { return false }
            }
            return true
        }
        if isSelectingLogs {
            selectedLogIDs.formIntersection(Set(filteredLogEntries.map(\.id)))
        }
    }

    func toggleLevel(_ level: NativeLogger.Entry.Level) {
        if activeLogLevels.contains(level) {
            if activeLogLevels.count > 1 {
                activeLogLevels.remove(level)
            }
        } else {
            activeLogLevels.insert(level)
        }
    }

    func toggleSource(_ source: String) {
        if activeLogSources.contains(source) {
            activeLogSources.remove(source)
        } else {
            activeLogSources.insert(source)
        }
    }

    var areAllSourcesSelected: Bool {
        !allLogSources.isEmpty && activeLogSources.count == allLogSources.count
    }

    func toggleAllSources() {
        if areAllSourcesSelected {
            activeLogSources.removeAll()
        } else {
            activeLogSources = Set(allLogSources)
        }
    }

    func toggleLogExpansion(_ id: String) {
        if expandedLogIDs.contains(id) {
            expandedLogIDs.remove(id)
        } else {
            expandedLogIDs.insert(id)
        }
    }

    func toggleLogSelection(_ id: String) {
        if selectedLogIDs.contains(id) {
            selectedLogIDs.remove(id)
        } else {
            selectedLogIDs.insert(id)
        }
    }

    func enterSelectionMode(initialID: String? = nil) {
        isSelectingLogs = true
        selectedLogIDs.removeAll()
        if let initialID {
            selectedLogIDs.insert(initialID)
        }
    }

    func exitSelectionMode() {
        isSelectingLogs = false
        selectedLogIDs.removeAll()
    }

    var areAllFilteredLogsSelected: Bool {
        !filteredLogEntries.isEmpty && selectedLogIDs.count == filteredLogEntries.count
    }

    func toggleSelectAllFilteredLogs() {
        if areAllFilteredLogsSelected {
            selectedLogIDs.removeAll()
        } else {
            selectedLogIDs = Set(filteredLogEntries.map(\.id))
        }
    }

    func clearLogs() {
        NativeLogger.shared.clear()
        hasInitializedLogSources = false
        allLogSources = []
        activeLogSources = []
        expandedLogIDs.removeAll()
        exitSelectionMode()
        refreshLogs()
    }

    func formatLogEntry(_ entry: NativeLogger.Entry) -> String {
        let time = Self.copyTimeFormatter.string(from: entry.timestamp)
        let src = entry.source.isEmpty ? "" : "[\(entry.source)] "
        return "\(time) \(entry.level.rawValue.uppercased()) \(src)\(entry.message)"
    }

    func formattedSelectedLogs() -> String {
        filteredLogEntries
            .filter { selectedLogIDs.contains($0.id) }
            .map { formatLogEntry($0.entry) }
            .joined(separator: "\n")
    }

    func formattedFilteredLogs() -> String {
        filteredLogEntries
            .map { formatLogEntry($0.entry) }
            .joined(separator: "\n")
    }

    func copyToClipboard(_ text: String) {
        UIPasteboard.general.string = text
        copiedTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) {
            copiedBannerVisible = true
        }
        copiedTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            guard let self, !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.2)) {
                self.copiedBannerVisible = false
            }
        }
    }

    func buildDiagnosticReport() -> String {
        var lines: [String] = []
        let timestamp = Self.copyTimeFormatter.string(from: Date())
        lines.append("=== Aonsoku iOS Diagnostic Report (\(timestamp)) ===")

        if let sys = systemSnapshot {
            lines.append("\n[App & Device]")
            lines.append("App: \(sys.appVersion) (\(sys.buildNumber))")
            lines.append("System: \(sys.osName) \(sys.osVersion) · \(sys.deviceModel)")
            lines.append("Memory: \(String(format: "%.1f", sys.memoryUsageMB)) MB / \(sys.physicalMemoryMB) MB RAM")
            lines.append("Thermal: \(sys.thermalState.rawValue) · Low Power: \(sys.isLowPowerModeEnabled)")
        }

        if let audio = audioSnapshot {
            lines.append("\n[Playback]")
            lines.append("Track: \(audio.title ?? "(idle)") — \(audio.artist ?? "")")
            lines.append("Status: \(audio.status) · Source: \(audio.sourceKind ?? "none")")
            lines.append("Time: \(Self.formatClock(audio.currentTime)) / \(Self.formatClock(audio.duration)) (Buffered: \(Self.formatClock(audio.bufferedTime)))")
            lines.append("Buffer: empty=\(audio.bufferEmpty) likelyToKeepUp=\(audio.likelyToKeepUp) recovery=\(audio.recoveryState)")
            lines.append("Queue: \(audio.queueItemCount) context, \(audio.userQueue.count) user")
        }

        if let session = sessionSnapshot {
            lines.append("\n[Audio Session]")
            lines.append("Category/Mode: \(session.category) / \(session.mode)")
            let routes = session.outputRoutes.map { "\($0.name) (\($0.portType))" }.joined(separator: ", ")
            lines.append("Routes: \(routes.isEmpty ? "none" : routes)")
            lines.append("Volume: \(Int(session.outputVolume * 100))% · SampleRate: \(Int(session.sampleRate)) Hz")
            lines.append("Latency: \(String(format: "%.1f", session.outputLatency * 1000)) ms · IO Buffer: \(String(format: "%.1f", session.ioBufferDuration * 1000)) ms")
        }

        if let conn = connectionSnapshot {
            lines.append("\n[Connection]")
            lines.append("Server: \(conn.serverUrl) (\(conn.serverType))")
            lines.append("User: \(conn.username) · Auth: \(conn.authType) · API: \(conn.protocolVersion)")
            if let fallback = conn.fallbackUrl {
                lines.append("Fallback: \(fallback)")
            }
        }

        let recentLogs = allLogEntries.prefix(60).map { formatLogEntry($0.entry) }
        if !recentLogs.isEmpty {
            lines.append("\n[Recent Logs (\(recentLogs.count))]")
            lines.append(contentsOf: recentLogs)
        }

        return lines.joined(separator: "\n")
    }

    static func formatClock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--:--" }
        let total = Int(seconds)
        let hours = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%d:%02d", mins, secs)
    }

    static let displayTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private static let copyTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()
}

#endif
