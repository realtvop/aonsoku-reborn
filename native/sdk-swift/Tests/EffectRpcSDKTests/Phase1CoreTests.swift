import AonsokuCoreGenerated
@testable import EffectRpcSDK
import Foundation
import QuickJSHost
import XCTest

final class Phase1CoreTests: XCTestCase {
    func testFrameDeliveryFailureFinishesPendingCalls() async throws {
        let engine = try QuickJSHost()
        let rpc = EffectRpcClient(transport: engine)
        try engine.evalModule(
            "globalThis.__qjs_on_frame = () => { throw new Error('frame failed'); };",
            filename: "failed-frame.js"
        )
        for _ in 0..<2 {
            do {
                let _: RpcVoid = try await rpc.callUnary(tag: "Test.ping", payload: RpcVoid())
                XCTFail("Expected the failed transport to finish the call")
            } catch let error as RpcDefectError {
                XCTAssertTrue(String(describing: error).contains("QuickJS frame delivery failed"))
            }
        }
    }

    func testQueueActionsWatchAndHandoff() async throws {
        try await withCore { core, _, _ in
            let queue = core.queue
            let first = Self.queueSong("first")
            let second = Self.queueSong("second")
            let third = Self.queueSong("third")
            let manual = Self.queueSong("manual")
            var states = queue.watchState().makeAsyncIterator()
            let initial = try await states.next()
            XCTAssertEqual(initial?.contextQueue.songs, [])

            let context = try await queue.setContextQueue(.init(
                autoplay: true, currentIndex: 1, songs: [first, second, third],
                sourceId: .album(id: "album"), sourceName: "Album", startTime: 1.25
            ))
            XCTAssertEqual(context.action, .loadSong(autoplay: true, song: second, startTime: 1.25))
            let published = try await states.next()
            XCTAssertEqual(published, context.state)

            let seek = try await queue.previous(.init(currentTime: 3.001))
            XCTAssertEqual(seek.action, .seekToStart(song: second))
            XCTAssertEqual(seek.state, context.state)
            let previous = try await queue.previous(.init(currentTime: 3))
            XCTAssertEqual(previous.action, .loadSong(song: first))
            let rewound = try await states.next()
            XCTAssertEqual(rewound, previous.state)

            let queued = try await queue.addToUserQueue(.init(position: .next, songs: [manual]))
            XCTAssertEqual(queued.state.userQueue, [manual])
            let publishedManual = try await states.next()
            XCTAssertEqual(publishedManual, queued.state)

            let shuffled = try await queue.setShuffle(.init(active: true))
            XCTAssertTrue(shuffled.state.isShuffleActive)
            XCTAssertEqual(shuffled.state.currentSongId, first.id)
            XCTAssertEqual(shuffled.state.originalContextSongs, [first, second, third])
            XCTAssertEqual(shuffled.events, [.queueContentsChanged(reason: .shuffle)])

            let advanced = try await queue.next(.init(autoplay: false))
            XCTAssertEqual(advanced.action, .loadSong(autoplay: false, song: manual))
            XCTAssertTrue(advanced.state.isInUserQueue)
            let handoff = try await queue.exportHandoffState()
            XCTAssertEqual(handoff.userQueue, [manual])
            _ = try await queue.clear()
            let restored = try await queue.restoreState(.init(state: handoff))
            XCTAssertTrue(restored.state.isRestored)
            XCTAssertEqual(restored.state.currentSongId, manual.id)
            let exportedAgain = try await queue.exportHandoffState()
            XCTAssertEqual(exportedAgain, handoff)
        }
    }

    func testLyricsParseLoadsThroughHostAndCachesMissForFiveMinutes() async throws {
        try await withCore { core, engine, host in
            let lyrics = core.lyrics
            let parsed = try await lyrics.parse(.init(
                rpcData: .init(structured: [], text: .init(
                    romaji: "[00:01.25]hoshi", value: "[offset:1000]\n[00:01.25]星\n[00:01.25]Star"
                )),
                durationMs: 4_000
            ))
            XCTAssertEqual(parsed, .synced(hasRoman: true, lines: [
                .init(endMs: 4_000, roman: "hoshi", startMs: 2_250, text: "星", translation: "Star"),
            ]))

            let settings = LyricsSettingsInput(
                customServerAuth: "", customServerUrl: "", lrcLibEnabled: true,
                serverType: nil, showTranslation: true, sourcePriority: [.lrclib]
            )
            let found = Self.lyricsSong("With lyrics")
            try await lyrics.setChoice(.init(
                choice: .init(customBody: nil, customKey: nil, disabled: false, offsetMs: 125),
                song: found
            ))
            let options = LyricsLoadPayload(settings: settings, song: found)
            let loaded = try await lyrics.load(options)
            XCTAssertEqual(loaded.offsetMs, 125)
            XCTAssertEqual(loaded.result, .synced(hasRoman: false, lines: [
                .init(endMs: 4_000, roman: "", startMs: 1_250, text: "From host", translation: ""),
            ]))
            let cached = try await lyrics.load(options)
            XCTAssertEqual(cached, loaded)
            let savedTexts = await host.savedTexts
            let cachedTextHits = await host.cachedTextHits
            XCTAssertEqual(savedTexts, 1)
            XCTAssertEqual(cachedTextHits, 1)

            let missing = LyricsLoadPayload(settings: settings, song: Self.lyricsSong("Missing"))
            try engine.evalModule("Date.now = () => 1700000000000;", filename: "test-clock-start.js")
            let miss = try await lyrics.load(missing)
            XCTAssertEqual(miss.result, .none)
            try engine.evalModule("Date.now = () => 1700000299999;", filename: "test-clock-before-expiry.js")
            let cachedMiss = try await lyrics.load(missing)
            XCTAssertEqual(cachedMiss, miss)
            let beforeExpiry = await host.requestedTitles
            XCTAssertEqual(beforeExpiry, ["With lyrics", "Missing"])

            try engine.evalModule("Date.now = () => 1700000300000;", filename: "test-clock-expiry.js")
            let retried = try await lyrics.load(missing)
            XCTAssertEqual(retried, miss)
            let afterExpiry = await host.requestedTitles
            XCTAssertEqual(afterExpiry, ["With lyrics", "Missing", "Missing"])

            do {
                _ = try await lyrics.load(.init(settings: settings, song: Self.lyricsSong("Storage error")))
                XCTFail("Expected a tagged storage error")
            } catch let error as LyricsLoadError {
                XCTAssertEqual(error, .lyricsError(message: "storage unavailable"))
            }
        }
    }


    func testGoldenContractVectors() throws {
        let nativeDirectory = (0..<4).reduce(URL(fileURLWithPath: #filePath)) { url, _ in
            url.deletingLastPathComponent()
        }
        let url = sdkTestResources.url(
            forResource: "core-contract-vectors", withExtension: "json", subdirectory: "DeviceFixtures"
        ) ?? sdkTestResources.url(forResource: "core-contract-vectors", withExtension: "json")
            ?? nativeDirectory.appendingPathComponent("fixtures/core-contract-vectors.json")
        guard FileManager.default.fileExists(atPath: url.path) else {
            return XCTFail("Run build:vectors before SwiftPM tests or scripts/prepare-ios-device-tests.sh before device tests")
        }
        let vectors = try JSONDecoder().decode(ContractVectors.self, from: Data(contentsOf: url))
        XCTAssertEqual(vectors.version, 1)
        XCTAssertEqual(vectors.core.channel, 0)
        XCTAssertEqual(vectors.host.channel, 1)
        var golden = Phase1GoldenVectors(vectors: vectors)

        try golden.schema("LyricsData", LyricsData.self)
        try golden.schema("LyricsResult", LyricsResult.self)
        try golden.schema("LyricsSettingsInput", LyricsSettingsInput.self)
        try golden.schema("LyricsSongQuery", LyricsSongQuery.self)
        try golden.schema("QueueAddToUserQueueSuccessStateContextQueue", QueueAddToUserQueueSuccessStateContextQueue.self)
        try golden.schema("QueueAddToUserQueueSuccessStateLoopState", QueueAddToUserQueueSuccessStateLoopState.self)
        try golden.schema("QueueExportHandoffStateSuccess", QueueExportHandoffStateSuccess.self)
        try golden.schema("QueueShuffleSkip", QueueShuffleSkip.self)
        try golden.schema("QueueSong", QueueSong.self)
        try golden.schema("QueueSourceId", QueueSourceId.self)
        try golden.schema("SubsonicLyricsParams", SubsonicLyricsParams.self)
        try golden.schema("HostHttpRequest", HostHttpRequest.self)
        try golden.schema("HostHttpResponse", HostHttpResponse.self)

        try golden.rpc("Lyrics.clearNegativeCache", RpcVoid.self, RpcVoid.self)
        try golden.rpc("Lyrics.load", LyricsLoadPayload.self, LyricsLoadSuccess.self,
            error: LyricsLoadError.self)
        try golden.rpc("Lyrics.parse", LyricsParsePayload.self, LyricsResult.self)
        try golden.rpc("Lyrics.searchCustom", LyricsSearchCustomPayload.self, [LyricsSearchCustomSuccessItem].self,
            error: LyricsSearchCustomError.self)
        try golden.rpc("Lyrics.setChoice", LyricsSetChoicePayload.self, RpcVoid.self,
            error: LyricsSetChoiceError.self)
        try golden.mutation("Queue.addToUserQueue", QueueAddToUserQueuePayload.self, QueueAddToUserQueueError.self)
        try golden.mutation("Queue.clear", RpcVoid.self, QueueClearError.self)
        try golden.rpc("Queue.exportHandoffState", RpcVoid.self, QueueExportHandoffStateSuccess.self)
        try golden.rpc("Queue.getState", RpcVoid.self, QueueAddToUserQueueSuccessState.self)
        try golden.mutation("Queue.markAsShuffled", QueueMarkAsShuffledPayload.self, QueueMarkAsShuffledError.self)
        try golden.rpc("Queue.needsReplacementConfirmation", RpcVoid.self, Bool.self)
        try golden.mutation("Queue.next", QueueNextPayload.self, QueueNextError.self)
        try golden.mutation("Queue.onTrackEnded", RpcVoid.self, QueueOnTrackEndedError.self)
        try golden.rpc("Queue.peekNextDeterministic", RpcVoid.self, (QueueSong?).self)
        try golden.mutation("Queue.playAtIndex", QueuePlayAtIndexPayload.self, QueuePlayAtIndexError.self)
        try golden.mutation("Queue.previous", QueuePreviousPayload.self, QueuePreviousError.self)
        try golden.mutation("Queue.removeFromUserQueue", QueueRemoveFromUserQueuePayload.self, QueueRemoveFromUserQueueError.self)
        try golden.mutation("Queue.reorderContextQueue", QueueReorderContextQueuePayload.self, QueueReorderContextQueueError.self)
        try golden.mutation("Queue.reorderUserQueue", QueueReorderUserQueuePayload.self, QueueReorderUserQueueError.self)
        try golden.mutation("Queue.restoreState", QueueRestoreStatePayload.self, QueueRestoreStateError.self)
        try golden.mutation("Queue.setContextQueue", QueueSetContextQueuePayload.self, QueueSetContextQueueError.self)
        try golden.mutation("Queue.setLoopState", QueueSetLoopStatePayload.self, QueueSetLoopStateError.self)
        try golden.mutation("Queue.setShuffle", QueueSetShufflePayload.self, QueueSetShuffleError.self)
        try golden.rpc("Queue.setShuffleSkip", QueueShuffleSkip.self, RpcVoid.self)
        try golden.mutation("Queue.updateContextQueue", QueueUpdateContextQueuePayload.self, QueueUpdateContextQueueError.self)
        try golden.rpc("Queue.watchState", RpcVoid.self, QueueAddToUserQueueSuccessState.self)
        try golden.rpc("Host.httpRequest", HostHttpRequest.self, HostHttpResponse.self,
            error: HostHttpRequestError.self)
        try golden.rpc("HostLyrics.clearSongData", HostLyricsClearSongDataPayload.self, RpcVoid.self,
            error: HostLyricsClearSongDataError.self)
        try golden.rpc("HostLyrics.getCachedText", HostLyricsGetCachedTextPayload.self, (HostLyricsGetCachedTextSuccess?).self,
            error: HostLyricsGetCachedTextError.self)
        try golden.rpc("HostLyrics.getChoice", HostLyricsGetChoicePayload.self, (HostLyricsGetChoiceSuccess?).self,
            error: HostLyricsGetChoiceError.self)
        try golden.rpc("HostLyrics.getStructured", HostLyricsGetStructuredPayload.self, [HostLyricsGetStructuredSuccessItem].self,
            error: HostLyricsGetStructuredError.self)
        try golden.rpc("HostLyrics.saveCachedText", HostLyricsSaveCachedTextPayload.self, RpcVoid.self,
            error: HostLyricsSaveCachedTextError.self)
        try golden.rpc("HostLyrics.saveChoice", HostLyricsSaveChoicePayload.self, RpcVoid.self,
            error: HostLyricsSaveChoiceError.self)
        try golden.rpc("HostLyrics.saveStructured", HostLyricsSaveStructuredPayload.self, RpcVoid.self,
            error: HostLyricsSaveStructuredError.self)

        try golden.schema("AccountScope", AccountScope.self)
        try golden.schema("CommittedHandoffInput", CommittedHandoffInput.self)
        try golden.schema("AlbumListOptions", AlbumListOptions.self)
        try golden.schema("AlbumQuery", AlbumQuery.self)
        try golden.schema("ArtistQuery", ArtistQuery.self)
        try golden.rpc("Companion.acquire", CompanionAcquirePayload.self, CompanionAcquireSuccess.self, error: CompanionAcquireError.self)
        try golden.rpc("Companion.acquisitions", RpcVoid.self, CompanionAcquisitionsSuccess.self, error: CompanionAcquisitionsError.self)
        try golden.rpc("Companion.findAddedSongs", RpcVoid.self, CompanionAcquisitionsSuccess.self, error: CompanionFindAddedSongsError.self)
        try golden.rpc("Companion.adminSettings", RpcVoid.self, CompanionAdminSettings.self, error: CompanionAdminSettingsError.self)
        try golden.rpc("Companion.adminWorkflow", CompanionAdminWorkflowPayload.self, CompanionWorkflowText.self, error: CompanionAdminWorkflowError.self)
        try golden.rpc("Companion.adminWorkflows", RpcVoid.self, CompanionWorkflowFileList.self, error: CompanionAdminWorkflowsError.self)
        try golden.rpc("Companion.cancelAcquisition", CompanionCancelAcquisitionPayload.self, CompanionAcquireSuccess.self, error: CompanionCancelAcquisitionError.self)
        try golden.rpc("Companion.cancelRun", CompanionCancelRunPayload.self, CompanionRun.self, error: CompanionCancelRunError.self)
        try golden.rpc("Companion.capabilities", RpcVoid.self, CompanionCapabilities.self, error: CompanionCapabilitiesError.self)
        try golden.rpc("Companion.clearConnection", RpcVoid.self, RpcVoid.self, error: CompanionClearConnectionError.self)
        try golden.rpc("Companion.commitRun", CompanionCommitRunPayload.self, CompanionCommitResult.self, error: CompanionCommitRunError.self)
        try golden.rpc("Companion.connection", RpcVoid.self, CompanionConnectionInfo.self, error: CompanionConnectionError.self)
        try golden.rpc("Companion.deleteRun", CompanionDeleteRunPayload.self, RpcVoid.self, error: CompanionDeleteRunError.self)
        try golden.rpc("Companion.deleteWorkflow", CompanionDeleteWorkflowPayload.self, CompanionWorkflowRemoved.self, error: CompanionDeleteWorkflowError.self)
        try golden.rpc("Companion.explore", CompanionExplorePayload.self, CompanionExplore.self, error: CompanionExploreError.self)
        try golden.rpc("Companion.feed", CompanionFeedPayload.self, CompanionFeedPage.self, error: CompanionFeedError.self)
        try golden.rpc("Companion.fileMetadata", CompanionFileMetadataPayload.self, CompanionFileMetadata.self, error: CompanionFileMetadataError.self)
        try golden.rpc("Companion.installPluginArchive", CompanionInstallPluginArchivePayload.self, CompanionPluginInstall.self, error: CompanionInstallPluginArchiveError.self)
        try golden.rpc("Companion.installPluginFromGitHub", CompanionInstallPluginFromGitHubPayload.self, CompanionPluginInstall.self, error: CompanionInstallPluginFromGitHubError.self)
        try golden.rpc("Companion.item", CompanionItemPayload.self, CompanionItemPage.self, error: CompanionItemError.self)
        try golden.rpc("Companion.libraryFiles", CompanionLibraryFilesPayload.self, CompanionLibraryListing.self, error: CompanionLibraryFilesError.self)
        try golden.rpc("Companion.moveFile", CompanionMoveFilePayload.self, CompanionMoveResult.self, error: CompanionMoveFileError.self)
        try golden.rpc("Companion.pluginUpdates", CompanionPluginUpdatesPayload.self, CompanionPluginUpdates.self, error: CompanionPluginUpdatesError.self)
        try golden.rpc("Companion.pluginVersions", CompanionPluginVersionsPayload.self, CompanionPluginVersions.self, error: CompanionPluginVersionsError.self)
        try golden.rpc("Companion.githubReleases", CompanionGithubReleasesPayload.self, CompanionGitHubReleases.self, error: CompanionGithubReleasesError.self)
        try golden.rpc("Companion.plugins", RpcVoid.self, CompanionPluginList.self, error: CompanionPluginsError.self)
        try golden.rpc("Companion.reload", CompanionReloadPayload.self, RpcVoid.self, error: CompanionReloadError.self)
        try golden.rpc("Companion.removePlugin", CompanionRemovePluginPayload.self, RpcVoid.self, error: CompanionRemovePluginError.self)
        try golden.rpc("Companion.rescanPlugins", RpcVoid.self, CompanionPluginRescan.self, error: CompanionRescanPluginsError.self)
        try golden.rpc("Companion.restartPlugin", CompanionRestartPluginPayload.self, CompanionPlugin.self, error: CompanionRestartPluginError.self)
        try golden.rpc("Companion.retryAcquisition", CompanionRetryAcquisitionPayload.self, CompanionAcquireSuccess.self, error: CompanionRetryAcquisitionError.self)
        try golden.rpc("Companion.retryRun", CompanionRetryRunPayload.self, CompanionRun.self, error: CompanionRetryRunError.self)
        try golden.rpc("Companion.rollbackPlugin", CompanionRollbackPluginPayload.self, CompanionPluginInstall.self, error: CompanionRollbackPluginError.self)
        try golden.rpc("Companion.run", CompanionRunPayload.self, CompanionRun.self, error: CompanionRunError.self)
        try golden.rpc("Companion.runPluginAction", CompanionRunPluginActionPayload.self, CompanionActionResult.self, error: CompanionRunPluginActionError.self)
        try golden.rpc("Companion.runs", CompanionRunsPayload.self, CompanionRunList.self, error: CompanionRunsError.self)
        try golden.rpc("Companion.savePluginSettings", CompanionSavePluginSettingsPayload.self, CompanionPlugin.self, error: CompanionSavePluginSettingsError.self)
        try golden.rpc("Companion.saveSettings", CompanionSaveSettingsPayload.self, CompanionAdminSettings.self, error: CompanionSaveSettingsError.self)
        try golden.rpc("Companion.saveWorkflow", CompanionSaveWorkflowPayload.self, CompanionWorkflowText.self, error: CompanionSaveWorkflowError.self)
        try golden.rpc("Companion.scanLibrary", RpcVoid.self, CompanionScanResult.self, error: CompanionScanLibraryError.self)
        try golden.rpc("Companion.search", CompanionSearchPayload.self, CompanionSearch.self, error: CompanionSearchError.self)
        try golden.rpc("Companion.services", RpcVoid.self, [CompanionServiceInfo].self, error: CompanionServicesError.self)
        try golden.rpc("Companion.setConnection", CompanionSetConnectionPayload.self, CompanionConnectionInfo.self, error: CompanionSetConnectionError.self)
        try golden.rpc("Companion.setPlugin", CompanionSetPluginPayload.self, CompanionPlugin.self, error: CompanionSetPluginError.self)
        try golden.rpc("Companion.stationNext", CompanionStationNextPayload.self, CompanionStationNext.self, error: CompanionStationNextError.self)
        try golden.rpc("Companion.stations", CompanionStationsPayload.self, CompanionStations.self, error: CompanionStationsError.self)
        try golden.rpc("Companion.trashFile", CompanionTrashFilePayload.self, CompanionTrashResult.self, error: CompanionTrashFileError.self)
        try golden.rpc("Companion.triggerRun", CompanionTriggerRunPayload.self, CompanionRun.self, error: CompanionTriggerRunError.self)
        try golden.rpc("Companion.updateAllPlugins", CompanionUpdateAllPluginsPayload.self, CompanionUpdateAll.self, error: CompanionUpdateAllPluginsError.self)
        try golden.rpc("Companion.updateArtifact", CompanionUpdateArtifactPayload.self, CompanionArtifact.self, error: CompanionUpdateArtifactError.self)
        try golden.rpc("Companion.updateFile", CompanionUpdateFilePayload.self, CompanionFileUpdateResult.self, error: CompanionUpdateFileError.self)
        try golden.rpc("Companion.updatePlugin", CompanionUpdatePluginPayload.self, CompanionPluginInstall.self, error: CompanionUpdatePluginError.self)
        try golden.rpc("Companion.validateWorkflow", CompanionValidateWorkflowPayload.self, CompanionWorkflowCheck.self, error: CompanionValidateWorkflowError.self)
        try golden.rpc("Companion.warmupService", CompanionWarmupServicePayload.self, CompanionServiceInfo.self, error: CompanionWarmupServiceError.self)
        try golden.rpc("Companion.watchRun", CompanionWatchRunPayload.self, CompanionRunUpdate.self, error: CompanionWatchRunError.self)
        try golden.rpc("Companion.workflows", RpcVoid.self, CompanionWorkflowList.self, error: CompanionWorkflowsError.self)
        try golden.rpc("HostUpload.uploadFile", HostUploadRequest.self, HostUploadResponse.self, error: HostUploadUploadFileError.self)
        try golden.schema("CompanionActionNext", CompanionActionNext.self)
        try golden.schema("CompanionActionResult", CompanionActionResult.self)
        try golden.schema("CompanionAdminSettings", CompanionAdminSettings.self)
        try golden.schema("CompanionArtifact", CompanionArtifact.self)
        try golden.schema("CompanionAudioInfo", CompanionAudioInfo.self)
        try golden.schema("CompanionCapabilities", CompanionCapabilities.self)
        try golden.schema("CompanionCommitResult", CompanionCommitResult.self)
        try golden.schema("CompanionConnectionInfo", CompanionConnectionInfo.self)
        try golden.schema("CompanionDiscoveryResult", CompanionDiscoveryResult.self)
        try golden.schema("CompanionDiscoveryType", CompanionDiscoveryType.self)
        try golden.schema("CompanionDuplicatePolicy", CompanionDuplicatePolicy.self)
        try golden.schema("CompanionExplore", CompanionExplore.self)
        try golden.schema("CompanionFeedPage", CompanionFeedPage.self)
        try golden.schema("CompanionFileMetadata", CompanionFileMetadata.self)
        try golden.schema("CompanionFileUpdateResult", CompanionFileUpdateResult.self)
        try golden.schema("CompanionGitHubReleases", CompanionGitHubReleases.self)
        try golden.schema("CompanionItemPage", CompanionItemPage.self)
        try golden.schema("CompanionItemType", CompanionItemType.self)
        try golden.schema("CompanionLibraryEntry", CompanionLibraryEntry.self)
        try golden.schema("CompanionLibraryListing", CompanionLibraryListing.self)
        try golden.schema("CompanionLogStream", CompanionLogStream.self)
        try golden.schema("CompanionLookupKind", CompanionLookupKind.self)
        try golden.schema("CompanionMoveResult", CompanionMoveResult.self)
        try golden.schema("CompanionPlugin", CompanionPlugin.self)
        try golden.schema("CompanionPluginAction", CompanionPluginAction.self)
        try golden.schema("CompanionPluginInput", CompanionPluginInput.self)
        try golden.schema("CompanionPluginInstall", CompanionPluginInstall.self)
        try golden.schema("CompanionPluginList", CompanionPluginList.self)
        try golden.schema("CompanionPluginRelease", CompanionPluginRelease.self)
        try golden.schema("CompanionPluginRescan", CompanionPluginRescan.self)
        try golden.schema("CompanionPluginSetting", CompanionPluginSetting.self)
        try golden.schema("CompanionPluginSource", CompanionPluginSource.self)
        try golden.schema("CompanionPluginUpdate", CompanionPluginUpdate.self)
        try golden.schema("CompanionPluginUpdates", CompanionPluginUpdates.self)
        try golden.schema("CompanionPluginValue", CompanionPluginValue.self)
        try golden.schema("CompanionPluginVersions", CompanionPluginVersions.self)
        try golden.schema("CompanionProvider", CompanionProvider.self)
        try golden.schema("CompanionProviderStatus", CompanionProviderStatus.self)
        try golden.schema("CompanionRun", CompanionRun.self)
        try golden.schema("CompanionRunFailure", CompanionRunFailure.self)
        try golden.schema("CompanionRunList", CompanionRunList.self)
        try golden.schema("CompanionRunStatus", CompanionRunStatus.self)
        try golden.schema("CompanionRunStep", CompanionRunStep.self)
        try golden.schema("CompanionRunUpdate", CompanionRunUpdate.self)
        try golden.schema("CompanionScanResult", CompanionScanResult.self)
        try golden.schema("CompanionSearch", CompanionSearch.self)
        try golden.schema("CompanionSection", CompanionSection.self)
        try golden.schema("CompanionSectionLayout", CompanionSectionLayout.self)
        try golden.schema("CompanionSectionMore", CompanionSectionMore.self)
        try golden.schema("CompanionServiceInfo", CompanionServiceInfo.self)
        try golden.schema("CompanionSetting", CompanionSetting.self)
        try golden.schema("CompanionSongRef", CompanionSongRef.self)
        try golden.schema("CompanionStationFeedback", CompanionStationFeedback.self)
        try golden.schema("CompanionStationNext", CompanionStationNext.self)
        try golden.schema("CompanionStationRef", CompanionStationRef.self)
        try golden.schema("CompanionStationSignal", CompanionStationSignal.self)
        try golden.schema("CompanionStations", CompanionStations.self)
        try golden.schema("CompanionStepStatus", CompanionStepStatus.self)
        try golden.schema("CompanionTrackMetadata", CompanionTrackMetadata.self)
        try golden.schema("CompanionTrashResult", CompanionTrashResult.self)
        try golden.schema("CompanionUpdateAll", CompanionUpdateAll.self)
        try golden.schema("CompanionUpdateKind", CompanionUpdateKind.self)
        try golden.schema("CompanionWorkflow", CompanionWorkflow.self)
        try golden.schema("CompanionWorkflowCheck", CompanionWorkflowCheck.self)
        try golden.schema("CompanionWorkflowFile", CompanionWorkflowFile.self)
        try golden.schema("CompanionWorkflowFileList", CompanionWorkflowFileList.self)
        try golden.schema("CompanionWorkflowInput", CompanionWorkflowInput.self)
        try golden.schema("CompanionWorkflowList", CompanionWorkflowList.self)
        try golden.schema("CompanionWorkflowProblem", CompanionWorkflowProblem.self)
        try golden.schema("CompanionWorkflowRemoved", CompanionWorkflowRemoved.self)
        try golden.schema("CompanionWorkflowSource", CompanionWorkflowSource.self)
        try golden.schema("CompanionWorkflowStep", CompanionWorkflowStep.self)
        try golden.schema("CompanionWorkflowStepKind", CompanionWorkflowStepKind.self)
        try golden.schema("CompanionWorkflowStepType", CompanionWorkflowStepType.self)
        try golden.schema("CompanionWorkflowText", CompanionWorkflowText.self)
        try golden.schema("HostUploadRequest", HostUploadRequest.self)
        try golden.schema("HostUploadResponse", HostUploadResponse.self)
        try golden.schema("CoordinationAlbumTrackCovers", CoordinationAlbumTrackCovers.self)
        try golden.schema("CoordinationConnectInput", CoordinationConnectInput.self)
        try golden.schema("CoordinationDevice", CoordinationDevice.self)
        try golden.schema("CoordinationEvent", CoordinationEvent.self)
        try golden.schema("CoordinationHistory", CoordinationHistory.self)
        try golden.schema("CoordinationHistoryEntry", CoordinationHistoryEntry.self)
        try golden.schema("CoordinationHistoryImport", CoordinationHistoryImport.self)
        try golden.schema("CoordinationHistorySong", CoordinationHistorySong.self)
        try golden.schema("CoordinationProjection", CoordinationProjection.self)
        try golden.schema("CoordinationShuffleExclusionKind", CoordinationShuffleExclusionKind.self)
        try golden.schema("CoordinationShuffleExclusions", CoordinationShuffleExclusions.self)
        try golden.schema("CoordinationState", CoordinationState.self)
        try golden.schema("GenreQuery", GenreQuery.self)
        try golden.schema("HomeSnapshot", HomeSnapshot.self)
        try golden.schema("LibraryAlbum", LibraryAlbum.self)
        try golden.schema("LibraryArtist", LibraryArtist.self)
        try golden.schema("LibraryGenre", LibraryGenre.self)
        try golden.schema("LibraryPlaylist", LibraryPlaylist.self)
        try golden.schema("LibrarySearch", LibrarySearch.self)
        try golden.schema("LibrarySearchResult", LibrarySearchResult.self)
        try golden.schema("LibrarySong", LibrarySong.self)
        try golden.schema("PendingAccountSwitch", PendingAccountSwitch.self)
        try golden.schema("PlaybackSnapshot", PlaybackSnapshot.self)
        try golden.schema("PlaylistCreate", PlaylistCreate.self)
        try golden.schema("PlaylistQuery", PlaylistQuery.self)
        try golden.schema("PlaylistReorder", PlaylistReorder.self)
        try golden.schema("PlaylistSongsQuery", PlaylistSongsQuery.self)
        try golden.schema("PlaylistUpdate", PlaylistUpdate.self)
        try golden.schema("RemoteCommand", RemoteCommand.self)
        try golden.schema("SearchOptions", SearchOptions.self)
        try golden.schema("SessionAccount", SessionAccount.self)
        try golden.schema("SessionState", SessionState.self)
        try golden.schema("SignInInput", SignInInput.self)
        try golden.schema("SongQuery", SongQuery.self)
        try golden.schema("StarTarget", StarTarget.self)
        try golden.schema("SubsonicAlbum", SubsonicAlbum.self)
        try golden.schema("SubsonicAlbumDetail", SubsonicAlbumDetail.self)
        try golden.schema("SubsonicArtist", SubsonicArtist.self)
        try golden.schema("SubsonicArtistDetail", SubsonicArtistDetail.self)
        try golden.schema("SubsonicPlaylist", SubsonicPlaylist.self)
        try golden.schema("SubsonicPlaylistDetail", SubsonicPlaylistDetail.self)
        try golden.schema("SubsonicSearchResult", SubsonicSearchResult.self)
        try golden.schema("SubsonicServerInfo", SubsonicServerInfo.self)
        try golden.schema("SubsonicSong", SubsonicSong.self)
        try golden.schema("SyncProgress", SyncProgress.self)
        try golden.rpc("Coordination.acknowledgeCommand", CoordinationAcknowledgeCommandPayload.self, RpcVoid.self, error: CoordinationAcknowledgeCommandError.self)
        try golden.rpc("Coordination.addHistory", CoordinationHistoryEntry.self, RpcVoid.self, error: CoordinationAddHistoryError.self)
        try golden.rpc("Coordination.clearHistory", RpcVoid.self, RpcVoid.self, error: CoordinationClearHistoryError.self)
        try golden.rpc("Coordination.importHistory", CoordinationHistoryImport.self, RpcVoid.self, error: CoordinationImportHistoryError.self)
        try golden.rpc("Coordination.removeHistory", CoordinationRemoveHistoryPayload.self, RpcVoid.self, error: CoordinationRemoveHistoryError.self)
        try golden.rpc("Coordination.replaceHistorySongs", CoordinationReplaceHistorySongsPayload.self, RpcVoid.self, error: CoordinationReplaceHistorySongsError.self)
        try golden.rpc("Coordination.setHistoryLimit", CoordinationSetHistoryLimitPayload.self, RpcVoid.self, error: CoordinationSetHistoryLimitError.self)
        try golden.rpc("Coordination.watchHistory", RpcVoid.self, CoordinationHistory.self, error: CoordinationWatchHistoryError.self)
        try golden.rpc("Coordination.cancelHandoff", CoordinationCancelHandoffPayload.self, RpcVoid.self, error: CoordinationCancelHandoffError.self)
        try golden.rpc("Coordination.connect", CoordinationConnectInput.self, RpcVoid.self, error: CoordinationConnectError.self)
        try golden.rpc("Coordination.controlDevice", CoordinationControlDevicePayload.self, RpcVoid.self, error: CoordinationControlDeviceError.self)
        try golden.rpc("Coordination.deleteAccount", RpcVoid.self, RpcVoid.self, error: CoordinationDeleteAccountError.self)
        try golden.rpc("Coordination.disconnect", RpcVoid.self, RpcVoid.self, error: CoordinationDisconnectError.self)
        try golden.rpc("Coordination.forgetDevice", RpcVoid.self, RpcVoid.self, error: CoordinationForgetDeviceError.self)
        try golden.rpc("Coordination.getAlbumTrackCovers", RpcVoid.self, CoordinationAlbumTrackCovers.self, error: CoordinationGetAlbumTrackCoversError.self)
        try golden.rpc("Coordination.getShuffleExclusions", RpcVoid.self, CoordinationShuffleExclusions.self, error: CoordinationGetShuffleExclusionsError.self)
        try golden.rpc("Coordination.getState", RpcVoid.self, CoordinationState.self, error: CoordinationGetStateError.self)
        try golden.rpc("Coordination.withdrawSnapshot", RpcVoid.self, RpcVoid.self, error: CoordinationWithdrawSnapshotError.self)
        try golden.rpc("Coordination.publishSnapshot", PlaybackSnapshot.self, RpcVoid.self, error: CoordinationPublishSnapshotError.self)
        try golden.rpc("Coordination.refreshDevices", RpcVoid.self, RpcVoid.self, error: CoordinationRefreshDevicesError.self)
        try golden.rpc("Coordination.relinquish", CoordinationRelinquishPayload.self, RpcVoid.self, error: CoordinationRelinquishError.self)
        try golden.rpc("Coordination.renameDevice", CoordinationRenameDevicePayload.self, RpcVoid.self, error: CoordinationRenameDeviceError.self)
        try golden.rpc("Coordination.requestHandoff", CoordinationRequestHandoffPayload.self, RpcVoid.self, error: CoordinationRequestHandoffError.self)
        try golden.rpc("Coordination.revokeDevice", CoordinationRevokeDevicePayload.self, RpcVoid.self, error: CoordinationRevokeDeviceError.self)
        try golden.rpc("Coordination.sendCommand", CoordinationSendCommandPayload.self, RpcVoid.self, error: CoordinationSendCommandError.self)
        try golden.rpc("Coordination.setAlbumTrackCover", CoordinationSetAlbumTrackCoverPayload.self, RpcVoid.self, error: CoordinationSetAlbumTrackCoverError.self)
        try golden.rpc("Coordination.setShuffleExclusions", CoordinationSetShuffleExclusionsPayload.self, RpcVoid.self, error: CoordinationSetShuffleExclusionsError.self)
        try golden.rpc("Coordination.targetReady", CoordinationTargetReadyPayload.self, RpcVoid.self, error: CoordinationTargetReadyError.self)
        try golden.rpc("Coordination.watchAlbumTrackCovers", RpcVoid.self, CoordinationAlbumTrackCovers.self, error: CoordinationWatchAlbumTrackCoversError.self)
        try golden.rpc("Coordination.watchEvents", RpcVoid.self, CoordinationEvent.self, error: CoordinationWatchEventsError.self)
        try golden.rpc("Coordination.watchShuffleExclusions", RpcVoid.self, CoordinationShuffleExclusions.self, error: CoordinationWatchShuffleExclusionsError.self)
        try golden.rpc("Coordination.watchState", RpcVoid.self, CoordinationState.self, error: CoordinationWatchStateError.self)
        try golden.rpc("Library.countAlbums", AlbumQuery.self, Int64.self, error: LibraryCountAlbumsError.self)
        try golden.rpc("Library.countSongs", SongQuery.self, Int64.self, error: LibraryCountSongsError.self)
        try golden.rpc("Library.refreshAlbum", LibraryRefreshAlbumPayload.self, SubsonicAlbumDetail.self, error: LibraryRefreshAlbumError.self)
        try golden.rpc("Library.refreshArtist", LibraryRefreshArtistPayload.self, SubsonicArtistDetail.self, error: LibraryRefreshArtistError.self)
        try golden.rpc("Library.refreshFavorites", RpcVoid.self, RpcVoid.self, error: LibraryRefreshFavoritesError.self)
        try golden.rpc("Library.refreshPlaylist", LibraryRefreshPlaylistPayload.self, SubsonicPlaylistDetail.self, error: LibraryRefreshPlaylistError.self)
        try golden.rpc("Library.refreshPlaylists", RpcVoid.self, [SubsonicPlaylist].self, error: LibraryRefreshPlaylistsError.self)
        try golden.rpc("Library.rememberSongs", LibraryRememberSongsPayload.self, RpcVoid.self, error: LibraryRememberSongsError.self)
        try golden.rpc("Library.seedHome", HomeSnapshot.self, RpcVoid.self, error: LibrarySeedHomeError.self)
        try golden.rpc("Library.createPlaylist", PlaylistCreate.self, (String?).self, error: LibraryCreatePlaylistError.self)
        try golden.rpc("Library.deletePlaylist", LibraryDeletePlaylistPayload.self, RpcVoid.self, error: LibraryDeletePlaylistError.self)
        try golden.rpc("Library.getHome", LibraryGetHomePayload.self, HomeSnapshot.self, error: LibraryGetHomeError.self)
        try golden.rpc("Library.queryAlbums", AlbumQuery.self, [LibraryAlbum].self, error: LibraryQueryAlbumsError.self)
        try golden.rpc("Library.queryArtists", ArtistQuery.self, [LibraryArtist].self, error: LibraryQueryArtistsError.self)
        try golden.rpc("Library.queryGenres", GenreQuery.self, [LibraryGenre].self, error: LibraryQueryGenresError.self)
        try golden.rpc("Library.queryPlaylistSongs", PlaylistSongsQuery.self, [LibrarySong].self, error: LibraryQueryPlaylistSongsError.self)
        try golden.rpc("Library.queryPlaylists", PlaylistQuery.self, [LibraryPlaylist].self, error: LibraryQueryPlaylistsError.self)
        try golden.rpc("Library.querySongs", SongQuery.self, [LibrarySong].self, error: LibraryQuerySongsError.self)
        try golden.rpc("Library.reorderPlaylist", PlaylistReorder.self, RpcVoid.self, error: LibraryReorderPlaylistError.self)
        try golden.rpc("Library.refreshHomeSection", LibraryRefreshHomeSectionPayload.self, [LibraryAlbum].self, error: LibraryRefreshHomeSectionError.self)
        try golden.rpc("Library.search", LibrarySearch.self, LibrarySearchResult.self, error: LibrarySearchError.self)
        try golden.rpc("Library.updatePlaylist", PlaylistUpdate.self, RpcVoid.self, error: LibraryUpdatePlaylistError.self)
        try golden.rpc("Session.canKeepServerData", SessionCanKeepServerDataPayload.self, Bool.self, error: SessionCanKeepServerDataError.self)
        try golden.rpc("Session.changeServer", SessionChangeServerPayload.self, SessionState.self, error: SessionChangeServerError.self)
        try golden.rpc("Session.eraseAccount", RpcVoid.self, RpcVoid.self, error: SessionEraseAccountError.self)
        try golden.rpc("Session.getState", RpcVoid.self, SessionState.self, error: SessionGetStateError.self)
        try golden.rpc("Session.resolveAccountSwitch", SessionResolveAccountSwitchPayload.self, SessionState.self, error: SessionResolveAccountSwitchError.self)
        try golden.rpc("Session.shutdown", RpcVoid.self, RpcVoid.self)
        try golden.rpc("Session.signIn", SignInInput.self, SessionState.self, error: SessionSignInError.self)
        try golden.rpc("Session.signOut", RpcVoid.self, RpcVoid.self, error: SessionSignOutError.self)
        try golden.rpc("Session.updateFallbackUrl", SessionUpdateFallbackUrlPayload.self, SessionState.self, error: SessionUpdateFallbackUrlError.self)
        try golden.rpc("Session.watchState", RpcVoid.self, SessionState.self, error: SessionWatchStateError.self)
        try golden.rpc("Subsonic.createRadio", SubsonicCreateRadioPayload.self, RpcVoid.self, error: SubsonicCreateRadioError.self)
        try golden.rpc("Subsonic.deleteRadio", SubsonicDeleteRadioPayload.self, RpcVoid.self, error: SubsonicDeleteRadioError.self)
        try golden.rpc("Subsonic.getArtists", RpcVoid.self, [SubsonicArtist].self, error: SubsonicGetArtistsError.self)
        try golden.rpc("Subsonic.getGenres", RpcVoid.self, [SubsonicGetGenresSuccessItem].self, error: SubsonicGetGenresError.self)
        try golden.rpc("Subsonic.getRadios", RpcVoid.self, [SubsonicGetRadiosSuccessItem].self, error: SubsonicGetRadiosError.self)
        try golden.rpc("Subsonic.getSong", SubsonicGetSongPayload.self, SubsonicSong.self, error: SubsonicGetSongError.self)
        try golden.rpc("Subsonic.probeServer", SubsonicProbeServerPayload.self, SubsonicServerInfo.self, error: SubsonicProbeServerError.self)
        try golden.rpc("Subsonic.setRating", SubsonicSetRatingPayload.self, RpcVoid.self, error: SubsonicSetRatingError.self)
        try golden.rpc("Subsonic.updateRadio", SubsonicGetRadiosSuccessItem.self, RpcVoid.self, error: SubsonicUpdateRadioError.self)
        try golden.rpc("Subsonic.getAlbum", SubsonicGetAlbumPayload.self, SubsonicAlbumDetail.self, error: SubsonicGetAlbumError.self)
        try golden.rpc("Subsonic.getAlbumPage", AlbumListOptions.self, SubsonicGetAlbumPageSuccess.self, error: SubsonicGetAlbumPageError.self)
        try golden.rpc("Subsonic.getAlbumList", AlbumListOptions.self, [SubsonicAlbum].self, error: SubsonicGetAlbumListError.self)
        try golden.rpc("Subsonic.getArtist", SubsonicGetArtistPayload.self, SubsonicArtistDetail.self, error: SubsonicGetArtistError.self)
        try golden.rpc("Subsonic.getPlaylist", SubsonicGetPlaylistPayload.self, SubsonicPlaylistDetail.self, error: SubsonicGetPlaylistError.self)
        try golden.rpc("Subsonic.ping", RpcVoid.self, SubsonicServerInfo.self, error: SubsonicPingError.self)
        try golden.rpc("Subsonic.search3", SearchOptions.self, SubsonicSearchResult.self, error: SubsonicSearch3Error.self)
        try golden.rpc("Subsonic.star", StarTarget.self, RpcVoid.self, error: SubsonicStarError.self)
        try golden.rpc("Subsonic.unstar", StarTarget.self, RpcVoid.self, error: SubsonicUnstarError.self)
        try golden.rpc("Subsonic.getAlbumInfo", SubsonicGetAlbumInfoPayload.self, SubsonicGetAlbumInfoSuccess.self, error: SubsonicGetAlbumInfoError.self)
        try golden.rpc("Subsonic.getArtistInfo", SubsonicGetArtistInfoPayload.self, SubsonicGetArtistInfoSuccess.self, error: SubsonicGetArtistInfoError.self)
        try golden.rpc("Subsonic.getPlaylists", RpcVoid.self, [SubsonicPlaylist].self, error: SubsonicGetPlaylistsError.self)
        try golden.rpc("Subsonic.getRandomSongs", SubsonicGetRandomSongsPayload.self, [SubsonicSong].self, error: SubsonicGetRandomSongsError.self)
        try golden.rpc("Subsonic.getScanStatus", RpcVoid.self, SubsonicGetScanStatusSuccess.self, error: SubsonicGetScanStatusError.self)
        try golden.rpc("Subsonic.getSongsByGenre", SubsonicGetSongsByGenrePayload.self, [SubsonicSong].self, error: SubsonicGetSongsByGenreError.self)
        try golden.rpc("Subsonic.getStarred", RpcVoid.self, SubsonicSearchResult.self, error: SubsonicGetStarredError.self)
        try golden.rpc("Subsonic.getTopSongs", SubsonicGetTopSongsPayload.self, [SubsonicSong].self, error: SubsonicGetTopSongsError.self)
        try golden.rpc("Subsonic.getUser", SubsonicGetUserPayload.self, SubsonicGetUserSuccess.self, error: SubsonicGetUserError.self)
        try golden.rpc("Subsonic.startScan", RpcVoid.self, SubsonicGetScanStatusSuccess.self, error: SubsonicStartScanError.self)
        try golden.rpc("Sync.run", SyncRunPayload.self, SyncProgress.self, error: SyncRunError.self)
        try golden.schema("HostDownloadEvent", HostDownloadEvent.self)
        try golden.schema("HostDownloadRequest", HostDownloadRequest.self)
        try golden.schema("HostErrorKind", HostErrorKind.self)
        try golden.schema("HostWebSocketEvent", HostWebSocketEvent.self)
        try golden.schema("HostWebSocketRequest", HostWebSocketRequest.self)
        try golden.schema("SqlExecuteResult", SqlExecuteResult.self)
        try golden.schema("SqlQueryResult", SqlQueryResult.self)
        try golden.schema("SqlStatement", SqlStatement.self)
        try golden.schema("SqlValue", SqlValue.self)
        try golden.rpc("Host.cancelDownload", HostCancelDownloadPayload.self, RpcVoid.self, error: HostCancelDownloadError.self)
        try golden.rpc("Host.downloadToFile", HostDownloadRequest.self, HostDownloadEvent.self, error: HostDownloadToFileError.self)
        try golden.rpc("Host.secureDelete", HostSecureDeletePayload.self, RpcVoid.self, error: HostSecureDeleteError.self)
        try golden.rpc("Host.secureGet", HostSecureGetPayload.self, (String?).self, error: HostSecureGetError.self)
        try golden.rpc("Host.secureSet", HostSecureSetPayload.self, RpcVoid.self, error: HostSecureSetError.self)
        try golden.rpc("Host.sqlExecute", SqlStatement.self, SqlExecuteResult.self, error: HostSqlExecuteError.self)
        try golden.rpc("Host.sqlQuery", SqlStatement.self, SqlQueryResult.self, error: HostSqlQueryError.self)
        try golden.rpc("Host.sqlTransaction", HostSqlTransactionPayload.self, [SqlExecuteResult].self, error: HostSqlTransactionError.self)
        try golden.rpc("Host.wsClose", HostWsClosePayload.self, RpcVoid.self, error: HostWsCloseError.self)
        try golden.rpc("Host.wsConnect", HostWebSocketRequest.self, HostWebSocketEvent.self, error: HostWsConnectError.self)
        try golden.rpc("Host.wsSend", HostWsSendPayload.self, RpcVoid.self, error: HostWsSendError.self)

        try golden.schema("CachedSongFile", CachedSongFile.self)
        try golden.schema("DownloadPriority", DownloadPriority.self)
        try golden.schema("DownloadStatus", DownloadStatus.self)
        try golden.schema("OfflineDownloadEntry", OfflineDownloadEntry.self)
        try golden.schema("OfflineEnqueueRequest", OfflineEnqueueRequest.self)
        try golden.schema("OfflineErrorKind", OfflineErrorKind.self)
        try golden.schema("OfflinePolicy", OfflinePolicy.self)
        try golden.schema("OfflineStateSnapshot", OfflineStateSnapshot.self)
        try golden.schema("PlaybackErrorKind", PlaybackErrorKind.self)
        try golden.schema("PlaybackSourceMode", PlaybackSourceMode.self)
        try golden.schema("PlaybackState", PlaybackState.self)
        try golden.schema("QueueSongReplayGain", QueueSongReplayGain.self)
        try golden.schema("ReplayGainMode", ReplayGainMode.self)
        try golden.schema("ReplayGainSettings", ReplayGainSettings.self)
        try golden.schema("SleepTimerInput", SleepTimerInput.self)
        try golden.schema("SleepTimerState", SleepTimerState.self)
        try golden.rpc("Offline.cancel", OfflineCancelPayload.self, RpcVoid.self, error: OfflineCancelError.self)
        try golden.rpc("Offline.cancelAll", RpcVoid.self, RpcVoid.self, error: OfflineCancelAllError.self)
        try golden.rpc("Offline.clearCache", RpcVoid.self, RpcVoid.self, error: OfflineClearCacheError.self)
        try golden.rpc("Offline.enqueue", OfflineEnqueueRequest.self, OfflineDownloadEntry.self, error: OfflineEnqueueError.self)
        try golden.rpc("Offline.evict", OfflineEvictPayload.self, RpcVoid.self, error: OfflineEvictError.self)
        try golden.rpc("Offline.getCachedSong", OfflineGetCachedSongPayload.self, CachedSongFile?.self, error: OfflineGetCachedSongError.self)
        try golden.rpc("Offline.getState", RpcVoid.self, OfflineStateSnapshot.self, error: OfflineGetStateError.self)
        try golden.rpc("Offline.setPolicy", OfflinePolicy.self, RpcVoid.self, error: OfflineSetPolicyError.self)
        try golden.rpc("Offline.watchState", RpcVoid.self, OfflineStateSnapshot.self, error: OfflineWatchStateError.self)
        try golden.rpc("Playback.applyCommittedHandoffSnapshot", CommittedHandoffInput.self, RpcVoid.self, error: PlaybackApplyCommittedHandoffSnapshotError.self)
        try golden.rpc("Playback.applyHandoffSnapshot", PlaybackApplyHandoffSnapshotPayload.self, RpcVoid.self, error: PlaybackApplyHandoffSnapshotError.self)
        try golden.rpc("Playback.clear", RpcVoid.self, RpcVoid.self, error: PlaybackClearError.self)
        try golden.rpc("Playback.clearSleepTimer", RpcVoid.self, RpcVoid.self, error: PlaybackClearSleepTimerError.self)
        try golden.rpc("Playback.exportHandoffSnapshot", RpcVoid.self, PlaybackSnapshot?.self, error: PlaybackExportHandoffSnapshotError.self)
        try golden.rpc("Playback.getState", RpcVoid.self, PlaybackState.self, error: PlaybackGetStateError.self)
        try golden.rpc("Playback.importLegacyQueue", PlaybackImportLegacyQueuePayload.self, RpcVoid.self, error: PlaybackImportLegacyQueueError.self)
        try golden.rpc("Playback.next", RpcVoid.self, RpcVoid.self, error: PlaybackNextError.self)
        try golden.rpc("Playback.pause", RpcVoid.self, RpcVoid.self, error: PlaybackPauseError.self)
        try golden.rpc("Playback.play", PlaybackPlayPayload.self, RpcVoid.self, error: PlaybackPlayError.self)
        try golden.rpc("Playback.playAtIndex", PlaybackPlayAtIndexPayload.self, RpcVoid.self, error: PlaybackPlayAtIndexError.self)
        try golden.rpc("Playback.previous", RpcVoid.self, RpcVoid.self, error: PlaybackPreviousError.self)
        try golden.rpc("Playback.restorePersistedState", RpcVoid.self, PlaybackState.self, error: PlaybackRestorePersistedStateError.self)
        try golden.rpc("Playback.seek", PlaybackSeekPayload.self, RpcVoid.self, error: PlaybackSeekError.self)
        try golden.rpc("Playback.setReplayGainConfig", ReplayGainSettings.self, RpcVoid.self, error: PlaybackSetReplayGainConfigError.self)
        try golden.rpc("Playback.setSleepTimer", PlaybackSetSleepTimerPayload.self, RpcVoid.self, error: PlaybackSetSleepTimerError.self)
        try golden.rpc("Playback.setVolume", PlaybackSetVolumePayload.self, RpcVoid.self, error: PlaybackSetVolumeError.self)
        try golden.rpc("Playback.stop", RpcVoid.self, RpcVoid.self, error: PlaybackStopError.self)
        try golden.rpc("Playback.togglePlayPause", RpcVoid.self, RpcVoid.self, error: PlaybackTogglePlayPauseError.self)
        try golden.rpc("Playback.watchState", RpcVoid.self, PlaybackState.self, error: PlaybackWatchStateError.self)
        try golden.schema("HostAudioGainRequest", HostAudioGainRequest.self)
        try golden.schema("HostAudioLoadRequest", HostAudioLoadRequest.self)
        try golden.schema("HostAudioPlaybackStatus", HostAudioPlaybackStatus.self)
        try golden.schema("HostAudioPlayerEvent", HostAudioPlayerEvent.self)
        try golden.schema("HostAudioPreloadRequest", HostAudioPreloadRequest.self)
        try golden.schema("HostAudioSeekRequest", HostAudioSeekRequest.self)
        try golden.schema("HostAudioSource", HostAudioSource.self)
        try golden.schema("HostFileDeleteRequest", HostFileDeleteRequest.self)
        try golden.schema("HostFilePath", HostFilePath.self)
        try golden.schema("HostFileStat", HostFileStat.self)
        try golden.schema("HostFileTransferRequest", HostFileTransferRequest.self)
        try golden.schema("HostInterruptionPhase", HostInterruptionPhase.self)
        try golden.schema("HostLifecycleEvent", HostLifecycleEvent.self)
        try golden.schema("HostNowPlayingInfo", HostNowPlayingInfo.self)
        try golden.schema("HostPlaybackClockAnchor", HostPlaybackClockAnchor.self)
        try golden.schema("HostStoragePaths", HostStoragePaths.self)
        try golden.schema("HostSystemMediaCommand", HostSystemMediaCommand.self)
        try golden.rpc("HostAudioPlayer.events", RpcVoid.self, HostAudioPlayerEvent.self, error: HostAudioPlayerEventsError.self)
        try golden.rpc("HostAudioPlayer.load", HostAudioLoadRequest.self, RpcVoid.self, error: HostAudioPlayerLoadError.self)
        try golden.rpc("HostAudioPlayer.pause", RpcVoid.self, RpcVoid.self, error: HostAudioPlayerPauseError.self)
        try golden.rpc("HostAudioPlayer.play", RpcVoid.self, RpcVoid.self, error: HostAudioPlayerPlayError.self)
        try golden.rpc("HostAudioPlayer.preloadNext", HostAudioPreloadRequest.self, RpcVoid.self, error: HostAudioPlayerPreloadNextError.self)
        try golden.rpc("HostAudioPlayer.seek", HostAudioSeekRequest.self, RpcVoid.self, error: HostAudioPlayerSeekError.self)
        try golden.rpc("HostAudioPlayer.setGain", HostAudioGainRequest.self, RpcVoid.self, error: HostAudioPlayerSetGainError.self)
        try golden.rpc("HostAudioPlayer.stop", RpcVoid.self, RpcVoid.self, error: HostAudioPlayerStopError.self)
        try golden.rpc("HostFileSystem.atomicMove", HostFileTransferRequest.self, RpcVoid.self, error: HostFileSystemAtomicMoveError.self)
        try golden.rpc("HostFileSystem.copyFile", HostFileTransferRequest.self, RpcVoid.self, error: HostFileSystemCopyFileError.self)
        try golden.rpc("HostFileSystem.delete", HostFileDeleteRequest.self, RpcVoid.self, error: HostFileSystemDeleteError.self)
        try golden.rpc("HostFileSystem.exists", HostFilePath.self, Bool.self, error: HostFileSystemExistsError.self)
        try golden.rpc("HostFileSystem.freeBytes", HostFilePath.self, String.self, error: HostFileSystemFreeBytesError.self)
        try golden.rpc("HostFileSystem.stat", HostFilePath.self, HostFileStat.self, error: HostFileSystemStatError.self)
        try golden.rpc("HostFileSystem.storagePaths", RpcVoid.self, HostStoragePaths.self, error: HostFileSystemStoragePathsError.self)
        try golden.rpc("HostLifecycle.events", RpcVoid.self, HostLifecycleEvent.self, error: HostLifecycleEventsError.self)
        try golden.rpc("HostSystemMedia.clear", RpcVoid.self, RpcVoid.self, error: HostSystemMediaClearError.self)
        try golden.rpc("HostSystemMedia.commands", RpcVoid.self, HostSystemMediaCommand.self, error: HostSystemMediaCommandsError.self)
        try golden.rpc("HostSystemMedia.publishNowPlaying", HostNowPlayingInfo.self, RpcVoid.self, error: HostSystemMediaPublishNowPlayingError.self)
        golden.assertComplete()
    }

    private func withCore(
        _ operation: @escaping @Sendable (CoreRpcClient, QuickJSHost, Phase1Host) async throws -> Void
    ) async throws {
        try await withDeadline(seconds: 10) {
            let url = AonsokuCoreBundle.url
            let bundle = try String(contentsOf: url, encoding: .utf8)
            let engine = try QuickJSHost()
            let host = Phase1Host()
            let server = HostRpcServer(transport: engine)
            let ports = UnconfiguredPhase3Ports()
            HostRpcDispatcher.register(
                on: server, host: host, hostAudioPlayer: ports, hostFileSystem: ports,
                hostLifecycle: ports, hostLyrics: host, hostSystemMedia: ports
            )
            defer { withExtendedLifetime(server) {} }
            try engine.evalModule(bundle, filename: url.lastPathComponent)
            let core = CoreRpcClient(client: EffectRpcClient(transport: engine))
            try await operation(core, engine, host)
        }
    }

    private static func queueSong(_ title: String) -> QueueSong {
        .init(album: "Album", artist: "Artist", duration: 4, id: title,
              streamUrl: "https://audio.example.test/\(title)", title: title)
    }

    private static func lyricsSong(_ title: String) -> LyricsSongQuery {
        .init(album: "Album", artist: "Artist", durationSeconds: 4,
              id: title, path: "Album/\(title).flac", title: title)
    }
}

private actor Phase1Host: HostService, HostLyricsService {
    private struct TextKey: Hashable {
        let song: String
        let cache: String
    }

    private var choices: [String: HostLyricsGetChoiceSuccess] = [:]
    private var structured: [String: [HostLyricsGetStructuredSuccessItem]] = [:]
    private var texts: [TextKey: HostLyricsGetCachedTextSuccess] = [:]
    private(set) var savedTexts = 0
    private(set) var cachedTextHits = 0
    private(set) var requestedTitles: [String] = []

    func cancelDownload(_ payload: HostCancelDownloadPayload) async throws { throw HostCancelDownloadError.hostError(kind: .other) }
    func downloadToFile(_ payload: HostDownloadRequest, emit: @escaping @Sendable ([HostDownloadEvent]) async throws -> Void) async throws { throw HostDownloadToFileError.hostError(kind: .other) }
    func secureDelete(_ payload: HostSecureDeletePayload) async throws { throw HostSecureDeleteError.hostError(kind: .other) }
    func secureGet(_ payload: HostSecureGetPayload) async throws -> String? { nil }
    func secureSet(_ payload: HostSecureSetPayload) async throws { throw HostSecureSetError.hostError(kind: .other) }
    func sqlExecute(_ payload: SqlStatement) async throws -> SqlExecuteResult { throw HostSqlExecuteError.hostError(kind: .other) }
    func sqlQuery(_ payload: SqlStatement) async throws -> SqlQueryResult { throw HostSqlQueryError.hostError(kind: .other) }
    func sqlTransaction(_ payload: HostSqlTransactionPayload) async throws -> [SqlExecuteResult] { throw HostSqlTransactionError.hostError(kind: .other) }
    func wsClose(_ payload: HostWsClosePayload) async throws { throw HostWsCloseError.hostError(kind: .other) }
    func wsConnect(_ payload: HostWebSocketRequest, emit: @escaping @Sendable ([HostWebSocketEvent]) async throws -> Void) async throws { throw HostWsConnectError.hostError(kind: .other) }
    func wsSend(_ payload: HostWsSendPayload) async throws { throw HostWsSendError.hostError(kind: .other) }

    func httpRequest(_ payload: HostHttpRequest) async throws -> HostHttpResponse {
        XCTAssertEqual(payload.method, "GET")
        XCTAssertEqual(payload.timeoutMs, 10_000)
        XCTAssertNil(payload.body)
        let url = try XCTUnwrap(URLComponents(string: payload.url))
        XCTAssertEqual(url.host, "lrclib.net")
        XCTAssertEqual(url.path, "/api/get")
        let title = try XCTUnwrap(url.queryItems?.first { $0.name == "track_name" }?.value)
        requestedTitles.append(title)
        if title == "With lyrics" {
            return .init(body: #"{"syncedLyrics":"[00:01.25]From host"}"#, headers: [:], status: 200)
        }
        XCTAssertEqual(title, "Missing")
        return .init(body: "", headers: [:], status: 404)
    }

    func getChoice(_ payload: HostLyricsGetChoicePayload) async throws -> HostLyricsGetChoiceSuccess? {
        if payload.songKey.contains("Storage error") {
            throw HostLyricsGetChoiceError.lyricsError(message: "storage unavailable")
        }
        return choices[payload.songKey]
    }

    func saveChoice(_ payload: HostLyricsSaveChoicePayload) async throws {
        XCTAssertEqual(payload.maxChoices, 50)
        choices[payload.songKey] = payload.choice
    }

    func getStructured(_ payload: HostLyricsGetStructuredPayload) async throws -> [HostLyricsGetStructuredSuccessItem] {
        structured[payload.songId] ?? []
    }

    func saveStructured(_ payload: HostLyricsSaveStructuredPayload) async throws {
        structured[payload.songId] = payload.tracks
    }

    func getCachedText(_ payload: HostLyricsGetCachedTextPayload) async throws -> HostLyricsGetCachedTextSuccess? {
        let text = texts[TextKey(song: payload.songKey, cache: payload.cacheKey)]
        if text != nil { cachedTextHits += 1 }
        return text
    }

    func saveCachedText(_ payload: HostLyricsSaveCachedTextPayload) async throws {
        texts[TextKey(song: payload.songKey, cache: payload.cacheKey)] = payload.text
        savedTexts += 1
    }

    func clearSongData(_ payload: HostLyricsClearSongDataPayload) async throws {
        structured.removeValue(forKey: payload.songId)
        texts = texts.filter { $0.key.song != payload.songKey }
    }
}

private struct Phase1GoldenVectors {
    let vectors: ContractVectors
    private var checkedRpcs: Set<String> = []
    private var checkedSchemas: Set<String> = []

    init(vectors: ContractVectors) {
        self.vectors = vectors
    }

    mutating func schema<T: Codable>(_ name: String, _ type: T.Type) throws {
        let channel = (name.hasPrefix("Host") || name.hasPrefix("Sql")) ? vectors.host : vectors.core
        try check(XCTUnwrap(channel.schemas[name]), as: type, label: name)
        checkedSchemas.insert(name)
    }

    mutating func mutation<P: Codable, E: Codable>(_ tag: String, _ payload: P.Type, _ error: E.Type) throws {
        try rpc(tag, payload, QueueAddToUserQueueSuccess.self, error: error)
    }

    mutating func rpc<P: Codable, S: Codable>(
        _ tag: String, _ payload: P.Type, _ success: S.Type, error: (any Codable.Type)? = nil
    ) throws {
        let channel = tag.hasPrefix("Host") ? vectors.host : vectors.core
        let rpc = try XCTUnwrap(channel.rpcs[tag])
        XCTAssertEqual(rpc.stream, ["Coordination.watchAlbumTrackCovers", "Coordination.watchEvents", "Coordination.watchHistory", "Coordination.watchShuffleExclusions", "Coordination.watchState", "Queue.watchState", "Session.watchState", "Sync.run", "Host.downloadToFile", "Host.wsConnect", "Offline.watchState", "Playback.watchState", "HostAudioPlayer.events", "HostLifecycle.events", "HostSystemMedia.commands", "Companion.watchRun"].contains(tag))
        let optionalPayloadKeys: Set<String>
        switch tag {
        case "Queue.setContextQueue": optionalPayloadKeys = ["sourceId", "sourceName"]
        case "Lyrics.load": optionalPayloadKeys = ["subsonic"]
        default: optionalPayloadKeys = []
        }
        try check(rpc.payload, as: payload, label: "\(tag) payload", optionalKeys: optionalPayloadKeys)
        try check(rpc.success, as: success, label: "\(tag) success")
        if let error {
            try check(XCTUnwrap(rpc.error), as: error, label: "\(tag) error")
        } else {
            XCTAssertNil(rpc.error, tag)
        }
        checkedRpcs.insert(tag)
    }

    func assertComplete() {
        XCTAssertEqual(checkedRpcs, Set(vectors.core.rpcs.keys).union(vectors.host.rpcs.keys))
        XCTAssertEqual(checkedSchemas, Set(vectors.core.schemas.keys).union(vectors.host.schemas.keys))
    }

    private func check<T: Codable>(
        _ samples: [RpcJSON], as type: T.Type, label: String, optionalKeys: Set<String> = []
    ) throws {
        XCTAssertFalse(samples.isEmpty, label)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for sample in samples {
            let decoded = try sample.decode(type)
            XCTAssertEqual(
                try encoder.encode(decoded),
                try encoder.encode(omitOptionalNulls(sample, optionalKeys: optionalKeys)),
                label
            )
        }
    }

    // The generated optionals encode nil as a missing key. Required nullable fields keep null.
    private func omitOptionalNulls(_ value: RpcJSON, optionalKeys: Set<String> = []) -> RpcJSON {
        switch value {
        case .object(let object):
            let keys = object["streamUrl"] == nil ? optionalKeys : optionalKeys.union([
                "albumId", "artistId", "cachedFileUri", "coverArtId", "extraJson", "replayGain",
            ])
            var result: [String: RpcJSON] = [:]
            for (key, child) in object {
                if case .null = child, keys.contains(key) { continue }
                result[key] = omitOptionalNulls(
                    child, optionalKeys: key == "replayGain" ? ["albumGain", "albumPeak", "trackGain", "trackPeak"] : []
                )
            }
            return .object(result)
        case .array(let values):
            return .array(values.map { omitOptionalNulls($0) })
        default:
            return value
        }
    }
}
