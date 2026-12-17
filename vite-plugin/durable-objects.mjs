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
  decodeStaticJsStringLiteral,
  extractCallArgs,
  findCloudflareConfig,
  findWorkerScopedBlock,
  parseCallObjectProps,
  skipJsString,
  skipTsGenericArgs,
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
  if (s === "@json.Json") {
    if (
      importedAliases &&
      Object.prototype.hasOwnProperty.call(importedAliases, "json") &&
      importedAliases.json !== "moonbitlang/core/json"
    ) {
      return false;
    }
    return true;
  }
  const m = s.match(/^@([A-Za-z_][A-Za-z0-9_]*)\.Json$/);
  if (m && importedAliases && importedAliases[m[1]] === "moonbitlang/core/json") {
    return true;
  }
  return false;
}

function jsonDecodePrefix(o) {
  if (o.preferredJsonAlias) return `@${o.preferredJsonAlias}`;
  const importedAliases = o.importedAliases;
  if (importedAliases) {
    if (importedAliases.json === "moonbitlang/core/json") return "@json";
    for (const [alias, pkgPath] of Object.entries(importedAliases)) {
      if (pkgPath === "moonbitlang/core/json") return `@${alias}`;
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

function preferredJsonAliasFromMap(importedAliases) {
  if (!importedAliases) return "json";
  if (importedAliases.json === "moonbitlang/core/json") return "json";
  for (const [alias, pkgPath] of Object.entries(importedAliases)) {
    if (pkgPath === "moonbitlang/core/json") return alias;
  }
  return "json";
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
  const preferredJsonAlias = preferredJsonAliasFromMap(importedAliases);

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
}) {
  const helperBlocks = [];
  const initLines = [];
  const preferredJsonAlias = preferredJsonAliasFromMap(importedAliases);

  for (const spec of serviceEntrypoints) {
    const cls = spec.name;
    if (!spec.rpcMethods || spec.rpcMethods.length === 0) continue;

    const typeOpts = {
      ownerAlias: spec.pkgAlias || userAlias,
      userAlias,
      importedAliases: spec.importMap || importedAliases || {},
      preferredJsonAlias,
    };

    const arms = renderRpcArms(spec.rpcMethods, userAlias, typeOpts);
    initLines.push(`  @bindings.on_service_rpc(${JSON.stringify(cls)}, async fn(ctx, env, method_name, args) {
    let _ = args
    let inst : @${userAlias}.${cls} = @bindings.WorkerEntrypoint::init(ctx, env)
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

/**
 * Token-aware scan of a config block body for `KEY : <prefix>.<kind>(...)`
 * entries. Skips string literals and comments so a `bindings.text("FAKE:
 * bindings.kv()")` argument can never be mis-parsed as a binding, while still
 * supporting quoted keys (`"KV": bindings.kv()`) and arbitrarily nested
 * TypeScript generics (`bindings.queue<Envelope<Message>>()`,
 * `bindings.queue<{ fn: (x: A) => B }>()`).
 */
function scanConfigEntries(body, prefix) {
  const entries = [];
  const headRe = new RegExp(
    `([A-Za-z_$][A-Za-z0-9_$]*|"([^"]+)"|'([^']+)')\\s*:\\s*${prefix}\\.([A-Za-z_$][A-Za-z0-9_$]*)`,
    "g",
  );
  let i = 0;
  const n = body.length;

  const tryMatchEntryAt = (pos) => {
    headRe.lastIndex = pos;
    const m = headRe.exec(body);
    if (!m || m.index !== pos) return null;
    let j = pos + m[0].length;
    while (j < n && /\s/.test(body[j])) j++;
    if (body[j] === "<") {
      const afterGeneric = skipTsGenericArgs(body, j);
      if (afterGeneric < 0) return null;
      j = afterGeneric;
      while (j < n && /\s/.test(body[j])) j++;
    }
    if (body[j] !== "(") return null;
    const key =
      m[1].startsWith('"') || m[1].startsWith("'")
        ? (decodeStaticJsStringLiteral(m[1]) ?? (m[2] || m[3]))
        : m[1];
    const kind = m[4];
    const args = extractCallArgs(body, j);
    if (args === null) return null;
    const nextPos = Math.min(n, j + args.length + 2);
    return { entry: { key, kind, args: args.trim() }, nextPos };
  };

  while (i < n) {
    const ch = body[i];
    if (ch === '"' || ch === "'" || ch === "`") {
      if (ch === '"' || ch === "'") {
        const matched = tryMatchEntryAt(i);
        if (matched) {
          entries.push(matched.entry);
          i = matched.nextPos;
          continue;
        }
      }
      i = skipJsString(body, i);
      continue;
    }
    if (ch === "/" && body[i + 1] === "/") {
      while (i < n && body[i] !== "\n") i++;
      continue;
    }
    if (ch === "/" && body[i + 1] === "*") {
      i += 2;
      while (i < n && !(body[i] === "*" && body[i + 1] === "/")) i++;
      i += 2;
      continue;
    }
    if (/[A-Za-z_$]/.test(ch) && (i === 0 || !/[A-Za-z0-9_$]/.test(body[i - 1]))) {
      const matched = tryMatchEntryAt(i);
      if (matched) {
        entries.push(matched.entry);
        i = matched.nextPos;
        continue;
      }
    }
    i++;
  }
  return entries;
}

/** Parse `env: { KEY: bindings.<kind>(...) }` entries (multi-line safe). */
export function parseEnvBindings(cfgText) {
  const envBody = findWorkerScopedBlock(cfgText, "env");
  if (envBody === null) return [];
  return scanConfigEntries(envBody, "bindings").map((e) => ({
    key: e.key,
    kind: normalizeBindingKind(e.kind),
    args: e.args,
  }));
}

/** Is a `exports.durableObject({...})` entry a historical migration entry? */
function isMigrationEntry(args) {
  // Only `deleted`, `renamed`, and `transferred` are historical (per
  // `@cloudflare/config`); `state: "expecting-transfer"` is LIVE. Supports
  // both quoted (`"state": "deleted"`) and unquoted top-level properties.
  const props = parseCallObjectProps(args);
  if (props.get("deleted")?.raw === "true") return true;
  const state = props.get("state")?.stringValue;
  return state === "deleted" || state === "renamed" || state === "transferred";
}

/**
 * Parse `exports: { Name: exports.<kind>(...) }` entries (quoted keys and
 * multi-line arguments supported; migration entries skipped).
 */
export function parseConfigExports(cfgText) {
  const exportsBody = findWorkerScopedBlock(cfgText, "exports");
  if (exportsBody === null) return [];
  return scanConfigEntries(exportsBody, "exports");
}

/**
 * Cross-check Durable Object / WorkerEntrypoint exports declared in
 * `cloudflare.config.{ts,mts,js,mjs,cjs}` against the structs actually exported
 * by the MoonBit worker package. Only live (non-migration) exports are
 * validated.
 */
export function validateCloudflareConfigExports({
  pkgDir,
  allDoNames,
  serviceEntrypointNames = [],
}) {
  const cfgPath = findCloudflareConfig(pkgDir);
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
