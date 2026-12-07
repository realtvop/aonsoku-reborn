import { mkdir, writeFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { build } from "esbuild";

// Transpile the contract's imports so this works with Node's default TS settings.
const { outputFiles } = await build({
  stdin: {
    contents: `
      import { emitVectors, validateContract } from "../../rpc-codegen/src/index.ts";
      import contract from "../src/contract.ts";
      export default emitVectors(validateContract(contract, undefined, true));
    `,
    resolveDir: fileURLToPath(new URL(".", import.meta.url)),
  },
  bundle: true,
  format: "esm",
  platform: "node",
  write: false,
});

const moduleUrl = `data:text/javascript;base64,${Buffer.from(outputFiles[0].contents).toString("base64")}`;
const { default: vectors } = await import(moduleUrl);
const fixtures = new URL("../../../native/fixtures/", import.meta.url);
await mkdir(fixtures, { recursive: true });
await writeFile(new URL("core-contract-vectors.json", fixtures), vectors);
