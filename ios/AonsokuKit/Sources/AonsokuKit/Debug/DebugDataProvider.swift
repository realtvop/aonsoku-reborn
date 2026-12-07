import Foundation

#if canImport(UIKit)
import AVFoundation
#endif

public struct QueueItemInfo: Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let duration: Double
    public let isCurrent: Bool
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
struct AudioSessionSnapshot {
    let category: String
    let mode: String
    let isOtherAudioPlaying: Bool
    let outputVolume: Float
    let sampleRate: Double
    let outputLatency: TimeInterval
    let ioBufferDuration: TimeInterval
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

    public func playPause() {
        if let corePlayer { corePlayer.togglePlayPause() }
        else { _ = audioService.execute(.togglePlayPause) }
    }

    public func skipNext() {
        if let corePlayer { corePlayer.next() }
        else { audioService.skipToNext() }
    }

    public func skipPrevious() {
        if let corePlayer { corePlayer.previous() }
        else { audioService.skipToPrevious() }
    }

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
        return AudioSessionSnapshot(
            category: session.category.rawValue,
            mode: session.mode.rawValue,
            isOtherAudioPlaying: session.isOtherAudioPlaying,
            outputVolume: session.outputVolume,
            sampleRate: session.sampleRate,
            outputLatency: session.outputLatency,
            ioBufferDuration: session.ioBufferDuration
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
