package github.realtvop.aonsoku.sdk.generated

import github.realtvop.aonsoku.sdk.phase0.ContractVectors
import github.realtvop.aonsoku.sdk.rpc.EffectRpcSdk
import github.realtvop.aonsoku.sdk.rpc.RpcCause
import github.realtvop.aonsoku.sdk.rpc.RpcChannel
import github.realtvop.aonsoku.sdk.rpc.RpcExit
import github.realtvop.aonsoku.sdk.rpc.RpcFrameTransport
import github.realtvop.aonsoku.sdk.rpc.RpcMessage
import github.realtvop.aonsoku.sdk.rpc.RpcVoid
import github.realtvop.aonsoku.sdk.rpc.decodeFrame
import github.realtvop.aonsoku.sdk.rpc.rpcJson
import java.io.File
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.KSerializer
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.nullable
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class Phase1CoreContractTests {
    @Test
    fun generatedQueueAndLyricsUseDuplexFrames() = runTest {
        val vectors = loadVectors()
        val core = vectors.core.rpcs
        val hostVectors = vectors.host.rpcs
        val transport = CorePeer()
        val host = LyricsHost()
        EffectRpcSdk(transport, StandardTestDispatcher(testScheduler)).use { sdk ->
            val client = CoreRpcClient(sdk.client)
            val ports = UnconfiguredPhase3Ports
            HostRpcDispatcher.register(
                sdk.host, host, ports.audioPlayer, ports.fileSystem, ports.lifecycle, host, ports.systemMedia,
            )

            val setContext = core.getValue("Queue.setContextQueue")
            val contextPayload = setContext.payload.first { it.jsonObject.getValue("songs").jsonArray.isNotEmpty() }
            val contextResult = setContext.success.first {
                (it.jsonObject["action"] as? JsonObject)?.get("_tag") == JsonPrimitive("loadSong")
            }
            val context = async {
                client.queue.setContextQueue(rpcJson.decodeFromJsonElement(QueueSetContextQueuePayload.serializer(), contextPayload))
            }
            val contextRequest = transport.request("Queue.setContextQueue")
            assertEquals(contextPayload, contextRequest.payload)
            transport.reply(RpcChannel.CORE, RpcMessage.Exit(contextRequest.id, RpcExit.Success(contextResult)))
            assertEquals(contextResult, rpcJson.encodeToJsonElement(QueueAddToUserQueueSuccess.serializer(), context.await()))

            val state = contextResult.jsonObject.getValue("state")
            val watched = async { client.queue.watchState().toList() }
            val watchRequest = transport.request("Queue.watchState")
            assertEquals(JsonNull, watchRequest.payload)
            transport.reply(RpcChannel.CORE, RpcMessage.Chunk(watchRequest.id, listOf(state)))
            assertEquals(RpcMessage.Ack(watchRequest.id), transport.next(RpcChannel.CORE))
            transport.reply(RpcChannel.CORE, RpcMessage.Exit(watchRequest.id, RpcExit.Success(JsonNull)))
            assertEquals(
                listOf(rpcJson.decodeFromJsonElement(QueueAddToUserQueueSuccessState.serializer(), state)),
                watched.await(),
            )

            val next = core.getValue("Queue.next")
            val failure = checkNotNull(next.error).single()
            val typedError = async {
                try {
                    client.queue.next(QueueNextPayload())
                    fail("Expected a tagged queue error")
                } catch (error: QueueNextErrorException) {
                    assertEquals(failure, rpcJson.encodeToJsonElement(QueueNextErrorException.Serializer, error))
                }
            }
            val nextRequest = transport.request("Queue.next")
            transport.reply(RpcChannel.CORE, RpcMessage.Exit(nextRequest.id, RpcExit.Failure(listOf(RpcCause.Fail(failure)))))
            typedError.await()

            val load = core.getValue("Lyrics.load")
            val loadPayload = load.payload.first()
            val lyrics = async { client.lyrics.load(rpcJson.decodeFromJsonElement(LyricsLoadPayload.serializer(), loadPayload)) }
            val loadRequest = transport.request("Lyrics.load")
            assertEquals(loadPayload, loadRequest.payload)

            val http = hostVectors.getValue("Host.httpRequest")
            val httpPayload = http.payload.first { it.jsonObject.getValue("headers").jsonObject.isNotEmpty() }
            val httpResult = transport.callHost("Host.httpRequest", httpPayload, 1)
            assertEquals(rpcJson.decodeFromJsonElement(HostHttpRequest.serializer(), httpPayload), host.lastRequest)
            assertEquals(rpcJson.encodeToJsonElement(HostHttpResponse.serializer(), LyricsHost.response), httpResult)

            val save = hostVectors.getValue("HostLyrics.saveCachedText").payload.first()
            assertEquals(JsonNull, transport.callHost("HostLyrics.saveCachedText", save, 2))
            val get = hostVectors.getValue("HostLyrics.getCachedText").payload.first()
            assertEquals(save.jsonObject.getValue("text"), transport.callHost("HostLyrics.getCachedText", get, 3))

            val lyricsResult = load.success.first {
                it.jsonObject.getValue("result").jsonObject["_tag"] == JsonPrimitive("synced")
            }
            transport.reply(RpcChannel.CORE, RpcMessage.Exit(loadRequest.id, RpcExit.Success(lyricsResult)))
            assertEquals(lyricsResult, rpcJson.encodeToJsonElement(LyricsLoadSuccess.serializer(), lyrics.await()))
            assertTrue(transport.sent.tryReceive().isFailure)
        }
    }


    @Test
    fun goldenContractVectorsRoundTripThroughGeneratedSerializers() {
        val vectors = loadVectors()
        assertEquals(1, vectors.version)
        assertEquals(0, vectors.core.channel)
        assertEquals(1, vectors.host.channel)
        val golden = Phase1GoldenVectors(vectors)

        golden.schema("LyricsData", LyricsData.serializer())
        golden.schema("LyricsResult", LyricsResult.serializer())
        golden.schema("LyricsSettingsInput", LyricsSettingsInput.serializer())
        golden.schema("LyricsSongQuery", LyricsSongQuery.serializer())
        golden.schema("QueueAddToUserQueueSuccessStateContextQueue", QueueAddToUserQueueSuccessStateContextQueue.serializer())
        golden.schema("QueueAddToUserQueueSuccessStateLoopState", QueueAddToUserQueueSuccessStateLoopState.serializer())
        golden.schema("QueueExportHandoffStateSuccess", QueueExportHandoffStateSuccess.serializer())
        golden.schema("QueueShuffleSkip", QueueShuffleSkip.serializer())
        golden.schema("QueueSong", QueueSong.serializer())
        golden.schema("QueueSourceId", QueueSourceId.serializer())
        golden.schema("SubsonicLyricsParams", SubsonicLyricsParams.serializer())
        golden.schema("HostHttpRequest", HostHttpRequest.serializer())
        golden.schema("HostHttpResponse", HostHttpResponse.serializer())

        golden.rpc("Lyrics.clearNegativeCache", RpcVoid.serializer(), RpcVoid.serializer())
        golden.rpc("Lyrics.load", LyricsLoadPayload.serializer(), LyricsLoadSuccess.serializer(),
            LyricsLoadErrorException.Serializer)
        golden.rpc("Lyrics.parse", LyricsParsePayload.serializer(), LyricsResult.serializer())
        golden.rpc("Lyrics.searchCustom", LyricsSearchCustomPayload.serializer(), ListSerializer(LyricsSearchCustomSuccessItem.serializer()),
            LyricsSearchCustomErrorException.Serializer)
        golden.rpc("Lyrics.setChoice", LyricsSetChoicePayload.serializer(), RpcVoid.serializer(),
            LyricsSetChoiceErrorException.Serializer)
        golden.mutation("Queue.addToUserQueue", QueueAddToUserQueuePayload.serializer(), QueueAddToUserQueueErrorException.Serializer)
        golden.mutation("Queue.clear", RpcVoid.serializer(), QueueClearErrorException.Serializer)
        golden.rpc("Queue.exportHandoffState", RpcVoid.serializer(), QueueExportHandoffStateSuccess.serializer())
        golden.rpc("Queue.getState", RpcVoid.serializer(), QueueAddToUserQueueSuccessState.serializer())
        golden.mutation("Queue.markAsShuffled", QueueMarkAsShuffledPayload.serializer(), QueueMarkAsShuffledErrorException.Serializer)
        golden.rpc("Queue.needsReplacementConfirmation", RpcVoid.serializer(), Boolean.serializer())
        golden.mutation("Queue.next", QueueNextPayload.serializer(), QueueNextErrorException.Serializer)
        golden.mutation("Queue.onTrackEnded", RpcVoid.serializer(), QueueOnTrackEndedErrorException.Serializer)
        golden.rpc("Queue.peekNextDeterministic", RpcVoid.serializer(), QueueSong.serializer().nullable)
        golden.mutation("Queue.playAtIndex", QueuePlayAtIndexPayload.serializer(), QueuePlayAtIndexErrorException.Serializer)
        golden.mutation("Queue.previous", QueuePreviousPayload.serializer(), QueuePreviousErrorException.Serializer)
        golden.mutation("Queue.removeFromUserQueue", QueueRemoveFromUserQueuePayload.serializer(), QueueRemoveFromUserQueueErrorException.Serializer)
        golden.mutation("Queue.reorderContextQueue", QueueReorderContextQueuePayload.serializer(), QueueReorderContextQueueErrorException.Serializer)
        golden.mutation("Queue.reorderUserQueue", QueueReorderUserQueuePayload.serializer(), QueueReorderUserQueueErrorException.Serializer)
        golden.mutation("Queue.restoreState", QueueRestoreStatePayload.serializer(), QueueRestoreStateErrorException.Serializer)
        golden.mutation("Queue.setContextQueue", QueueSetContextQueuePayload.serializer(), QueueSetContextQueueErrorException.Serializer)
        golden.mutation("Queue.setLoopState", QueueSetLoopStatePayload.serializer(), QueueSetLoopStateErrorException.Serializer)
        golden.mutation("Queue.setShuffle", QueueSetShufflePayload.serializer(), QueueSetShuffleErrorException.Serializer)
        golden.rpc("Queue.setShuffleSkip", QueueShuffleSkip.serializer(), RpcVoid.serializer())
        golden.mutation("Queue.updateContextQueue", QueueUpdateContextQueuePayload.serializer(), QueueUpdateContextQueueErrorException.Serializer)
        golden.rpc("Queue.watchState", RpcVoid.serializer(), QueueAddToUserQueueSuccessState.serializer())
        golden.rpc("Host.httpRequest", HostHttpRequest.serializer(), HostHttpResponse.serializer(),
            HostHttpRequestErrorException.Serializer)
        golden.rpc("HostLyrics.clearSongData", HostLyricsClearSongDataPayload.serializer(), RpcVoid.serializer(),
            HostLyricsClearSongDataErrorException.Serializer)
        golden.rpc("HostLyrics.getCachedText", HostLyricsGetCachedTextPayload.serializer(), HostLyricsGetCachedTextSuccess.serializer().nullable,
            HostLyricsGetCachedTextErrorException.Serializer)
        golden.rpc("HostLyrics.getChoice", HostLyricsGetChoicePayload.serializer(), HostLyricsGetChoiceSuccess.serializer().nullable,
            HostLyricsGetChoiceErrorException.Serializer)
        golden.rpc("HostLyrics.getStructured", HostLyricsGetStructuredPayload.serializer(), ListSerializer(HostLyricsGetStructuredSuccessItem.serializer()),
            HostLyricsGetStructuredErrorException.Serializer)
        golden.rpc("HostLyrics.saveCachedText", HostLyricsSaveCachedTextPayload.serializer(), RpcVoid.serializer(),
            HostLyricsSaveCachedTextErrorException.Serializer)
        golden.rpc("HostLyrics.saveChoice", HostLyricsSaveChoicePayload.serializer(), RpcVoid.serializer(),
            HostLyricsSaveChoiceErrorException.Serializer)
        golden.rpc("HostLyrics.saveStructured", HostLyricsSaveStructuredPayload.serializer(), RpcVoid.serializer(),
            HostLyricsSaveStructuredErrorException.Serializer)

        golden.schema("AccountScope", AccountScope.serializer())
        golden.schema("CommittedHandoffInput", CommittedHandoffInput.serializer())
        golden.schema("AlbumListOptions", AlbumListOptions.serializer())
        golden.schema("AlbumQuery", AlbumQuery.serializer())
        golden.schema("ArtistQuery", ArtistQuery.serializer())
        golden.rpc("Companion.acquire", CompanionAcquirePayload.serializer(), CompanionAcquireSuccess.serializer(), CompanionAcquireErrorException.Serializer)
        golden.rpc("Companion.acquisitions", RpcVoid.serializer(), CompanionAcquisitionsSuccess.serializer(), CompanionAcquisitionsErrorException.Serializer)
        golden.rpc("Companion.findAddedSongs", RpcVoid.serializer(), CompanionAcquisitionsSuccess.serializer(), CompanionFindAddedSongsErrorException.Serializer)
        golden.rpc("Companion.adminSettings", RpcVoid.serializer(), CompanionAdminSettings.serializer(), CompanionAdminSettingsErrorException.Serializer)
        golden.rpc("Companion.adminWorkflow", CompanionAdminWorkflowPayload.serializer(), CompanionWorkflowText.serializer(), CompanionAdminWorkflowErrorException.Serializer)
        golden.rpc("Companion.adminWorkflows", RpcVoid.serializer(), CompanionWorkflowFileList.serializer(), CompanionAdminWorkflowsErrorException.Serializer)
        golden.rpc("Companion.cancelAcquisition", CompanionCancelAcquisitionPayload.serializer(), CompanionAcquireSuccess.serializer(), CompanionCancelAcquisitionErrorException.Serializer)
        golden.rpc("Companion.cancelRun", CompanionCancelRunPayload.serializer(), CompanionRun.serializer(), CompanionCancelRunErrorException.Serializer)
        golden.rpc("Companion.capabilities", RpcVoid.serializer(), CompanionCapabilities.serializer(), CompanionCapabilitiesErrorException.Serializer)
        golden.rpc("Companion.clearConnection", RpcVoid.serializer(), RpcVoid.serializer(), CompanionClearConnectionErrorException.Serializer)
        golden.rpc("Companion.commitRun", CompanionCommitRunPayload.serializer(), CompanionCommitResult.serializer(), CompanionCommitRunErrorException.Serializer)
        golden.rpc("Companion.connection", RpcVoid.serializer(), CompanionConnectionInfo.serializer(), CompanionConnectionErrorException.Serializer)
        golden.rpc("Companion.deleteRun", CompanionDeleteRunPayload.serializer(), RpcVoid.serializer(), CompanionDeleteRunErrorException.Serializer)
        golden.rpc("Companion.deleteWorkflow", CompanionDeleteWorkflowPayload.serializer(), CompanionWorkflowRemoved.serializer(), CompanionDeleteWorkflowErrorException.Serializer)
        golden.rpc("Companion.explore", CompanionExplorePayload.serializer(), CompanionExplore.serializer(), CompanionExploreErrorException.Serializer)
        golden.rpc("Companion.feed", CompanionFeedPayload.serializer(), CompanionFeedPage.serializer(), CompanionFeedErrorException.Serializer)
        golden.rpc("Companion.fileMetadata", CompanionFileMetadataPayload.serializer(), CompanionFileMetadata.serializer(), CompanionFileMetadataErrorException.Serializer)
        golden.rpc("Companion.installPluginArchive", CompanionInstallPluginArchivePayload.serializer(), CompanionPluginInstall.serializer(), CompanionInstallPluginArchiveErrorException.Serializer)
        golden.rpc("Companion.installPluginFromGitHub", CompanionInstallPluginFromGitHubPayload.serializer(), CompanionPluginInstall.serializer(), CompanionInstallPluginFromGitHubErrorException.Serializer)
        golden.rpc("Companion.item", CompanionItemPayload.serializer(), CompanionItemPage.serializer(), CompanionItemErrorException.Serializer)
        golden.rpc("Companion.libraryFiles", CompanionLibraryFilesPayload.serializer(), CompanionLibraryListing.serializer(), CompanionLibraryFilesErrorException.Serializer)
        golden.rpc("Companion.moveFile", CompanionMoveFilePayload.serializer(), CompanionMoveResult.serializer(), CompanionMoveFileErrorException.Serializer)
        golden.rpc("Companion.pluginUpdates", CompanionPluginUpdatesPayload.serializer(), CompanionPluginUpdates.serializer(), CompanionPluginUpdatesErrorException.Serializer)
        golden.rpc("Companion.pluginVersions", CompanionPluginVersionsPayload.serializer(), CompanionPluginVersions.serializer(), CompanionPluginVersionsErrorException.Serializer)
        golden.rpc("Companion.githubReleases", CompanionGithubReleasesPayload.serializer(), CompanionGitHubReleases.serializer(), CompanionGithubReleasesErrorException.Serializer)
        golden.rpc("Companion.plugins", RpcVoid.serializer(), CompanionPluginList.serializer(), CompanionPluginsErrorException.Serializer)
        golden.rpc("Companion.reload", CompanionReloadPayload.serializer(), RpcVoid.serializer(), CompanionReloadErrorException.Serializer)
        golden.rpc("Companion.removePlugin", CompanionRemovePluginPayload.serializer(), RpcVoid.serializer(), CompanionRemovePluginErrorException.Serializer)
        golden.rpc("Companion.rescanPlugins", RpcVoid.serializer(), CompanionPluginRescan.serializer(), CompanionRescanPluginsErrorException.Serializer)
        golden.rpc("Companion.restartPlugin", CompanionRestartPluginPayload.serializer(), CompanionPlugin.serializer(), CompanionRestartPluginErrorException.Serializer)
        golden.rpc("Companion.retryAcquisition", CompanionRetryAcquisitionPayload.serializer(), CompanionAcquireSuccess.serializer(), CompanionRetryAcquisitionErrorException.Serializer)
        golden.rpc("Companion.retryRun", CompanionRetryRunPayload.serializer(), CompanionRun.serializer(), CompanionRetryRunErrorException.Serializer)
        golden.rpc("Companion.rollbackPlugin", CompanionRollbackPluginPayload.serializer(), CompanionPluginInstall.serializer(), CompanionRollbackPluginErrorException.Serializer)
        golden.rpc("Companion.run", CompanionRunPayload.serializer(), CompanionRun.serializer(), CompanionRunErrorException.Serializer)
        golden.rpc("Companion.runPluginAction", CompanionRunPluginActionPayload.serializer(), CompanionActionResult.serializer(), CompanionRunPluginActionErrorException.Serializer)
        golden.rpc("Companion.runs", CompanionRunsPayload.serializer(), CompanionRunList.serializer(), CompanionRunsErrorException.Serializer)
        golden.rpc("Companion.savePluginSettings", CompanionSavePluginSettingsPayload.serializer(), CompanionPlugin.serializer(), CompanionSavePluginSettingsErrorException.Serializer)
        golden.rpc("Companion.saveSettings", CompanionSaveSettingsPayload.serializer(), CompanionAdminSettings.serializer(), CompanionSaveSettingsErrorException.Serializer)
        golden.rpc("Companion.saveWorkflow", CompanionSaveWorkflowPayload.serializer(), CompanionWorkflowText.serializer(), CompanionSaveWorkflowErrorException.Serializer)
        golden.rpc("Companion.scanLibrary", RpcVoid.serializer(), CompanionScanResult.serializer(), CompanionScanLibraryErrorException.Serializer)
        golden.rpc("Companion.search", CompanionSearchPayload.serializer(), CompanionSearch.serializer(), CompanionSearchErrorException.Serializer)
        golden.rpc("Companion.services", RpcVoid.serializer(), ListSerializer(CompanionServiceInfo.serializer()), CompanionServicesErrorException.Serializer)
        golden.rpc("Companion.setConnection", CompanionSetConnectionPayload.serializer(), CompanionConnectionInfo.serializer(), CompanionSetConnectionErrorException.Serializer)
        golden.rpc("Companion.setPlugin", CompanionSetPluginPayload.serializer(), CompanionPlugin.serializer(), CompanionSetPluginErrorException.Serializer)
        golden.rpc("Companion.stationNext", CompanionStationNextPayload.serializer(), CompanionStationNext.serializer(), CompanionStationNextErrorException.Serializer)
        golden.rpc("Companion.stations", CompanionStationsPayload.serializer(), CompanionStations.serializer(), CompanionStationsErrorException.Serializer)
        golden.rpc("Companion.trashFile", CompanionTrashFilePayload.serializer(), CompanionTrashResult.serializer(), CompanionTrashFileErrorException.Serializer)
        golden.rpc("Companion.triggerRun", CompanionTriggerRunPayload.serializer(), CompanionRun.serializer(), CompanionTriggerRunErrorException.Serializer)
        golden.rpc("Companion.updateAllPlugins", CompanionUpdateAllPluginsPayload.serializer(), CompanionUpdateAll.serializer(), CompanionUpdateAllPluginsErrorException.Serializer)
        golden.rpc("Companion.updateArtifact", CompanionUpdateArtifactPayload.serializer(), CompanionArtifact.serializer(), CompanionUpdateArtifactErrorException.Serializer)
        golden.rpc("Companion.updateFile", CompanionUpdateFilePayload.serializer(), CompanionFileUpdateResult.serializer(), CompanionUpdateFileErrorException.Serializer)
        golden.rpc("Companion.updatePlugin", CompanionUpdatePluginPayload.serializer(), CompanionPluginInstall.serializer(), CompanionUpdatePluginErrorException.Serializer)
        golden.rpc("Companion.validateWorkflow", CompanionValidateWorkflowPayload.serializer(), CompanionWorkflowCheck.serializer(), CompanionValidateWorkflowErrorException.Serializer)
        golden.rpc("Companion.warmupService", CompanionWarmupServicePayload.serializer(), CompanionServiceInfo.serializer(), CompanionWarmupServiceErrorException.Serializer)
        golden.rpc("Companion.watchRun", CompanionWatchRunPayload.serializer(), CompanionRunUpdate.serializer(), CompanionWatchRunErrorException.Serializer)
        golden.rpc("Companion.workflows", RpcVoid.serializer(), CompanionWorkflowList.serializer(), CompanionWorkflowsErrorException.Serializer)
        golden.rpc("HostUpload.uploadFile", HostUploadRequest.serializer(), HostUploadResponse.serializer(), HostUploadUploadFileErrorException.Serializer)
        golden.schema("CompanionActionResult", CompanionActionResult.serializer())
        golden.schema("CompanionAdminSettings", CompanionAdminSettings.serializer())
        golden.schema("CompanionArtifact", CompanionArtifact.serializer())
        golden.schema("CompanionAudioInfo", CompanionAudioInfo.serializer())
        golden.schema("CompanionCapabilities", CompanionCapabilities.serializer())
        golden.schema("CompanionCommitResult", CompanionCommitResult.serializer())
        golden.schema("CompanionConnectionInfo", CompanionConnectionInfo.serializer())
        golden.schema("CompanionDiscoveryResult", CompanionDiscoveryResult.serializer())
        golden.schema("CompanionDiscoveryType", CompanionDiscoveryType.serializer())
        golden.schema("CompanionDuplicatePolicy", CompanionDuplicatePolicy.serializer())
        golden.schema("CompanionFileMetadata", CompanionFileMetadata.serializer())
        golden.schema("CompanionFileUpdateResult", CompanionFileUpdateResult.serializer())
        golden.schema("CompanionGitHubReleases", CompanionGitHubReleases.serializer())
        golden.schema("CompanionLibraryEntry", CompanionLibraryEntry.serializer())
        golden.schema("CompanionLibraryListing", CompanionLibraryListing.serializer())
        golden.schema("CompanionLogStream", CompanionLogStream.serializer())
        golden.schema("CompanionMoveResult", CompanionMoveResult.serializer())
        golden.schema("CompanionPlugin", CompanionPlugin.serializer())
        golden.schema("CompanionPluginInstall", CompanionPluginInstall.serializer())
        golden.schema("CompanionPluginList", CompanionPluginList.serializer())
        golden.schema("CompanionPluginRelease", CompanionPluginRelease.serializer())
        golden.schema("CompanionPluginRescan", CompanionPluginRescan.serializer())
        golden.schema("CompanionPluginSetting", CompanionPluginSetting.serializer())
        golden.schema("CompanionPluginSource", CompanionPluginSource.serializer())
        golden.schema("CompanionPluginUpdate", CompanionPluginUpdate.serializer())
        golden.schema("CompanionPluginUpdates", CompanionPluginUpdates.serializer())
        golden.schema("CompanionPluginValue", CompanionPluginValue.serializer())
        golden.schema("CompanionPluginVersions", CompanionPluginVersions.serializer())
        golden.schema("CompanionProvider", CompanionProvider.serializer())
        golden.schema("CompanionProviderStatus", CompanionProviderStatus.serializer())
        golden.schema("CompanionRun", CompanionRun.serializer())
        golden.schema("CompanionRunFailure", CompanionRunFailure.serializer())
        golden.schema("CompanionRunList", CompanionRunList.serializer())
        golden.schema("CompanionRunStatus", CompanionRunStatus.serializer())
        golden.schema("CompanionRunStep", CompanionRunStep.serializer())
        golden.schema("CompanionRunUpdate", CompanionRunUpdate.serializer())
        golden.schema("CompanionScanResult", CompanionScanResult.serializer())
        golden.schema("CompanionSearch", CompanionSearch.serializer())
        golden.schema("CompanionServiceInfo", CompanionServiceInfo.serializer())
        golden.schema("CompanionSetting", CompanionSetting.serializer())
        golden.schema("CompanionStepStatus", CompanionStepStatus.serializer())
        golden.schema("CompanionTrackMetadata", CompanionTrackMetadata.serializer())
        golden.schema("CompanionTrashResult", CompanionTrashResult.serializer())
        golden.schema("CompanionUpdateAll", CompanionUpdateAll.serializer())
        golden.schema("CompanionUpdateKind", CompanionUpdateKind.serializer())
        golden.schema("CompanionWorkflow", CompanionWorkflow.serializer())
        golden.schema("CompanionWorkflowCheck", CompanionWorkflowCheck.serializer())
        golden.schema("CompanionWorkflowFile", CompanionWorkflowFile.serializer())
        golden.schema("CompanionWorkflowFileList", CompanionWorkflowFileList.serializer())
        golden.schema("CompanionWorkflowInput", CompanionWorkflowInput.serializer())
        golden.schema("CompanionWorkflowList", CompanionWorkflowList.serializer())
        golden.schema("CompanionWorkflowProblem", CompanionWorkflowProblem.serializer())
        golden.schema("CompanionWorkflowRemoved", CompanionWorkflowRemoved.serializer())
        golden.schema("CompanionWorkflowSource", CompanionWorkflowSource.serializer())
        golden.schema("CompanionWorkflowStep", CompanionWorkflowStep.serializer())
        golden.schema("CompanionWorkflowStepKind", CompanionWorkflowStepKind.serializer())
        golden.schema("CompanionWorkflowStepType", CompanionWorkflowStepType.serializer())
        golden.schema("CompanionWorkflowText", CompanionWorkflowText.serializer())
        golden.schema("CompanionActionNext", CompanionActionNext.serializer())
        golden.schema("CompanionExplore", CompanionExplore.serializer())
        golden.schema("CompanionFeedPage", CompanionFeedPage.serializer())
        golden.schema("CompanionItemPage", CompanionItemPage.serializer())
        golden.schema("CompanionItemType", CompanionItemType.serializer())
        golden.schema("CompanionLookupKind", CompanionLookupKind.serializer())
        golden.schema("CompanionPluginAction", CompanionPluginAction.serializer())
        golden.schema("CompanionPluginInput", CompanionPluginInput.serializer())
        golden.schema("CompanionSection", CompanionSection.serializer())
        golden.schema("CompanionSectionLayout", CompanionSectionLayout.serializer())
        golden.schema("CompanionSectionMore", CompanionSectionMore.serializer())
        golden.schema("CompanionSongRef", CompanionSongRef.serializer())
        golden.schema("CompanionStationFeedback", CompanionStationFeedback.serializer())
        golden.schema("CompanionStationNext", CompanionStationNext.serializer())
        golden.schema("CompanionStationRef", CompanionStationRef.serializer())
        golden.schema("CompanionStationSignal", CompanionStationSignal.serializer())
        golden.schema("CompanionStations", CompanionStations.serializer())
        golden.schema("HostUploadRequest", HostUploadRequest.serializer())
        golden.schema("HostUploadResponse", HostUploadResponse.serializer())
        golden.schema("CoordinationAlbumTrackCovers", CoordinationAlbumTrackCovers.serializer())
        golden.schema("CoordinationConnectInput", CoordinationConnectInput.serializer())
        golden.schema("CoordinationDevice", CoordinationDevice.serializer())
        golden.schema("CoordinationEvent", CoordinationEvent.serializer())
        golden.schema("CoordinationHistory", CoordinationHistory.serializer())
        golden.schema("CoordinationHistoryEntry", CoordinationHistoryEntry.serializer())
        golden.schema("CoordinationHistoryImport", CoordinationHistoryImport.serializer())
        golden.schema("CoordinationHistorySong", CoordinationHistorySong.serializer())
        golden.schema("CoordinationProjection", CoordinationProjection.serializer())
        golden.schema("CoordinationShuffleExclusionKind", CoordinationShuffleExclusionKind.serializer())
        golden.schema("CoordinationShuffleExclusions", CoordinationShuffleExclusions.serializer())
        golden.schema("CoordinationState", CoordinationState.serializer())
        golden.schema("GenreQuery", GenreQuery.serializer())
        golden.schema("HomeSnapshot", HomeSnapshot.serializer())
        golden.schema("LibraryAlbum", LibraryAlbum.serializer())
        golden.schema("LibraryArtist", LibraryArtist.serializer())
        golden.schema("LibraryGenre", LibraryGenre.serializer())
        golden.schema("LibraryPlaylist", LibraryPlaylist.serializer())
        golden.schema("LibrarySearch", LibrarySearch.serializer())
        golden.schema("LibrarySearchResult", LibrarySearchResult.serializer())
        golden.schema("LibrarySong", LibrarySong.serializer())
        golden.schema("PendingAccountSwitch", PendingAccountSwitch.serializer())
        golden.schema("PlaybackSnapshot", PlaybackSnapshot.serializer())
        golden.schema("PlaylistCreate", PlaylistCreate.serializer())
        golden.schema("PlaylistQuery", PlaylistQuery.serializer())
        golden.schema("PlaylistReorder", PlaylistReorder.serializer())
        golden.schema("PlaylistSongsQuery", PlaylistSongsQuery.serializer())
        golden.schema("PlaylistUpdate", PlaylistUpdate.serializer())
        golden.schema("RemoteCommand", RemoteCommand.serializer())
        golden.schema("SearchOptions", SearchOptions.serializer())
        golden.schema("SessionAccount", SessionAccount.serializer())
        golden.schema("SessionState", SessionState.serializer())
        golden.schema("SignInInput", SignInInput.serializer())
        golden.schema("SongQuery", SongQuery.serializer())
        golden.schema("StarTarget", StarTarget.serializer())
        golden.schema("SubsonicAlbum", SubsonicAlbum.serializer())
        golden.schema("SubsonicAlbumDetail", SubsonicAlbumDetail.serializer())
        golden.schema("SubsonicArtist", SubsonicArtist.serializer())
        golden.schema("SubsonicArtistDetail", SubsonicArtistDetail.serializer())
        golden.schema("SubsonicPlaylist", SubsonicPlaylist.serializer())
        golden.schema("SubsonicPlaylistDetail", SubsonicPlaylistDetail.serializer())
        golden.schema("SubsonicSearchResult", SubsonicSearchResult.serializer())
        golden.schema("SubsonicServerInfo", SubsonicServerInfo.serializer())
        golden.schema("SubsonicSong", SubsonicSong.serializer())
        golden.schema("SyncProgress", SyncProgress.serializer())
        golden.rpc("Coordination.acknowledgeCommand", CoordinationAcknowledgeCommandPayload.serializer(), RpcVoid.serializer(), CoordinationAcknowledgeCommandErrorException.Serializer)
        golden.rpc("Coordination.addHistory", CoordinationHistoryEntry.serializer(), RpcVoid.serializer(), CoordinationAddHistoryErrorException.Serializer)
        golden.rpc("Coordination.clearHistory", RpcVoid.serializer(), RpcVoid.serializer(), CoordinationClearHistoryErrorException.Serializer)
        golden.rpc("Coordination.importHistory", CoordinationHistoryImport.serializer(), RpcVoid.serializer(), CoordinationImportHistoryErrorException.Serializer)
        golden.rpc("Coordination.removeHistory", CoordinationRemoveHistoryPayload.serializer(), RpcVoid.serializer(), CoordinationRemoveHistoryErrorException.Serializer)
        golden.rpc("Coordination.replaceHistorySongs", CoordinationReplaceHistorySongsPayload.serializer(), RpcVoid.serializer(), CoordinationReplaceHistorySongsErrorException.Serializer)
        golden.rpc("Coordination.setHistoryLimit", CoordinationSetHistoryLimitPayload.serializer(), RpcVoid.serializer(), CoordinationSetHistoryLimitErrorException.Serializer)
        golden.rpc("Coordination.watchHistory", RpcVoid.serializer(), CoordinationHistory.serializer(), CoordinationWatchHistoryErrorException.Serializer)
        golden.rpc("Coordination.cancelHandoff", CoordinationCancelHandoffPayload.serializer(), RpcVoid.serializer(), CoordinationCancelHandoffErrorException.Serializer)
        golden.rpc("Coordination.connect", CoordinationConnectInput.serializer(), RpcVoid.serializer(), CoordinationConnectErrorException.Serializer)
        golden.rpc("Coordination.controlDevice", CoordinationControlDevicePayload.serializer(), RpcVoid.serializer(), CoordinationControlDeviceErrorException.Serializer)
        golden.rpc("Coordination.deleteAccount", RpcVoid.serializer(), RpcVoid.serializer(), CoordinationDeleteAccountErrorException.Serializer)
        golden.rpc("Coordination.disconnect", RpcVoid.serializer(), RpcVoid.serializer(), CoordinationDisconnectErrorException.Serializer)
        golden.rpc("Coordination.forgetDevice", RpcVoid.serializer(), RpcVoid.serializer(), CoordinationForgetDeviceErrorException.Serializer)
        golden.rpc("Coordination.getAlbumTrackCovers", RpcVoid.serializer(), CoordinationAlbumTrackCovers.serializer(), CoordinationGetAlbumTrackCoversErrorException.Serializer)
        golden.rpc("Coordination.getShuffleExclusions", RpcVoid.serializer(), CoordinationShuffleExclusions.serializer(), CoordinationGetShuffleExclusionsErrorException.Serializer)
        golden.rpc("Coordination.getState", RpcVoid.serializer(), CoordinationState.serializer(), CoordinationGetStateErrorException.Serializer)
        golden.rpc("Coordination.withdrawSnapshot", RpcVoid.serializer(), RpcVoid.serializer(), CoordinationWithdrawSnapshotErrorException.Serializer)
        golden.rpc("Coordination.publishSnapshot", PlaybackSnapshot.serializer(), RpcVoid.serializer(), CoordinationPublishSnapshotErrorException.Serializer)
        golden.rpc("Coordination.refreshDevices", RpcVoid.serializer(), RpcVoid.serializer(), CoordinationRefreshDevicesErrorException.Serializer)
        golden.rpc("Coordination.relinquish", CoordinationRelinquishPayload.serializer(), RpcVoid.serializer(), CoordinationRelinquishErrorException.Serializer)
        golden.rpc("Coordination.renameDevice", CoordinationRenameDevicePayload.serializer(), RpcVoid.serializer(), CoordinationRenameDeviceErrorException.Serializer)
        golden.rpc("Coordination.requestHandoff", CoordinationRequestHandoffPayload.serializer(), RpcVoid.serializer(), CoordinationRequestHandoffErrorException.Serializer)
        golden.rpc("Coordination.revokeDevice", CoordinationRevokeDevicePayload.serializer(), RpcVoid.serializer(), CoordinationRevokeDeviceErrorException.Serializer)
        golden.rpc("Coordination.sendCommand", CoordinationSendCommandPayload.serializer(), RpcVoid.serializer(), CoordinationSendCommandErrorException.Serializer)
        golden.rpc("Coordination.setAlbumTrackCover", CoordinationSetAlbumTrackCoverPayload.serializer(), RpcVoid.serializer(), CoordinationSetAlbumTrackCoverErrorException.Serializer)
        golden.rpc("Coordination.setShuffleExclusions", CoordinationSetShuffleExclusionsPayload.serializer(), RpcVoid.serializer(), CoordinationSetShuffleExclusionsErrorException.Serializer)
        golden.rpc("Coordination.targetReady", CoordinationTargetReadyPayload.serializer(), RpcVoid.serializer(), CoordinationTargetReadyErrorException.Serializer)
        golden.rpc("Coordination.watchAlbumTrackCovers", RpcVoid.serializer(), CoordinationAlbumTrackCovers.serializer(), CoordinationWatchAlbumTrackCoversErrorException.Serializer)
        golden.rpc("Coordination.watchEvents", RpcVoid.serializer(), CoordinationEvent.serializer(), CoordinationWatchEventsErrorException.Serializer)
        golden.rpc("Coordination.watchShuffleExclusions", RpcVoid.serializer(), CoordinationShuffleExclusions.serializer(), CoordinationWatchShuffleExclusionsErrorException.Serializer)
        golden.rpc("Coordination.watchState", RpcVoid.serializer(), CoordinationState.serializer(), CoordinationWatchStateErrorException.Serializer)
        golden.rpc("Library.countAlbums", AlbumQuery.serializer(), Long.serializer(), LibraryCountAlbumsErrorException.Serializer)
        golden.rpc("Library.countSongs", SongQuery.serializer(), Long.serializer(), LibraryCountSongsErrorException.Serializer)
        golden.rpc("Library.refreshAlbum", LibraryRefreshAlbumPayload.serializer(), SubsonicAlbumDetail.serializer(), LibraryRefreshAlbumErrorException.Serializer)
        golden.rpc("Library.refreshArtist", LibraryRefreshArtistPayload.serializer(), SubsonicArtistDetail.serializer(), LibraryRefreshArtistErrorException.Serializer)
        golden.rpc("Library.refreshFavorites", RpcVoid.serializer(), RpcVoid.serializer(), LibraryRefreshFavoritesErrorException.Serializer)
        golden.rpc("Library.refreshPlaylist", LibraryRefreshPlaylistPayload.serializer(), SubsonicPlaylistDetail.serializer(), LibraryRefreshPlaylistErrorException.Serializer)
        golden.rpc("Library.refreshPlaylists", RpcVoid.serializer(), ListSerializer(SubsonicPlaylist.serializer()), LibraryRefreshPlaylistsErrorException.Serializer)
        golden.rpc("Library.rememberSongs", LibraryRememberSongsPayload.serializer(), RpcVoid.serializer(), LibraryRememberSongsErrorException.Serializer)
        golden.rpc("Library.seedHome", HomeSnapshot.serializer(), RpcVoid.serializer(), LibrarySeedHomeErrorException.Serializer)
        golden.rpc("Library.createPlaylist", PlaylistCreate.serializer(), String.serializer().nullable, LibraryCreatePlaylistErrorException.Serializer)
        golden.rpc("Library.deletePlaylist", LibraryDeletePlaylistPayload.serializer(), RpcVoid.serializer(), LibraryDeletePlaylistErrorException.Serializer)
        golden.rpc("Library.getHome", LibraryGetHomePayload.serializer(), HomeSnapshot.serializer(), LibraryGetHomeErrorException.Serializer)
        golden.rpc("Library.queryAlbums", AlbumQuery.serializer(), ListSerializer(LibraryAlbum.serializer()), LibraryQueryAlbumsErrorException.Serializer)
        golden.rpc("Library.queryArtists", ArtistQuery.serializer(), ListSerializer(LibraryArtist.serializer()), LibraryQueryArtistsErrorException.Serializer)
        golden.rpc("Library.queryGenres", GenreQuery.serializer(), ListSerializer(LibraryGenre.serializer()), LibraryQueryGenresErrorException.Serializer)
        golden.rpc("Library.queryPlaylistSongs", PlaylistSongsQuery.serializer(), ListSerializer(LibrarySong.serializer()), LibraryQueryPlaylistSongsErrorException.Serializer)
        golden.rpc("Library.queryPlaylists", PlaylistQuery.serializer(), ListSerializer(LibraryPlaylist.serializer()), LibraryQueryPlaylistsErrorException.Serializer)
        golden.rpc("Library.querySongs", SongQuery.serializer(), ListSerializer(LibrarySong.serializer()), LibraryQuerySongsErrorException.Serializer)
        golden.rpc("Library.reorderPlaylist", PlaylistReorder.serializer(), RpcVoid.serializer(), LibraryReorderPlaylistErrorException.Serializer)
        golden.rpc("Library.refreshHomeSection", LibraryRefreshHomeSectionPayload.serializer(), ListSerializer(LibraryAlbum.serializer()), LibraryRefreshHomeSectionErrorException.Serializer)
        golden.rpc("Library.search", LibrarySearch.serializer(), LibrarySearchResult.serializer(), LibrarySearchErrorException.Serializer)
        golden.rpc("Library.updatePlaylist", PlaylistUpdate.serializer(), RpcVoid.serializer(), LibraryUpdatePlaylistErrorException.Serializer)
        golden.rpc("Session.canKeepServerData", SessionCanKeepServerDataPayload.serializer(), Boolean.serializer(), SessionCanKeepServerDataErrorException.Serializer)
        golden.rpc("Session.changeServer", SessionChangeServerPayload.serializer(), SessionState.serializer(), SessionChangeServerErrorException.Serializer)
        golden.rpc("Session.eraseAccount", RpcVoid.serializer(), RpcVoid.serializer(), SessionEraseAccountErrorException.Serializer)
        golden.rpc("Session.getState", RpcVoid.serializer(), SessionState.serializer(), SessionGetStateErrorException.Serializer)
        golden.rpc("Session.resolveAccountSwitch", SessionResolveAccountSwitchPayload.serializer(), SessionState.serializer(), SessionResolveAccountSwitchErrorException.Serializer)
        golden.rpc("Session.shutdown", RpcVoid.serializer(), RpcVoid.serializer())
        golden.rpc("Session.signIn", SignInInput.serializer(), SessionState.serializer(), SessionSignInErrorException.Serializer)
        golden.rpc("Session.signOut", RpcVoid.serializer(), RpcVoid.serializer(), SessionSignOutErrorException.Serializer)
        golden.rpc("Session.updateFallbackUrl", SessionUpdateFallbackUrlPayload.serializer(), SessionState.serializer(), SessionUpdateFallbackUrlErrorException.Serializer)
        golden.rpc("Session.watchState", RpcVoid.serializer(), SessionState.serializer(), SessionWatchStateErrorException.Serializer)
        golden.rpc("Subsonic.createRadio", SubsonicCreateRadioPayload.serializer(), RpcVoid.serializer(), SubsonicCreateRadioErrorException.Serializer)
        golden.rpc("Subsonic.deleteRadio", SubsonicDeleteRadioPayload.serializer(), RpcVoid.serializer(), SubsonicDeleteRadioErrorException.Serializer)
        golden.rpc("Subsonic.getArtists", RpcVoid.serializer(), ListSerializer(SubsonicArtist.serializer()), SubsonicGetArtistsErrorException.Serializer)
        golden.rpc("Subsonic.getGenres", RpcVoid.serializer(), ListSerializer(SubsonicGetGenresSuccessItem.serializer()), SubsonicGetGenresErrorException.Serializer)
        golden.rpc("Subsonic.getRadios", RpcVoid.serializer(), ListSerializer(SubsonicGetRadiosSuccessItem.serializer()), SubsonicGetRadiosErrorException.Serializer)
        golden.rpc("Subsonic.getSong", SubsonicGetSongPayload.serializer(), SubsonicSong.serializer(), SubsonicGetSongErrorException.Serializer)
        golden.rpc("Subsonic.probeServer", SubsonicProbeServerPayload.serializer(), SubsonicServerInfo.serializer(), SubsonicProbeServerErrorException.Serializer)
        golden.rpc("Subsonic.setRating", SubsonicSetRatingPayload.serializer(), RpcVoid.serializer(), SubsonicSetRatingErrorException.Serializer)
        golden.rpc("Subsonic.updateRadio", SubsonicGetRadiosSuccessItem.serializer(), RpcVoid.serializer(), SubsonicUpdateRadioErrorException.Serializer)
        golden.rpc("Subsonic.getAlbum", SubsonicGetAlbumPayload.serializer(), SubsonicAlbumDetail.serializer(), SubsonicGetAlbumErrorException.Serializer)
        golden.rpc("Subsonic.getAlbumPage", AlbumListOptions.serializer(), SubsonicGetAlbumPageSuccess.serializer(), SubsonicGetAlbumPageErrorException.Serializer)
        golden.rpc("Subsonic.getAlbumList", AlbumListOptions.serializer(), ListSerializer(SubsonicAlbum.serializer()), SubsonicGetAlbumListErrorException.Serializer)
        golden.rpc("Subsonic.getArtist", SubsonicGetArtistPayload.serializer(), SubsonicArtistDetail.serializer(), SubsonicGetArtistErrorException.Serializer)
        golden.rpc("Subsonic.getPlaylist", SubsonicGetPlaylistPayload.serializer(), SubsonicPlaylistDetail.serializer(), SubsonicGetPlaylistErrorException.Serializer)
        golden.rpc("Subsonic.ping", RpcVoid.serializer(), SubsonicServerInfo.serializer(), SubsonicPingErrorException.Serializer)
        golden.rpc("Subsonic.search3", SearchOptions.serializer(), SubsonicSearchResult.serializer(), SubsonicSearch3ErrorException.Serializer)
        golden.rpc("Subsonic.star", StarTarget.serializer(), RpcVoid.serializer(), SubsonicStarErrorException.Serializer)
        golden.rpc("Subsonic.unstar", StarTarget.serializer(), RpcVoid.serializer(), SubsonicUnstarErrorException.Serializer)
        golden.rpc("Subsonic.getAlbumInfo", SubsonicGetAlbumInfoPayload.serializer(), SubsonicGetAlbumInfoSuccess.serializer(), SubsonicGetAlbumInfoErrorException.Serializer)
        golden.rpc("Subsonic.getArtistInfo", SubsonicGetArtistInfoPayload.serializer(), SubsonicGetArtistInfoSuccess.serializer(), SubsonicGetArtistInfoErrorException.Serializer)
        golden.rpc("Subsonic.getPlaylists", RpcVoid.serializer(), ListSerializer(SubsonicPlaylist.serializer()), SubsonicGetPlaylistsErrorException.Serializer)
        golden.rpc("Subsonic.getRandomSongs", SubsonicGetRandomSongsPayload.serializer(), ListSerializer(SubsonicSong.serializer()), SubsonicGetRandomSongsErrorException.Serializer)
        golden.rpc("Subsonic.getScanStatus", RpcVoid.serializer(), SubsonicGetScanStatusSuccess.serializer(), SubsonicGetScanStatusErrorException.Serializer)
        golden.rpc("Subsonic.getSongsByGenre", SubsonicGetSongsByGenrePayload.serializer(), ListSerializer(SubsonicSong.serializer()), SubsonicGetSongsByGenreErrorException.Serializer)
        golden.rpc("Subsonic.getStarred", RpcVoid.serializer(), SubsonicSearchResult.serializer(), SubsonicGetStarredErrorException.Serializer)
        golden.rpc("Subsonic.getTopSongs", SubsonicGetTopSongsPayload.serializer(), ListSerializer(SubsonicSong.serializer()), SubsonicGetTopSongsErrorException.Serializer)
        golden.rpc("Subsonic.getUser", SubsonicGetUserPayload.serializer(), SubsonicGetUserSuccess.serializer(), SubsonicGetUserErrorException.Serializer)
        golden.rpc("Subsonic.startScan", RpcVoid.serializer(), SubsonicGetScanStatusSuccess.serializer(), SubsonicStartScanErrorException.Serializer)
        golden.rpc("Sync.run", SyncRunPayload.serializer(), SyncProgress.serializer(), SyncRunErrorException.Serializer)
        golden.schema("HostDownloadEvent", HostDownloadEvent.serializer())
        golden.schema("HostDownloadRequest", HostDownloadRequest.serializer())
        golden.schema("HostErrorKind", HostErrorKind.serializer())
        golden.schema("HostWebSocketEvent", HostWebSocketEvent.serializer())
        golden.schema("HostWebSocketRequest", HostWebSocketRequest.serializer())
        golden.schema("SqlExecuteResult", SqlExecuteResult.serializer())
        golden.schema("SqlQueryResult", SqlQueryResult.serializer())
        golden.schema("SqlStatement", SqlStatement.serializer())
        golden.schema("SqlValue", SqlValue.serializer())
        golden.rpc("Host.cancelDownload", HostCancelDownloadPayload.serializer(), RpcVoid.serializer(), HostCancelDownloadErrorException.Serializer)
        golden.rpc("Host.downloadToFile", HostDownloadRequest.serializer(), HostDownloadEvent.serializer(), HostDownloadToFileErrorException.Serializer)
        golden.rpc("Host.secureDelete", HostSecureDeletePayload.serializer(), RpcVoid.serializer(), HostSecureDeleteErrorException.Serializer)
        golden.rpc("Host.secureGet", HostSecureGetPayload.serializer(), String.serializer().nullable, HostSecureGetErrorException.Serializer)
        golden.rpc("Host.secureSet", HostSecureSetPayload.serializer(), RpcVoid.serializer(), HostSecureSetErrorException.Serializer)
        golden.rpc("Host.sqlExecute", SqlStatement.serializer(), SqlExecuteResult.serializer(), HostSqlExecuteErrorException.Serializer)
        golden.rpc("Host.sqlQuery", SqlStatement.serializer(), SqlQueryResult.serializer(), HostSqlQueryErrorException.Serializer)
        golden.rpc("Host.sqlTransaction", HostSqlTransactionPayload.serializer(), ListSerializer(SqlExecuteResult.serializer()), HostSqlTransactionErrorException.Serializer)
        golden.rpc("Host.wsClose", HostWsClosePayload.serializer(), RpcVoid.serializer(), HostWsCloseErrorException.Serializer)
        golden.rpc("Host.wsConnect", HostWebSocketRequest.serializer(), HostWebSocketEvent.serializer(), HostWsConnectErrorException.Serializer)
        golden.rpc("Host.wsSend", HostWsSendPayload.serializer(), RpcVoid.serializer(), HostWsSendErrorException.Serializer)

        golden.schema("CachedSongFile", CachedSongFile.serializer())
        golden.schema("DownloadPriority", DownloadPriority.serializer())
        golden.schema("DownloadStatus", DownloadStatus.serializer())
        golden.schema("OfflineDownloadEntry", OfflineDownloadEntry.serializer())
        golden.schema("OfflineEnqueueRequest", OfflineEnqueueRequest.serializer())
        golden.schema("OfflineErrorKind", OfflineErrorKind.serializer())
        golden.schema("OfflinePolicy", OfflinePolicy.serializer())
        golden.schema("OfflineStateSnapshot", OfflineStateSnapshot.serializer())
        golden.schema("PlaybackErrorKind", PlaybackErrorKind.serializer())
        golden.schema("PlaybackSourceMode", PlaybackSourceMode.serializer())
        golden.schema("PlaybackState", PlaybackState.serializer())
        golden.schema("QueueSongReplayGain", QueueSongReplayGain.serializer())
        golden.schema("ReplayGainMode", ReplayGainMode.serializer())
        golden.schema("ReplayGainSettings", ReplayGainSettings.serializer())
        golden.schema("SleepTimerInput", SleepTimerInput.serializer())
        golden.schema("SleepTimerState", SleepTimerState.serializer())
        golden.rpc("Offline.cancel", OfflineCancelPayload.serializer(), RpcVoid.serializer(), OfflineCancelErrorException.Serializer)
        golden.rpc("Offline.cancelAll", RpcVoid.serializer(), RpcVoid.serializer(), OfflineCancelAllErrorException.Serializer)
        golden.rpc("Offline.clearCache", RpcVoid.serializer(), RpcVoid.serializer(), OfflineClearCacheErrorException.Serializer)
        golden.rpc("Offline.enqueue", OfflineEnqueueRequest.serializer(), OfflineDownloadEntry.serializer(), OfflineEnqueueErrorException.Serializer)
        golden.rpc("Offline.evict", OfflineEvictPayload.serializer(), RpcVoid.serializer(), OfflineEvictErrorException.Serializer)
        golden.rpc("Offline.getCachedSong", OfflineGetCachedSongPayload.serializer(), CachedSongFile.serializer().nullable, OfflineGetCachedSongErrorException.Serializer)
        golden.rpc("Offline.getState", RpcVoid.serializer(), OfflineStateSnapshot.serializer(), OfflineGetStateErrorException.Serializer)
        golden.rpc("Offline.setPolicy", OfflinePolicy.serializer(), RpcVoid.serializer(), OfflineSetPolicyErrorException.Serializer)
        golden.rpc("Offline.watchState", RpcVoid.serializer(), OfflineStateSnapshot.serializer(), OfflineWatchStateErrorException.Serializer)
        golden.rpc("Playback.applyCommittedHandoffSnapshot", CommittedHandoffInput.serializer(), RpcVoid.serializer(), PlaybackApplyCommittedHandoffSnapshotErrorException.Serializer)
        golden.rpc("Playback.applyHandoffSnapshot", PlaybackApplyHandoffSnapshotPayload.serializer(), RpcVoid.serializer(), PlaybackApplyHandoffSnapshotErrorException.Serializer)
        golden.rpc("Playback.clear", RpcVoid.serializer(), RpcVoid.serializer(), PlaybackClearErrorException.Serializer)
        golden.rpc("Playback.clearSleepTimer", RpcVoid.serializer(), RpcVoid.serializer(), PlaybackClearSleepTimerErrorException.Serializer)
        golden.rpc("Playback.exportHandoffSnapshot", RpcVoid.serializer(), PlaybackSnapshot.serializer().nullable, PlaybackExportHandoffSnapshotErrorException.Serializer)
        golden.rpc("Playback.getState", RpcVoid.serializer(), PlaybackState.serializer(), PlaybackGetStateErrorException.Serializer)
        golden.rpc("Playback.importLegacyQueue", PlaybackImportLegacyQueuePayload.serializer(), RpcVoid.serializer(), PlaybackImportLegacyQueueErrorException.Serializer)
        golden.rpc("Playback.next", RpcVoid.serializer(), RpcVoid.serializer(), PlaybackNextErrorException.Serializer)
        golden.rpc("Playback.pause", RpcVoid.serializer(), RpcVoid.serializer(), PlaybackPauseErrorException.Serializer)
        golden.rpc("Playback.play", PlaybackPlayPayload.serializer(), RpcVoid.serializer(), PlaybackPlayErrorException.Serializer)
        golden.rpc("Playback.playAtIndex", PlaybackPlayAtIndexPayload.serializer(), RpcVoid.serializer(), PlaybackPlayAtIndexErrorException.Serializer)
        golden.rpc("Playback.previous", RpcVoid.serializer(), RpcVoid.serializer(), PlaybackPreviousErrorException.Serializer)
        golden.rpc("Playback.restorePersistedState", RpcVoid.serializer(), PlaybackState.serializer(), PlaybackRestorePersistedStateErrorException.Serializer)
        golden.rpc("Playback.seek", PlaybackSeekPayload.serializer(), RpcVoid.serializer(), PlaybackSeekErrorException.Serializer)
        golden.rpc("Playback.setReplayGainConfig", ReplayGainSettings.serializer(), RpcVoid.serializer(), PlaybackSetReplayGainConfigErrorException.Serializer)
        golden.rpc("Playback.setServerReachable", PlaybackSetServerReachablePayload.serializer(), RpcVoid.serializer(), PlaybackSetServerReachableErrorException.Serializer)
        golden.rpc("Playback.setSleepTimer", PlaybackSetSleepTimerPayload.serializer(), RpcVoid.serializer(), PlaybackSetSleepTimerErrorException.Serializer)
        golden.rpc("Playback.setVolume", PlaybackSetVolumePayload.serializer(), RpcVoid.serializer(), PlaybackSetVolumeErrorException.Serializer)
        golden.rpc("Playback.stop", RpcVoid.serializer(), RpcVoid.serializer(), PlaybackStopErrorException.Serializer)
        golden.rpc("Playback.togglePlayPause", RpcVoid.serializer(), RpcVoid.serializer(), PlaybackTogglePlayPauseErrorException.Serializer)
        golden.rpc("Playback.watchState", RpcVoid.serializer(), PlaybackState.serializer(), PlaybackWatchStateErrorException.Serializer)
        golden.schema("HostAudioGainRequest", HostAudioGainRequest.serializer())
        golden.schema("HostAudioLoadRequest", HostAudioLoadRequest.serializer())
        golden.schema("HostAudioPlaybackStatus", HostAudioPlaybackStatus.serializer())
        golden.schema("HostAudioPlayerEvent", HostAudioPlayerEvent.serializer())
        golden.schema("HostAudioPreloadRequest", HostAudioPreloadRequest.serializer())
        golden.schema("HostAudioSeekRequest", HostAudioSeekRequest.serializer())
        golden.schema("HostAudioSource", HostAudioSource.serializer())
        golden.schema("HostFileDeleteRequest", HostFileDeleteRequest.serializer())
        golden.schema("HostFilePath", HostFilePath.serializer())
        golden.schema("HostFileStat", HostFileStat.serializer())
        golden.schema("HostFileTransferRequest", HostFileTransferRequest.serializer())
        golden.schema("HostInterruptionPhase", HostInterruptionPhase.serializer())
        golden.schema("HostLifecycleEvent", HostLifecycleEvent.serializer())
        golden.schema("HostNowPlayingInfo", HostNowPlayingInfo.serializer())
        golden.schema("HostPlaybackClockAnchor", HostPlaybackClockAnchor.serializer())
        golden.schema("HostStoragePaths", HostStoragePaths.serializer())
        golden.schema("HostSystemMediaCommand", HostSystemMediaCommand.serializer())
        golden.rpc("HostAudioPlayer.events", RpcVoid.serializer(), HostAudioPlayerEvent.serializer(), HostAudioPlayerEventsErrorException.Serializer)
        golden.rpc("HostAudioPlayer.load", HostAudioLoadRequest.serializer(), RpcVoid.serializer(), HostAudioPlayerLoadErrorException.Serializer)
        golden.rpc("HostAudioPlayer.pause", RpcVoid.serializer(), RpcVoid.serializer(), HostAudioPlayerPauseErrorException.Serializer)
        golden.rpc("HostAudioPlayer.play", RpcVoid.serializer(), RpcVoid.serializer(), HostAudioPlayerPlayErrorException.Serializer)
        golden.rpc("HostAudioPlayer.preloadNext", HostAudioPreloadRequest.serializer(), RpcVoid.serializer(), HostAudioPlayerPreloadNextErrorException.Serializer)
        golden.rpc("HostAudioPlayer.seek", HostAudioSeekRequest.serializer(), RpcVoid.serializer(), HostAudioPlayerSeekErrorException.Serializer)
        golden.rpc("HostAudioPlayer.setGain", HostAudioGainRequest.serializer(), RpcVoid.serializer(), HostAudioPlayerSetGainErrorException.Serializer)
        golden.rpc("HostAudioPlayer.stop", RpcVoid.serializer(), RpcVoid.serializer(), HostAudioPlayerStopErrorException.Serializer)
        golden.rpc("HostFileSystem.atomicMove", HostFileTransferRequest.serializer(), RpcVoid.serializer(), HostFileSystemAtomicMoveErrorException.Serializer)
        golden.rpc("HostFileSystem.copyFile", HostFileTransferRequest.serializer(), RpcVoid.serializer(), HostFileSystemCopyFileErrorException.Serializer)
        golden.rpc("HostFileSystem.delete", HostFileDeleteRequest.serializer(), RpcVoid.serializer(), HostFileSystemDeleteErrorException.Serializer)
        golden.rpc("HostFileSystem.exists", HostFilePath.serializer(), Boolean.serializer(), HostFileSystemExistsErrorException.Serializer)
        golden.rpc("HostFileSystem.freeBytes", HostFilePath.serializer(), String.serializer(), HostFileSystemFreeBytesErrorException.Serializer)
        golden.rpc("HostFileSystem.stat", HostFilePath.serializer(), HostFileStat.serializer(), HostFileSystemStatErrorException.Serializer)
        golden.rpc("HostFileSystem.storagePaths", RpcVoid.serializer(), HostStoragePaths.serializer(), HostFileSystemStoragePathsErrorException.Serializer)
        golden.rpc("HostLifecycle.events", RpcVoid.serializer(), HostLifecycleEvent.serializer(), HostLifecycleEventsErrorException.Serializer)
        golden.rpc("HostSystemMedia.clear", RpcVoid.serializer(), RpcVoid.serializer(), HostSystemMediaClearErrorException.Serializer)
        golden.rpc("HostSystemMedia.commands", RpcVoid.serializer(), HostSystemMediaCommand.serializer(), HostSystemMediaCommandsErrorException.Serializer)
        golden.rpc("HostSystemMedia.publishNowPlaying", HostNowPlayingInfo.serializer(), RpcVoid.serializer(), HostSystemMediaPublishNowPlayingErrorException.Serializer)
        golden.assertComplete()
    }

    private fun loadVectors(): ContractVectors {
        val configuredPath = System.getProperty("aonsoku.core.contractVectors")?.let(::File)
        val repoFixture = File("../../native/fixtures/core-contract-vectors.json")
        val input = listOfNotNull(configuredPath, repoFixture).firstOrNull(File::isFile)?.inputStream()
            ?: javaClass.getResourceAsStream("/core-contract-vectors.json")
        return checkNotNull(input) {
            "Run :sdk-kotlin:testDebugUnitTest or generate native/fixtures/core-contract-vectors.json"
        }.bufferedReader().use { reader ->
            rpcJson.decodeFromString(reader.readText())
        }
    }

    private class CorePeer : RpcFrameTransport {
        private val handlers = mutableListOf<(String) -> Unit>()
        val sent = Channel<Pair<RpcChannel, RpcMessage>>(Channel.UNLIMITED)

        override fun sendFrame(utf8Json: String) {
            for (channel in RpcChannel.entries) {
                val message = decodeFrame(utf8Json, channel) ?: continue
                check(sent.trySend(channel to message).isSuccess)
                return
            }
            error("Frame has no RPC channel")
        }

        override fun onFrame(handler: (String) -> Unit): () -> Unit {
            handlers.add(handler)
            return { handlers.remove(handler) }
        }

        fun reply(channel: RpcChannel, message: RpcMessage) {
            val encoded = rpcJson.encodeToString(RpcMessage.serializer(), message)
            handlers.toList().forEach { it("""{"c":${channel.wire},"m":$encoded}""") }
        }

        suspend fun next(expectedChannel: RpcChannel): RpcMessage {
            val (channel, message) = sent.receive()
            assertEquals(expectedChannel, channel)
            return message
        }

        suspend fun request(expectedTag: String): RpcMessage.Request =
            (next(RpcChannel.CORE) as RpcMessage.Request).also { assertEquals(expectedTag, it.tag) }

        suspend fun callHost(tag: String, payload: JsonElement, number: Int): JsonElement {
            val id = JsonPrimitive(number)
            reply(RpcChannel.HOST, RpcMessage.Request(id, tag, payload, emptyList()))
            val exit = next(RpcChannel.HOST) as RpcMessage.Exit
            assertEquals(id, exit.requestId)
            return (exit.exit as RpcExit.Success).value
        }
    }

    private class LyricsHost : HostService, HostLyricsService {
        private val texts = mutableMapOf<Pair<String, String>, HostLyricsGetCachedTextSuccess>()
        var lastRequest: HostHttpRequest? = null
            private set

        override suspend fun cancelDownload(payload: HostCancelDownloadPayload): Unit = error("Unexpected cancelDownload")
        override suspend fun downloadToFile(payload: HostDownloadRequest, emit: suspend (List<HostDownloadEvent>) -> Unit): Unit = error("Unexpected downloadToFile")
        override suspend fun secureDelete(payload: HostSecureDeletePayload): Unit = error("Unexpected secureDelete")
        override suspend fun secureGet(payload: HostSecureGetPayload): String? = null
        override suspend fun secureSet(payload: HostSecureSetPayload): Unit = error("Unexpected secureSet")
        override suspend fun sqlExecute(payload: SqlStatement): SqlExecuteResult = error("Unexpected sqlExecute")
        override suspend fun sqlQuery(payload: SqlStatement): SqlQueryResult = error("Unexpected sqlQuery")
        override suspend fun sqlTransaction(payload: HostSqlTransactionPayload): List<SqlExecuteResult> = error("Unexpected sqlTransaction")
        override suspend fun wsClose(payload: HostWsClosePayload): Unit = error("Unexpected wsClose")
        override suspend fun wsConnect(payload: HostWebSocketRequest, emit: suspend (List<HostWebSocketEvent>) -> Unit): Unit = error("Unexpected wsConnect")
        override suspend fun wsSend(payload: HostWsSendPayload): Unit = error("Unexpected wsSend")

        override suspend fun httpRequest(payload: HostHttpRequest): HostHttpResponse {
            lastRequest = payload
            return response
        }

        override suspend fun getCachedText(payload: HostLyricsGetCachedTextPayload): HostLyricsGetCachedTextSuccess? =
            texts[payload.songKey to payload.cacheKey]

        override suspend fun saveCachedText(payload: HostLyricsSaveCachedTextPayload) {
            texts[payload.songKey to payload.cacheKey] = payload.text
        }

        override suspend fun clearSongData(payload: HostLyricsClearSongDataPayload): Unit = error("Unexpected clear")
        override suspend fun getChoice(payload: HostLyricsGetChoicePayload): Nothing = error("Unexpected choice lookup")
        override suspend fun saveChoice(payload: HostLyricsSaveChoicePayload): Unit = error("Unexpected choice save")
        override suspend fun getStructured(payload: HostLyricsGetStructuredPayload): Nothing = error("Unexpected structured lookup")
        override suspend fun saveStructured(payload: HostLyricsSaveStructuredPayload): Unit = error("Unexpected structured save")

        companion object {
            val response = HostHttpResponse(body = "lyrics", headers = mapOf("content-type" to "text/plain"), status = 200)
        }
    }
}

private class Phase1GoldenVectors(private val vectors: ContractVectors) {
    private val checkedRpcs = mutableSetOf<String>()
    private val checkedSchemas = mutableSetOf<String>()

    fun <T> schema(name: String, serializer: KSerializer<T>) {
        val channel = if (name.startsWith("Host") || name.startsWith("Sql")) vectors.host else vectors.core
        check(channel.schemas.getValue(name), serializer, name)
        checkedSchemas.add(name)
    }

    fun <P> mutation(tag: String, payload: KSerializer<P>, error: KSerializer<*>) {
        rpc(tag, payload, QueueAddToUserQueueSuccess.serializer(), error)
    }

    fun <P, S> rpc(tag: String, payload: KSerializer<P>, success: KSerializer<S>, error: KSerializer<*>? = null) {
        val channel = if (tag.startsWith("Host")) vectors.host else vectors.core
        val rpc = channel.rpcs.getValue(tag)
        assertEquals(tag in setOf("Coordination.watchAlbumTrackCovers", "Coordination.watchEvents", "Coordination.watchHistory", "Coordination.watchShuffleExclusions", "Coordination.watchState", "Queue.watchState", "Session.watchState", "Sync.run", "Host.downloadToFile", "Host.wsConnect", "Offline.watchState", "Playback.watchState", "HostAudioPlayer.events", "HostLifecycle.events", "HostSystemMedia.commands", "Companion.watchRun"), rpc.stream)
        val optionalPayloadKeys = when (tag) {
            "Queue.setContextQueue" -> setOf("sourceId", "sourceName")
            "Lyrics.load" -> setOf("subsonic")
            else -> emptySet()
        }
        check(rpc.payload, payload, "$tag payload", optionalPayloadKeys)
        check(rpc.success, success, "$tag success")
        if (error == null) {
            assertNull(tag, rpc.error)
        } else {
            check(checkNotNull(rpc.error), error, "$tag error")
        }
        checkedRpcs.add(tag)
    }

    fun assertComplete() {
        assertEquals(vectors.core.rpcs.keys + vectors.host.rpcs.keys, checkedRpcs)
        assertEquals(vectors.core.schemas.keys + vectors.host.schemas.keys, checkedSchemas)
    }

    private fun <T> check(samples: List<JsonElement>, serializer: KSerializer<T>, label: String, optionalKeys: Set<String> = emptySet()) {
        assertTrue(label, samples.isNotEmpty())
        for (sample in samples) {
            val decoded = rpcJson.decodeFromJsonElement(serializer, sample)
            assertEquals(label, omitOptionalNulls(sample, optionalKeys), rpcJson.encodeToJsonElement(serializer, decoded))
        }
    }

    // The generated optionals encode null as a missing key. Required nullable fields keep null.
    private fun omitOptionalNulls(value: JsonElement, optionalKeys: Set<String> = emptySet()): JsonElement = when (value) {
        is JsonObject -> {
            val keys = if ("streamUrl" in value) optionalKeys + songOptionalKeys else optionalKeys
            JsonObject(value.filterNot { (key, child) -> key in keys && child == JsonNull }.mapValues { (key, child) ->
                omitOptionalNulls(child, if (key == "replayGain") replayGainOptionalKeys else emptySet())
            })
        }
        is JsonArray -> JsonArray(value.map { omitOptionalNulls(it) })
        else -> value
    }

    private companion object {
        val songOptionalKeys = setOf("albumId", "artistId", "cachedFileUri", "coverArtId", "extraJson", "replayGain")
        val replayGainOptionalKeys = setOf("albumGain", "albumPeak", "trackGain", "trackPeak")
    }
}
