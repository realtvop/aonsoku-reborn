import Foundation

/// Bridge for coordination plugin to access audio service without importing the plugin.
enum AudioCoordinationBridge {
    // MARK: - Remote Control

    static func executeRemoteControlCommand(
        _ object: [String: Any],
        completion: ((Bool) -> Void)? = nil
    ) -> Bool {
        guard let command = AudioPayloadCodec.decodeRemoteControlCommand(object) else {
            return false
        }
        if let completion {
            return AppServices.shared.audio.executeRemote(command, completion: completion)
        }
        return AppServices.shared.audio.execute(command)
    }

    // MARK: - State Retrieval

    static func getFullState() -> [String: Any]? {
        let audio = AppServices.shared.audio
        guard var state = audio.fullState().map(encodeFullState) else { return nil }
        // Meant to play but waiting for audio: a device controlling this one
        // stops its clock meanwhile. Read on the main thread, as it is kept.
        state["isWaiting"] = state["isPlaying"] as? Bool == true && audio.isWaitingForAudio
        return state
    }

    static func pauseAndGetFullState() -> [String: Any]? {
        AppServices.shared.audio.pauseAndGetFullState().map(encodeFullState)
    }

    // MARK: - Remote Playback Projection

    static func updateRemotePlaybackProjection(
        snapshot: [String: Any],
        targetDeviceId: String,
        expectedGeneration: Int
    ) -> Bool {
        let songId = snapshot["songId"] as? String ?? ""
        let song = AppServices.shared.audio.resolveSongs(ids: [songId]).first
        let metadata = song.map {
            AudioMetadata(
                title: $0.title,
                artist: $0.artist,
                album: $0.album,
                duration: Double($0.duration),
                coverArtId: $0.coverArt ?? $0.albumId
            )
        } ?? AudioMetadata(title: songId.isEmpty ? "Remote playback" : songId)
        AppServices.shared.audio.updateRemotePlaybackState(
            AudioRemotePlaybackProjection(
                metadata: metadata,
                isPlaying: snapshot["isPlaying"] as? Bool ?? false,
                isWaiting: snapshot["isPlaying"] as? Bool == true
                    && snapshot["isWaiting"] as? Bool == true,
                position: number(snapshot["progressSeconds"]) ?? 0,
                duration: number(snapshot["durationSeconds"]) ?? metadata.duration ?? 0,
                isShuffleActive: snapshot["shuffle"] as? Bool ?? false,
                repeatMode: AudioRepeatMode(rawValue: snapshot["repeat"] as? String ?? "off") ?? .off,
                volume: number(snapshot["volume"]),
                targetDeviceId: targetDeviceId,
                expectedGeneration: expectedGeneration
            )
        )
        return true
    }

    static func clearRemotePlaybackProjection() -> Bool {
        AppServices.shared.audio.clearRemotePlaybackState()
        return true
    }

    // MARK: - Handoff

    static func prepareHandoffPlayback(
        snapshot: [String: Any],
        autoplay: Bool,
        completion: @escaping (Bool) -> Void
    ) -> Bool {
        guard let handoff = AudioPayloadCodec.decodeHandoffSnapshot(snapshot) else {
            return false
        }
        AppServices.shared.audio.prepareHandoff(handoff, autoplay: autoplay, completion: completion)
        return true
    }

    static func rollbackHandoffPlayback() {
        AppServices.shared.audio.rollbackHandoff()
    }

    // MARK: - Private Helpers

    private static func encodeFullState(_ snapshot: AudioQueueSnapshot) -> [String: Any] {
        var result = AudioPayloadCodec.encodeQueueSnapshot(snapshot)
        result["requestId"] = nil // No requestId for internal calls
        return result
    }

    private static func number(_ value: Any?) -> Double? {
        switch value {
        case let value as Double: return value
        case let value as Float: return Double(value)
        case let value as Int: return Double(value)
        case let value as NSNumber: return value.doubleValue
        default: return nil
        }
    }
}
