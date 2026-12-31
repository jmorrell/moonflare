#!/usr/bin/env node
/**
 * `.d.ts` -> MoonFlare `cf_sys` binding generator CLI.
 *
 * Usage:
 *   node tools/cf-sys-gen/generate.ts           # regenerate all artifacts
 *   node tools/cf-sys-gen/generate.ts --check   # verify disk matches in-memory output
 */

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { emitJsBridge } from "./emit-bridge.ts";
import { emitJsFfi, emitMoonflareCfReexport, emitSharedBindings, emitSharedTypes, emitWasmGcFfi } from "./emit-mbt.ts";
import { extractIr } from "./extract.ts";
import type { Manifest } from "./types.ts";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, "../..");
const MANIFEST_PATH = path.join(__dirname, "manifest.json");

function generateAll(manifest: Manifest) {
  const ir = extractIr(manifest, ROOT);
  const out = (relPath: string, content: string) => ({ relPath, absPath: path.join(ROOT, relPath), content });
  const outputs = [
    out("tools/cf-sys-gen/ir.json", `${JSON.stringify(ir, null, 2)}\n`),
    out("packages/cf_sys/types.generated.mbt", emitSharedTypes(ir)),
    out("packages/cf_sys/bindings.generated.mbt", emitSharedBindings(ir)),
    out("packages/cf_sys/ffi_js.generated.mbt", emitJsFfi(ir)),
    out("packages/cf_sys/ffi_wasm_gc.generated.mbt", emitWasmGcFfi(ir)),
    out("packages/moonflare/cf/cf.generated.mbt", emitMoonflareCfReexport(ir)),
    out("runtime-js/cf-sys-bridge.generated.mjs", emitJsBridge(ir)),
  ];
  const methodCount = ir.interfaces.reduce((sum, i) => sum + i.methods.length + i.properties.length, 0);
  const summary = `Extracted ${ir.interfaces.length} interfaces (${methodCount} methods/getters), ${ir.enums.length} enum(s), ${ir.dataStructs.length} data structs, ${ir.optionStructs.length} option structs, ${ir.singletons.length} singleton(s)`;
  return { outputs, summary };
}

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
  const mismatched = outputs
    .filter((o) => !fs.existsSync(o.absPath) || fs.readFileSync(o.absPath, "utf8") !== o.content)
    .map((o) => `${o.relPath}${fs.existsSync(o.absPath) ? "" : " (missing)"}`);
  if (mismatched.length > 0) {
    console.error("[cf-sys-gen] Generated output is out of date:");
    for (const file of mismatched) console.error(`  - ${file}`);
    process.exit(1);
  }
  console.log(`[cf-sys-gen] Check passed (${outputs.length} files up to date; ${summary}).`);
} else {
  for (const o of outputs) {
    fs.mkdirSync(path.dirname(o.absPath), { recursive: true });
    fs.writeFileSync(o.absPath, o.content, "utf8");
  }
  console.log(`[cf-sys-gen] ${summary} -> packages/cf_sys/ + runtime-js/cf-sys-bridge.generated.mjs`);
}
