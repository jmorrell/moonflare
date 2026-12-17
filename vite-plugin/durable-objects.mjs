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
 *  - checked integer decoding (rejects fractional `Int`/`Int32`)
 *  - WebSocket Hibernation wiring (all three hooks when any is present)
 *  - per-invocation `WorkerEntrypoint` lifecycle (no global singleton)
 *  - `cloudflare.config.{ts,mts,js,mjs}` env/exports cross-validation
 */

import fs from "node:fs";
import path from "node:path";
import {
  MOONBIT_PRIMITIVES,
  extractCallArgs,
  findBlockAfterKey,
  splitTopLevelCommas,
  stripJsComments,
} from "./shared.mjs";

/**
 * Qualify a MoonBit type expression for a generated package's scope.
 *
 * @param {string} type The type string to qualify.
 * @param {object} [opts]
 * @param {string} [opts.ownerAlias] Alias of the package that DEFINES the type
 *   (custom bare names qualify as `@<ownerAlias>.<Name>`).
 * @param {string} [opts.userAlias] Fallback alias when `ownerAlias` is unset.
 * @param {Set<string>} [opts.primitives] Built-in type names to leave bare.
 */
export function qualifyType(type, opts = {}) {
  const o = typeof opts === "string" ? { userAlias: opts } : opts || {};
  const t = String(type || "").trim();
  if (!t) return t;
  const primitives = o.primitives || MOONBIT_PRIMITIVES;
  const ownerAlias = o.ownerAlias || o.userAlias || null;

  if (t.endsWith("?")) {
    return `${qualifyType(t.slice(0, -1).trim(), o)}?`;
  }

  // Function types (`async () -> T`) are not valid RPC wire types; leave intact.
  if (/^(?:async\s+)?\(/.test(t) && /->/.test(t)) return t;

  // Tuple.
  if (t.startsWith("(")) {
    let depth = 1;
    let closeIdx = -1;
    for (let i = 1; i < t.length; i++) {
      if (t[i] === "(") depth++;
      else if (t[i] === ")") {
        depth--;
        if (depth === 0) {
          closeIdx = i;
          break;
        }
      }
    }
    if (closeIdx === t.length - 1) {
      const inner = t.slice(1, closeIdx).trim();
      if (!inner) return t;
      const parts = splitTopLevelCommas(inner);
      return `(${parts.map((p) => qualifyType(p, o)).join(", ")})`;
    }
    return t;
  }

  // Generic `Head[Args...]`.
  const genMatch = t.match(
    /^([A-Za-z_][A-Za-z0-9_.]*|@[A-Za-z_][A-Za-z0-9_.]*)\s*\[([\s\S]*)\]$/,
  );
  if (genMatch) {
    const head = genMatch[1];
    const args = splitTopLevelCommas(genMatch[2]);
    const qualifiedHead = head.startsWith("@")
      ? head
      : primitives.has(head)
        ? head
        : ownerAlias
          ? `@${ownerAlias}.${head}`
          : head;
    return `${qualifiedHead}[${args.map((a) => qualifyType(a, o)).join(", ")}]`;
  }

  if (t.startsWith("@")) return t;
  if (primitives.has(t)) return t;
  return ownerAlias ? `@${ownerAlias}.${t}` : t;
}

function normOpts(opts) {
  if (!opts) return {};
  if (typeof opts === "string") return { userAlias: opts };
  return opts;
}

function argAtExpr(index, optional) {
  if (optional) {
    return `(if ${index} < args.length() { args[${index}] } else { Json::null() })`;
  }
  return `(if ${index} < args.length() { args[${index}] } else { fail("Missing RPC argument ${index}") })`;
}

/**
 * Decode a JSON `Json` value into a MoonBit typed value (RPC argument decoding
 * and typed-stub return decoding share this).
 */
export function decodeArgExpr(type, jsonExpr, opts) {
  const o = normOpts(opts);
  const t = String(type || "").trim();
  if (t === "Unit") return "()";
  if (t === "Json" || t === "@json.Json") return jsonExpr;
  if (t.endsWith("?")) {
    const inner = t.slice(0, -1).trim();
    return `(match ${jsonExpr} { Null => None; _ => Some(${decodeArgExpr(inner, jsonExpr, o)}) })`;
  }
  if (t === "Int" || t === "Int32") {
    // Checked: reject fractional numbers instead of silently truncating.
    return `(match ${jsonExpr} { Number(n, ..) => if n.to_int().to_double() == n { n.to_int() } else { fail("RPC argument must be an integer") }; _ => fail("RPC argument must be an integer") })`;
  }
  return `(@json.from_json(${jsonExpr}) : ${qualifyType(t, o)})`;
}

/**
 * Encode a MoonBit typed value into a JSON `Json` value (RPC return encoding
 * and typed-stub argument encoding share this).
 */
export function encodeReturnExpr(type, valueExpr, opts) {
  const o = normOpts(opts);
  const t = String(type || "").trim();
  if (t === "Unit") return `{ let _ = ${valueExpr}; Json::null() }`;
  if (t === "Json" || t === "@json.Json") return valueExpr;
  if (t.endsWith("?")) {
    const inner = t.slice(0, -1).trim();
    return `(match ${valueExpr} { Some(v) => ${encodeReturnExpr(inner, "v", o)}; None => Json::null() })`;
  }
  return `ToJson::to_json(${valueExpr})`;
}

function renderRpcArms(methods, userAlias, typeOpts) {
  const arms = [];
  for (const method of methods) {
    const rpcParams = method.params.slice(1);
    // Reject labelled arguments: they have no positional JSON wire mapping.
    for (const p of rpcParams) {
      if (p.label) {
        throw new Error(
          `[moonflare/vite] RPC method "${method.name}" has a labelled parameter ` +
            `"${p.name}~" which cannot be marshalled over Workers RPC. ` +
            `Use a positional parameter instead.`,
        );
      }
    }
    const argBindings = rpcParams.map((p, idx) => {
      const optional = Boolean(p.optional) || String(p.type || "").endsWith("?");
      const expr = decodeArgExpr(p.type, argAtExpr(idx, optional), typeOpts);
      return `        let arg_${idx} = ${expr}`;
    });
    const callArgs = rpcParams.map((_, idx) => `arg_${idx}`).join(", ");
    const callExpr = `inst.${method.name}(${callArgs})`;
    const encoded = encodeReturnExpr(method.returnType, "res", typeOpts);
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
export function renderDurableObjectMoonbitCode({
  durableObjects,
  userAlias,
  importedAliases = {},
}) {
  const helperBlocks = [];
  const initLines = [];

  for (const spec of durableObjects) {
    const cls = spec.name;
    const hasAnyHook =
      spec.hasFetch ||
      spec.hasAlarm ||
      spec.hasWebSocket ||
      (spec.rpcMethods && spec.rpcMethods.length > 0);
    if (!hasAnyHook) continue;

    const typeOpts = {
      ownerAlias: spec.pkgAlias || userAlias,
      userAlias,
      importedAliases,
    };

    const mapName = `mf_do_${cls}_instances`;
    const getterName = `mf_do_${cls}_get`;
    const initEnv = spec.initUsesAppEnv
      ? `@${userAlias}.AppEnv::from(env)`
      : "env";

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
            let inst : @${userAlias}.${cls} = @bindings.DurableObject::init(ctx, ${initEnv})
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

    if (spec.hasWebSocket) {
      // `@bindings.DurableObject` provides default no-op trait impls for the
      // omitted hooks, so register ALL THREE to avoid unregistered-handler
      // errors when only a subset is overridden.
      initLines.push(`  @bindings.on_durable_object_ws_message(${JSON.stringify(cls)}, async fn(ctx, env, ws, message) {
    let inst = ${getterName}(ctx, env)
    @bindings.DurableObject::web_socket_message(inst, ws, message)
  })`);
      initLines.push(`  @bindings.on_durable_object_ws_close(${JSON.stringify(cls)}, async fn(ctx, env, ws, code, reason, was_clean) {
    let inst = ${getterName}(ctx, env)
    @bindings.DurableObject::web_socket_close(inst, ws, code, reason, was_clean)
  })`);
      initLines.push(`  @bindings.on_durable_object_ws_error(${JSON.stringify(cls)}, async fn(ctx, env, ws, error) {
    let inst = ${getterName}(ctx, env)
    @bindings.DurableObject::web_socket_error(inst, ws, error)
  })`);
    }

    if (spec.rpcMethods.length > 0) {
      const arms = renderRpcArms(spec.rpcMethods, userAlias, typeOpts);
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
 *
 * `WorkerEntrypoint` uses a per-invocation lifecycle: `init(ctx, env)` is called
 * for every RPC so each request gets its own fresh `ExecutionContext`.
 */
export function renderServiceEntrypointMoonbitCode({
  serviceEntrypoints,
  userAlias,
  importedAliases = {},
}) {
  const helperBlocks = [];
  const initLines = [];

  for (const spec of serviceEntrypoints) {
    const cls = spec.name;
    if (!spec.rpcMethods || spec.rpcMethods.length === 0) continue;

    const typeOpts = {
      ownerAlias: spec.pkgAlias || userAlias,
      userAlias,
      importedAliases,
    };

    const arms = renderRpcArms(spec.rpcMethods, userAlias, typeOpts);
    const initEnv = spec.initUsesAppEnv
      ? `@${userAlias}.AppEnv::from(env)`
      : "env";
    initLines.push(`  @bindings.on_service_rpc(${JSON.stringify(cls)}, async fn(ctx, env, method_name, args) {
    let _ = args
    let inst : @${userAlias}.${cls} = @bindings.WorkerEntrypoint::init(ctx, ${initEnv})
    match method_name {
${arms.join("\n")}
      _ => fail("Unknown WorkerEntrypoint RPC method: ${cls}.\\{method_name}")
    }
  })`);
  }

  return { helperBlocks, initLines };
}

// ---------------------------------------------------------------------------
// cloudflare.config.{ts,mts,js,mjs} parsing + cross-validation
// ---------------------------------------------------------------------------

function normalizeBindingKind(kind) {
  switch (kind) {
    case "worker":
    case "service":
      return "service";
    case "analyticsEngineDataset":
    case "analyticsEngine":
      return "analyticsEngine";
    default:
      return kind;
  }
}

function extractStringArg(args, key) {
  const m = String(args || "").match(
    new RegExp(`\\b${key}\\s*:\\s*["']([^"']+)["']`),
  );
  return m ? m[1] : null;
}

/** Parse `env: { KEY: bindings.<kind>(...) }` entries (multi-line safe). */
export function parseEnvBindings(cfgText) {
  const clean = stripJsComments(cfgText);
  const envBody = findBlockAfterKey(clean, "env");
  if (envBody === null) return [];
  const entries = [];
  const re = /([A-Za-z_$][A-Za-z0-9_$]*)\s*:\s*bindings\.([A-Za-z_$][A-Za-z0-9_$]*)\s*\(/g;
  let m;
  while ((m = re.exec(envBody)) !== null) {
    const args = extractCallArgs(envBody, m.index + m[0].length - 1);
    entries.push({
      key: m[1],
      kind: normalizeBindingKind(m[2]),
      args: args.trim(),
    });
  }
  return entries;
}

/** Is a `exports.durableObject({...})` entry a historical migration entry? */
function isMigrationEntry(args) {
  const a = String(args || "");
  return (
    /\bdeleted\s*:\s*true\b/.test(a) ||
    /\brenamedFrom\b/.test(a) ||
    /\brenamedTo\b/.test(a) ||
    /\btransferredTo\b/.test(a) ||
    /\btransferFrom\b/.test(a) ||
    /\bstate\s*:\s*"(deleted|renamed|transferred|expecting-transfer)"/.test(a)
  );
}

/**
 * Parse `exports: { Name: exports.<kind>(...) }` entries (quoted keys and
 * multi-line arguments supported; migration entries skipped).
 */
export function parseConfigExports(cfgText) {
  const clean = stripJsComments(cfgText);
  const exportsBody = findBlockAfterKey(clean, "exports");
  if (exportsBody === null) return [];

  const result = [];
  const re =
    /([A-Za-z_$][A-Za-z0-9_$]*|"([^"]+)"|'([^']+)')\s*:\s*exports\.([A-Za-z_$][A-Za-z0-9_$]*)\s*\(/g;
  let m;
  while ((m = re.exec(exportsBody)) !== null) {
    const key = m[1].startsWith('"') || m[1].startsWith("'") ? (m[2] || m[3]) : m[1];
    const kind = m[4];
    const args = extractCallArgs(exportsBody, m.index + m[0].length - 1);
    result.push({ key, kind, args: args.trim() });
  }
  return result;
}

/**
 * Cross-check Durable Object / WorkerEntrypoint exports declared in
 * `cloudflare.config.{ts,mts,js,mjs}` against the structs actually exported by
 * the MoonBit worker package. Only live (non-migration) exports are validated.
 */
export function validateCloudflareConfigExports({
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

  const text = fs.readFileSync(cfgPath, "utf8");
  const exportedDo = new Set(allDoNames);
  const exportedSvc = new Set(serviceEntrypointNames);

  for (const entry of parseConfigExports(text)) {
    if (entry.key === "default") continue;
    if (entry.kind === "durableObject") {
      if (isMigrationEntry(entry.args)) continue;
      if (!exportedDo.has(entry.key)) {
        throw new Error(
          `[moonflare/vite] ${path.basename(cfgPath)} declares Durable Object export "${entry.key}", ` +
            `but no struct implementing @bindings.DurableObject was found in "${pkgDir}". ` +
            `Add \`pub impl @bindings.DurableObject for ${entry.key} with init(ctx, env)\` and export it from your worker package (or re-export via \`pub using @pkg { type ${entry.key} }\`).`,
        );
      }
    } else if (entry.kind === "worker" || entry.kind === "entrypoint") {
      if (!exportedSvc.has(entry.key)) {
        throw new Error(
          `[moonflare/vite] ${path.basename(cfgPath)} declares WorkerEntrypoint export "${entry.key}", ` +
            `but no struct implementing @bindings.WorkerEntrypoint was found in "${pkgDir}". ` +
            `Add \`pub impl @bindings.WorkerEntrypoint for ${entry.key} with init(ctx, env)\` and export it from your worker package.`,
        );
      }
    }
  }
}

/**
 * Backward-compatible alias: validate Durable Object (and WorkerEntrypoint)
 * exports declared in `cloudflare.config.*` against discovered classes.
 */
export function validateCloudflareDurableObjectExports({
  pkgDir,
  allDoNames,
  serviceEntrypointNames = [],
}) {
  return validateCloudflareConfigExports({
    pkgDir,
    allDoNames,
    serviceEntrypointNames,
  });
}
