import { readdirSync, readFileSync, statSync } from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";

const pluginRoot = path.join(
  process.cwd(),
  "capacitor-plugins/capacitor-native",
);
const kitRoot = path.join(process.cwd(), "ios/AonsokuKit");
const kitSourcesRoot = path.join(kitRoot, "Sources/AonsokuKit");
const nativeAudioServiceModelsPath = path.join(
  kitSourcesRoot,
  "Audio/AudioServiceModels.swift",
);

const nativeAudioMethods = [
  "load",
  "play",
  "pause",
  "stop",
  "seek",
  "setRepeatMode",
  "setShuffle",
  "setQueue",
  "skipToNext",
  "skipToPrevious",
  "updateMetadata",
  "preload",
  "clear",
  "storeAudioFile",
  "resolveAudioFile",
  "getAudioFileSize",
  "deleteAudioFile",
  "clearAudioFiles",
  "setSystemVolume",
  "getSystemVolume",
  "setVolumeHUDEnabled",
  "setLikeActive",
] as const;

const nativeAudioEventNames = [
  "playbackStateChanged",
  "progress",
  "durationChanged",
  "bufferingChanged",
  "ended",
  "error",
  "remoteCommand",
  "interruptionChanged",
  "routeChanged",
  "systemVolumeChanged",
] as const;

const nativeAudioSourceKinds = [
  "stream",
  "blob",
  "native-file",
  "radio",
] as const;

interface PackageJson {
  name?: string;
  dependencies?: Record<string, string>;
  peerDependencies?: Record<string, string>;
  capacitor?: {
    ios?: unknown;
    android?: unknown;
  };
}

function readText(filePath: string) {
  return readFileSync(filePath, "utf-8");
}

function readPackageJson(filePath: string): PackageJson {
  return JSON.parse(readText(filePath)) as PackageJson;
}

describe("Aonsoku native audio packages", () => {
  it("keeps shared bridge definitions without Capacitor platform targets", () => {
    const manifest = readPackageJson(path.join(pluginRoot, "package.json"));

    expect(manifest).toMatchObject({
      name: "@aonsoku/capacitor-native",
      peerDependencies: {
        "@capacitor/core": ">=8.0.0",
      },
    });
    expect(manifest.capacitor).toBeUndefined();
  });

  it("is included by the app through a local file dependency", () => {
    const manifest = readPackageJson(path.join(process.cwd(), "package.json"));

    expect(manifest.dependencies?.["@aonsoku/capacitor-native"]).toBe(
      "workspace:*",
    );
  });

  it("declares the iOS AonsokuKit Swift package without Android targets", () => {
    const packageSwift = readText(path.join(kitRoot, "Package.swift"));

    expect(packageSwift).toContain('name: "AonsokuKit"');
    expect(packageSwift).toMatch(/platforms:\s*\[\.iOS\(\.v16\)\]/);
    expect(packageSwift).toContain('path: "Sources/AonsokuKit"');
    expect(packageSwift).not.toContain("Android");
  });

  it("models the shared playback backend events in native iOS", () => {
    const audioServiceModelsSwift = readText(nativeAudioServiceModelsPath);

    expect(audioServiceModelsSwift).toContain(
      "public enum AudioServiceEvent: Sendable",
    );
    for (const eventName of nativeAudioEventNames) {
      expect(audioServiceModelsSwift).toContain(`case ${eventName}`);
    }
  });

  it("keeps the app facade, plugin package, and iOS event contracts in parity", () => {
    const appTypes = readText(
      path.join(process.cwd(), "src/native/audio/types.ts"),
    );
    const audioContract = readText(
      path.join(process.cwd(), "packages/audio-contract/src/index.ts"),
    );
    const packageDefinitions = readText(
      path.join(pluginRoot, "src/audio/definitions.ts"),
    );
    const audioServiceModelsSwift = readText(nativeAudioServiceModelsPath);

    expect(appTypes).toContain('export * from "@aonsoku/audio-contract"');
    expect(appTypes).toContain("AonsokuAudioBridge as NativeAudioPlugin");
    expect(packageDefinitions).toContain(
      'export * from "@aonsoku/audio-contract"',
    );
    expect(packageDefinitions).toContain("extends Plugin, AonsokuAudioApi");

    for (const method of nativeAudioMethods) {
      expect(audioContract).toContain(`${method}(`);
    }

    for (const eventName of nativeAudioEventNames) {
      expect(audioContract).toContain(`${eventName}:`);
      expect(audioServiceModelsSwift).toContain(`case ${eventName}`);
    }

    for (const sourceKind of nativeAudioSourceKinds) {
      expect(audioContract).toContain(`kind: "${sourceKind}"`);
    }
  });

  it("enables iOS background audio in Info.plist", () => {
    const infoPlist = readText(
      path.join(process.cwd(), "ios/Aonsoku/Resources/Info.plist"),
    );

    expect(infoPlist).toContain("<key>UIBackgroundModes</key>");
    expect(infoPlist).toContain("<string>audio</string>");
  });

  it("links AonsokuKit into the native SwiftUI app target", () => {
    const project = readText(
      path.join(process.cwd(), "ios/Aonsoku.xcodeproj/project.pbxproj"),
    );

    expect(project).toContain('XCLocalSwiftPackageReference "AonsokuKit"');
    expect(project).toContain("relativePath = AonsokuKit;");
    expect(project).toContain("productName = AonsokuKit;");
    expect(project).toContain(
      "PRODUCT_BUNDLE_IDENTIFIER = github.realtvop.aonsoku;",
    );
    expect(project).not.toContain("Capacitor");
  });

  it("ensures no AonsokuKit sources import Capacitor", () => {
    function walkDir(dir: string, callback: (filePath: string) => void) {
      const files = readdirSync(dir);
      for (const file of files) {
        const filePath = path.join(dir, file);
        const stat = statSync(filePath);
        if (stat.isDirectory()) {
          walkDir(filePath, callback);
        } else if (file.endsWith(".swift")) {
          callback(filePath);
        }
      }
    }

    const sourceRoots = [
      kitSourcesRoot,
      path.join(process.cwd(), "ios/Aonsoku"),
    ];

    const importCapacitorPattern = /^import (Capacitor|Cordova)\b/m;

    for (const root of sourceRoots) {
      walkDir(root, (filePath: string) => {
        const content = readText(filePath);
        expect(
          content,
          `File ${filePath} should not import Capacitor or Cordova`,
        ).not.toMatch(importCapacitorPattern);
      });
    }
  });
});
