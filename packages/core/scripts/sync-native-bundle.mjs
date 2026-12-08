import { copyFile, mkdir, readFile } from "node:fs/promises";

const fileName = "aonsoku-core.bundle.js";
const source = new URL(`../dist/${fileName}`, import.meta.url);
const resources = new URL(
  "../../../native/sdk-swift/Sources/AonsokuCoreGenerated/Resources/",
  import.meta.url,
);
const target = new URL(fileName, resources);

// An unchanged resource keeps its timestamp, so Xcode does not copy it and
// re-sign the app on every build.
const [next, current] = await Promise.all([
  readFile(source),
  readFile(target).catch(() => null),
]);
if (!current?.equals(next)) {
  await mkdir(resources, { recursive: true });
  await copyFile(source, target);
}
