import { Context, Effect, Layer, PubSub, Ref, Stream } from "effect";
import {
  type HandoffQueueState,
  type LoopState,
  QueueError,
  type QueueFullState,
  type QueueMutationResult,
  type QueueSong,
  type UserQueuePosition,
} from "./models.ts";
import {
  type PlayAtIndexOptions,
  QueueEngine,
  type SetContextQueueOptions,
} from "./queue-engine.ts";

function makeQueueService(random?: () => number) {
  return Effect.gen(function* () {
    const engine = new QueueEngine(random);
    const state = yield* Ref.make(engine.state);
    const updates = yield* PubSub.unbounded<QueueFullState>({ replay: 1 });
    yield* Effect.addFinalizer(() => PubSub.shutdown(updates));
    yield* PubSub.publish(updates, engine.state);

    function mutate(run: () => QueueMutationResult) {
      // The transition, Ref write and publication run in one synchronous step.
      return Ref.modify(state, (previous) => {
        const result = run();
        if (result.state !== previous)
          PubSub.publishUnsafe(updates, result.state);
        return [result, result.state];
      }).pipe(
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
      getState: Ref.get(state),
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
      peekNextDeterministic: Effect.sync(() => engine.peekNextDeterministic()),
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
