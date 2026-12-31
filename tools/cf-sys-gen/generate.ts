#!/usr/bin/env node
/**
 * `.d.ts` -> MoonFlare `cf_sys` binding generator CLI.
 *
 * Usage:
 *   node tools/cf-sys-gen/generate.ts                  # regenerate all generated .mbt artifacts
 *   node tools/cf-sys-gen/generate.ts --check          # verify disk matches in-memory output
 *   node tools/cf-sys-gen/generate.ts --dump-ir        # print extracted IR JSON to stdout
 *   node tools/cf-sys-gen/generate.ts --dump-ir=<path> # write extracted IR JSON to <path>
 */

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { emitJsBindings, emitMoonflareCfReexport, emitSharedTypes } from "./emit-mbt.ts";
import { extractIr } from "./extract.ts";
import type { Manifest } from "./types.ts";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, "../..");
const MANIFEST_PATH = path.join(__dirname, "manifest.json");

function generateAll(manifest: Manifest) {
  const ir = extractIr(manifest, ROOT);
  const out = (relPath: string, content: string) => ({ relPath, absPath: path.join(ROOT, relPath), content });
  const outputs = [
    out("packages/cf_sys/types.generated.mbt", emitSharedTypes(ir)),
    out("packages/cf_sys/bindings.generated.mbt", emitJsBindings(ir)),
    out("packages/moonflare/cf/cf.generated.mbt", emitMoonflareCfReexport(ir)),
  ];
  const methodCount = ir.interfaces.reduce((sum, i) => sum + i.methods.length + i.properties.length, 0);
  const summary = `Extracted ${ir.interfaces.length} interfaces (${methodCount} methods/getters), ${ir.enums.length} enum(s), ${ir.dataStructs.length} data structs, ${ir.optionStructs.length} option structs, ${ir.singletons.length} singleton(s)`;
  return { ir, outputs, summary };
}

const args = process.argv.slice(2);
let checkMode = false;
let dumpIr = false;
let dumpIrPath: string | null = null;
const unknownArgs: string[] = [];

for (const arg of args) {
  if (arg === "--check") {
    checkMode = true;
  } else if (arg === "--dump-ir") {
    dumpIr = true;
  } else if (arg.startsWith("--dump-ir=")) {
    dumpIr = true;
    const target = arg.slice("--dump-ir=".length);
    if (!target) {
      console.error("[cf-sys-gen] --dump-ir=<path> requires a non-empty file path");
      process.exit(1);
    }
    dumpIrPath = target;
  } else {
    unknownArgs.push(arg);
  }
}

if (unknownArgs.length > 0) {
  console.error(`[cf-sys-gen] Unknown argument(s): ${unknownArgs.join(" ")}`);
  process.exit(1);
}
if (checkMode && dumpIr) {
  console.error("[cf-sys-gen] Cannot combine --check with --dump-ir");
  process.exit(1);
}

const manifest = JSON.parse(fs.readFileSync(MANIFEST_PATH, "utf8")) as Manifest;
const { ir, outputs, summary } = generateAll(manifest);

if (dumpIr) {
  const irJson = `${JSON.stringify(ir, null, 2)}\n`;
  if (dumpIrPath !== null) {
    const absPath = path.resolve(dumpIrPath);
    fs.mkdirSync(path.dirname(absPath), { recursive: true });
    fs.writeFileSync(absPath, irJson, "utf8");
    console.log(`[cf-sys-gen] Wrote IR (${summary}) -> ${absPath}`);
  } else {
    process.stdout.on("error", (err: NodeJS.ErrnoException) => {
      if (err.code === "EPIPE") process.exit(0);
      throw err;
    });
    process.stdout.write(irJson);
  }
} else if (checkMode) {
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
  console.log(`[cf-sys-gen] ${summary} -> packages/cf_sys/ + packages/moonflare/cf/`);
}
