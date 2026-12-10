import { Effect, Schema, type Stream } from "effect";
import { Rpc, RpcGroup } from "effect/rpc";
import {
  HandoffQueueState,
  LoopState,
  QueueError,
  QueueFullState,
  QueueMutationResult,
  QueueShuffleSkip,
  QueueSong,
  QueueSourceId,
  QueueTier,
  UserQueuePosition,
} from "./models.ts";
import { SessionScope } from "../session/session-scope.ts";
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
      startTime: Schema.optional(Schema.Finite),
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
      startTime: Schema.optional(Schema.Finite),
    },
  }),
  Rpc.make("Queue.next", {
    ...Mutation,
    payload: { autoplay: Schema.optional(Schema.Boolean) },
  }),
  Rpc.make("Queue.previous", {
    ...Mutation,
    payload: { currentTime: Schema.optional(Schema.Finite) },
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
  Rpc.make("Queue.setShuffleSkip", { payload: QueueShuffleSkip }),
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

function handlers(
  use: <A, E>(run: (queue: QueueService["Service"]) => Effect.Effect<A, E>) => Effect.Effect<A, E>,
  watchState: Stream.Stream<QueueFullState>,
) {
  return QueueRpcs.of({
    "Queue.getState": () => use((queue) => queue.getState),
    "Queue.watchState": () => watchState,
    "Queue.setContextQueue": (options) => use((queue) => queue.setContextQueue(options)),
    "Queue.addToUserQueue": ({ songs, position }) =>
      use((queue) => queue.addToUserQueue(songs, position)),
    "Queue.removeFromUserQueue": ({ indices }) =>
      use((queue) => queue.removeFromUserQueue(indices)),
    "Queue.reorderUserQueue": ({ fromIndex, toIndex }) =>
      use((queue) => queue.reorderUserQueue(fromIndex, toIndex)),
    "Queue.reorderContextQueue": ({ fromIndex, toIndex }) =>
      use((queue) => queue.reorderContextQueue(fromIndex, toIndex)),
    "Queue.updateContextQueue": ({ songs, currentIndex }) =>
      use((queue) => queue.updateContextQueue(songs, currentIndex)),
    "Queue.playAtIndex": (options) => use((queue) => queue.playAtIndex(options)),
    "Queue.next": ({ autoplay }) => use((queue) => queue.next(autoplay)),
    "Queue.previous": ({ currentTime }) => use((queue) => queue.previous(currentTime)),
    "Queue.onTrackEnded": () => use((queue) => queue.onTrackEnded),
    "Queue.setLoopState": ({ loopState }) => use((queue) => queue.setLoopState(loopState)),
    "Queue.setShuffle": ({ active }) => use((queue) => queue.setShuffle(active)),
    "Queue.markAsShuffled": ({ originalSongs }) => use((queue) => queue.markAsShuffled(originalSongs)),
    "Queue.setShuffleSkip": (skip) =>
      use((queue) => queue.setShuffleSkip(skip)),
    "Queue.peekNextDeterministic": () => use((queue) => queue.peekNextDeterministic),
    "Queue.needsReplacementConfirmation": () => use((queue) => queue.needsReplacementConfirmation),
    "Queue.exportHandoffState": () => use((queue) => queue.exportHandoffState),
    "Queue.restoreState": ({ state }) => use((queue) => queue.restoreState(state)),
    "Queue.clear": () => use((queue) => queue.clear),
  });
}

export const QueueRpcHandlers = QueueRpcs.toLayer(Effect.map(
  QueueService, (queue) => handlers((use) => use(queue), queue.watchState),
));

export const SessionQueueRpcHandlers = QueueRpcs.toLayer(Effect.map(
  SessionScope, (session) => handlers(session.withQueue, session.watchQueue),
));
