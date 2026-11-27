import { beforeEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => {
  let serviceConstructorOptions: {
    streamUrlResolver: (url: string) => string;
    downloadUrlResolver: (options: { songId: string }) => unknown;
    artworkUrlResolver: (artworkUrl: string | undefined) => string | undefined;
  } | null = null;
  const unsubscribe = vi.fn();
  class MockNativeAudioService {
    ready = vi.fn(async () => {});
    destroy = vi.fn(async () => {});
    onEvent = vi.fn(() => unsubscribe);
    #bound = true;

    async resolveSongs(options: { ids: string[] }) {
      if (!this.#bound) {
        throw new Error("lost service binding");
      }
      return { songs: options.ids };
    }
  }
  const service = new MockNativeAudioService();
  const ipcMain = {
    removeHandler: vi.fn(),
    removeAllListeners: vi.fn(),
    on: vi.fn(),
    handle: vi.fn(),
  };
  const webContents = {
    send: vi.fn(),
  };
  const window = {
    isDestroyed: vi.fn(() => false),
    webContents,
  };
  const BrowserWindow = {
    getAllWindows: vi.fn(() => [window]),
  };

  return {
    BrowserWindow,
    ipcMain,
    service,
    unsubscribe,
    webContents,
    window,
    serviceConstructorOptions: () => {
      if (!serviceConstructorOptions) {
        throw new Error("NativeAudioService was not constructed");
      }
      return serviceConstructorOptions;
    },
    setServiceConstructorOptions: (
      options: typeof serviceConstructorOptions,
    ) => {
      serviceConstructorOptions = options;
    },
  };
});

vi.mock("electron", () => ({
  BrowserWindow: mocks.BrowserWindow,
  ipcMain: mocks.ipcMain,
}));

vi.mock("./service", () => ({
  NativeAudioService: class {
    constructor(options: {
      streamUrlResolver: (url: string) => string;
      downloadUrlResolver: (options: { songId: string }) => unknown;
      artworkUrlResolver: (
        artworkUrl: string | undefined,
      ) => string | undefined;
    }) {
      mocks.setServiceConstructorOptions(options);
      return mocks.service;
    }
  },
}));

import {
  DESKTOP_NATIVE_AUDIO_INVOKE_CHANNEL,
  destroyDesktopNativeAudioService,
  setupDesktopNativeAudioIpc,
} from "./ipc";

function windowArg(): Parameters<typeof setupDesktopNativeAudioIpc>[0] {
  return mocks.window as unknown as Parameters<
    typeof setupDesktopNativeAudioIpc
  >[0];
}

describe("desktop native audio IPC", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mocks.window.isDestroyed.mockReturnValue(false);
    mocks.BrowserWindow.getAllWindows.mockReturnValue([mocks.window]);
  });

  it("keeps service prototype methods bound to the service instance", async () => {
    setupDesktopNativeAudioIpc(windowArg());

    const handler = mocks.ipcMain.handle.mock.calls[0]?.[1];
    await expect(
      handler?.(
        {},
        {
          method: "resolveSongs",
          args: [{ ids: [] }],
        },
      ),
    ).resolves.toEqual({ songs: [] });
  });

  it("installs networking resolvers before starting playback restore", () => {
    const streamUrlResolver = vi.fn(
      () => "https://server/rest/stream.view?id=song-1",
    );
    const downloadUrlResolver = vi.fn(() => null);
    const artworkUrlResolver = vi.fn(
      () => "https://server/rest/getCoverArt.view?id=cover-1",
    );
    mocks.service.ready.mockImplementationOnce(async () => {
      const options = mocks.serviceConstructorOptions();
      expect(
        options.streamUrlResolver("aonsoku-media://stream?id=song-1"),
      ).toBe("https://server/rest/stream.view?id=song-1");
      expect(
        options.artworkUrlResolver("aonsoku-media://getCoverArt?id=cover-1"),
      ).toBe("https://server/rest/getCoverArt.view?id=cover-1");
      expect(options.downloadUrlResolver({ songId: "song-1" })).toBeNull();
    });

    setupDesktopNativeAudioIpc(windowArg(), {
      streamUrlResolver,
      downloadUrlResolver,
      artworkUrlResolver,
    });

    expect(mocks.service.ready).toHaveBeenCalledTimes(1);
    expect(streamUrlResolver).toHaveBeenCalledTimes(1);
    expect(downloadUrlResolver).toHaveBeenCalledTimes(1);
    expect(artworkUrlResolver).toHaveBeenCalledTimes(1);
  });

  it("rejects unknown invoke methods", async () => {
    setupDesktopNativeAudioIpc(windowArg());

    const handler = mocks.ipcMain.handle.mock.calls[0]?.[1];

    await expect(
      handler?.(
        {},
        {
          method: "missingMethod",
          args: [],
        },
      ),
    ).rejects.toThrow("Unknown desktop native audio method missingMethod");
  });

  it("replaces the previous service event subscription on setup", () => {
    setupDesktopNativeAudioIpc(windowArg());
    const unsubscribeCallsAfterFirstSetup = mocks.unsubscribe.mock.calls.length;

    setupDesktopNativeAudioIpc(windowArg());

    expect(mocks.unsubscribe).toHaveBeenCalledTimes(
      unsubscribeCallsAfterFirstSetup + 1,
    );
    expect(mocks.service.onEvent).toHaveBeenCalledTimes(2);
  });

  it("destroys the service and removes IPC bindings", async () => {
    setupDesktopNativeAudioIpc(windowArg());
    const unsubscribeCallsAfterSetup = mocks.unsubscribe.mock.calls.length;

    await destroyDesktopNativeAudioService();

    expect(mocks.ipcMain.removeHandler).toHaveBeenLastCalledWith(
      DESKTOP_NATIVE_AUDIO_INVOKE_CHANNEL,
    );
    expect(mocks.unsubscribe).toHaveBeenCalledTimes(
      unsubscribeCallsAfterSetup + 1,
    );
    expect(mocks.service.destroy).toHaveBeenCalledTimes(1);
  });
});
