import { Effect, Schema } from "effect";
import { Rpc, RpcGroup } from "effect/rpc";
import {
  HandoffQueueState,
  LoopState,
  QueueError,
  QueueFullState,
  QueueMutationResult,
  QueueSong,
  QueueSourceId,
  QueueTier,
  UserQueuePosition,
} from "./models.ts";
import { QueueService } from "./queue-service.ts";

const Mutation = { success: QueueMutationResult, error: QueueError };
const Songs = Schema.Array(QueueSong);
const Reorder = { fromIndex: Schema.Int, toIndex: Schema.Int };
const ContextSongs = { songs: Songs, currentIndex: Schema.Int };

export const QueueRpcs = RpcGroup.make(
  Rpc.make("Queue.getState", { success: QueueFullState }),
  Rpc.make("Queue.watchState", { success: QueueFullState, stream: true }),
  Rpc.make("Queue.setContextQueue", {
    ...Mutation,
    payload: {
      ...ContextSongs,
      sourceId: Schema.optional(Schema.NullOr(QueueSourceId)),
      sourceName: Schema.optional(Schema.NullOr(Schema.String)),
      autoplay: Schema.optional(Schema.Boolean),
      startTime: Schema.optional(Schema.Number),
      repeatMode: Schema.optional(LoopState),
    },
  }),
  Rpc.make("Queue.addToUserQueue", {
    ...Mutation,
    payload: { songs: Songs, position: UserQueuePosition },
  }),
  Rpc.make("Queue.removeFromUserQueue", {
    ...Mutation,
    payload: { indices: Schema.Array(Schema.Int) },
  }),
  Rpc.make("Queue.reorderUserQueue", { ...Mutation, payload: Reorder }),
  Rpc.make("Queue.reorderContextQueue", { ...Mutation, payload: Reorder }),
  Rpc.make("Queue.updateContextQueue", { ...Mutation, payload: ContextSongs }),
  Rpc.make("Queue.playAtIndex", {
    ...Mutation,
    payload: {
      index: Schema.Int,
      tier: Schema.optional(QueueTier),
      startTime: Schema.optional(Schema.Number),
    },
  }),
  Rpc.make("Queue.next", {
    ...Mutation,
    payload: { autoplay: Schema.optional(Schema.Boolean) },
  }),
  Rpc.make("Queue.previous", {
    ...Mutation,
    payload: { currentTime: Schema.optional(Schema.Number) },
  }),
  Rpc.make("Queue.onTrackEnded", Mutation),
  Rpc.make("Queue.setLoopState", {
    ...Mutation,
    payload: { loopState: LoopState },
  }),
  Rpc.make("Queue.setShuffle", {
    ...Mutation,
    payload: { active: Schema.Boolean },
  }),
  Rpc.make("Queue.markAsShuffled", {
    ...Mutation,
    payload: { originalSongs: Songs },
  }),
  Rpc.make("Queue.peekNextDeterministic", {
    success: Schema.NullOr(QueueSong),
  }),
  Rpc.make("Queue.needsReplacementConfirmation", { success: Schema.Boolean }),
  Rpc.make("Queue.exportHandoffState", { success: HandoffQueueState }),
  Rpc.make("Queue.restoreState", {
    ...Mutation,
    payload: { state: HandoffQueueState },
  }),
  Rpc.make("Queue.clear", Mutation),
);

export const QueueRpcHandlers = QueueRpcs.toLayer(
  Effect.gen(function* () {
    const queue = yield* QueueService;
    return {
      "Queue.getState": () => queue.getState,
      "Queue.watchState": () => queue.watchState,
      "Queue.setContextQueue": (options) => queue.setContextQueue(options),
      "Queue.addToUserQueue": ({ songs, position }) =>
        queue.addToUserQueue(songs, position),
      "Queue.removeFromUserQueue": ({ indices }) =>
        queue.removeFromUserQueue(indices),
      "Queue.reorderUserQueue": ({ fromIndex, toIndex }) =>
        queue.reorderUserQueue(fromIndex, toIndex),
      "Queue.reorderContextQueue": ({ fromIndex, toIndex }) =>
        queue.reorderContextQueue(fromIndex, toIndex),
      "Queue.updateContextQueue": ({ songs, currentIndex }) =>
        queue.updateContextQueue(songs, currentIndex),
      "Queue.playAtIndex": (options) => queue.playAtIndex(options),
      "Queue.next": ({ autoplay }) => queue.next(autoplay),
      "Queue.previous": ({ currentTime }) => queue.previous(currentTime),
      "Queue.onTrackEnded": () => queue.onTrackEnded,
      "Queue.setLoopState": ({ loopState }) => queue.setLoopState(loopState),
      "Queue.setShuffle": ({ active }) => queue.setShuffle(active),
      "Queue.markAsShuffled": ({ originalSongs }) =>
        queue.markAsShuffled(originalSongs),
      "Queue.peekNextDeterministic": () => queue.peekNextDeterministic,
      "Queue.needsReplacementConfirmation": () =>
        queue.needsReplacementConfirmation,
      "Queue.exportHandoffState": () => queue.exportHandoffState,
      "Queue.restoreState": ({ state }) => queue.restoreState(state),
      "Queue.clear": () => queue.clear,
    };
  }),
);
