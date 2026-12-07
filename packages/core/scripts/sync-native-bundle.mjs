import { copyFile, mkdir } from "node:fs/promises";

const fileName = "aonsoku-core.bundle.js";
const source = new URL(`../dist/${fileName}`, import.meta.url);
const resources = new URL(
  "../../../native/sdk-swift/Sources/AonsokuCoreGenerated/Resources/",
  import.meta.url,
);

await mkdir(resources, { recursive: true });
await copyFile(source, new URL(fileName, resources));
