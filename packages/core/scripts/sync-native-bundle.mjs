import { copyFile, mkdir } from "node:fs/promises";

const fileName = "aonsoku-core.bundle.js";
const source = new URL(`../dist/${fileName}`, import.meta.url);
const native = new URL("../../../native/", import.meta.url);
const resourceDirectories = [
  "sdk-swift/Sources/AonsokuCoreGenerated/Resources/",
  "sdk-kotlin/src/main/assets/",
];

await Promise.all(
  resourceDirectories.map(async (path) => {
    const directory = new URL(path, native);
    await mkdir(directory, { recursive: true });
    await copyFile(source, new URL(fileName, directory));
  }),
);
