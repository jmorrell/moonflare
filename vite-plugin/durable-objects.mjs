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

import path from "node:path";
import { loadCloudflareWorkerConfig } from "./config-loader.mjs";
import {
  MOONBIT_PRIMITIVES,
  collectNonJsonAliases,
  findCloudflareConfig,
  selectSharedJsonAlias,
  splitTopLevelCommas,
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
    /^([A-Za-z_][A-Za-z0-9_.]*|@[A-Za-z_][A-Za-z0-9_]*\s*\.\s*[A-Za-z_][A-Za-z0-9_.]*)\s*\[([\s\S]*)\]$/,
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

  if (isJsonType(t, o.importedAliases)) return "Json";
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

function isJsonType(type, importedAliases = null) {
  const s = String(type || "").trim();
  if (s === "Json") return true;
  const m = s.match(/^@([A-Za-z_][A-Za-z0-9_]*)\s*\.\s*Json$/);
  if (!m) return false;
  const alias = m[1];
  if (alias === "json") {
    if (
      importedAliases &&
      Object.prototype.hasOwnProperty.call(importedAliases, "json") &&
      importedAliases.json !== "moonbitlang/core/json"
    ) {
      return false;
    }
    return true;
  }
  return Boolean(importedAliases && importedAliases[alias] === "moonbitlang/core/json");
}

function jsonDecodePrefix(o) {
  if (o.preferredJsonAlias) return `@${o.preferredJsonAlias}`;
  const importedAliases = o.importedAliases;
  const rootAliases = o.rootAliases;
  const nonJsonAliases = o.nonJsonAliases;
  const compatible = (alias) => {
    if (nonJsonAliases && nonJsonAliases.has(alias)) return false;
    if (
      rootAliases &&
      Object.prototype.hasOwnProperty.call(rootAliases, alias) &&
      rootAliases[alias] !== "moonbitlang/core/json"
    ) {
      return false;
    }
    return true;
  };
  if (importedAliases) {
    if (importedAliases.json === "moonbitlang/core/json" && compatible("json")) {
      return "@json";
    }
    for (const [alias, pkgPath] of Object.entries(importedAliases)) {
      if (pkgPath === "moonbitlang/core/json" && compatible(alias)) {
        return `@${alias}`;
      }
    }
  }
  return "@json";
}

/**
 * Decode a JSON `Json` value into a MoonBit typed value (RPC argument decoding
 * and typed-stub return decoding share this).
 */
export function decodeArgExpr(type, jsonExpr, opts) {
  const o = normOpts(opts);
  const t = String(type || "").trim();
  if (t === "Unit") return "()";
  if (isJsonType(t, o.importedAliases)) return jsonExpr;
  if (t.endsWith("?")) {
    const inner = t.slice(0, -1).trim();
    return `(match ${jsonExpr} { Null => None; _ => Some(${decodeArgExpr(inner, jsonExpr, o)}) })`;
  }
  if (t === "Int" || t === "Int32") {
    // Checked: reject fractional numbers instead of silently truncating.
    return `(match ${jsonExpr} { Number(n, ..) => if n.to_int().to_double() == n { n.to_int() } else { fail("RPC argument must be an integer") }; _ => fail("RPC argument must be an integer") })`;
  }
  const jp = jsonDecodePrefix(o);
  return `(${jp}.from_json(${jsonExpr}) : ${qualifyType(t, o)})`;
}

/**
 * Encode a MoonBit typed value into a JSON `Json` value (RPC return encoding
 * and typed-stub argument encoding share this).
 */
export function encodeReturnExpr(type, valueExpr, opts) {
  const o = normOpts(opts);
  const t = String(type || "").trim();
  if (t === "Unit") return `{ let _ = ${valueExpr}; Json::null() }`;
  if (isJsonType(t, o.importedAliases)) return valueExpr;
  if (t.endsWith("?")) {
    const inner = t.slice(0, -1).trim();
    return `(match ${valueExpr} { Some(v) => ${encodeReturnExpr(inner, "v", o)}; None => Json::null() })`;
  }
  return `ToJson::to_json(${valueExpr})`;
}

function isNullableRpcType(type, importedAliases = null) {
  const s = String(type || "").trim();
  return (
    s === "Unit" ||
    isJsonType(s, importedAliases) ||
    s.endsWith("?") ||
    /^Option\s*\[/.test(s)
  );
}

/**
 * Validate RPC method parameters (excluding receiver): reject required labelled
 * (`foo~`), defaulted (`foo~ : T = ...`), and optional-labelled nullable
 * (`foo? : Unit`, `foo? : Json`, `foo? : Int32?`, `foo? : Option[T]`) parameters.
 */
export function validateRpcMethodParams(method, importedAliases = null) {
  const rpcParams = method.params.slice(1);
  for (const p of rpcParams) {
    if ((p.label && !p.optional) || p.hasDefault) {
      const kind = p.hasDefault ? "defaulted" : "required labelled";
      throw new Error(
        `[moonflare/vite] RPC method "${method.name}" has a ${kind} parameter ` +
          `"${p.name}${p.hasDefault ? "~ : T = ..." : "~"}" which cannot be marshalled ` +
          `over Workers RPC. Use a positional or optional-labelled (\`${p.name}? : T\`) ` +
          `parameter instead.`,
      );
    }
    if (p.optional && isNullableRpcType(p.type, importedAliases)) {
      throw new Error(
        `[moonflare/vite] RPC method "${method.name}" has an optional-labelled nullable parameter ` +
          `"${p.name}? : ${p.type}" which is ambiguous over JSON RPC (cannot distinguish omission ` +
          `from explicit null). Use a positional parameter (\`${p.name} : ${p.type}\`) instead.`,
      );
    }
  }
  return rpcParams;
}

function renderRpcArms(methods, userAlias, typeOpts) {
  const arms = [];
  for (const method of methods) {
    const rpcParams = validateRpcMethodParams(method, typeOpts.importedAliases);
    const argBindings = rpcParams.map((p, idx) => {
      // Optional-labelled (`foo? : T`) decodes as `T?` and is invoked `foo?=arg`.
      const optionalLabelled = Boolean(p.optional);
      const type = optionalLabelled ? `${p.type}?` : p.type;
      const expr = decodeArgExpr(type, argAtExpr(idx, optionalLabelled), typeOpts);
      const ann = optionalLabelled ? ` : ${qualifyType(p.type, typeOpts)}?` : "";
      return `        let arg_${idx}${ann} = ${expr}`;
    });
    const callArgs = rpcParams
      .map((p, idx) => (p.optional ? `${p.name}?=arg_${idx}` : `arg_${idx}`))
      .join(", ");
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
  nonJsonAliases = null,
  sharedJsonAlias = null,
}) {
  const helperBlocks = [];
  const initLines = [];
  const resolvedNonJson = nonJsonAliases || collectNonJsonAliases(importedAliases, durableObjects);
  const preferredJsonAlias =
    sharedJsonAlias ||
    selectSharedJsonAlias(importedAliases, durableObjects, resolvedNonJson);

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
      importedAliases: spec.importMap || importedAliases || {},
      rootAliases: importedAliases,
      nonJsonAliases: resolvedNonJson,
      preferredJsonAlias,
    };

    const mapName = `mf_do_${cls}_instances`;
    const getterName = `mf_do_${cls}_get`;

    helperBlocks.push(`///|
let ${mapName} : Map[String, (Int32, @${userAlias}.${cls})] = Map([])

///|
async fn ${getterName}(
  ctx : @bindings.DurableObjectContext,
  env : @runtime.Env,
) -> @${userAlias}.${cls} raise Error {
  match ${mapName}.get(ctx.do_id) {
    Some((inc, inst)) if inc == ctx.incarnation => inst
    _ => {
      ctx.block_concurrency_while(async fn() {
        match ${mapName}.get(ctx.do_id) {
          Some((inc, inst)) if inc == ctx.incarnation => inst
          _ => {
            let inst : @${userAlias}.${cls} = @bindings.DurableObject::init(ctx, env)
            ${mapName}.set(ctx.do_id, (ctx.incarnation, inst))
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
  nonJsonAliases = null,
  sharedJsonAlias = null,
}) {
  const helperBlocks = [];
  const initLines = [];
  const resolvedNonJson =
    nonJsonAliases || collectNonJsonAliases(importedAliases, serviceEntrypoints);
  const preferredJsonAlias =
    sharedJsonAlias ||
    selectSharedJsonAlias(importedAliases, serviceEntrypoints, resolvedNonJson);

  for (const spec of serviceEntrypoints) {
    const cls = spec.name;
    const hasFetch = Boolean(spec.hasFetch);
    const rpcMethods = spec.rpcMethods || [];
    if (!hasFetch && rpcMethods.length === 0) continue;

    const typeOpts = {
      ownerAlias: spec.pkgAlias || userAlias,
      userAlias,
      importedAliases: spec.importMap || importedAliases || {},
      rootAliases: importedAliases,
      nonJsonAliases: resolvedNonJson,
      preferredJsonAlias,
    };

    if (hasFetch) {
      initLines.push(`  @bindings.on_service_fetch(${JSON.stringify(cls)}, async fn(ctx, env, req) {
    let inst : @${userAlias}.${cls} = @bindings.WorkerEntrypoint::init(ctx, env)
    @${userAlias}.${cls}::fetch(inst, req)
  })`);
    }

    if (rpcMethods.length > 0) {
      const arms = renderRpcArms(rpcMethods, userAlias, typeOpts);
      initLines.push(`  @bindings.on_service_rpc(${JSON.stringify(cls)}, async fn(ctx, env, method_name, args) {
    let _ = args
    let inst : @${userAlias}.${cls} = @bindings.WorkerEntrypoint::init(ctx, env)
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
 * Emit MoonBit helper functions + `mf_init` registrations for discovered
 * trait-based WorkflowEntrypoints.
 */
export function renderWorkflowEntrypointMoonbitCode({
  workflows,
  userAlias,
  importedAliases = {},
  nonJsonAliases = null,
  sharedJsonAlias = null,
}) {
  const helperBlocks = [];
  const initLines = [];
  const list = workflows || [];
  const resolvedNonJson =
    nonJsonAliases || collectNonJsonAliases(importedAliases, list);
  const preferredJsonAlias =
    sharedJsonAlias ||
    selectSharedJsonAlias(importedAliases, list, resolvedNonJson);

  for (const spec of list) {
    const cls = spec.name;
    const typeOpts = {
      ownerAlias: spec.pkgAlias || userAlias,
      userAlias,
      importedAliases: spec.importMap || importedAliases || {},
      rootAliases: importedAliases,
      nonJsonAliases: resolvedNonJson,
      preferredJsonAlias,
    };
    const encoded = encodeReturnExpr(
      spec.runReturnType || "Json",
      "res",
      typeOpts,
    );
    initLines.push(`  @bindings.on_workflow_run(${JSON.stringify(cls)}, async fn(ctx, env, event, step) {
    let inst : @${userAlias}.${cls} = @bindings.WorkflowEntrypoint::init(ctx, env)
    let res = @${userAlias}.${cls}::run(inst, event, step)
    ${encoded}
  })`);
  }

  return { helperBlocks, initLines };
}

/**
 * Emit `mf_init` registrations for discovered trait-based
 * `PipelineTransformationEntrypoint` structs.
 */
export function renderPipelineTransformationEntrypointMoonbitCode({
  pipelineEntrypoints,
  userAlias,
}) {
  const helperBlocks = [];
  const initLines = [];
  for (const spec of pipelineEntrypoints || []) {
    const cls = spec.name;
    initLines.push(`  @bindings.on_pipeline_transform(${JSON.stringify(cls)}, async fn(ctx, env, records, metadata) {
    let inst : @${userAlias}.${cls} = @bindings.PipelineTransformationEntrypoint::init(ctx, env)
    @bindings.PipelineTransformationEntrypoint::run(inst, records, metadata)
  })`);
  }
  return { helperBlocks, initLines };
}

// ---------------------------------------------------------------------------
// cloudflare.config cross-validation
// ---------------------------------------------------------------------------

/**
 * Cross-check Durable Object / WorkerEntrypoint / Workflow exports declared in
 * `cloudflare.config.{ts,mts,js,mjs,cjs}` against the structs actually exported
 * by the MoonBit worker package.
 *
 * Accepts an already-loaded config (`config` from `loadCloudflareWorkerConfig`)
 * to avoid evaluating the config twice, or loads it from `configPath`/`pkgDir`.
 */
export async function validateCloudflareConfigExports({
  pkgDir,
  config,
  configPath,
  allDoNames,
  serviceEntrypointNames = [],
  workflowNames = [],
  workflowEntrypointNames = [],
  workflows = [],
  pipelineEntrypointNames = [],
}) {
  let loaded = config;
  let cfgPath = configPath || (pkgDir ? findCloudflareConfig(pkgDir) : null);
  if (!loaded) {
    if (!cfgPath) return;
    loaded = await loadCloudflareWorkerConfig(cfgPath);
  }
  if (!loaded) return;
  if (!cfgPath) cfgPath = loaded.configPath || null;
  if (!cfgPath && !loaded.worker) return;

  const cfgName = cfgPath ? path.basename(cfgPath) : "cloudflare.config.ts";
  const exportedDo = new Set(allDoNames || []);
  const exportedSvc = new Set([
    ...(serviceEntrypointNames || []),
    ...(pipelineEntrypointNames || []),
  ]);
  const exportedWorkflows = new Set([
    ...(workflowNames || []),
    ...(workflowEntrypointNames || []),
    ...(workflows || []).map((w) => (typeof w === "string" ? w : w?.name)).filter(Boolean),
  ]);

  for (const entry of loaded.worker?.exports || []) {
    if (entry.key === "default") continue;
    if (entry.kind === "durableObject") {
      if (!exportedDo.has(entry.key)) {
        throw new Error(
          `[moonflare/vite] ${cfgName} declares Durable Object export "${entry.key}", ` +
            `but no struct implementing @bindings.DurableObject was found in "${pkgDir}". ` +
            `Add \`pub impl @bindings.DurableObject for ${entry.key} with init(ctx, env)\` and export it from your worker package (or re-export via \`pub using @pkg { type ${entry.key} }\`).`,
        );
      }
    } else if (entry.kind === "worker" || entry.kind === "entrypoint") {
      if (!exportedSvc.has(entry.key)) {
        throw new Error(
          `[moonflare/vite] ${cfgName} declares WorkerEntrypoint export "${entry.key}", ` +
            `but no struct implementing @bindings.WorkerEntrypoint was found in "${pkgDir}". ` +
            `Add \`pub impl @bindings.WorkerEntrypoint for ${entry.key} with init(ctx, env)\` and export it from your worker package.`,
        );
      }
    } else if (entry.kind === "workflow") {
      if (!exportedWorkflows.has(entry.key)) {
        throw new Error(
          `[moonflare/vite] ${cfgName} declares Workflow export "${entry.key}", ` +
            `but no struct implementing @bindings.WorkflowEntrypoint was found in "${pkgDir}". ` +
            `Add \`pub impl @bindings.WorkflowEntrypoint for ${entry.key} with init(ctx, env)\` and define \`pub async fn ${entry.key}::run(self, event, step)\` in your worker package (or re-export via \`pub using @pkg { type ${entry.key} }\`).`,
        );
      }
    }
  }
}

/**
 * Backward-compatible alias: validate Durable Object (and WorkerEntrypoint)
 * exports declared in `cloudflare.config.*` against discovered classes.
 */
export function validateCloudflareDurableObjectExports(opts) {
  return validateCloudflareConfigExports(opts);
}

/**
 * Backward-compatible alias for callers that still use the older name.
 */
export const validateExportedClassesAgainstConfig = validateCloudflareConfigExports;
export const validateDurableObjectsAgainstConfig = validateCloudflareConfigExports;
