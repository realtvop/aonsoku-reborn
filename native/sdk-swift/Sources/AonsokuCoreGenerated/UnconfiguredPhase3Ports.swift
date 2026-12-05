/// Typed failures for hosts that only mount the queue and lyrics slices.
public struct UnconfiguredPhase3Ports: HostAudioPlayerService, HostFileSystemService, HostLifecycleService, HostSystemMediaService {
    public init() {}

    public func events(emit: @escaping @Sendable ([HostAudioPlayerEvent]) async throws -> Void) async throws {
        throw HostAudioPlayerEventsError.hostError(kind: .other)
    }
    public func load(_ payload: HostAudioLoadRequest) async throws -> Void {
        throw HostAudioPlayerLoadError.hostError(kind: .other)
    }
    public func pause() async throws -> Void {
        throw HostAudioPlayerPauseError.hostError(kind: .other)
    }
    public func play() async throws -> Void {
        throw HostAudioPlayerPlayError.hostError(kind: .other)
    }
    public func preloadNext(_ payload: HostAudioPreloadRequest) async throws -> Void {
        throw HostAudioPlayerPreloadNextError.hostError(kind: .other)
    }
    public func seek(_ payload: HostAudioSeekRequest) async throws -> Void {
        throw HostAudioPlayerSeekError.hostError(kind: .other)
    }
    public func setGain(_ payload: HostAudioGainRequest) async throws -> Void {
        throw HostAudioPlayerSetGainError.hostError(kind: .other)
    }
    public func stop() async throws -> Void {
        throw HostAudioPlayerStopError.hostError(kind: .other)
    }

    public func atomicMove(_ payload: HostFileTransferRequest) async throws -> Void {
        throw HostFileSystemAtomicMoveError.hostError(kind: .other)
    }
    public func copyFile(_ payload: HostFileTransferRequest) async throws -> Void {
        throw HostFileSystemCopyFileError.hostError(kind: .other)
    }
    public func delete(_ payload: HostFileDeleteRequest) async throws -> Void {
        throw HostFileSystemDeleteError.hostError(kind: .other)
    }
    public func exists(_ payload: HostFilePath) async throws -> Bool {
        throw HostFileSystemExistsError.hostError(kind: .other)
    }
    public func freeBytes(_ payload: HostFilePath) async throws -> String {
        throw HostFileSystemFreeBytesError.hostError(kind: .other)
    }
    public func stat(_ payload: HostFilePath) async throws -> HostFileStat {
        throw HostFileSystemStatError.hostError(kind: .other)
    }
    public func storagePaths() async throws -> HostStoragePaths {
        throw HostFileSystemStoragePathsError.hostError(kind: .other)
    }

    public func events(emit: @escaping @Sendable ([HostLifecycleEvent]) async throws -> Void) async throws {
        throw HostLifecycleEventsError.hostError(kind: .other)
    }

    public func clear() async throws -> Void {
        throw HostSystemMediaClearError.hostError(kind: .other)
    }
    public func commands(emit: @escaping @Sendable ([HostSystemMediaCommand]) async throws -> Void) async throws {
        throw HostSystemMediaCommandsError.hostError(kind: .other)
    }
    public func publishNowPlaying(_ payload: HostNowPlayingInfo) async throws -> Void {
        throw HostSystemMediaPublishNowPlayingError.hostError(kind: .other)
    }
}
