import { mkdir, writeFile } from "node:fs/promises";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { build } from "esbuild";

const packageDir = fileURLToPath(new URL("../", import.meta.url));
const entry = resolve(process.argv[2] ?? resolve(packageDir, "src/index.ts"));
const outfile = resolve(
  process.argv[3] ?? resolve(packageDir, "dist/aonsoku-core.bundle.js"),
);
const bootstrap = resolve(packageDir, "src/quickjs-bootstrap.ts");

const result = await build({
  stdin: {
    contents: [
      `import ${JSON.stringify(bootstrap)};`,
      `export * from ${JSON.stringify(entry)};`,
    ].join("\n"),
    resolveDir: process.cwd(),
    sourcefile: "aonsoku-core-entry.js",
  },
  outfile,
  bundle: true,
  format: "esm",
  platform: "neutral",
  mainFields: ["module", "main"],
  target: "es2022",
  sourcemap: "linked",
  metafile: true,
  write: false,
});

const imports = Object.values(result.metafile.outputs).flatMap(
  (output) => output.imports,
);
if (
  imports.some((entry) => entry.external) ||
  result.outputFiles.length !== 2
) {
  throw new Error("Expected a self-contained ESM bundle and its source map");
}

await mkdir(dirname(outfile), { recursive: true });
await Promise.all(
  result.outputFiles.map(({ path, contents }) => writeFile(path, contents)),
);
