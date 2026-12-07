import { Context, Effect, Layer, Option, Queue, Schema } from "effect";
import {
  RpcClient,
  RpcClientError,
  type RpcMessage,
  type RpcSerialization,
  RpcServer,
} from "effect/rpc";

export type RpcChannel = 0 | 1;
export type RpcEndpoint = "core" | "host";

export interface RpcFrame {
  readonly c: RpcChannel;
  readonly m: RpcMessage.FromClientEncoded | RpcMessage.FromServerEncoded;
}

export interface RpcFrameTransport {
  sendFrame(utf8Json: string): void;
  onFrame(handler: (utf8Json: string) => void): () => void;
}

export interface RpcFrameSerialization {
  encode(frame: RpcFrame): string;
  decode(utf8Json: string): RpcFrame;
  readonly codecFor?: RpcSerialization.CodecFor;
}

export const jsonFrameSerialization: RpcFrameSerialization = {
  encode: (frame) => JSON.stringify(frame),
  decode(utf8Json) {
    const frame: unknown = JSON.parse(utf8Json);
    if (
      typeof frame !== "object" ||
      frame === null ||
      !("c" in frame) ||
      (frame.c !== 0 && frame.c !== 1) ||
      !("m" in frame) ||
      typeof frame.m !== "object" ||
      frame.m === null ||
      !("_tag" in frame.m) ||
      typeof frame.m._tag !== "string"
    ) {
      throw new TypeError("Invalid duplex RPC envelope");
    }
    return frame as RpcFrame;
  },
};

const peerClientId = 0;

function protocolError(message: string, cause: unknown) {
  return new RpcClientError.RpcClientError({
    reason: new RpcClientError.RpcClientDefect({ message, cause }),
  });
}

/**
 * Installs one scoped subscription for both channels. A core endpoint serves
 * channel 0 and calls channel 1. A host endpoint does the reverse.
 */
export function layerDuplexProtocol(
  transport: RpcFrameTransport,
  endpoint: RpcEndpoint,
  serialization: RpcFrameSerialization = jsonFrameSerialization,
): Layer.Layer<RpcClient.Protocol | RpcServer.Protocol> {
  const serverChannel = endpoint === "core" ? 0 : 1;
  const clientChannel = endpoint === "core" ? 1 : 0;
  const codecFor = serialization.codecFor ?? Schema.toCodecJson;
  const sendFrame = (frame: RpcFrame) =>
    transport.sendFrame(serialization.encode(frame));

  return Layer.effectContext(
    Effect.gen(function* () {
      const requests = yield* Queue.unbounded<RpcMessage.FromClientEncoded>();
      const responses = yield* Queue.unbounded<RpcMessage.FromServerEncoded>();
      const disconnects = yield* Queue.unbounded<number>();

      const server = RpcServer.Protocol.of({
        run: (write) =>
          Effect.forever(
            Effect.flatMap(Queue.take(requests), (message) =>
              write(peerClientId, message),
            ),
          ),
        disconnects,
        send: (_, m) => Effect.sync(() => sendFrame({ c: serverChannel, m })),
        end: () => Effect.void,
        clientIds: Effect.succeed(new Set([peerClientId])),
        initialMessage: Effect.succeed(Option.none()),
        supportsAck: true,
        supportsTransferables: false,
        supportsSpanPropagation: true,
        supportsNotifications: false,
        codecFor,
      });

      const client = yield* RpcClient.Protocol.make((write, clientIds) =>
        Effect.gen(function* () {
          const owners = new Map<string | number, number>();

          yield* Effect.forkScoped(
            Effect.forever(
              Effect.flatMap(Queue.take(responses), (message) => {
                switch (message._tag) {
                  case "Chunk":
                  case "Exit": {
                    const owner = owners.get(message.requestId);
                    if (message._tag === "Exit")
                      owners.delete(message.requestId);
                    return owner === undefined
                      ? Effect.void
                      : write(owner, message);
                  }
                  case "Defect":
                  case "ClientProtocolError":
                    owners.clear();
                    return Effect.forEach(
                      clientIds,
                      (id) => write(id, message),
                      {
                        discard: true,
                      },
                    );
                  case "Pong":
                    return Effect.forEach(
                      clientIds,
                      (id) => write(id, message),
                      {
                        discard: true,
                      },
                    );
                  case "Request":
                    return Effect.void;
                }
              }),
            ),
          );

          return {
            send: (clientId, m) =>
              Effect.try({
                try: () => {
                  if (m._tag === "Request") owners.set(m.id, clientId);
                  if (m._tag === "Interrupt") owners.delete(m.requestId);
                  sendFrame({ c: clientChannel, m });
                },
                catch: (cause) => {
                  if (m._tag === "Request") owners.delete(m.id);
                  return protocolError(
                    "Failed to send duplex RPC frame",
                    cause,
                  );
                },
              }),
            supportsAck: true,
            supportsTransferables: false,
            codecFor,
          };
        }),
      );

      yield* Effect.acquireRelease(
        Effect.sync(() =>
          transport.onFrame((data) => {
            try {
              const { c, m } = serialization.decode(data);
              if (c === serverChannel) {
                switch (m._tag) {
                  case "Request":
                  case "Ack":
                  case "Interrupt":
                  case "Ping":
                  case "Eof":
                    Queue.offerUnsafe(requests, m);
                    return;
                }
              } else if (c === clientChannel) {
                switch (m._tag) {
                  case "Chunk":
                  case "Exit":
                  case "Defect":
                  case "Pong":
                    Queue.offerUnsafe(responses, m);
                    return;
                }
              }
              throw new TypeError("Unexpected message on duplex RPC channel");
            } catch (cause) {
              Queue.offerUnsafe(responses, {
                _tag: "ClientProtocolError",
                error: protocolError(
                  "Failed to receive duplex RPC frame",
                  cause,
                ),
              });
            }
          }),
        ),
        (unsubscribe) => Effect.sync(unsubscribe),
      );
      return Context.make(RpcClient.Protocol, client).pipe(
        Context.add(RpcServer.Protocol, server),
      );
    }),
  );
}
