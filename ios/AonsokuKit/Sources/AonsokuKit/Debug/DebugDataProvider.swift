import Foundation

#if canImport(UIKit)
import AVFoundation
import UIKit
#endif

public struct QueueItemInfo: Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let duration: Double
    public let isCurrent: Bool

    public init(id: String, title: String, artist: String, duration: Double, isCurrent: Bool) {
        self.id = id
        self.title = title
        self.artist = artist
        self.duration = duration
        self.isCurrent = isCurrent
    }
}

public struct AudioDebugSnapshot: Sendable {
    public let title: String?
    public let artist: String?
    public let album: String?
    public let isPlaying: Bool
    public let status: String
    public let currentTime: Double
    public let duration: Double
    public let bufferedTime: Double
    public let sourceKind: String?
    public let bufferEmpty: Bool
    public let likelyToKeepUp: Bool
    public let recoveryState: String
    public let repeatMode: String
    public let shuffleEnabled: Bool
    public let queueIndex: Int
    public let queueItemCount: Int
    public let queue: [QueueItemInfo]
    public let userQueue: [QueueItemInfo]
    public let sourceName: String?
    public let isRadio: Bool
    public let isRemote: Bool
    public let remoteDeviceName: String?

    public init(
        title: String?,
        artist: String?,
        album: String?,
        isPlaying: Bool,
        status: String,
        currentTime: Double,
        duration: Double,
        bufferedTime: Double,
        sourceKind: String?,
        bufferEmpty: Bool,
        likelyToKeepUp: Bool,
        recoveryState: String,
        repeatMode: String,
        shuffleEnabled: Bool,
        queueIndex: Int,
        queueItemCount: Int,
        queue: [QueueItemInfo],
        userQueue: [QueueItemInfo],
        sourceName: String? = nil,
        isRadio: Bool = false,
        isRemote: Bool = false,
        remoteDeviceName: String? = nil
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.isPlaying = isPlaying
        self.status = status
        self.currentTime = currentTime
        self.duration = duration
        self.bufferedTime = bufferedTime
        self.sourceKind = sourceKind
        self.bufferEmpty = bufferEmpty
        self.likelyToKeepUp = likelyToKeepUp
        self.recoveryState = recoveryState
        self.repeatMode = repeatMode
        self.shuffleEnabled = shuffleEnabled
        self.queueIndex = queueIndex
        self.queueItemCount = queueItemCount
        self.queue = queue
        self.userQueue = userQueue
        self.sourceName = sourceName
        self.isRadio = isRadio
        self.isRemote = isRemote
        self.remoteDeviceName = remoteDeviceName
    }
}

public struct ConnectionDebugSnapshot: Sendable {
    public let serverUrl: String
    public let username: String
    public let authType: String
    public let protocolVersion: String
    public let serverType: String
    public let fallbackUrl: String?
    public var hasFallbackUrl: Bool { fallbackUrl != nil }
}

#if canImport(UIKit)
/// What `AVAudioSession` reports. macOS has no audio session, and the debug
/// screen that shows this is iOS-only.
struct AudioSessionSnapshot: Sendable {
    struct OutputRouteInfo: Sendable, Hashable {
        let name: String
        let portType: String
    }

    let category: String
    let mode: String
    let isOtherAudioPlaying: Bool
    let outputVolume: Float
    let sampleRate: Double
    let outputLatency: TimeInterval
    let ioBufferDuration: TimeInterval
    let outputRoutes: [OutputRouteInfo]
}

struct SystemDebugSnapshot: Sendable {
    let appVersion: String
    let buildNumber: String
    let osName: String
    let osVersion: String
    let deviceModel: String
    let memoryUsageMB: Double
    let physicalMemoryMB: UInt64
    let thermalState: ProcessInfo.ThermalState
    let isLowPowerModeEnabled: Bool
}

struct TailscaleDebugSnapshot: Sendable {
    let isSupported: Bool
    let isEnabled: Bool
    let acceptSubnetRoutes: Bool
    let status: TailscaleStatusSnapshot?
}
#endif

/// What the native player debug screens show: the playback snapshot, the
/// signed-in connection and memory use.
@MainActor
public final class DebugDataProvider {
    private let audioService: AudioService
    private weak var player: PlayerStore?
    private weak var session: SessionStore?

    public init(
        audioService: AudioService = AppServices.shared.audio,
        player: PlayerStore? = nil,
        session: SessionStore? = nil
    ) {
        self.audioService = audioService
        self.player = player
        self.session = session
    }

    private var corePlayer: PlayerStore? {
        guard let player = player ?? audioService.corePlayerStore, player.usesCoreForDebug else { return nil }
        return player
    }

    public func audioSnapshot() -> AudioDebugSnapshot? {
        corePlayer?.coreDebugSnapshot() ?? audioService.debugSnapshot()
    }

    /// The debug controls drive the player store, which routes to the core
    /// for songs and to the native player for radio.
    private var controlledPlayer: PlayerStore? { player ?? audioService.corePlayerStore }

    public func playPause() { controlledPlayer?.togglePlayPause() }

    public func skipNext() { controlledPlayer?.next() }

    public func skipPrevious() { controlledPlayer?.previous() }

    public func connectionSnapshot() -> ConnectionDebugSnapshot? {
        if let session {
            return session.account.map {
                ConnectionDebugSnapshot(
                    serverUrl: $0.activeUrl, username: $0.username, authType: $0.authType,
                    protocolVersion: $0.protocolVersion, serverType: $0.serverType, fallbackUrl: $0.fallbackUrl
                )
            }
        }
        guard let creds = KeychainManager.retrieve() else { return nil }
        return ConnectionDebugSnapshot(
            serverUrl: creds.serverUrl,
            username: creds.username,
            authType: creds.authType,
            protocolVersion: creds.protocolVersion,
            serverType: creds.serverType,
            fallbackUrl: creds.fallbackUrl
        )
    }

    #if canImport(UIKit)
    func audioSessionSnapshot() -> AudioSessionSnapshot {
        let session = AVAudioSession.sharedInstance()
        let routes = session.currentRoute.outputs.map {
            AudioSessionSnapshot.OutputRouteInfo(name: $0.portName, portType: $0.portType.rawValue)
        }
        return AudioSessionSnapshot(
            category: session.category.rawValue,
            mode: session.mode.rawValue,
            isOtherAudioPlaying: session.isOtherAudioPlaying,
            outputVolume: session.outputVolume,
            sampleRate: session.sampleRate,
            outputLatency: session.outputLatency,
            ioBufferDuration: session.ioBufferDuration,
            outputRoutes: routes
        )
    }

    func systemSnapshot() -> SystemDebugSnapshot {
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        let device = UIDevice.current
        let process = ProcessInfo.processInfo
        return SystemDebugSnapshot(
            appVersion: version,
            buildNumber: build,
            osName: device.systemName,
            osVersion: device.systemVersion,
            deviceModel: device.model,
            memoryUsageMB: memoryUsageMB(),
            physicalMemoryMB: process.physicalMemory / 1_048_576,
            thermalState: process.thermalState,
            isLowPowerModeEnabled: process.isLowPowerModeEnabled
        )
    }

    func tailscaleSnapshot() async -> TailscaleDebugSnapshot {
        let routing = TailscaleRouting.shared.current
        let supported = TailscaleSupport.isAvailable
        var status: TailscaleStatusSnapshot?
        if #available(iOS 18.1, *), supported, routing.enabled {
            status = try? await TailscaleService.shared.status()
        }
        return TailscaleDebugSnapshot(
            isSupported: supported,
            isEnabled: routing.enabled,
            acceptSubnetRoutes: routing.acceptSubnetRoutes,
            status: status
        )
    }
    #endif

    public func memoryUsageMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.resident_size) / (1024 * 1024)
    }
}
