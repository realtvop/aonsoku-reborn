import {
  Cause,
  Context,
  Deferred,
  Effect,
  Fiber,
  Layer,
  Queue,
  Schema,
  Stream,
} from "effect";
import { Rpc, RpcClient, RpcGroup, RpcServer } from "effect/rpc";
import { expect, it } from "vitest";
import {
  jsonFrameSerialization,
  layerDuplexProtocol,
  type RpcFrame,
  type RpcFrameTransport,
} from "./index";

const coreRpcs = RpcGroup.make(
  Rpc.make("echo", {
    payload: { text: Schema.String },
    success: Schema.String,
  }),
  Rpc.make("reverse", { success: Schema.String }),
  Rpc.make("stream", { success: Schema.Number, stream: true }),
  Rpc.make("wait"),
);
const hostRpcs = RpcGroup.make(
  Rpc.make("label", { success: Schema.String }),
  Rpc.make("wait"),
);

it("routes unary, reverse, streaming, and cancellation frames", async () => {
  const frames: RpcFrame[] = [];
  const receivers = new Map<string, (text: string) => void>();
  const secondChunk = Deferred.makeUnsafe<undefined>();

  const transport = (side: string, peer: string): RpcFrameTransport => ({
    sendFrame(text) {
      const frame = jsonFrameSerialization.decode(text);
      frames.push(frame);
      if (
        frame.c === 0 &&
        frame.m._tag === "Chunk" &&
        frame.m.values[0] === 2
      ) {
        Deferred.doneUnsafe(secondChunk, Effect.succeed(undefined));
      }
      receivers.get(peer)?.(text);
    },
    onFrame(handler) {
      expect(receivers.has(side)).toBe(false);
      receivers.set(side, handler);
      return () => {
        receivers.delete(side);
      };
    },
  });

  await Effect.runPromise(
    Effect.scoped(
      Effect.gen(function* () {
        const core = yield* Layer.build(
          layerDuplexProtocol(transport("core", "host"), "core"),
        );
        const host = yield* Layer.build(
          layerDuplexProtocol(transport("host", "core"), "host"),
        );
        const hostClient = yield* RpcClient.make(hostRpcs).pipe(
          Effect.provideService(
            RpcClient.Protocol,
            Context.get(core, RpcClient.Protocol),
          ),
        );
        const appClient = yield* RpcClient.make(coreRpcs).pipe(
          Effect.provideService(
            RpcClient.Protocol,
            Context.get(host, RpcClient.Protocol),
          ),
        );

        const hostStarted = yield* Deferred.make<undefined>();
        const hostStopped = yield* Deferred.make<undefined>();
        const coreStopped = yield* Deferred.make<undefined>();
        const hostHandlers = hostRpcs.toLayer({
          label: () => Effect.succeed("host"),
          wait: () =>
            Deferred.succeed(hostStarted, undefined).pipe(
              Effect.andThen(Effect.never),
              Effect.onInterrupt(() =>
                Effect.asVoid(Deferred.succeed(hostStopped, undefined)),
              ),
            ),
        });
        const coreHandlers = coreRpcs.toLayer({
          echo: ({ text }) => Effect.succeed(text),
          reverse: () => hostClient.label().pipe(Effect.orDie),
          stream: () => Stream.fromArrays([1], [2], [3]),
          wait: () =>
            hostClient.wait().pipe(
              Effect.orDie,
              Effect.onInterrupt(() =>
                Effect.asVoid(Deferred.succeed(coreStopped, undefined)),
              ),
            ),
        });
        yield* RpcServer.make(hostRpcs).pipe(
          Effect.provide(hostHandlers),
          Effect.provideService(
            RpcServer.Protocol,
            Context.get(host, RpcServer.Protocol),
          ),
          Effect.forkScoped,
        );
        yield* RpcServer.make(coreRpcs).pipe(
          Effect.provide(coreHandlers),
          Effect.provideService(
            RpcServer.Protocol,
            Context.get(core, RpcServer.Protocol),
          ),
          Effect.forkScoped,
        );

        expect(yield* appClient.echo({ text: "音楽 🎵" })).toBe("音楽 🎵");
        expect(yield* appClient.reverse()).toBe("host");
        const tags = () => frames.map(({ c, m }) => [c, m._tag]);
        expect(tags()).toEqual([
          [0, "Request"],
          [0, "Exit"],
          [0, "Request"],
          [1, "Request"],
          [1, "Exit"],
          [0, "Exit"],
        ]);

        frames.length = 0;
        const queue = yield* appClient.stream(undefined, {
          asQueue: true,
          streamBufferSize: 1,
        });
        yield* Deferred.await(secondChunk);
        yield* Effect.yieldNow;
        expect(tags()).toEqual([
          [0, "Request"],
          [0, "Chunk"],
          [0, "Ack"],
          [0, "Chunk"],
        ]);
        expect(yield* Queue.take(queue)).toBe(1);
        expect(yield* Stream.runCollect(Stream.fromQueue(queue))).toEqual([
          2, 3,
        ]);
        expect(tags()).toEqual([
          [0, "Request"],
          [0, "Chunk"],
          [0, "Ack"],
          [0, "Chunk"],
          [0, "Ack"],
          [0, "Chunk"],
          [0, "Ack"],
          [0, "Exit"],
        ]);

        frames.length = 0;
        const call = yield* Effect.forkChild(appClient.wait());
        yield* Deferred.await(hostStarted);
        yield* Fiber.interrupt(call);
        const exit = yield* Fiber.await(call);
        expect(
          exit._tag === "Failure" && Cause.hasInterruptsOnly(exit.cause),
        ).toBe(true);
        yield* Deferred.await(coreStopped);
        yield* Deferred.await(hostStopped);
        expect(tags().filter(([, tag]) => tag === "Interrupt")).toEqual([
          [0, "Interrupt"],
          [1, "Interrupt"],
        ]);
      }),
    ),
  );
  expect(receivers.size).toBe(0);
});
