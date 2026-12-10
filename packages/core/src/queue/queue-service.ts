import { Context, Effect, Layer, PubSub, Semaphore, Stream } from "effect";
import {
  type HandoffQueueState,
  type LoopState,
  QueueError,
  type QueueFullState,
  type QueueMutationResult,
  type QueueShuffleSkip,
  type QueueSong,
  type UserQueuePosition,
} from "./models.ts";
import {
  type PlayAtIndexOptions,
  QueueEngine,
  type SetContextQueueOptions,
} from "./queue-engine.ts";
import { makeShuffleSkip } from "./shuffle-engine.ts";

export function makeQueueService(random?: () => number) {
  return Effect.gen(function* () {
    const engine = new QueueEngine(random);
    const mutations = yield* Semaphore.make(1);
    const updates = yield* PubSub.sliding<QueueFullState>({
      capacity: 1,
      replay: 1,
    });
    yield* Effect.addFinalizer(() => PubSub.shutdown(updates));
    yield* PubSub.publish(updates, engine.state);

    function mutate(run: () => QueueMutationResult) {
      // Publish in mutation order even if RPC requests are interrupted.
      return Effect.gen(function* () {
        const previous = engine.state;
        const result = run();
        if (result.state !== previous) {
          yield* PubSub.publish(updates, result.state);
        }
        return result;
      }).pipe(
        Effect.uninterruptible,
        mutations.withPermit,
        Effect.catchDefect((cause) =>
          Effect.fail(
            new QueueError({
              message: cause instanceof Error ? cause.message : String(cause),
            }),
          ),
        ),
      );
    }

    return {
      getState: Effect.sync(() => engine.state),
      watchState: Stream.fromPubSub(updates),
      setContextQueue: (options: SetContextQueueOptions) =>
        mutate(() => engine.setContextQueue(options)),
      addToUserQueue: (
        songs: readonly QueueSong[],
        position: UserQueuePosition,
      ) => mutate(() => engine.addToUserQueue(songs, position)),
      removeFromUserQueue: (indices: readonly number[]) =>
        mutate(() => engine.removeFromUserQueue(indices)),
      reorderUserQueue: (fromIndex: number, toIndex: number) =>
        mutate(() => engine.reorderUserQueue(fromIndex, toIndex)),
      reorderContextQueue: (fromIndex: number, toIndex: number) =>
        mutate(() => engine.reorderContextQueue(fromIndex, toIndex)),
      updateContextQueue: (songs: readonly QueueSong[], currentIndex: number) =>
        mutate(() => engine.updateContextQueue(songs, currentIndex)),
      playAtIndex: (options: PlayAtIndexOptions) =>
        mutate(() => engine.playAtIndex(options)),
      next: (autoplay?: boolean) => mutate(() => engine.next(autoplay)),
      previous: (currentTime?: number) =>
        mutate(() => engine.previous(currentTime)),
      onTrackEnded: mutate(() => engine.onTrackEnded()),
      setLoopState: (loopState: LoopState) =>
        mutate(() => engine.setLoopState(loopState)),
      setShuffle: (active: boolean) => mutate(() => engine.setShuffle(active)),
      markAsShuffled: (originalSongs: readonly QueueSong[]) =>
        mutate(() => engine.markAsShuffled(originalSongs)),
      // Applies from the next shuffle; the queue itself is left as it is.
      setShuffleSkip: (skip: QueueShuffleSkip) =>
        mutations.withPermit(
          Effect.sync(() => engine.setShuffleSkip(makeShuffleSkip(skip))),
        ),
      peekNextDeterministic: Effect.sync(() => engine.peekNextDeterministic()),
      canNextManual: Effect.sync(() => engine.canNextManual()),
      needsReplacementConfirmation: Effect.sync(() =>
        engine.needsReplacementConfirmation(),
      ),
      exportHandoffState: Effect.sync(() => engine.exportHandoffState()),
      restoreState: (handoff: HandoffQueueState) =>
        mutate(() => engine.restoreState(handoff)),
      clear: mutate(() => engine.clear()),
    };
  });
}

export class QueueService extends Context.Service<
  QueueService,
  Effect.Success<ReturnType<typeof makeQueueService>>
>()("@aonsoku/core/QueueService") {
  static layer(random?: () => number) {
    return Layer.effect(QueueService, makeQueueService(random));
  }
}
