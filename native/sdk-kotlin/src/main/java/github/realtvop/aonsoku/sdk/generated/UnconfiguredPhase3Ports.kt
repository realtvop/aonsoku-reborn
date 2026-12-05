package github.realtvop.aonsoku.sdk.generated

/** Typed failures for hosts that only mount earlier core slices. */
object UnconfiguredPhase3Ports {
    val audioPlayer: HostAudioPlayerService = object : HostAudioPlayerService {
        override suspend fun events(emit: suspend (List<HostAudioPlayerEvent>) -> Unit): Unit =
            throw HostAudioPlayerEventsErrorException(HostAudioPlayerEventsError.HostError(HostErrorKind.Other))
        override suspend fun load(payload: HostAudioLoadRequest): Unit =
            throw HostAudioPlayerLoadErrorException(HostAudioPlayerLoadError.HostError(HostErrorKind.Other))
        override suspend fun pause(): Unit =
            throw HostAudioPlayerPauseErrorException(HostAudioPlayerPauseError.HostError(HostErrorKind.Other))
        override suspend fun play(): Unit =
            throw HostAudioPlayerPlayErrorException(HostAudioPlayerPlayError.HostError(HostErrorKind.Other))
        override suspend fun preloadNext(payload: HostAudioPreloadRequest): Unit =
            throw HostAudioPlayerPreloadNextErrorException(HostAudioPlayerPreloadNextError.HostError(HostErrorKind.Other))
        override suspend fun seek(payload: HostAudioSeekRequest): Unit =
            throw HostAudioPlayerSeekErrorException(HostAudioPlayerSeekError.HostError(HostErrorKind.Other))
        override suspend fun setGain(payload: HostAudioGainRequest): Unit =
            throw HostAudioPlayerSetGainErrorException(HostAudioPlayerSetGainError.HostError(HostErrorKind.Other))
        override suspend fun stop(): Unit =
            throw HostAudioPlayerStopErrorException(HostAudioPlayerStopError.HostError(HostErrorKind.Other))
    }

    val fileSystem: HostFileSystemService = object : HostFileSystemService {
        override suspend fun atomicMove(payload: HostFileTransferRequest): Unit =
            throw HostFileSystemAtomicMoveErrorException(HostFileSystemAtomicMoveError.HostError(HostErrorKind.Other))
        override suspend fun copyFile(payload: HostFileTransferRequest): Unit =
            throw HostFileSystemCopyFileErrorException(HostFileSystemCopyFileError.HostError(HostErrorKind.Other))
        override suspend fun delete(payload: HostFileDeleteRequest): Unit =
            throw HostFileSystemDeleteErrorException(HostFileSystemDeleteError.HostError(HostErrorKind.Other))
        override suspend fun exists(payload: HostFilePath): Boolean =
            throw HostFileSystemExistsErrorException(HostFileSystemExistsError.HostError(HostErrorKind.Other))
        override suspend fun freeBytes(payload: HostFilePath): String =
            throw HostFileSystemFreeBytesErrorException(HostFileSystemFreeBytesError.HostError(HostErrorKind.Other))
        override suspend fun stat(payload: HostFilePath): HostFileStat =
            throw HostFileSystemStatErrorException(HostFileSystemStatError.HostError(HostErrorKind.Other))
        override suspend fun storagePaths(): HostStoragePaths =
            throw HostFileSystemStoragePathsErrorException(HostFileSystemStoragePathsError.HostError(HostErrorKind.Other))
    }

    val lifecycle: HostLifecycleService = object : HostLifecycleService {
        override suspend fun events(emit: suspend (List<HostLifecycleEvent>) -> Unit): Unit =
            throw HostLifecycleEventsErrorException(HostLifecycleEventsError.HostError(HostErrorKind.Other))
    }

    val systemMedia: HostSystemMediaService = object : HostSystemMediaService {
        override suspend fun clear(): Unit =
            throw HostSystemMediaClearErrorException(HostSystemMediaClearError.HostError(HostErrorKind.Other))
        override suspend fun commands(emit: suspend (List<HostSystemMediaCommand>) -> Unit): Unit =
            throw HostSystemMediaCommandsErrorException(HostSystemMediaCommandsError.HostError(HostErrorKind.Other))
        override suspend fun publishNowPlaying(payload: HostNowPlayingInfo): Unit =
            throw HostSystemMediaPublishNowPlayingErrorException(HostSystemMediaPublishNowPlayingError.HostError(HostErrorKind.Other))
    }
}
