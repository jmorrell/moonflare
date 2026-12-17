/**
 * MoonBit code rendering for trait-based Durable Objects and WorkerEntrypoints.
 *
 * Emits the helper functions + `mf_init` registrations that the generated
 * zero-boilerplate wrapper (`vite-plugin/shared.mjs`) splices into `entry.mbt`.
 *
 * Responsibilities:
 *  - single-flight per-`do_id` instance cache (`block_concurrency_while`)
 *  - generic `@json.from_json` / `ToJson::to_json` RPC marshaling for ANY type
 *    implementing `FromJson` / `ToJson` (not just hardcoded primitives)
 *  - WebSocket Hibernation wiring (`web_socket_message`/`close`/`error`)
 *  - `cloudflare.config.{ts,mts,js,mjs}` export cross-validation
 */

import fs from "node:fs";
import path from "node:path";

function stripComments(source) {
  return source
    .replace(/\/\/[^\n]*/g, "")
    .replace(/\/\*[\s\S]*?\*\//g, "");
}

function splitTopLevelCommas(text) {
  const parts = [];
  let depth = 0;
  let start = 0;
  for (let i = 0; i < text.length; i++) {
    const ch = text[i];
    if (ch === "(" || ch === "[" || ch === "{") depth++;
    else if (ch === ")" || ch === "]" || ch === "}") depth--;
    else if (ch === "," && depth === 0) {
      const seg = text.slice(start, i).trim();
      if (seg) parts.push(seg);
      start = i + 1;
    }
  }
  const tail = text.slice(start).trim();
  if (tail) parts.push(tail);
  return parts;
}

const CORE_TYPES = new Set([
  "String",
  "StringView",
  "Int",
  "Int32",
  "Int64",
  "UInt",
  "UInt32",
  "UInt64",
  "Double",
  "Float",
  "Bool",
  "Unit",
  "Bytes",
  "BytesView",
  "Char",
  "Byte",
  "Json",
  "Array",
  "Map",
  "FixedArray",
  "ReadOnlyArray",
  "Iter",
  "Option",
  "Result",
  "Ref",
  "Self",
  "JsonDecodeError",
]);

/**
 * Qualify a MoonBit type expression for the generated wrapper scope.
 *
 * Core types (`String`, `Int32`, `Json`, …) and already-qualified types
 * (`@json.Json`, `@runtime.Env`, …) are left untouched; custom type names are
 * qualified as `@<userAlias>.<Name>` (assumes the worker package re-exports
 * them under the same name via `pub using @pkg { type Name }`).
 *
 * @param {string} type
 * @param {string|null} userAlias When null/empty, custom types stay unqualified.
 */
export function qualifyType(type, userAlias) {
  const t = String(type || "").trim();
  if (!t) return t;
  if (t.endsWith("?")) {
    return `${qualifyType(t.slice(0, -1).trim(), userAlias)}?`;
  }
  if (t.startsWith("(")) {
    const close = t.lastIndexOf(")");
    const inner = t.slice(1, close).trim();
    if (!inner) return t;
    const parts = splitTopLevelCommas(inner);
    return `(${parts.map((p) => qualifyType(p, userAlias)).join(", ")})`;
  }
  const genMatch = t.match(/^([A-Za-z_][A-Za-z0-9_]*)\s*\[(.*)\]$/);
  if (genMatch) {
    const head = genMatch[1];
    const args = splitTopLevelCommas(genMatch[2]);
    return `${head}[${args.map((a) => qualifyType(a, userAlias)).join(", ")}]`;
  }
  if (t.startsWith("@")) return t;
  if (CORE_TYPES.has(t)) return t;
  return userAlias ? `@${userAlias}.${t}` : t;
}

function argAtExpr(index) {
  return `(if ${index} < args.length() { args[${index}] } else { fail("Missing RPC argument ${index}") })`;
}

/**
 * Decode a JSON `Json` value into a MoonBit typed value (RPC argument decoding
 * and typed-stub return decoding share this).
 */
export function decodeArgExpr(type, jsonExpr, userAlias) {
  const t = String(type || "").trim();
  if (t === "Unit") return "()";
  if (t === "Json" || t === "@json.Json") return jsonExpr;
  if (t.endsWith("?")) {
    const inner = t.slice(0, -1).trim();
    return `(match ${jsonExpr} { Null => None; _ => Some(${decodeArgExpr(inner, jsonExpr, userAlias)}) })`;
  }
  if (t === "Int" || t === "Int32") {
    return `(match ${jsonExpr} { Number(n, ..) => n.to_int(); _ => fail("RPC argument must be an Int") })`;
  }
  return `(@json.from_json(${jsonExpr}) : ${qualifyType(t, userAlias)})`;
}

/**
 * Encode a MoonBit typed value into a JSON `Json` value (RPC return encoding
 * and typed-stub argument encoding share this).
 */
export function encodeReturnExpr(type, valueExpr, userAlias) {
  const t = String(type || "").trim();
  if (t === "Unit") return `{ let _ = ${valueExpr}; Json::null() }`;
  if (t === "Json" || t === "@json.Json") return valueExpr;
  if (t.endsWith("?")) {
    const inner = t.slice(0, -1).trim();
    return `(match ${valueExpr} { Some(v) => ${encodeReturnExpr(inner, "v", userAlias)}; None => Json::null() })`;
  }
  return `ToJson::to_json(${valueExpr})`;
}

function renderRpcArms(methods, userAlias) {
  const arms = [];
  for (const method of methods) {
    const rpcParams = method.params.slice(1);
    const argBindings = rpcParams.map((p, idx) => {
      const expr = decodeArgExpr(p.type, argAtExpr(idx), userAlias);
      return `        let arg_${idx} = ${expr}`;
    });
    const callArgs = rpcParams.map((_, idx) => `arg_${idx}`).join(", ");
    const callExpr = `inst.${method.name}(${callArgs})`;
    const encoded = encodeReturnExpr(method.returnType, "res", userAlias);
    arms.push(
      `      ${JSON.stringify(method.name)} => {\n${
        argBindings.length > 0 ? `${argBindings.join("\n")}\n` : ""
      }        let res = ${callExpr}\n        ${encoded}\n      }`,
    );
  }
  return arms;
}

/**
 * Emit MoonBit helper functions + `mf_init` registrations for discovered
 * trait-based Durable Objects.
 */
export function renderDurableObjectMoonbitCode({ durableObjects, userAlias }) {
  const helperBlocks = [];
  const initLines = [];

  for (const spec of durableObjects) {
    const cls = spec.name;
    const mapName = `mf_do_${cls}_instances`;
    const getterName = `mf_do_${cls}_get`;

    helperBlocks.push(`///|
let ${mapName} : Map[String, @${userAlias}.${cls}] = Map([])

///|
async fn ${getterName}(
  ctx : @bindings.DurableObjectContext,
  env : @runtime.Env,
) -> @${userAlias}.${cls} raise Error {
  match ${mapName}.get(ctx.do_id) {
    Some(inst) => inst
    None => {
      ctx.block_concurrency_while(async fn() {
        match ${mapName}.get(ctx.do_id) {
          Some(inst) => inst
          None => {
            let inst : @${userAlias}.${cls} = @bindings.DurableObject::init(ctx, env)
            ${mapName}.set(ctx.do_id, inst)
            inst
          }
        }
      })
    }
  }
}`);

    if (spec.hasFetch) {
      initLines.push(`  @bindings.on_durable_object_fetch_with_env(${JSON.stringify(cls)}, async fn(ctx, env, req) {
    let inst = ${getterName}(ctx, env)
    @bindings.DurableObject::fetch(inst, req)
  })`);
    }

    if (spec.hasAlarm) {
      initLines.push(`  @bindings.on_durable_object_alarm_with_env(${JSON.stringify(cls)}, async fn(ctx, env) {
    let inst = ${getterName}(ctx, env)
    @bindings.DurableObject::alarm(inst)
  })`);
    }

    if (spec.hasWsMessage) {
      initLines.push(`  @bindings.on_durable_object_ws_message(${JSON.stringify(cls)}, async fn(ctx, env, ws, message) {
    let inst = ${getterName}(ctx, env)
    @bindings.DurableObject::web_socket_message(inst, ws, message)
  })`);
    }

    if (spec.hasWsClose) {
      initLines.push(`  @bindings.on_durable_object_ws_close(${JSON.stringify(cls)}, async fn(ctx, env, ws, code, reason, was_clean) {
    let inst = ${getterName}(ctx, env)
    @bindings.DurableObject::web_socket_close(inst, ws, code, reason, was_clean)
  })`);
    }

    if (spec.hasWsError) {
      initLines.push(`  @bindings.on_durable_object_ws_error(${JSON.stringify(cls)}, async fn(ctx, env, ws, error) {
    let inst = ${getterName}(ctx, env)
    @bindings.DurableObject::web_socket_error(inst, ws, error)
  })`);
    }

    if (spec.rpcMethods.length > 0) {
      const arms = renderRpcArms(spec.rpcMethods, userAlias);
      initLines.push(`  @bindings.on_durable_object_rpc(${JSON.stringify(cls)}, async fn(ctx, env, method_name, args) {
    let _ = args
    let inst = ${getterName}(ctx, env)
    match method_name {
${arms.join("\n")}
      _ => fail("Unknown Durable Object RPC method: ${cls}.\\{method_name}")
    }
  })`);
    }
  }

  return { helperBlocks, initLines };
}

/**
 * Emit MoonBit helper functions + `mf_init` registrations for discovered
 * trait-based WorkerEntrypoints.
 */
export function renderServiceEntrypointMoonbitCode({
  serviceEntrypoints,
  userAlias,
}) {
  const helperBlocks = [];
  const initLines = [];

  for (const spec of serviceEntrypoints) {
    const cls = spec.name;
    const instName = `mf_svc_${cls}_inst`;
    const getterName = `mf_svc_${cls}_get`;

    helperBlocks.push(`///|
let ${instName} : Ref[Option[@${userAlias}.${cls}]] = { val: None }

///|
fn ${getterName}(
  ctx : @runtime.ExecutionContext,
  env : @runtime.Env,
) -> @${userAlias}.${cls} {
  match ${instName}.val {
    Some(inst) => inst
    None => {
      let inst : @${userAlias}.${cls} = @bindings.WorkerEntrypoint::init(ctx, env)
      ${instName}.val = Some(inst)
      inst
    }
  }
}`);

    if (spec.rpcMethods.length > 0) {
      const arms = renderRpcArms(spec.rpcMethods, userAlias);
      initLines.push(`  @bindings.on_service_rpc(${JSON.stringify(cls)}, async fn(ctx, env, method_name, args) {
    let _ = args
    let inst = ${getterName}(ctx, env)
    match method_name {
${arms.join("\n")}
      _ => fail("Unknown WorkerEntrypoint RPC method: ${cls}.\\{method_name}")
    }
  })`);
    }
  }

  return { helperBlocks, initLines };
}

/**
 * Cross-check Durable Object / WorkerEntrypoint exports declared in
 * `cloudflare.config.{ts,mts,js,mjs}` against the structs actually exported by
 * the MoonBit worker package.
 */
export function validateCloudflareDurableObjectExports({
  pkgDir,
  allDoNames,
  serviceEntrypointNames = [],
}) {
  const candidates = [
    "cloudflare.config.ts",
    "cloudflare.config.mts",
    "cloudflare.config.js",
    "cloudflare.config.mjs",
  ];
  let cfgPath = null;
  for (const file of candidates) {
    const p = path.join(pkgDir, file);
    if (fs.existsSync(p)) {
      cfgPath = p;
      break;
    }
  }
  if (!cfgPath) return;

  const text = stripComments(fs.readFileSync(cfgPath, "utf8"));
  const exported = new Set(allDoNames);

  const doDeclared = new Set();
  const doRe = /\b([A-Za-z_$][A-Za-z0-9_$]*)\s*:\s*exports\.durableObject\s*\(/g;
  let m;
  while ((m = doRe.exec(text)) !== null) doDeclared.add(m[1]);
  for (const name of doDeclared) {
    if (!exported.has(name)) {
      throw new Error(
        `[moonflare/vite] ${path.basename(cfgPath)} declares Durable Object export "${name}", ` +
          `but no struct implementing @bindings.DurableObject was found in "${pkgDir}". ` +
          `Add \`pub impl @bindings.DurableObject for ${name} with init(ctx, env)\` and export it from your worker package (or re-export via \`pub using @pkg { type ${name} }\`).`,
      );
    }
  }

  const svcExported = new Set(serviceEntrypointNames);
  const svcDeclared = new Set();
  const svcRe =
    /\b([A-Za-z_$][A-Za-z0-9_$]*)\s*:\s*exports\.entrypoint\s*\(/g;
  while ((m = svcRe.exec(text)) !== null) svcDeclared.add(m[1]);
  for (const name of svcDeclared) {
    if (!svcExported.has(name)) {
      throw new Error(
        `[moonflare/vite] ${path.basename(cfgPath)} declares WorkerEntrypoint export "${name}", ` +
          `but no struct implementing @bindings.WorkerEntrypoint was found in "${pkgDir}". ` +
          `Add \`pub impl @bindings.WorkerEntrypoint for ${name} with init(ctx, env)\` and export it from your worker package.`,
      );
    }
  }
}
