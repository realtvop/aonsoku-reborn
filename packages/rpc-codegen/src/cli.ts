import { mkdir, writeFile } from "node:fs/promises";
import { dirname, resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { parseArgs } from "node:util";
import {
  type Contract,
  emitKotlin,
  emitSwift,
  emitVectors,
  validateContract,
} from "./index.ts";

const usage =
  "Usage: node packages/rpc-codegen/src/cli.ts --contract <ts-file> " +
  "--swift-out <dir> --kotlin-out <dir> --vectors-out <file> " +
  "[--name <binding-prefix>] [--kotlin-package <package>] [--group-by-prefix]";

async function main() {
  const { values } = parseArgs({
    options: {
      contract: { type: "string" },
      "swift-out": { type: "string" },
      "kotlin-out": { type: "string" },
      "vectors-out": { type: "string" },
      name: { type: "string" },
      "kotlin-package": { type: "string" },
      "group-by-prefix": { type: "boolean" },
      help: { type: "boolean", short: "h" },
    },
  });
  if (values.help) {
    console.log(usage);
    return;
  }
  const {
    contract: input,
    "swift-out": swiftOut,
    "kotlin-out": kotlinOut,
    "vectors-out": vectorsOut,
  } = values;
  if (!input || !swiftOut || !kotlinOut || !vectorsOut) throw new Error(usage);

  const module = await import(pathToFileURL(resolve(input)).href);
  const contract = (module.default ?? module.contract) as Contract | undefined;
  if (!contract?.core || !contract.host) {
    throw new TypeError("Export a contract with core and host RpcGroups");
  }

  const ir = validateContract(contract, values.name, values["group-by-prefix"]);
  const swift = emitSwift(ir);
  const kotlin = emitKotlin(ir, values["kotlin-package"]);
  const vectors = emitVectors(ir);

  await Promise.all(
    [swiftOut, kotlinOut, dirname(vectorsOut)].map((dir) =>
      mkdir(dir, { recursive: true }),
    ),
  );
  await Promise.all([
    ...Object.entries(swift).map(([name, source]) =>
      writeFile(resolve(swiftOut, name), source),
    ),
    ...Object.entries(kotlin).map(([name, source]) =>
      writeFile(resolve(kotlinOut, name), source),
    ),
    writeFile(vectorsOut, vectors),
  ]);
}

main().catch((error: unknown) => {
  console.error(error instanceof Error ? error.message : String(error));
  process.exitCode = 1;
});
