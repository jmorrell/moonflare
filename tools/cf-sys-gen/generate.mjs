#!/usr/bin/env node
/**
 * Phase 1 `.d.ts` -> MoonFlare `cf_sys` binding generator.
 *
 * Pipeline:
 *   1. Parse `@cloudflare/workers-types/index.d.ts` via the TypeScript Compiler API.
 *   2. Extract allowlisted interfaces, classes, singletons, and data structs into a
 *      language-neutral intermediate representation (`tools/cf-sys-gen/ir.json`).
 *   3. Emit:
 *      - `src/cf_sys/types.generated.mbt`       (shared handles & data structs)
 *      - `src/cf_sys/bindings_js.generated.mbt` (--target js direct `extern "js"`)
 *      - `src/cf_sys/bindings_wasm_gc.generated.mbt` (--target wasm-gc `externref` + `wasm:js-string`)
 *      - `runtime-js/cf-sys-bridge.generated.mjs`    (tree-shakeable ESM `"cf_sys"` import bridge)
 */

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import ts from "typescript";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, "../..");
const MANIFEST_PATH = path.join(__dirname, "manifest.json");
const IR_PATH = path.join(__dirname, "ir.json");

const RESERVED_MBT_IDENTS = new Set([
  "type",
  "fn",
  "let",
  "mut",
  "pub",
  "priv",
  "struct",
  "enum",
  "trait",
  "impl",
  "match",
  "if",
  "else",
  "for",
  "while",
  "in",
  "loop",
  "break",
  "continue",
  "return",
  "raise",
  "try",
  "catch",
  "async",
  "self",
  "true",
  "false",
  "as",
  "is",
  "test",
  "extern",
  "import",
  "using",
]);

function toSnakeCase(name) {
  return String(name)
    .replace(/([a-z0-9])([A-Z])/g, "$1_$2")
    .replace(/([A-Z]+)([A-Z][a-z])/g, "$1_$2")
    .toLowerCase();
}

function safeMbtIdent(name) {
  const s = toSnakeCase(name).replace(/[^a-z0-9_]/g, "_");
  if (!s || /^[0-9]/.test(s)) return `p_${s}`;
  return RESERVED_MBT_IDENTS.has(s) ? `${s}_` : s;
}

function extractJsDoc(node, sf) {
  const raw = ts.getJSDocCommentsAndTags(node);
  if (!raw || raw.length === 0) return "";
  for (const doc of raw) {
    if (ts.isJSDoc(doc) && doc.comment) {
      if (typeof doc.comment === "string") {
        return doc.comment.replace(/\s+/g, " ").trim();
      }
      if (Array.isArray(doc.comment)) {
        return doc.comment
          .map((c) => (typeof c.text === "string" ? c.text : ""))
          .join("")
          .replace(/\s+/g, " ")
          .trim();
      }
    }
  }
  void sf;
  return "";
}

function getPropertyNameText(nameNode) {
  if (!nameNode) return null;
  if (ts.isIdentifier(nameNode)) return nameNode.text;
  if (ts.isStringLiteral(nameNode)) return nameNode.text;
  return null;
}

function getStringLiteralType(typeNode) {
  if (!typeNode) return null;
  if (ts.isLiteralTypeNode(typeNode) && ts.isStringLiteral(typeNode.literal)) {
    return typeNode.literal.text;
  }
  return null;
}

function isArrayTypeNode(typeNode) {
  if (!typeNode) return false;
  if (ts.isArrayTypeNode(typeNode)) return true;
  if (
    ts.isTypeReferenceNode(typeNode) &&
    ts.isIdentifier(typeNode.typeName) &&
    (typeNode.typeName.text === "Array" || typeNode.typeName.text === "ReadonlyArray")
  ) {
    return true;
  }
  return false;
}

function parseOverrideType(spec, handleSet, dataStructSet) {
  if (spec.startsWith("async:")) {
    return { kind: "async", inner: parseOverrideType(spec.slice(6), handleSet, dataStructSet) };
  }
  if (spec.endsWith("?")) {
    return { kind: "option", inner: parseOverrideType(spec.slice(0, -1), handleSet, dataStructSet) };
  }
  switch (spec) {
    case "void":
    case "string":
    case "bool":
    case "double":
    case "int":
    case "json":
    case "js_value":
      return { kind: spec };
    default:
      if (handleSet.has(spec)) return { kind: "handle", name: spec };
      if (dataStructSet.has(spec)) return { kind: "data", name: spec };
      return { kind: "js_value" };
  }
}

function mapTsTypeNode(typeNode, ownerName, handleSet, dataStructSet, typeAliasMap) {
  if (!typeNode) return { kind: "js_value" };
  if (ts.isParenthesizedTypeNode(typeNode)) {
    return mapTsTypeNode(typeNode.type, ownerName, handleSet, dataStructSet, typeAliasMap);
  }
  switch (typeNode.kind) {
    case ts.SyntaxKind.VoidKeyword:
      return { kind: "void" };
    case ts.SyntaxKind.StringKeyword:
      return { kind: "string" };
    case ts.SyntaxKind.BooleanKeyword:
      return { kind: "bool" };
    case ts.SyntaxKind.NumberKeyword:
      return { kind: "double" };
    case ts.SyntaxKind.ThisType:
      return { kind: "handle", name: ownerName };
    default:
      break;
  }
  if (ts.isLiteralTypeNode(typeNode) && ts.isStringLiteral(typeNode.literal)) {
    return { kind: "string" };
  }
  if (ts.isUnionTypeNode(typeNode)) {
    const nonNull = [];
    let nullable = false;
    for (const member of typeNode.types) {
      if (
        member.kind === ts.SyntaxKind.UndefinedKeyword ||
        member.kind === ts.SyntaxKind.NullKeyword ||
        (ts.isLiteralTypeNode(member) && member.literal.kind === ts.SyntaxKind.NullKeyword)
      ) {
        nullable = true;
      } else {
        nonNull.push(member);
      }
    }
    if (nullable && nonNull.length === 1) {
      return {
        kind: "option",
        inner: mapTsTypeNode(nonNull[0], ownerName, handleSet, dataStructSet, typeAliasMap),
      };
    }
    // String literal union -> string
    if (
      nonNull.length > 0 &&
      nonNull.every((m) => ts.isLiteralTypeNode(m) && ts.isStringLiteral(m.literal))
    ) {
      return nullable ? { kind: "option", inner: { kind: "string" } } : { kind: "string" };
    }
    return nullable ? { kind: "option", inner: { kind: "json" } } : { kind: "json" };
  }
  if (ts.isTypeReferenceNode(typeNode) && ts.isIdentifier(typeNode.typeName)) {
    const name = typeNode.typeName.text;
    if (name === "Promise" && typeNode.typeArguments && typeNode.typeArguments.length === 1) {
      return {
        kind: "async",
        inner: mapTsTypeNode(typeNode.typeArguments[0], ownerName, handleSet, dataStructSet, typeAliasMap),
      };
    }
    if (name === "Key") return { kind: "string" };
    if (handleSet.has(name)) return { kind: "handle", name };
    if (dataStructSet.has(name)) return { kind: "data", name };
    if (name === "Record" || name === "Partial") return { kind: "json" };
    if (typeAliasMap && typeAliasMap.has(name)) {
      return mapTsTypeNode(typeAliasMap.get(name).type, ownerName, handleSet, dataStructSet, typeAliasMap);
    }
    return { kind: "js_value" };
  }
  return { kind: "js_value" };
}

function extractIr(manifest) {
  const dtsPath = path.resolve(ROOT, manifest.sourceDts);
  const sourceText = fs.readFileSync(dtsPath, "utf8");
  const sf = ts.createSourceFile(dtsPath, sourceText, ts.ScriptTarget.Latest, true, ts.ScriptKind.TS);

  const declMap = new Map();
  const typeAliasMap = new Map();
  function collect(node) {
    if (ts.isInterfaceDeclaration(node) || ts.isClassDeclaration(node)) {
      if (node.name) {
        const list = declMap.get(node.name.text) || [];
        list.push(node);
        declMap.set(node.name.text, list);
      }
    } else if (ts.isTypeAliasDeclaration(node)) {
      typeAliasMap.set(node.name.text, node);
    }
    ts.forEachChild(node, collect);
  }
  collect(sf);

  const handleSet = new Set(Object.keys(manifest.interfaces));
  const dataStructSet = new Set(manifest.dataStructs || []);

  // Extract data structs
  const dataStructs = [];
  for (const structName of manifest.dataStructs || []) {
    const decls = declMap.get(structName);
    if (!decls || decls.length === 0) {
      throw new Error(`Data struct "${structName}" not found in ${manifest.sourceDts}`);
    }
    const fields = [];
    const seen = new Set();
    for (const decl of decls) {
      for (const member of decl.members) {
        if (!ts.isPropertySignature(member)) continue;
        const jsName = getPropertyNameText(member.name);
        if (!jsName || seen.has(jsName)) continue;
        seen.add(jsName);
        const optional = Boolean(member.questionToken);
        const baseType = mapTsTypeNode(member.type, structName, handleSet, dataStructSet, typeAliasMap);
        fields.push({
          jsName,
          mbtName: safeMbtIdent(jsName),
          optional,
          type: optional && baseType.kind !== "option" ? { kind: "option", inner: baseType } : baseType,
        });
      }
    }
    dataStructs.push({
      name: structName,
      doc: extractJsDoc(decls[0], sf),
      fields,
    });
  }

  // Extract interfaces / classes
  const interfaces = [];
  for (const [ifaceName, cfg] of Object.entries(manifest.interfaces)) {
    const decls = declMap.get(ifaceName);
    if (!decls || decls.length === 0) {
      throw new Error(`Interface/class "${ifaceName}" not found in ${manifest.sourceDts}`);
    }
    const skipMethods = new Set(cfg.skipMethods || []);
    const skipProperties = new Set(cfg.skipProperties || []);
    const overloadRules = cfg.overloads || {};
    const methodCfgs = cfg.methods || {};
    const propCfgs = cfg.properties || {};

    const properties = [];
    const methods = [];
    const seenProps = new Set();
    const seenMethods = new Set();

    // Group method declarations by JS name so overloads can be matched cleanly.
    const methodsByJsName = new Map();

    for (const decl of decls) {
      for (const member of decl.members) {
        if (ts.isPropertySignature(member) || ts.isGetAccessorDeclaration(member)) {
          const jsName = getPropertyNameText(member.name);
          if (!jsName || skipProperties.has(jsName) || seenProps.has(jsName)) continue;
          seenProps.add(jsName);
          const pCfg = propCfgs[jsName] || {};
          const retType = pCfg.type
            ? parseOverrideType(pCfg.type, handleSet, dataStructSet)
            : mapTsTypeNode(member.type, ifaceName, handleSet, dataStructSet, typeAliasMap);
          properties.push({
            jsName,
            mbtName: pCfg.name || safeMbtIdent(jsName),
            doc: extractJsDoc(member, sf),
            type: retType,
          });
        } else if (ts.isMethodSignature(member) || ts.isMethodDeclaration(member)) {
          const jsName = getPropertyNameText(member.name);
          if (!jsName || skipMethods.has(jsName)) continue;
          const list = methodsByJsName.get(jsName) || [];
          list.push(member);
          methodsByJsName.set(jsName, list);
        }
      }
    }

    for (const [jsName, sigs] of methodsByJsName.entries()) {
      if (overloadRules[jsName]) {
        for (const rule of overloadRules[jsName]) {
          const matched = sigs.find((sig) => {
            const p = sig.parameters[rule.match.paramIndex];
            if (!p) return false;
            if (rule.match.firstParamNotArray && isArrayTypeNode(sig.parameters[0]?.type)) {
              return false;
            }
            return getStringLiteralType(p.type) === rule.match.literal;
          });
          if (!matched) {
            throw new Error(
              `Overload rule "${ifaceName}.${jsName} -> ${rule.name}" did not match any signature in ${manifest.sourceDts}`,
            );
          }
          const fixedArgs = rule.fixedArgs || {};
          const params = [];
          matched.parameters.forEach((p, idx) => {
            if (Object.prototype.hasOwnProperty.call(fixedArgs, String(idx))) return;
            const pName = getPropertyNameText(p.name) || `arg${idx}`;
            const optional = Boolean(p.questionToken);
            let t = mapTsTypeNode(p.type, ifaceName, handleSet, dataStructSet, typeAliasMap);
            if (optional && t.kind !== "option") t = { kind: "option", inner: t };
            params.push({
              jsName: pName,
              mbtName: safeMbtIdent(pName),
              optional,
              type: t,
              jsIndex: idx,
            });
          });
          const returnType = rule.returnType
            ? parseOverrideType(rule.returnType, handleSet, dataStructSet)
            : mapTsTypeNode(matched.type, ifaceName, handleSet, dataStructSet, typeAliasMap);
          methods.push({
            jsName,
            mbtName: rule.name,
            doc: extractJsDoc(matched, sf),
            params,
            fixedArgs,
            totalJsArity: matched.parameters.length,
            returnType,
          });
        }
        continue;
      }

      if (seenMethods.has(jsName)) continue;
      seenMethods.add(jsName);
      const sig = sigs[0];
      const mCfg = methodCfgs[jsName] || {};
      const paramTypeOverrides = mCfg.paramTypes || {};
      const params = [];
      sig.parameters.forEach((p, idx) => {
        const pName = getPropertyNameText(p.name) || `arg${idx}`;
        const optional = Boolean(p.questionToken);
        let t = paramTypeOverrides[pName]
          ? parseOverrideType(paramTypeOverrides[pName], handleSet, dataStructSet)
          : mapTsTypeNode(p.type, ifaceName, handleSet, dataStructSet, typeAliasMap);
        if (optional && t.kind !== "option") t = { kind: "option", inner: t };
        params.push({
          jsName: pName,
          mbtName: safeMbtIdent(pName),
          optional,
          type: t,
          jsIndex: idx,
        });
      });
      const returnType = mCfg.returnType
        ? parseOverrideType(mCfg.returnType, handleSet, dataStructSet)
        : mapTsTypeNode(sig.type, ifaceName, handleSet, dataStructSet, typeAliasMap);
      methods.push({
        jsName,
        mbtName: mCfg.name || safeMbtIdent(jsName),
        doc: extractJsDoc(sig, sf),
        params,
        fixedArgs: {},
        totalJsArity: sig.parameters.length,
        returnType,
      });
    }

    interfaces.push({
      name: ifaceName,
      doc: extractJsDoc(decls[0], sf),
      properties,
      methods,
    });
  }

  return {
    version: 1,
    sourceDts: manifest.sourceDts,
    singletons: manifest.singletons || [],
    envBindings: manifest.envBindings || [],
    dataStructs,
    interfaces,
  };
}

// ---------------------------------------------------------------------------
// MoonBit type & marshaling helpers
// ---------------------------------------------------------------------------

function mbtType(t) {
  switch (t.kind) {
    case "void":
      return "Unit";
    case "string":
      return "String";
    case "bool":
      return "Bool";
    case "double":
      return "Double";
    case "int":
      return "Int32";
    case "json":
      return "Json";
    case "js_value":
      return "JsValue";
    case "handle":
      return t.name;
    case "data":
      return t.name;
    case "option":
      return `${mbtType(t.inner)}?`;
    case "async":
      return mbtType(t.inner);
    default:
      throw new Error(`Unsupported IR type: ${JSON.stringify(t)}`);
  }
}

function mbtParamDecl(p) {
  if (p.optional && p.type.kind === "option") {
    return `${p.mbtName}? : ${mbtType(p.type.inner)}`;
  }
  return `${p.mbtName} : ${mbtType(p.type)}`;
}

function mbtFfiParamType(t) {
  switch (t.kind) {
    case "string":
      return "String";
    case "bool":
      return "Bool";
    case "double":
      return "Double";
    case "int":
      return "Int32";
    case "handle":
      return t.name;
    case "js_value":
    case "json":
    case "data":
    case "option":
      return "JsValue";
    default:
      return "JsValue";
  }
}

function marshalArgToJsValue(expr, t) {
  switch (t.kind) {
    case "string":
    case "bool":
    case "double":
    case "int":
    case "handle":
    case "js_value":
      return expr;
    case "json":
      return `json_to_js(${expr})`;
    case "data":
      return `json_to_js(ToJson::to_json(${expr}))`;
    case "option": {
      const inner = t.inner;
      if (inner.kind === "json") return `json_opt_to_js(${expr})`;
      if (inner.kind === "string") return `string_opt_to_js(${expr})`;
      if (inner.kind === "js_value") return `js_opt_to_js(${expr})`;
      if (inner.kind === "data") {
        return `match ${expr} { Some(v) => json_to_js(ToJson::to_json(v)); None => js_undefined() }`;
      }
      return `json_opt_to_js(${expr})`;
    }
    default:
      return expr;
  }
}

function unmarshalJsValue(expr, t) {
  switch (t.kind) {
    case "void":
      return `let _ = ${expr}\n  ()`;
    case "string":
      return `js_as_string(${expr})`;
    case "bool":
      return `js_as_bool(${expr})`;
    case "double":
      return `js_as_double(${expr})`;
    case "int":
      return `js_as_int(${expr})`;
    case "json":
      return `js_to_json(${expr})`;
    case "js_value":
      return expr;
    case "handle":
      return `${t.name}::from_js_value(${expr})`;
    case "data":
      return `decode_data_struct(js_to_json(${expr}))`;
    case "option": {
      const innerExpr = unmarshalJsValue("v", t.inner);
      return `let v = ${expr}\n  if js_is_nullish(v) {\n    None\n  } else {\n    Some(${innerExpr})\n  }`;
    }
    default:
      return expr;
  }
}

function emitDocLines(doc) {
  if (!doc) return ["///|"];
  const clean = doc.replace(/\r?\n/g, " ").trim();
  return ["///|", `/// ${clean}`];
}

// ---------------------------------------------------------------------------
// Emitters
// ---------------------------------------------------------------------------

function emitSharedTypes(ir) {
  const out = [
    "// GENERATED BY tools/cf-sys-gen/generate.mjs — DO NOT EDIT BY HAND.",
    `// Source: ${ir.sourceDts}`,
    "",
  ];

  // Opaque external handle types (zero-cost JS value on --target js, native externref on --target wasm-gc)
  for (const iface of ir.interfaces) {
    out.push(...emitDocLines(iface.doc || `Cloudflare \`${iface.name}\` handle.`));
    out.push("#external");
    out.push(`pub type ${iface.name}`);
    out.push("");
  }

  // Typed data structs with ToJson / FromJson
  for (const st of ir.dataStructs) {
    out.push(...emitDocLines(st.doc || `Cloudflare \`${st.name}\` data structure.`));
    out.push("pub(all) struct " + st.name + " {");
    for (const f of st.fields) {
      out.push(`  ${f.mbtName} : ${mbtType(f.type)}`);
    }
    out.push("}");
    out.push("");

    // ToJson impl using original camelCase JS field names
    out.push(`///|`);
    out.push(`pub impl ToJson for ${st.name} with to_json(self) {`);
    out.push(`  let m : Map[String, Json] = Map([])`);
    for (const f of st.fields) {
      if (f.type.kind === "option") {
        out.push(`  match self.${f.mbtName} {`);
        out.push(`    Some(v) => m.set(${JSON.stringify(f.jsName)}, ToJson::to_json(v))`);
        out.push(`    None => ()`);
        out.push(`  }`);
      } else {
        out.push(`  m.set(${JSON.stringify(f.jsName)}, ToJson::to_json(self.${f.mbtName}))`);
      }
    }
    out.push(`  Json::object(m)`);
    out.push(`}`);
    out.push("");

    // FromJson impl using original camelCase JS field names
    out.push(`///|`);
    out.push(`pub impl @json.FromJson for ${st.name} with from_json(json, path) {`);
    out.push(`  match json {`);
    out.push(`    Object(m) => {`);
    for (const f of st.fields) {
      if (f.type.kind === "option") {
        out.push(`      let ${f.mbtName} : ${mbtType(f.type)} = match m.get(${JSON.stringify(f.jsName)}) {`);
        out.push(`        Some(Null) | None => None`);
        out.push(`        Some(v) => Some(@json.from_json(v, path=path.add_key(${JSON.stringify(f.jsName)})))`);
        out.push(`      }`);
      } else {
        out.push(`      let ${f.mbtName} : ${mbtType(f.type)} = match m.get(${JSON.stringify(f.jsName)}) {`);
        out.push(`        Some(v) => @json.from_json(v, path=path.add_key(${JSON.stringify(f.jsName)}))`);
        out.push(`        None => raise @json.JsonDecodeError((path, "Missing field '${f.jsName}' on ${st.name}"))`);
        out.push(`      }`);
      }
    }
    const fieldInits = st.fields.map((f) => f.mbtName).join(", ");
    out.push(`      { ${fieldInits}, }`);
    out.push(`    }`);
    out.push(`    _ => raise @json.JsonDecodeError((path, "Expected JSON object for ${st.name}"))`);
    out.push(`  }`);
    out.push(`}`);
    out.push("");
  }

  // Env binding constructors
  for (const eb of ir.envBindings) {
    out.push(...emitDocLines(eb.doc));
    out.push(`pub fn ${eb.type}::${eb.ctorName}(`);
    out.push(`  env : @runtime.Env,`);
    out.push(`  binding : String,`);
    out.push(`) -> ${eb.type} raise @runtime.HostError {`);
    out.push(`  ${eb.type}::from_js_value(env_binding(env, binding))`);
    out.push(`}`);
    out.push("");
  }

  // Module singletons
  for (const s of ir.singletons) {
    out.push(...emitDocLines(s.doc));
    out.push(`pub fn ${s.moonbitName}() -> ${s.type} raise @runtime.HostError {`);
    out.push(`  ${s.type}::from_js_value(cf_workers_export(${JSON.stringify(s.exportName)}))`);
    out.push(`}`);
    out.push("");
  }

  return `${out.join("\n")}\n`;
}

function emitJsBindings(ir) {
  const out = [
    "// GENERATED BY tools/cf-sys-gen/generate.mjs — DO NOT EDIT BY HAND.",
    `// Target: js (--target js direct V8 interop, zero shim)`,
    "",
  ];

  for (const iface of ir.interfaces) {
    const typeName = iface.name;
    const snakeType = toSnakeCase(typeName);
    out.push(`///|`);
    out.push(`extern "js" fn js_cast_${snakeType}(v : JsValue) -> ${typeName} = #| (v) => v`);
    out.push("");
    out.push(`///|`);
    out.push(`pub fn ${typeName}::from_js_value(v : JsValue) -> ${typeName} {`);
    out.push(`  js_cast_${snakeType}(v)`);
    out.push(`}`);
    out.push("");
    out.push(`///|`);
    out.push(`extern "js" fn js_as_val_${snakeType}(v : ${typeName}) -> JsValue = #| (v) => v`);
    out.push("");
    out.push(`///|`);
    out.push(`pub fn ${typeName}::as_js_value(self : ${typeName}) -> JsValue {`);
    out.push(`  js_as_val_${snakeType}(self)`);
    out.push(`}`);
    out.push("");

    // Property getters
    for (const prop of iface.properties) {
      const ffiName = `js_${snakeType}_get_${prop.mbtName}`;
      out.push(`///|`);
      out.push(`extern "js" fn ${ffiName}(self : ${typeName}) -> JsValue =`);
      out.push(`  #| (self) => {`);
      out.push(`  #|   try { return { ok: true, value: self[${JSON.stringify(prop.jsName)}] }; }`);
      out.push(`  #|   catch (e) { return { ok: false, error: e && e.message ? String(e.message) : String(e) }; }`);
      out.push(`  #| }`);
      out.push("");
      out.push(...emitDocLines(prop.doc));
      out.push(`pub fn ${typeName}::${prop.mbtName}(self : ${typeName}) -> ${mbtType(prop.type)} raise @runtime.HostError {`);
      out.push(`  let raw = unwrap_sync_envelope(${ffiName}(self))`);
      out.push(`  ${unmarshalJsValue("raw", prop.type)}`);
      out.push(`}`);
      out.push("");
    }

    // Methods
    for (const m of iface.methods) {
      const isAsync = m.returnType.kind === "async";
      const innerRet = isAsync ? m.returnType.inner : m.returnType;
      const ffiName = `js_${snakeType}_${m.mbtName}`;
      const ffiParams = [
        `self : ${typeName}`,
        ...m.params.map((p) => `${p.mbtName} : ${mbtFfiParamType(p.type)}`),
      ];
      const jsParamNames = ["self", ...m.params.map((p) => p.mbtName)];
      const jsCallArgs = [];
      let paramCursor = 0;
      for (let i = 0; i < m.totalJsArity; i++) {
        if (Object.prototype.hasOwnProperty.call(m.fixedArgs, String(i))) {
          jsCallArgs.push(m.fixedArgs[String(i)]);
        } else if (paramCursor < m.params.length) {
          jsCallArgs.push(m.params[paramCursor].mbtName);
          paramCursor++;
        }
      }
      // Trim trailing optional args that are undefined so JS methods with arity checks work cleanly.
      const callExpr =
        m.params.some((p) => p.optional)
          ? `(() => { const __a = [${jsCallArgs.join(", ")}]; while (__a.length > 0 && __a[__a.length - 1] === undefined) __a.pop(); return self[${JSON.stringify(m.jsName)}](...__a); })()`
          : `self[${JSON.stringify(m.jsName)}](${jsCallArgs.join(", ")})`;

      out.push(`///|`);
      if (isAsync) {
        out.push(`extern "js" fn ${ffiName}(${ffiParams.join(", ")}) -> JsPromise =`);
        out.push(`  #| (${jsParamNames.join(", ")}) => {`);
        out.push(`  #|   try { return Promise.resolve(${callExpr}); }`);
        out.push(`  #|   catch (e) { return Promise.reject(e); }`);
        out.push(`  #| }`);
      } else {
        out.push(`extern "js" fn ${ffiName}(${ffiParams.join(", ")}) -> JsValue =`);
        out.push(`  #| (${jsParamNames.join(", ")}) => {`);
        out.push(`  #|   try { return { ok: true, value: ${callExpr} }; }`);
        out.push(`  #|   catch (e) { return { ok: false, error: e && e.message ? String(e.message) : String(e) }; }`);
        out.push(`  #| }`);
      }
      out.push("");

      const pubParams = [`self : ${typeName}`, ...m.params.map(mbtParamDecl)];
      const callArgsMbt = [
        "self",
        ...m.params.map((p) => marshalArgToJsValue(p.mbtName, p.type)),
      ];
      out.push(...emitDocLines(m.doc));
      if (isAsync) {
        out.push(
          `pub async fn ${typeName}::${m.mbtName}(${pubParams.join(", ")}) -> ${mbtType(innerRet)} raise @runtime.HostError {`,
        );
        out.push(`  let raw = await_promise(${ffiName}(${callArgsMbt.join(", ")}))`);
        out.push(`  ${unmarshalJsValue("raw", innerRet)}`);
        out.push(`}`);
      } else {
        out.push(
          `pub fn ${typeName}::${m.mbtName}(${pubParams.join(", ")}) -> ${mbtType(innerRet)} raise @runtime.HostError {`,
        );
        out.push(`  let raw = unwrap_sync_envelope(${ffiName}(${callArgsMbt.join(", ")}))`);
        out.push(`  ${unmarshalJsValue("raw", innerRet)}`);
        out.push(`}`);
      }
      out.push("");
    }
  }

  return `${out.join("\n")}\n`;
}

function emitWasmGcBindings(ir) {
  const out = [
    "// GENERATED BY tools/cf-sys-gen/generate.mjs — DO NOT EDIT BY HAND.",
    `// Target: wasm-gc (direct externref + wasm:js-string imports via "cf_sys")`,
    "",
  ];

  for (const iface of ir.interfaces) {
    const typeName = iface.name;
    const snakeType = toSnakeCase(typeName);
    out.push(`///|`);
    out.push(`fn wasm_cast_${snakeType}(v : JsValue) -> ${typeName} = "cf_sys" "identity"`);
    out.push("");
    out.push(`///|`);
    out.push(`pub fn ${typeName}::from_js_value(v : JsValue) -> ${typeName} {`);
    out.push(`  wasm_cast_${snakeType}(v)`);
    out.push(`}`);
    out.push("");
    out.push(`///|`);
    out.push(`fn wasm_as_val_${snakeType}(v : ${typeName}) -> JsValue = "cf_sys" "identity"`);
    out.push("");
    out.push(`///|`);
    out.push(`pub fn ${typeName}::as_js_value(self : ${typeName}) -> JsValue {`);
    out.push(`  wasm_as_val_${snakeType}(self)`);
    out.push(`}`);
    out.push("");

    // Property getters
    for (const prop of iface.properties) {
      const importName = `${typeName}_get_${prop.jsName}`;
      const ffiName = `wasm_${snakeType}_get_${prop.mbtName}`;
      out.push(`///|`);
      out.push(`fn ${ffiName}(self : ${typeName}) -> JsValue = "cf_sys" ${JSON.stringify(importName)}`);
      out.push("");
      out.push(...emitDocLines(prop.doc));
      out.push(`pub fn ${typeName}::${prop.mbtName}(self : ${typeName}) -> ${mbtType(prop.type)} raise @runtime.HostError {`);
      out.push(`  let raw = check_sync_result(${ffiName}(self))`);
      out.push(`  ${unmarshalJsValue("raw", prop.type)}`);
      out.push(`}`);
      out.push("");
    }

    // Methods
    for (const m of iface.methods) {
      const isAsync = m.returnType.kind === "async";
      const innerRet = isAsync ? m.returnType.inner : m.returnType;
      const importName = `${typeName}_${m.mbtName}`;
      const ffiName = `wasm_${snakeType}_${m.mbtName}`;
      const ffiParams = [
        `self : ${typeName}`,
        ...m.params.map((p) => `${p.mbtName} : ${mbtFfiParamType(p.type)}`),
      ];
      out.push(`///|`);
      if (isAsync) {
        out.push(
          `fn ${ffiName}(${ffiParams.join(", ")}) -> JsPromise = "cf_sys" ${JSON.stringify(importName)}`,
        );
      } else {
        out.push(
          `fn ${ffiName}(${ffiParams.join(", ")}) -> JsValue = "cf_sys" ${JSON.stringify(importName)}`,
        );
      }
      out.push("");

      const pubParams = [`self : ${typeName}`, ...m.params.map(mbtParamDecl)];
      const callArgsMbt = [
        "self",
        ...m.params.map((p) => marshalArgToJsValue(p.mbtName, p.type)),
      ];
      out.push(...emitDocLines(m.doc));
      if (isAsync) {
        out.push(
          `pub async fn ${typeName}::${m.mbtName}(${pubParams.join(", ")}) -> ${mbtType(innerRet)} raise @runtime.HostError {`,
        );
        out.push(`  let raw = await_promise(${ffiName}(${callArgsMbt.join(", ")}))`);
        out.push(`  ${unmarshalJsValue("raw", innerRet)}`);
        out.push(`}`);
      } else {
        out.push(
          `pub fn ${typeName}::${m.mbtName}(${pubParams.join(", ")}) -> ${mbtType(innerRet)} raise @runtime.HostError {`,
        );
        out.push(`  let raw = check_sync_result(${ffiName}(${callArgsMbt.join(", ")}))`);
        out.push(`  ${unmarshalJsValue("raw", innerRet)}`);
        out.push(`}`);
      }
      out.push("");
    }
  }

  return `${out.join("\n")}\n`;
}

function emitJsBridge(ir) {
  const methodEntries = [];

  for (const iface of ir.interfaces) {
    const typeName = iface.name;
    for (const prop of iface.properties) {
      const importName = `${typeName}_get_${prop.jsName}`;
      methodEntries.push(
        `    ${JSON.stringify(importName)}(self) {\n      return runSync(() => self[${JSON.stringify(prop.jsName)}]);\n    },`,
      );
    }
    for (const m of iface.methods) {
      const isAsync = m.returnType.kind === "async";
      const importName = `${typeName}_${m.mbtName}`;
      const jsParamNames = ["self", ...m.params.map((p) => p.mbtName)];
      const jsCallArgs = [];
      let paramCursor = 0;
      for (let i = 0; i < m.totalJsArity; i++) {
        if (Object.prototype.hasOwnProperty.call(m.fixedArgs, String(i))) {
          jsCallArgs.push(m.fixedArgs[String(i)]);
        } else if (paramCursor < m.params.length) {
          jsCallArgs.push(m.params[paramCursor].mbtName);
          paramCursor++;
        }
      }
      const invokeExpr = m.params.some((p) => p.optional)
        ? `(() => { const __a = [${jsCallArgs.join(", ")}]; while (__a.length > 0 && __a[__a.length - 1] === undefined) __a.pop(); return self[${JSON.stringify(m.jsName)}](...__a); })()`
        : `self[${JSON.stringify(m.jsName)}](${jsCallArgs.join(", ")})`;
      if (isAsync) {
        methodEntries.push(
          `    ${JSON.stringify(importName)}(${jsParamNames.join(", ")}) {\n      try { return Promise.resolve(${invokeExpr}); } catch (err) { return Promise.reject(err); }\n    },`,
        );
      } else {
        methodEntries.push(
          `    ${JSON.stringify(importName)}(${jsParamNames.join(", ")}) {\n      return runSync(() => ${invokeExpr});\n    },`,
        );
      }
    }
  }

  return `// GENERATED BY tools/cf-sys-gen/generate.mjs — DO NOT EDIT BY HAND.
// Tree-shakeable ESM "cf_sys" import bridge for MoonBit --target wasm-gc.

function errorMessage(err) {
  if (err && typeof err.message === "string" && err.message.length > 0) {
    return err.message;
  }
  return String(err);
}

export function createCfSysImports({
  getContext,
  awaitPromise,
  resolvePromise,
  cfWorkers = null,
} = {}) {
  let lastError = null;

  function runSync(fn) {
    lastError = null;
    try {
      return fn();
    } catch (err) {
      lastError = errorMessage(err);
      return undefined;
    }
  }

  return {
    // Core externref / primitive conversions
    identity(v) {
      return v;
    },
    js_undefined() {
      return undefined;
    },
    is_nullish(v) {
      return v === null || v === undefined ? 1 : 0;
    },
    as_string(v) {
      return v === null || v === undefined ? "" : String(v);
    },
    as_bool(v) {
      return v ? 1 : 0;
    },
    as_double(v) {
      return Number(v);
    },
    as_int(v) {
      return Number(v) | 0;
    },
    from_string(s) {
      return String(s);
    },
    json_parse(s) {
      return runSync(() => JSON.parse(String(s)));
    },
    json_stringify(v) {
      return runSync(() => {
        const s = JSON.stringify(v);
        return s === undefined ? "null" : s;
      });
    },
    has_error() {
      return lastError !== null ? 1 : 0;
    },
    take_error() {
      const msg = lastError || "";
      lastError = null;
      return msg;
    },
    env_binding(name) {
      return runSync(() => {
        const ctx = typeof getContext === "function" ? getContext() : null;
        const env = ctx && ctx.env;
        if (!env || env[name] === undefined || env[name] === null) {
          throw new Error(\`[moonflare/cf_sys] Missing env binding "\${String(name)}"\`);
        }
        return env[name];
      });
    },
    cf_workers_export(exportName) {
      return runSync(() => {
        const mod = cfWorkers || (globalThis && globalThis.__mf_cf_workers);
        if (!mod || mod[exportName] === undefined || mod[exportName] === null) {
          throw new Error(
            \`[moonflare/cf_sys] cloudflare:workers export "\${String(exportName)}" is not available\`,
          );
        }
        return mod[exportName];
      });
    },
    await_promise(callId, promise) {
      if (typeof awaitPromise === "function") {
        awaitPromise(callId, promise);
        return;
      }
      Promise.resolve(promise).then(
        (val) => resolvePromise(callId, 1, val),
        (err) => resolvePromise(callId, 0, errorMessage(err)),
      );
    },

    // Generated Cloudflare binding & API methods
${methodEntries.join("\n")}
  };
}
`;
}

function main() {
  const manifest = JSON.parse(fs.readFileSync(MANIFEST_PATH, "utf8"));
  const ir = extractIr(manifest);

  fs.writeFileSync(IR_PATH, `${JSON.stringify(ir, null, 2)}\n`, "utf8");

  const cfSysDir = path.join(ROOT, "src", "cf_sys");
  fs.mkdirSync(cfSysDir, { recursive: true });
  fs.writeFileSync(path.join(cfSysDir, "types.generated.mbt"), emitSharedTypes(ir), "utf8");
  fs.writeFileSync(path.join(cfSysDir, "bindings_js.generated.mbt"), emitJsBindings(ir), "utf8");
  fs.writeFileSync(
    path.join(cfSysDir, "bindings_wasm_gc.generated.mbt"),
    emitWasmGcBindings(ir),
    "utf8",
  );
  fs.writeFileSync(
    path.join(ROOT, "runtime-js", "cf-sys-bridge.generated.mjs"),
    emitJsBridge(ir),
    "utf8",
  );

  const methodCount = ir.interfaces.reduce((sum, i) => sum + i.methods.length + i.properties.length, 0);
  console.log(
    `[cf-sys-gen] Extracted ${ir.interfaces.length} interfaces (${methodCount} methods/getters), ${ir.dataStructs.length} data structs, ${ir.singletons.length} singleton(s) -> src/cf_sys/ + runtime-js/cf-sys-bridge.generated.mjs`,
  );
}

main();
