import type { RpcFrameTransport } from "@aonsoku/core-protocol";

type QuickJsGlobal = typeof globalThis & {
  __host_post_frame(frame: string): void;
  __qjs_on_frame?: (frame: string) => void;
};

export function createQuickJsFrameTransport(): RpcFrameTransport {
  const globals = globalThis as QuickJsGlobal;
  return {
    sendFrame: (frame) => globals.__host_post_frame(frame),
    onFrame(handler) {
      globals.__qjs_on_frame = handler;
      return () => {
        delete globals.__qjs_on_frame;
      };
    },
  };
}
