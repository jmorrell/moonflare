#!/usr/bin/env node
/**
 * `.d.ts` -> MoonFlare `cf_sys` binding generator CLI.
 *
 * Runs natively under Node v26+ with zero build step (erasable TypeScript syntax).
 *
 * Usage:
 *   node tools/cf-sys-gen/generate.ts           # regenerate all artifacts
 *   node tools/cf-sys-gen/generate.ts --check   # verify disk matches in-memory output
 */

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { emitJsBridge } from "./emit-bridge.ts";
import {
  emitJsBindings,
  emitMoonflareCfReexport,
  emitSharedTypes,
  emitWasmGcBindings,
} from "./emit-mbt.ts";
import { extractIr } from "./extract.ts";
import type { Manifest } from "./types.ts";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, "../..");
const MANIFEST_PATH = path.join(__dirname, "manifest.json");

interface GeneratedOutput {
  relPath: string;
  absPath: string;
  content: string;
}

function generateAll(manifest: Manifest): { outputs: GeneratedOutput[]; summary: string } {
  const ir = extractIr(manifest, ROOT);

  const outputs: GeneratedOutput[] = [
    {
      relPath: "tools/cf-sys-gen/ir.json",
      absPath: path.join(__dirname, "ir.json"),
      content: `${JSON.stringify(ir, null, 2)}\n`,
    },
    {
      relPath: "packages/cf_sys/types.generated.mbt",
      absPath: path.join(ROOT, "packages", "cf_sys", "types.generated.mbt"),
      content: emitSharedTypes(ir),
    },
    {
      relPath: "packages/cf_sys/bindings_js.generated.mbt",
      absPath: path.join(ROOT, "packages", "cf_sys", "bindings_js.generated.mbt"),
      content: emitJsBindings(ir),
    },
    {
      relPath: "packages/cf_sys/bindings_wasm_gc.generated.mbt",
      absPath: path.join(ROOT, "packages", "cf_sys", "bindings_wasm_gc.generated.mbt"),
      content: emitWasmGcBindings(ir),
    },
    {
      relPath: "packages/moonflare/cf/cf.generated.mbt",
      absPath: path.join(ROOT, "packages", "moonflare", "cf", "cf.generated.mbt"),
      content: emitMoonflareCfReexport(ir),
    },
    {
      relPath: "runtime-js/cf-sys-bridge.generated.mjs",
      absPath: path.join(ROOT, "runtime-js", "cf-sys-bridge.generated.mjs"),
      content: emitJsBridge(ir),
    },
  ];

  const methodCount = ir.interfaces.reduce((sum, i) => sum + i.methods.length + i.properties.length, 0);
  const summary = `Extracted ${ir.interfaces.length} interfaces (${methodCount} methods/getters), ${ir.enums.length} enum(s), ${ir.dataStructs.length} data structs, ${ir.optionStructs.length} option structs, ${ir.singletons.length} singleton(s)`;

  return { outputs, summary };
}

function main(): void {
  const args = process.argv.slice(2);
  const checkMode = args.includes("--check");
  const unknownArgs = args.filter((a) => a !== "--check");
  if (unknownArgs.length > 0) {
    console.error(`[cf-sys-gen] Unknown argument(s): ${unknownArgs.join(" ")}`);
    process.exit(1);
  }

  const manifest = JSON.parse(fs.readFileSync(MANIFEST_PATH, "utf8")) as Manifest;
  const { outputs, summary } = generateAll(manifest);

  if (checkMode) {
    const mismatched: string[] = [];
    for (const out of outputs) {
      if (!fs.existsSync(out.absPath)) {
        mismatched.push(`${out.relPath} (missing)`);
        continue;
      }
      const onDisk = fs.readFileSync(out.absPath, "utf8");
      if (onDisk !== out.content) {
        mismatched.push(out.relPath);
      }
    }
    if (mismatched.length > 0) {
      console.error("[cf-sys-gen] Generated output is out of date:");
      for (const file of mismatched) {
        console.error(`  - ${file}`);
      }
      process.exit(1);
    }
    console.log(`[cf-sys-gen] Check passed (${outputs.length} files up to date; ${summary}).`);
    return;
  }

  for (const out of outputs) {
    fs.mkdirSync(path.dirname(out.absPath), { recursive: true });
    fs.writeFileSync(out.absPath, out.content, "utf8");
  }

  console.log(
    `[cf-sys-gen] ${summary} -> packages/cf_sys/ + runtime-js/cf-sys-bridge.generated.mjs`,
  );
}

main();
