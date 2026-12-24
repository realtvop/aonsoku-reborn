import { Effect, Schema } from "effect";
import { Rpc, RpcGroup } from "effect/rpc";
import {
  CoordinationConnectInput,
  CoordinationService,
} from "./coordination-service.ts";
import {
  CoordinationAlbumTrackCovers,
  CoordinationError,
  CoordinationEvent,
  CoordinationHistory,
  CoordinationHistoryEntry,
  CoordinationHistoryImport,
  CoordinationHistorySong,
  CoordinationShuffleExclusionKind,
  CoordinationShuffleExclusions,
  CoordinationState,
  PlaybackSnapshot,
  RemoteCommand,
} from "./models.ts";

const error = CoordinationError;

export const CoordinationRpcs = RpcGroup.make(
  Rpc.make("Coordination.connect", {
    payload: CoordinationConnectInput,
    error,
  }),
  Rpc.make("Coordination.disconnect", { error }),
  Rpc.make("Coordination.controlDevice", { payload: { targetDeviceId: Schema.NullOr(Schema.String) }, error }),
  Rpc.make("Coordination.refreshDevices", { error }),
  Rpc.make("Coordination.renameDevice", { payload: { deviceId: Schema.String, name: Schema.String }, error }),
  Rpc.make("Coordination.revokeDevice", { payload: { deviceId: Schema.String }, error }),
  Rpc.make("Coordination.forgetDevice", { error }),
  Rpc.make("Coordination.deleteAccount", { error }),
  Rpc.make("Coordination.getState", { success: CoordinationState, error }),
  Rpc.make("Coordination.watchState", {
    success: CoordinationState,
    error,
    stream: true,
  }),
  Rpc.make("Coordination.watchEvents", {
    success: CoordinationEvent,
    error,
    stream: true,
  }),
  Rpc.make("Coordination.withdrawSnapshot", { error }),
  Rpc.make("Coordination.publishSnapshot", {
    payload: PlaybackSnapshot,
    error,
  }),
  Rpc.make("Coordination.sendCommand", {
    payload: {
      targetDeviceId: Schema.String,
      expectedGeneration: Schema.Int,
      command: RemoteCommand,
    },
    error,
  }),
  Rpc.make("Coordination.acknowledgeCommand", {
    payload: { messageId: Schema.String, succeeded: Schema.Boolean },
    error,
  }),
  Rpc.make("Coordination.requestHandoff", {
    payload: {
      sourceDeviceId: Schema.String,
      expectedGeneration: Schema.Int,
      expectedSnapshotRevision: Schema.Int,
    },
    error,
  }),
  Rpc.make("Coordination.targetReady", {
    payload: { transactionId: Schema.String, autoplay: Schema.optional(Schema.Boolean) },
    error,
  }),
  Rpc.make("Coordination.relinquish", {
    payload: { transactionId: Schema.String, snapshot: PlaybackSnapshot },
    error,
  }),
  Rpc.make("Coordination.cancelHandoff", {
    payload: { transactionId: Schema.NullOr(Schema.String) },
    error,
  }),
  Rpc.make("Coordination.setAlbumTrackCover", {
    payload: { albumId: Schema.String, enabled: Schema.Boolean },
    error,
  }),
  Rpc.make("Coordination.getAlbumTrackCovers", {
    success: CoordinationAlbumTrackCovers,
    error,
  }),
  Rpc.make("Coordination.watchAlbumTrackCovers", {
    success: CoordinationAlbumTrackCovers,
    error,
    stream: true,
  }),
  Rpc.make("Coordination.setShuffleExclusions", {
    payload: {
      kind: CoordinationShuffleExclusionKind,
      ids: Schema.Array(Schema.String),
      enabled: Schema.Boolean,
    },
    error,
  }),
  Rpc.make("Coordination.getShuffleExclusions", {
    success: CoordinationShuffleExclusions,
    error,
  }),
  Rpc.make("Coordination.watchShuffleExclusions", {
    success: CoordinationShuffleExclusions,
    error,
    stream: true,
  }),
  Rpc.make("Coordination.watchHistory", {
    success: CoordinationHistory,
    error,
    stream: true,
  }),
  Rpc.make("Coordination.importHistory", {
    payload: CoordinationHistoryImport,
    error,
  }),
  Rpc.make("Coordination.addHistory", {
    payload: CoordinationHistoryEntry,
    error,
  }),
  Rpc.make("Coordination.removeHistory", {
    payload: { eventIds: Schema.Array(Schema.String) },
    error,
  }),
  Rpc.make("Coordination.clearHistory", { error }),
  Rpc.make("Coordination.replaceHistorySongs", {
    payload: { songs: Schema.Array(CoordinationHistorySong) },
    error,
  }),
  Rpc.make("Coordination.setHistoryLimit", {
    payload: { limit: Schema.Int },
    error,
  }),
);

export const CoordinationRpcHandlers = CoordinationRpcs.toLayer(
  Effect.gen(function* () {
    const coordination = yield* CoordinationService;
    return {
      "Coordination.connect": coordination.connect,
      "Coordination.disconnect": () => coordination.disconnect,
      "Coordination.controlDevice": ({ targetDeviceId }) => coordination.controlDevice(targetDeviceId),
      "Coordination.refreshDevices": () => coordination.refreshDevices,
      "Coordination.renameDevice": ({ deviceId, name }) => coordination.renameDevice(deviceId, name),
      "Coordination.revokeDevice": ({ deviceId }) => coordination.revokeDevice(deviceId),
      "Coordination.forgetDevice": () => coordination.forgetDevice,
      "Coordination.deleteAccount": () => coordination.deleteAccount,
      "Coordination.getState": () => coordination.getState,
      "Coordination.watchState": () => coordination.watchState,
      "Coordination.watchEvents": () => coordination.watchEvents,
      "Coordination.publishSnapshot": coordination.publishSnapshot,
      "Coordination.withdrawSnapshot": () => coordination.withdrawSnapshot,
      "Coordination.sendCommand": ({
        targetDeviceId,
        expectedGeneration,
        command,
      }) =>
        coordination.sendCommand(targetDeviceId, expectedGeneration, command),
      "Coordination.acknowledgeCommand": ({ messageId, succeeded }) =>
        coordination.acknowledgeCommand(messageId, succeeded),
      "Coordination.requestHandoff": ({
        sourceDeviceId,
        expectedGeneration,
        expectedSnapshotRevision,
      }) =>
        coordination.requestHandoff(
          sourceDeviceId,
          expectedGeneration,
          expectedSnapshotRevision,
        ),
      "Coordination.targetReady": ({ transactionId, autoplay }) =>
        coordination.targetReady(transactionId, autoplay),
      "Coordination.relinquish": ({ transactionId, snapshot }) =>
        coordination.relinquish(transactionId, snapshot),
      "Coordination.cancelHandoff": ({ transactionId }) =>
        coordination.cancelHandoff(transactionId),
      "Coordination.setAlbumTrackCover": ({ albumId, enabled }) =>
        coordination.setAlbumTrackCover(albumId, enabled),
      "Coordination.getAlbumTrackCovers": () =>
        coordination.getAlbumTrackCovers,
      "Coordination.watchAlbumTrackCovers": () =>
        coordination.watchAlbumTrackCovers,
      "Coordination.setShuffleExclusions": ({ kind, ids, enabled }) =>
        coordination.setShuffleExclusions(kind, ids, enabled),
      "Coordination.getShuffleExclusions": () =>
        coordination.getShuffleExclusions,
      "Coordination.watchShuffleExclusions": () =>
        coordination.watchShuffleExclusions,
      "Coordination.watchHistory": () => coordination.watchHistory,
      "Coordination.importHistory": coordination.importHistory,
      "Coordination.addHistory": coordination.addHistory,
      "Coordination.removeHistory": ({ eventIds }) =>
        coordination.removeHistory(eventIds),
      "Coordination.clearHistory": () => coordination.clearHistory,
      "Coordination.replaceHistorySongs": ({ songs }) =>
        coordination.replaceHistorySongs(songs),
      "Coordination.setHistoryLimit": ({ limit }) =>
        coordination.setHistoryLimit(limit),
    };
  }),
);
