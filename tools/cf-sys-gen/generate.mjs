#!/usr/bin/env node
/**
 * Phase 1 `.d.ts` -> MoonFlare `cf_sys` binding generator.
 *
 * Pipeline:
 *   1. Parse `@cloudflare/workers-types/index.d.ts` via the TypeScript Compiler API.
 *   2. Extract allowlisted interfaces, classes, singletons, and data structs into a
 *      language-neutral intermediate representation (`tools/cf-sys-gen/ir.json`).
 *   3. Emit:
 *      - `packages/cf_sys/types.generated.mbt`       (shared handles & data structs)
 *      - `packages/cf_sys/bindings_js.generated.mbt` (--target js direct `extern "js"`)
 *      - `packages/cf_sys/bindings_wasm_gc.generated.mbt` (--target wasm-gc `externref` + `wasm:js-string`)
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
  "resume",
  "method",
  "default",
  "namespace",
  "include",
  "ref",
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

function unwrapTypeNode(typeNode) {
  let t = typeNode;
  while (t && (ts.isParenthesizedTypeNode(t) || ts.isTypeOperatorNode(t))) {
    t = t.type;
  }
  return t;
}

function isNullishTypeNode(typeNode) {
  const t = unwrapTypeNode(typeNode);
  if (!t) return false;
  return (
    t.kind === ts.SyntaxKind.UndefinedKeyword ||
    t.kind === ts.SyntaxKind.NullKeyword ||
    (ts.isLiteralTypeNode(t) && t.literal.kind === ts.SyntaxKind.NullKeyword)
  );
}

function splitNullableUnion(typeNode) {
  const t = unwrapTypeNode(typeNode);
  if (!t) return { nullish: false, members: [] };
  if (ts.isUnionTypeNode(t)) {
    const members = [];
    let nullish = false;
    for (const raw of t.types) {
      if (isNullishTypeNode(raw)) {
        nullish = true;
      } else {
        members.push(unwrapTypeNode(raw));
      }
    }
    return { nullish, members };
  }
  if (isNullishTypeNode(t)) return { nullish: true, members: [] };
  return { nullish: false, members: [t] };
}

function literalValueFromTypeNode(typeNode) {
  const t = unwrapTypeNode(typeNode);
  if (!t || !ts.isLiteralTypeNode(t)) return null;
  const literal = t.literal;
  if (ts.isStringLiteral(literal)) return { base: "string", value: literal.text };
  if (ts.isNumericLiteral(literal)) return { base: "number", value: Number(literal.text) };
  if (
    ts.isPrefixUnaryExpression(literal) &&
    literal.operator === ts.SyntaxKind.MinusToken &&
    ts.isNumericLiteral(literal.operand)
  ) {
    return { base: "number", value: -Number(literal.operand.text) };
  }
  return null;
}

function extractLiteralUnionValues(typeNode) {
  const { nullish, members } = splitNullableUnion(typeNode);
  if (members.length === 0) return null;
  let base = null;
  const values = [];
  for (const member of members) {
    const lit = literalValueFromTypeNode(member);
    if (!lit) return null;
    if (base === null) base = lit.base;
    else if (base !== lit.base) return null;
    values.push(lit.value);
  }
  return { base, values, nullish };
}

function extractNamedLiteralUnion(name, typeAliasMap, visited) {
  visited = visited || new Set();
  if (visited.has(name)) return null;
  const decl = typeAliasMap.get(name);
  if (!decl) return null;
  visited.add(name);
  const direct = extractLiteralUnionValues(decl.type);
  if (direct) return direct;
  const t = unwrapTypeNode(decl.type);
  const { nullish, members } = splitNullableUnion(t);
  if (members.length === 1) {
    const only = unwrapTypeNode(members[0]);
    if (ts.isTypeReferenceNode(only) && ts.isIdentifier(only.typeName)) {
      const inner = extractNamedLiteralUnion(only.typeName.text, typeAliasMap, visited);
      if (inner) {
        return { ...inner, nullish: inner.nullish || nullish };
      }
    }
  }
  return null;
}

function pascalCaseIdent(text) {
  const tokens = String(text)
    .split(/[^A-Za-z0-9]+/)
    .filter(Boolean);
  let out = tokens.map((tok) => tok.charAt(0).toUpperCase() + tok.slice(1)).join("");
  if (!out) out = "Value";
  if (/^[0-9]/.test(out)) out = `V${out}`;
  return out;
}

function defaultEnumVariantName(value, base, fieldJsName) {
  if (base === "number") {
    const isAngle = /rotate|angle/i.test(fieldJsName || "");
    const text = String(value);
    const cleaned = text.startsWith("-")
      ? `Neg${text.slice(1).replace(/[^A-Za-z0-9_]/g, "_")}`
      : text.replace(/[^A-Za-z0-9_]/g, "_");
    return `${isAngle ? "Deg" : "N"}${cleaned}`;
  }
  let text = String(value);
  if (text.startsWith("image/")) text = text.slice("image/".length);
  return pascalCaseIdent(text);
}

function formatMbtDouble(value) {
  const n = Number(value);
  const s = String(n);
  return s.includes(".") || s.includes("e") || s.includes("E") ? s : `${s}.0`;
}

function registerLiteralEnum(enumMap, enumNames, enumVariants, union, opts) {
  const name = enumNames[opts.key] || opts.defaultName;
  if (enumMap.has(name)) return { kind: "enum", name };
  const overrides = enumVariants[name] || enumVariants[opts.key] || {};
  const used = new Set();
  const members = union.values.map((value) => {
    let variant =
      overrides[String(value)] ||
      defaultEnumVariantName(value, union.base, opts.fieldJsName);
    if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(variant)) {
      variant = pascalCaseIdent(variant);
    }
    let unique = variant;
    let suffix = 2;
    while (used.has(unique)) {
      unique = `${variant}${suffix}`;
      suffix++;
    }
    used.add(unique);
    return { name: unique, value };
  });
  enumMap.set(name, {
    name,
    base: union.base,
    doc: opts.doc || `TypeScript literal union \`${name}\`.`,
    members,
  });
  return { kind: "enum", name };
}

function parseOverrideType(spec, handleSet, dataStructSet, optionStructSet, enumMap) {
  optionStructSet = optionStructSet || new Set();
  if (spec && typeof spec === "object") {
    if (typeof spec.trait === "string") {
      return {
        kind: "trait",
        name: spec.trait,
        method: typeof spec.method === "string" ? spec.method : "to_js_attr",
      };
    }
    if (typeof spec.type === "string") {
      return parseOverrideType(spec.type, handleSet, dataStructSet, optionStructSet, enumMap);
    }
    return { kind: "js_value" };
  }
  spec = String(spec);
  if (spec.startsWith("trait:")) {
    return { kind: "trait", name: spec.slice(6), method: "to_js_attr" };
  }
  if (spec.startsWith("async:")) {
    return {
      kind: "async",
      inner: parseOverrideType(
        spec.slice(6),
        handleSet,
        dataStructSet,
        optionStructSet,
        enumMap,
      ),
    };
  }
  if (spec.endsWith("?")) {
    return {
      kind: "option",
      inner: parseOverrideType(
        spec.slice(0, -1),
        handleSet,
        dataStructSet,
        optionStructSet,
        enumMap,
      ),
    };
  }
  if (spec.endsWith("[]")) {
    return {
      kind: "array",
      inner: parseOverrideType(
        spec.slice(0, -2),
        handleSet,
        dataStructSet,
        optionStructSet,
        enumMap,
      ),
    };
  }
  switch (spec) {
    case "void":
    case "string":
    case "bool":
    case "double":
    case "int":
    case "bytes":
    case "json":
    case "js_value":
    case "string_map":
    case "headers_init":
      return { kind: spec };
    default:
      if (enumMap && enumMap.has(spec)) return { kind: "enum", name: spec };
      if (handleSet.has(spec)) return { kind: "handle", name: spec };
      if (dataStructSet.has(spec)) return { kind: "data", name: spec };
      if (optionStructSet.has(spec)) return { kind: "option_struct", name: spec };
      return { kind: "js_value" };
  }
}

function mapTsTypeNode(
  typeNode,
  ownerName,
  handleSet,
  dataStructSet,
  typeAliasMap,
  optionStructSet,
) {
  optionStructSet = optionStructSet || new Set();
  if (!typeNode) return { kind: "js_value" };
  if (ts.isParenthesizedTypeNode(typeNode)) {
    return mapTsTypeNode(
      typeNode.type,
      ownerName,
      handleSet,
      dataStructSet,
      typeAliasMap,
      optionStructSet,
    );
  }
  if (ts.isTypeOperatorNode(typeNode)) {
    return mapTsTypeNode(
      typeNode.type,
      ownerName,
      handleSet,
      dataStructSet,
      typeAliasMap,
      optionStructSet,
    );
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
  if (ts.isLiteralTypeNode(typeNode)) {
    if (ts.isStringLiteral(typeNode.literal)) return { kind: "string" };
    if (ts.isNumericLiteral(typeNode.literal)) return { kind: "double" };
    if (
      typeNode.literal.kind === ts.SyntaxKind.TrueKeyword ||
      typeNode.literal.kind === ts.SyntaxKind.FalseKeyword
    ) {
      return { kind: "bool" };
    }
  }
  if (ts.isArrayTypeNode(typeNode)) {
    let inner = mapTsTypeNode(
      typeNode.elementType,
      ownerName,
      handleSet,
      dataStructSet,
      typeAliasMap,
      optionStructSet,
    );
    if (inner.kind === "js_value") inner = { kind: "json" };
    return { kind: "array", inner };
  }
  if (ts.isTypeLiteralNode(typeNode)) {
    return { kind: "json" };
  }
  if (ts.isIntersectionTypeNode(typeNode)) {
    return { kind: "json" };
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
        inner: mapTsTypeNode(
          nonNull[0],
          ownerName,
          handleSet,
          dataStructSet,
          typeAliasMap,
          optionStructSet,
        ),
      };
    }
    if (nonNull.length === 1) {
      const inner = mapTsTypeNode(
        nonNull[0],
        ownerName,
        handleSet,
        dataStructSet,
        typeAliasMap,
        optionStructSet,
      );
      return nullable ? { kind: "option", inner } : inner;
    }
    // String literal union -> string
    if (
      nonNull.length > 0 &&
      nonNull.every((m) => ts.isLiteralTypeNode(m) && ts.isStringLiteral(m.literal))
    ) {
      return nullable ? { kind: "option", inner: { kind: "string" } } : { kind: "string" };
    }
    // Numeric literal union -> double
    if (
      nonNull.length > 0 &&
      nonNull.every((m) => ts.isLiteralTypeNode(m) && ts.isNumericLiteral(m.literal))
    ) {
      return nullable ? { kind: "option", inner: { kind: "double" } } : { kind: "double" };
    }
    return nullable ? { kind: "option", inner: { kind: "json" } } : { kind: "json" };
  }
  if (ts.isTypeReferenceNode(typeNode) && ts.isIdentifier(typeNode.typeName)) {
    const name = typeNode.typeName.text;
    if (name === "Promise" && typeNode.typeArguments && typeNode.typeArguments.length === 1) {
      return {
        kind: "async",
        inner: mapTsTypeNode(
          typeNode.typeArguments[0],
          ownerName,
          handleSet,
          dataStructSet,
          typeAliasMap,
          optionStructSet,
        ),
      };
    }
    if (
      (name === "Array" || name === "ReadonlyArray") &&
      typeNode.typeArguments &&
      typeNode.typeArguments.length === 1
    ) {
      let inner = mapTsTypeNode(
        typeNode.typeArguments[0],
        ownerName,
        handleSet,
        dataStructSet,
        typeAliasMap,
        optionStructSet,
      );
      if (inner.kind === "js_value") inner = { kind: "json" };
      return { kind: "array", inner };
    }
    if (name === "Key") return { kind: "string" };
    if (handleSet.has(name)) return { kind: "handle", name };
    if (dataStructSet.has(name)) return { kind: "data", name };
    if (optionStructSet.has(name)) return { kind: "option_struct", name };
    if (name === "Record" || name === "Partial") return { kind: "json" };
    if (typeAliasMap && typeAliasMap.has(name)) {
      return mapTsTypeNode(
        typeAliasMap.get(name).type,
        ownerName,
        handleSet,
        dataStructSet,
        typeAliasMap,
        optionStructSet,
      );
    }
    return { kind: "js_value" };
  }
  return { kind: "js_value" };
}

function collectTypeNodeMembers(typeNode) {
  if (!typeNode) return [];
  if (ts.isParenthesizedTypeNode(typeNode)) return collectTypeNodeMembers(typeNode.type);
  if (ts.isTypeLiteralNode(typeNode)) return Array.from(typeNode.members);
  if (ts.isIntersectionTypeNode(typeNode)) {
    return typeNode.types.flatMap((t) => collectTypeNodeMembers(t));
  }
  return [];
}

function resolveDeclMembers(decl, declMap, typeAliasMap, visited) {
  const out = [];
  if (ts.isInterfaceDeclaration(decl) || ts.isClassDeclaration(decl)) {
    if (decl.heritageClauses) {
      for (const clause of decl.heritageClauses) {
        if (clause.token !== ts.SyntaxKind.ExtendsKeyword) continue;
        for (const expr of clause.types) {
          let name = null;
          if (ts.isIdentifier(expr.expression)) name = expr.expression.text;
          else if (ts.isPropertyAccessExpression(expr.expression)) name = expr.expression.name.text;
          if (!name || visited.has(name)) continue;
          visited.add(name);
          const bases = declMap.get(name) || [];
          for (const base of bases) {
            out.push(...resolveDeclMembers(base, declMap, typeAliasMap, visited));
          }
          const alias = typeAliasMap.get(name);
          if (alias) out.push(...collectTypeNodeMembers(alias.type));
        }
      }
    }
    out.push(...decl.members);
  }
  return out;
}

function normalizeOptionStructFieldType(t, { preserveJsValue = false } = {}) {
  if (!t) return { kind: "json" };
  if (t.kind === "js_value" && !preserveJsValue) return { kind: "json" };
  if (t.kind === "option") {
    const inner = normalizeOptionStructFieldType(t.inner, { preserveJsValue });
    if (inner.kind === "option") return inner;
    return { kind: "option", inner };
  }
  if (t.kind === "array") {
    return { kind: "array", inner: normalizeOptionStructFieldType(t.inner, { preserveJsValue }) };
  }
  return t;
}

function resolveRelativeDtsPath(fromFile, specifier) {
  if (!specifier || !specifier.startsWith(".")) return null;
  const base = path.resolve(path.dirname(fromFile), specifier);
  const candidates = [base];
  if (base.endsWith(".mjs")) candidates.push(base.replace(/\.mjs$/, ".d.mts"));
  if (base.endsWith(".js")) candidates.push(base.replace(/\.js$/, ".d.ts"));
  if (base.endsWith(".cjs")) candidates.push(base.replace(/\.cjs$/, ".d.cts"));
  candidates.push(`${base}.d.mts`, `${base}.d.ts`);
  for (const c of candidates) {
    if (fs.existsSync(c) && fs.statSync(c).isFile()) return c;
  }
  return null;
}

function loadDtsDeclarations(entryPath, declMap, typeAliasMap, { only = null, allowOverwrite = true } = {}) {
  const visitedFiles = new Set();
  const onlySet = Array.isArray(only) ? new Set(only) : null;
  const resolvedEntry = path.resolve(entryPath);
  if (!fs.existsSync(resolvedEntry)) {
    throw new Error(`[cf-sys-gen] Missing declaration file: ${entryPath}`);
  }

  function visitFile(filePath, canOverwrite) {
    const resolved = path.resolve(filePath);
    if (visitedFiles.has(resolved) || !fs.existsSync(resolved)) return null;
    visitedFiles.add(resolved);
    const sourceText = fs.readFileSync(resolved, "utf8");
    const sf = ts.createSourceFile(resolved, sourceText, ts.ScriptTarget.Latest, true, ts.ScriptKind.TS);

    const referencedFiles = [];
    function collect(node) {
      if (
        (ts.isImportDeclaration(node) || ts.isExportDeclaration(node)) &&
        node.moduleSpecifier &&
        ts.isStringLiteral(node.moduleSpecifier)
      ) {
        const nextFile = resolveRelativeDtsPath(resolved, node.moduleSpecifier.text);
        if (nextFile) referencedFiles.push(nextFile);
      }
      if (ts.isInterfaceDeclaration(node) || ts.isClassDeclaration(node)) {
        if (node.name) {
          const name = node.name.text;
          if ((!onlySet || onlySet.has(name)) && (canOverwrite || (!declMap.has(name) && !typeAliasMap.has(name)))) {
            const list = declMap.get(name) || [];
            list.push(node);
            declMap.set(name, list);
          }
        }
      } else if (ts.isTypeAliasDeclaration(node)) {
        const name = node.name.text;
        if ((!onlySet || onlySet.has(name)) && (canOverwrite || (!declMap.has(name) && !typeAliasMap.has(name)))) {
          typeAliasMap.set(name, node);
        }
      }
      ts.forEachChild(node, collect);
    }
    collect(sf);

    for (const nextFile of referencedFiles) {
      visitFile(nextFile, false);
    }
    return sf;
  }

  return visitFile(resolvedEntry, allowOverwrite);
}

function extractIr(manifest) {
  const dtsPath = path.resolve(ROOT, manifest.sourceDts);
  const declMap = new Map();
  const typeAliasMap = new Map();
  const sf = loadDtsDeclarations(dtsPath, declMap, typeAliasMap, { allowOverwrite: true });

  for (const extra of manifest.extraSourceDts || []) {
    const extraPath = path.resolve(ROOT, typeof extra === "string" ? extra : extra.path);
    const only = typeof extra === "object" && extra ? extra.only : null;
    loadDtsDeclarations(extraPath, declMap, typeAliasMap, { only, allowOverwrite: false });
  }

  const handleSet = new Set(Object.keys(manifest.interfaces));
  const extraDataStructs = manifest.extraDataStructs || [];
  const dataStructSet = new Set([
    ...(manifest.dataStructs || []),
    ...extraDataStructs.map((entry) => entry.name),
  ]);
  const optionStructNames = (manifest.optionStructs || []).map((entry) =>
    typeof entry === "string" ? entry : entry.name,
  );
  const extraOptionStructs = manifest.extraOptionStructs || [];
  const optionStructSet = new Set([
    ...optionStructNames,
    ...extraOptionStructs.map((entry) => entry.name),
  ]);
  const enumMap = new Map();
  const enumNames = manifest.enumNames || {};
  const enumVariants = manifest.enumVariants || {};

  for (const [enumName, cfg] of Object.entries(manifest.extraEnums || {})) {
    const base = cfg.base || "string";
    const members = [];
    if (Array.isArray(cfg.members)) {
      for (const m of cfg.members) {
        if (typeof m === "string") {
          members.push({ name: m, value: m });
        } else {
          members.push({ name: m.name, value: m.value });
        }
      }
    } else {
      for (const [value, name] of Object.entries(cfg.members || {})) {
        members.push({
          name,
          value: base === "number" ? Number(value) : value,
        });
      }
    }
    enumMap.set(enumName, {
      name: enumName,
      base,
      doc: cfg.doc || `TypeScript literal union \`${enumName}\`.`,
      members,
    });
  }

  function classifyStructFieldType(typeNode, ownerName, fieldJsName) {
    const split = splitNullableUnion(typeNode);
    if (split.members.length === 1) {
      const only = unwrapTypeNode(split.members[0]);
      if (ts.isTypeReferenceNode(only) && ts.isIdentifier(only.typeName)) {
        const aliasName = only.typeName.text;
        const aliasUnion = extractNamedLiteralUnion(aliasName, typeAliasMap);
        if (aliasUnion) {
          const aliasDecl = typeAliasMap.get(aliasName);
          const doc = aliasDecl ? extractJsDoc(aliasDecl, sf) : "";
          const enumType = registerLiteralEnum(enumMap, enumNames, enumVariants, aliasUnion, {
            key: aliasName,
            defaultName: aliasName,
            fieldJsName,
            doc,
          });
          const isOption = split.nullish || aliasUnion.nullish;
          return isOption ? { kind: "option", inner: enumType } : enumType;
        }
      }
    }
    const inlineUnion = extractLiteralUnionValues(typeNode);
    if (inlineUnion) {
      const key = `${ownerName}.${fieldJsName}`;
      const defaultName = `${ownerName}${pascalCaseIdent(fieldJsName)}`;
      const enumType = registerLiteralEnum(enumMap, enumNames, enumVariants, inlineUnion, {
        key,
        defaultName,
        fieldJsName,
        doc: "",
      });
      return inlineUnion.nullish ? { kind: "option", inner: enumType } : enumType;
    }
    return mapTsTypeNode(
      typeNode,
      ownerName,
      handleSet,
      dataStructSet,
      typeAliasMap,
      optionStructSet,
    );
  }

  function assignTraitTypeParams(params) {
    const symbols = ["V", "W", "X", "Y", "Z"];
    const typeParams = [];
    const visit = (t) => {
      if (!t || typeof t !== "object") return;
      if (t.kind === "trait") {
        const symbol = symbols[typeParams.length] || `V${typeParams.length + 1}`;
        t.symbol = symbol;
        typeParams.push({ symbol, trait: t.name });
      } else if (t.kind === "option" || t.kind === "array") {
        visit(t.inner);
      }
    };
    for (const p of params) visit(p.type);
    return typeParams;
  }

  function buildSpecParams(paramSpecs, ownerName) {
    const params = [];
    for (let idx = 0; idx < (paramSpecs || []).length; idx++) {
      const p = paramSpecs[idx];
      const jsName = p.jsName || p.name || `arg${idx}`;
      const mbtName = safeMbtIdent(p.moonbitName || p.name || jsName);
      const optional = Boolean(p.optional) || /^\s*.*\?\s*$/.test(String(p.type || ""));
      let t = parseOverrideType(
        p.type !== undefined ? p.type : "js_value",
        handleSet,
        dataStructSet,
        optionStructSet,
        enumMap,
      );
      if (optional && t.kind !== "option") t = { kind: "option", inner: t };
      params.push({
        jsName,
        mbtName,
        optional,
        rest: false,
        type: t,
        jsIndex: idx,
      });
    }
    return params;
  }

  function buildParams(
    sig,
    ifaceName,
    paramTypeOverrides,
    fixedArgs,
    paramNameOverrides,
  ) {
    const params = [];
    const fixed = fixedArgs || {};
    const nameOverrides = paramNameOverrides || {};
    sig.parameters.forEach((p, idx) => {
      if (Object.prototype.hasOwnProperty.call(fixed, String(idx))) return;
      const pName = getPropertyNameText(p.name) || `arg${idx}`;
      const optional = Boolean(p.questionToken);
      let t = paramTypeOverrides[pName]
        ? parseOverrideType(
            paramTypeOverrides[pName],
            handleSet,
            dataStructSet,
            optionStructSet,
            enumMap,
          )
        : mapTsTypeNode(
            p.type,
            ifaceName,
            handleSet,
            dataStructSet,
            typeAliasMap,
            optionStructSet,
          );
      if (optional && t.kind !== "option") t = { kind: "option", inner: t };
      const mbtNameOverride =
        nameOverrides[pName] !== undefined ? nameOverrides[pName] : nameOverrides[String(idx)];
      params.push({
        jsName: pName,
        mbtName: safeMbtIdent(mbtNameOverride || pName),
        optional,
        rest: Boolean(p.dotDotDotToken),
        type: t,
        jsIndex: idx,
      });
    });
    return params;
  }

  // Extract data structs (interfaces, classes, type aliases, intersections & unions)
  const dataStructOverrides = manifest.dataStructOverrides || {};

  function extractLiteralKeysFromTypeNode(typeNode) {
    const t = unwrapTypeNode(typeNode);
    if (!t) return null;
    if (ts.isLiteralTypeNode(t) && ts.isStringLiteral(t.literal)) {
      return new Set([t.literal.text]);
    }
    if (ts.isUnionTypeNode(t)) {
      const keys = new Set();
      for (const member of t.types) {
        const m = unwrapTypeNode(member);
        if (ts.isLiteralTypeNode(m) && ts.isStringLiteral(m.literal)) {
          keys.add(m.literal.text);
        } else {
          return null;
        }
      }
      return keys;
    }
    return null;
  }

  function collectTypeNodeBranches(typeNode, visited) {
    const t = unwrapTypeNode(typeNode);
    if (!t) return [];
    if (ts.isUnionTypeNode(t)) {
      const branches = [];
      for (const member of t.types) {
        if (isNullishTypeNode(member)) continue;
        branches.push(...collectTypeNodeBranches(member, visited));
      }
      return branches;
    }
    if (ts.isIntersectionTypeNode(t)) {
      let branches = [[]];
      for (const part of t.types) {
        const partBranches = collectTypeNodeBranches(part, visited);
        if (partBranches.length === 0) continue;
        const next = [];
        for (const b of branches) {
          for (const pb of partBranches) {
            next.push([...b, ...pb]);
          }
        }
        branches = next;
      }
      return branches;
    }
    if (ts.isTypeLiteralNode(t)) {
      return [Array.from(t.members).map((member) => ({ member }))];
    }
    if (ts.isTypeReferenceNode(t) && ts.isIdentifier(t.typeName)) {
      const name = t.typeName.text;
      if (name === "Partial" || name === "Required" || name === "Pick" || name === "Omit") {
        if (!t.typeArguments || t.typeArguments.length === 0) return [];
        let branches = collectTypeNodeBranches(t.typeArguments[0], visited);
        if (name === "Partial") {
          return branches.map((branch) =>
            branch.map((entry) => ({ ...entry, forceOptional: true })),
          );
        }
        if (name === "Required") {
          return branches.map((branch) =>
            branch.map((entry) => ({ ...entry, forceOptional: false })),
          );
        }
        const keys = t.typeArguments[1]
          ? extractLiteralKeysFromTypeNode(t.typeArguments[1])
          : null;
        if (!keys) return branches;
        return branches.map((branch) =>
          branch.filter((entry) => {
            const jsName = ts.isPropertySignature(entry.member)
              ? getPropertyNameText(entry.member.name)
              : null;
            if (!jsName) return false;
            return name === "Pick" ? keys.has(jsName) : !keys.has(jsName);
          }),
        );
      }
      if (name === "Record") return [];
      if (visited.has(name)) return [];
      const nextVisited = new Set(visited);
      nextVisited.add(name);
      const decls = declMap.get(name) || [];
      const alias = typeAliasMap.get(name);
      if (decls.length === 0 && !alias) return [];
      const branches = [];
      if (decls.length > 0) {
        const members = [];
        for (const decl of decls) {
          members.push(
            ...resolveDeclMembers(decl, declMap, typeAliasMap, new Set(nextVisited)),
          );
        }
        branches.push(members.map((member) => ({ member, sourceName: name })));
      }
      if (alias) {
        branches.push(...collectTypeNodeBranches(alias.type, nextVisited));
      }
      return branches;
    }
    return [];
  }

  function mergeDataFieldTypes(a, b) {
    if (!a) return b;
    if (!b) return a;
    if (JSON.stringify(a) === JSON.stringify(b)) return a;
    if (a.kind === "js_value") return b;
    if (b.kind === "js_value") return a;
    if (a.kind === "option" && b.kind === "option") {
      return { kind: "option", inner: mergeDataFieldTypes(a.inner, b.inner) };
    }
    if (a.kind === "option") {
      const merged = mergeDataFieldTypes(a.inner, b);
      return merged === a.inner ? a : { kind: "option", inner: merged };
    }
    if (b.kind === "option") {
      const merged = mergeDataFieldTypes(a, b.inner);
      return merged === b.inner ? b : { kind: "option", inner: merged };
    }
    if (a.kind === "array" && b.kind === "array") {
      return { kind: "array", inner: mergeDataFieldTypes(a.inner, b.inner) };
    }
    if (a.kind === "json" || b.kind === "json") return { kind: "json" };
    if (a.kind === b.kind) {
      if (
        a.kind === "data" ||
        a.kind === "handle" ||
        a.kind === "enum" ||
        a.kind === "option_struct" ||
        a.kind === "trait"
      ) {
        return a.name === b.name ? a : { kind: "json" };
      }
      return a;
    }
    if (
      (a.kind === "string" && b.kind === "enum") ||
      (a.kind === "enum" && b.kind === "string")
    ) {
      return { kind: "string" };
    }
    return { kind: "json" };
  }

  const dataStructs = [];
  for (const structName of manifest.dataStructs || []) {
    const decls = declMap.get(structName) || [];
    const aliasDecl = typeAliasMap.get(structName);
    if (decls.length === 0 && !aliasDecl) {
      throw new Error(`Data struct "${structName}" not found in ${manifest.sourceDts}`);
    }
    const overrides = dataStructOverrides[structName] || {};
    let branches = [];
    if (decls.length > 0) {
      const members = [];
      for (const decl of decls) {
        members.push(
          ...resolveDeclMembers(decl, declMap, typeAliasMap, new Set([structName])),
        );
      }
      branches.push(members.map((member) => ({ member, sourceName: structName })));
    }
    if (aliasDecl) {
      branches.push(...collectTypeNodeBranches(aliasDecl.type, new Set([structName])));
    }
    if (branches.length === 0) branches = [[]];
    const totalBranches = branches.length;
    const order = [];
    const occurrences = new Map();
    for (let bIdx = 0; bIdx < branches.length; bIdx++) {
      const seenInBranch = new Set();
      for (const entry of branches[bIdx]) {
        const member = entry.member;
        if (!ts.isPropertySignature(member)) continue;
        const jsName = getPropertyNameText(member.name);
        if (!jsName || seenInBranch.has(jsName)) continue;
        seenInBranch.add(jsName);
        if (!occurrences.has(jsName)) {
          order.push(jsName);
          occurrences.set(jsName, []);
        }
        occurrences.get(jsName).push({
          member,
          forceOptional: entry.forceOptional,
          sourceName: entry.sourceName,
          branchIndex: bIdx,
        });
      }
    }
    const fields = [];
    for (const jsName of order) {
      const occs = occurrences.get(jsName) || [];
      let override = overrides[jsName];
      if (override === undefined) {
        for (const occ of occs) {
          const srcOverrides = occ.sourceName
            ? dataStructOverrides[occ.sourceName]
            : undefined;
          if (srcOverrides && srcOverrides[jsName] !== undefined) {
            override = srcOverrides[jsName];
            break;
          }
        }
      }
      if (override === "skip") continue;
      if (override && typeof override === "object" && override.skip === true) continue;
      let optional = occs.length < totalBranches;
      let baseType = null;
      const hasTypeOverride =
        override !== undefined &&
        override !== null &&
        (typeof override === "string" ||
          (typeof override === "object" &&
            (override.type !== undefined || override.trait !== undefined)));
      for (const occ of occs) {
        if (occ.member.questionToken) optional = true;
        if (occ.forceOptional === true) optional = true;
        if (occ.forceOptional === false) optional = false;
        let t;
        if (hasTypeOverride) {
          t = parseOverrideType(
            override,
            handleSet,
            dataStructSet,
            optionStructSet,
            enumMap,
          );
        } else {
          t = classifyStructFieldType(occ.member.type, structName, jsName);
        }
        t = normalizeOptionStructFieldType(t);
        baseType = mergeDataFieldTypes(baseType, t);
      }
      if (
        override &&
        typeof override === "object" &&
        override.optional === true
      ) {
        optional = true;
      }
      if (
        override &&
        typeof override === "object" &&
        override.optional === false
      ) {
        optional = false;
      }
      if (!baseType) baseType = { kind: "json" };
      baseType = normalizeOptionStructFieldType(baseType);
      if (optional) {
        if (baseType.kind !== "option") {
          baseType = { kind: "option", inner: baseType };
        } else if (baseType.inner.kind === "option") {
          baseType = baseType.inner;
        }
      }
      const mbtName =
        override &&
        typeof override === "object" &&
        (override.mbtName || override.name)
          ? safeMbtIdent(override.mbtName || override.name)
          : safeMbtIdent(jsName);
      fields.push({
        jsName,
        mbtName,
        optional,
        type: baseType,
        default:
          override &&
          typeof override === "object" &&
          typeof override.default === "string"
            ? override.default
            : undefined,
      });
    }
    dataStructs.push({
      name: structName,
      doc: extractJsDoc(decls[0] || aliasDecl, sf),
      fields,
    });
  }

  for (const extra of extraDataStructs) {
    const fields = [];
    const seen = new Set();
    for (const f of extra.fields || []) {
      const jsName = f.jsName || f.name;
      if (!jsName || seen.has(jsName)) continue;
      seen.add(jsName);
      const mbtName = safeMbtIdent(f.mbtName || f.name || jsName);
      let fieldType = parseOverrideType(
        f.type !== undefined ? f.type : "json",
        handleSet,
        dataStructSet,
        optionStructSet,
        enumMap,
      );
      fieldType = normalizeOptionStructFieldType(fieldType);
      const optional = f.optional !== undefined ? Boolean(f.optional) : fieldType.kind === "option";
      if (optional && fieldType.kind !== "option") {
        fieldType = { kind: "option", inner: fieldType };
      }
      fields.push({
        jsName,
        mbtName,
        optional,
        type: fieldType,
        default: typeof f.default === "string" ? f.default : undefined,
      });
    }
    dataStructs.push({
      name: extra.name,
      doc: extra.doc || `Cloudflare \`${extra.name}\` data structure.`,
      fields,
    });
  }

  // Extract option structs (interfaces, classes, and `type X = { ... }` aliases)
  const optionStructs = [];
  const optionStructOverrides = manifest.optionStructOverrides || {};
  for (const structName of optionStructNames) {
    const decls = declMap.get(structName) || [];
    const aliasDecl = typeAliasMap.get(structName);
    if (decls.length === 0 && !aliasDecl) {
      throw new Error(`Option struct "${structName}" not found in ${manifest.sourceDts}`);
    }
    const members = [];
    const visited = new Set([structName]);
    for (const decl of decls) {
      members.push(...resolveDeclMembers(decl, declMap, typeAliasMap, visited));
    }
    if (aliasDecl) members.push(...collectTypeNodeMembers(aliasDecl.type));
    const fields = [];
    const seen = new Set();
    const overrides = optionStructOverrides[structName] || {};
    for (const member of members) {
      if (!ts.isPropertySignature(member)) continue;
      const jsName = getPropertyNameText(member.name);
      if (!jsName || seen.has(jsName)) continue;
      seen.add(jsName);
      const override = overrides[jsName];
      if (override === "skip") continue;
      if (override && typeof override === "object" && override.skip === true) continue;
      const hasTypeOverride =
        override !== undefined &&
        override !== null &&
        (typeof override === "string" ||
          (typeof override === "object" &&
            (override.type !== undefined || override.trait !== undefined)));
      let optional = Boolean(member.questionToken);
      if (
        override &&
        typeof override === "object" &&
        override.optional === true
      ) {
        optional = true;
      }
      if (
        override &&
        typeof override === "object" &&
        override.optional === false
      ) {
        optional = false;
      }
      let fieldType;
      if (hasTypeOverride) {
        fieldType = parseOverrideType(
          override,
          handleSet,
          dataStructSet,
          optionStructSet,
          enumMap,
        );
      } else {
        fieldType = classifyStructFieldType(member.type, structName, jsName);
      }
      fieldType = normalizeOptionStructFieldType(fieldType, {
        preserveJsValue: hasTypeOverride,
      });
      if (optional) {
        if (fieldType.kind !== "option") {
          fieldType = { kind: "option", inner: fieldType };
        } else if (fieldType.inner.kind === "option") {
          fieldType = fieldType.inner;
        }
      }
      const mbtName =
        override &&
        typeof override === "object" &&
        (override.mbtName || override.name)
          ? safeMbtIdent(override.mbtName || override.name)
          : safeMbtIdent(jsName);
      fields.push({
        jsName,
        mbtName,
        required: fieldType.kind !== "option",
        type: fieldType,
      });
    }
    optionStructs.push({
      name: structName,
      doc: extractJsDoc(decls[0] || aliasDecl, sf),
      fields,
    });
  }

  for (const extra of extraOptionStructs) {
    const fields = [];
    const seen = new Set();
    for (const f of extra.fields || []) {
      const jsName = f.jsName || f.name;
      if (!jsName || seen.has(jsName)) continue;
      seen.add(jsName);
      const mbtName = safeMbtIdent(f.mbtName || f.name || jsName);
      let fieldType = parseOverrideType(
        f.type !== undefined ? f.type : "json",
        handleSet,
        dataStructSet,
        optionStructSet,
        enumMap,
      );
      fieldType = normalizeOptionStructFieldType(fieldType, {
        preserveJsValue: true,
      });
      let required = f.required !== undefined ? Boolean(f.required) : fieldType.kind !== "option";
      if (!required) {
        if (fieldType.kind !== "option") {
          fieldType = { kind: "option", inner: fieldType };
        } else if (fieldType.inner.kind === "option") {
          fieldType = fieldType.inner;
        }
      }
      fields.push({
        jsName,
        mbtName,
        required,
        type: fieldType,
      });
    }
    optionStructs.push({
      name: extra.name,
      doc: extra.doc || `Cloudflare \`${extra.name}\` options struct.`,
      fields,
    });
  }

  // Extract interfaces / classes (and type aliases with object/intersection members)
  const interfaces = [];
  for (const [ifaceName, cfg] of Object.entries(manifest.interfaces)) {
    const decls = declMap.get(ifaceName) || [];
    const aliasDecl = typeAliasMap.get(ifaceName);
    if (decls.length === 0 && !aliasDecl) {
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
    const allMembers = [];
    const visited = new Set([ifaceName]);
    for (const decl of decls) {
      allMembers.push(...resolveDeclMembers(decl, declMap, typeAliasMap, visited));
    }
    if (aliasDecl) allMembers.push(...collectTypeNodeMembers(aliasDecl.type));

    for (const member of allMembers) {
      if (
        ts.isPropertySignature(member) ||
        ts.isPropertyDeclaration(member) ||
        ts.isGetAccessorDeclaration(member)
      ) {
        const jsName = getPropertyNameText(member.name);
        if (!jsName || skipProperties.has(jsName) || seenProps.has(jsName)) continue;
        seenProps.add(jsName);
        const pCfg = propCfgs[jsName] || {};
        const retType = pCfg.type
          ? parseOverrideType(
              pCfg.type,
              handleSet,
              dataStructSet,
              optionStructSet,
              enumMap,
            )
          : mapTsTypeNode(
              member.type,
              ifaceName,
              handleSet,
              dataStructSet,
              typeAliasMap,
              optionStructSet,
            );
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

    for (const [jsName, sigs] of methodsByJsName.entries()) {
      if (overloadRules[jsName]) {
        for (const rule of overloadRules[jsName]) {
          let matched;
          if (rule.match) {
            matched = sigs.find((sig) => {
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
          } else {
            const idx =
              typeof rule.overloadIndex === "number"
                ? Math.max(0, Math.min(rule.overloadIndex, sigs.length - 1))
                : 0;
            matched = sigs[idx];
          }
          const fixedArgs = rule.fixedArgs || {};
          const params = buildParams(
            matched,
            ifaceName,
            rule.paramTypes || {},
            fixedArgs,
            rule.paramNames || {},
          );
          const typeParams = assignTraitTypeParams(params);
          const returnType = rule.returnType
            ? parseOverrideType(
                rule.returnType,
                handleSet,
                dataStructSet,
                optionStructSet,
                enumMap,
              )
            : mapTsTypeNode(
                matched.type,
                ifaceName,
                handleSet,
                dataStructSet,
                typeAliasMap,
                optionStructSet,
              );
          methods.push({
            jsName,
            mbtName: rule.name,
            doc: rule.doc || extractJsDoc(matched, sf),
            params,
            typeParams,
            fixedArgs,
            totalJsArity: matched.parameters.length,
            returnType,
          });
        }
        continue;
      }

      if (seenMethods.has(jsName)) continue;
      seenMethods.add(jsName);
      const mCfg = methodCfgs[jsName] || {};
      const sigIndex =
        typeof mCfg.overloadIndex === "number"
          ? Math.max(0, Math.min(mCfg.overloadIndex, sigs.length - 1))
          : 0;
      const sig = sigs[sigIndex];
      const paramTypeOverrides = mCfg.paramTypes || {};
      const params = buildParams(
        sig,
        ifaceName,
        paramTypeOverrides,
        {},
        mCfg.paramNames || {},
      );
      const typeParams = assignTraitTypeParams(params);
      const returnType = mCfg.returnType
        ? parseOverrideType(
            mCfg.returnType,
            handleSet,
            dataStructSet,
            optionStructSet,
            enumMap,
          )
        : mapTsTypeNode(
            sig.type,
            ifaceName,
            handleSet,
            dataStructSet,
            typeAliasMap,
            optionStructSet,
          );
      methods.push({
        jsName,
        mbtName: mCfg.name || safeMbtIdent(jsName),
        doc: extractJsDoc(sig, sf),
        params,
        typeParams,
        fixedArgs: {},
        totalJsArity: sig.parameters.length,
        returnType,
      });
    }

    const constructors = (cfg.constructors || []).map((c) => {
      const params = buildSpecParams(c.params || [], ifaceName);
      const typeParams = assignTraitTypeParams(params);
      return {
        jsName: "constructor",
        mbtName: safeMbtIdent(c.name || "new"),
        doc: c.doc || "",
        module: c.module || null,
        exportName: c.exportName || ifaceName,
        params,
        typeParams,
        fixedArgs: {},
        totalJsArity: params.length,
        returnType: { kind: "handle", name: ifaceName },
      };
    });

    const staticMethods = (cfg.staticMethods || []).map((m) => {
      const params = buildSpecParams(m.params || [], ifaceName);
      const typeParams = assignTraitTypeParams(params);
      const fixedArgs = m.fixedArgs || {};
      let totalJsArity = params.length;
      for (const key of Object.keys(fixedArgs)) {
        totalJsArity = Math.max(totalJsArity, Number(key) + 1);
      }
      if (typeof m.totalJsArity === "number") totalJsArity = m.totalJsArity;
      return {
        jsName: m.jsName || m.name,
        mbtName: safeMbtIdent(m.moonbitName || m.name),
        doc: m.doc || "",
        params,
        typeParams,
        fixedArgs,
        totalJsArity,
        returnType: m.returnType
          ? parseOverrideType(
              m.returnType,
              handleSet,
              dataStructSet,
              optionStructSet,
              enumMap,
            )
          : { kind: "js_value" },
      };
    });

    interfaces.push({
      name: ifaceName,
      doc: extractJsDoc(decls[0] || aliasDecl, sf),
      properties,
      methods,
      constructors,
      staticMethods,
    });
  }

  const globalFunctions = (manifest.globalFunctions || []).map((g) => {
    const params = buildSpecParams(g.params || [], "Global");
    const typeParams = assignTraitTypeParams(params);
    const fixedArgs = g.fixedArgs || {};
    let totalJsArity = params.length;
    for (const key of Object.keys(fixedArgs)) {
      totalJsArity = Math.max(totalJsArity, Number(key) + 1);
    }
    if (typeof g.totalJsArity === "number") totalJsArity = g.totalJsArity;
    return {
      jsName: g.global || g.jsName,
      mbtName: safeMbtIdent(g.moonbitName || g.name),
      doc: g.doc || "",
      params,
      typeParams,
      fixedArgs,
      totalJsArity,
      returnType: g.returnType
        ? parseOverrideType(
            g.returnType,
            handleSet,
            dataStructSet,
            optionStructSet,
            enumMap,
          )
        : { kind: "js_value" },
    };
  });

  const globalSingletons = (manifest.globalSingletons || []).map((g) => ({
    global: g.global,
    moonbitName: safeMbtIdent(g.moonbitName || g.global || g.name),
    type: g.type,
    doc: g.doc || "",
  }));

  return {
    version: 1,
    sourceDts: manifest.sourceDts,
    singletons: manifest.singletons || [],
    globalSingletons,
    globalFunctions,
    envBindings: manifest.envBindings || [],
    enums: Array.from(enumMap.values()),
    dataStructs,
    optionStructs,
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
    case "bytes":
      return "Bytes";
    case "json":
      return "Json";
    case "js_value":
      return "JsValue";
    case "string_map":
      return "Map[String, String]";
    case "headers_init":
      return "Array[(String, String)]";
    case "handle":
      return t.name;
    case "data":
      return t.name;
    case "enum":
      return t.name;
    case "option_struct":
      return t.name;
    case "array":
      return `Array[${mbtType(t.inner)}]`;
    case "option":
      return `${mbtType(t.inner)}?`;
    case "async":
      return mbtType(t.inner);
    case "trait":
      return t.symbol || "V";
    default:
      throw new Error(`Unsupported IR type: ${JSON.stringify(t)}`);
  }
}

function mbtTypeParams(typeParams) {
  if (!typeParams || typeParams.length === 0) return "";
  return `[${typeParams.map((tp) => `${tp.symbol} : ${tp.trait}`).join(", ")}]`;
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
    case "enum":
    case "option_struct":
    case "array":
    case "option":
    case "trait":
      return "JsValue";
    default:
      return "JsValue";
  }
}

function valueToJsValueExpr(expr, t) {
  switch (t.kind) {
    case "void":
      return "js_undefined()";
    case "string":
      return `js_from_string(${expr})`;
    case "bool":
      return `js_from_bool(${expr})`;
    case "double":
      return `js_from_double(${expr})`;
    case "int":
      return `js_from_int(${expr})`;
    case "bytes":
      return `js_from_bytes(${expr})`;
    case "json":
      return `json_to_js(${expr})`;
    case "js_value":
      return expr;
    case "string_map":
      return `string_map_to_js(${expr})`;
    case "headers_init":
      return `headers_init_to_js(${expr})`;
    case "handle":
      return `${t.name}::as_js_value(${expr})`;
    case "data":
    case "enum":
      return `json_to_js(ToJson::to_json(${expr}))`;
    case "option_struct":
      return `${expr}.to_js_value()`;
    case "array":
      if (t.inner.kind === "handle") {
        return `js_array_from_values(${expr}.map(fn(__v) { ${t.inner.name}::as_js_value(__v) }))`;
      }
      if (t.inner.kind === "js_value") {
        return `js_array_from_values(${expr})`;
      }
      if (t.inner.kind === "option_struct") {
        return `js_array_from_values(${expr}.map((__v) => __v.to_js_value()))`;
      }
      if (t.inner.kind === "double") {
        return `js_array_from_values(${expr}.map(fn(__v) { js_from_double(__v) }))`;
      }
      if (t.inner.kind === "string") {
        return `js_array_from_values(${expr}.map(fn(__v) { js_from_string(__v) }))`;
      }
      if (t.inner.kind === "option") {
        const innerVal = valueToJsValueExpr("v", t.inner.inner);
        return `js_array_from_values(${expr}.map((__v) => match __v { Some(v) => ${innerVal}; None => js_null() }))`;
      }
      return `json_to_js(ToJson::to_json(${expr}))`;
    case "trait":
      if (t.name === "ToJson") return `json_to_js(ToJson::to_json(${expr}))`;
      return `${t.name}::${t.method || "to_js_attr"}(${expr})`;
    case "option":
      return `match ${expr} { Some(v) => ${valueToJsValueExpr("v", t.inner)}; None => js_undefined() }`;
    default:
      return expr;
  }
}

function valueToJsValueExprCanRaise(t, raisingOptionStructs) {
  switch (t.kind) {
    case "string":
    case "bool":
    case "double":
    case "int":
    case "bytes":
    case "js_value":
    case "string_map":
    case "headers_init":
    case "handle":
      return false;
    case "json":
    case "data":
    case "enum":
    case "trait":
      return true;
    case "option_struct":
      return raisingOptionStructs.has(t.name);
    case "array":
      if (
        t.inner.kind === "handle" ||
        t.inner.kind === "js_value" ||
        t.inner.kind === "double" ||
        t.inner.kind === "string"
      ) {
        return false;
      }
      if (t.inner.kind === "option_struct") {
        return raisingOptionStructs.has(t.inner.name);
      }
      if (t.inner.kind === "option") {
        return valueToJsValueExprCanRaise(t.inner.inner, raisingOptionStructs);
      }
      return true;
    case "option":
      return valueToJsValueExprCanRaise(t.inner, raisingOptionStructs);
    default:
      return false;
  }
}

function computeRaisingOptionStructs(optionStructs) {
  const raising = new Set();
  let changed = true;
  while (changed) {
    changed = false;
    for (const st of optionStructs || []) {
      if (raising.has(st.name)) continue;
      if (st.fields.some((f) => valueToJsValueExprCanRaise(f.type, raising))) {
        raising.add(st.name);
        changed = true;
      }
    }
  }
  return raising;
}

function typeSupportsToJson(t) {
  switch (t.kind) {
    case "void":
    case "string":
    case "bool":
    case "double":
    case "int":
    case "json":
    case "string_map":
    case "headers_init":
    case "data":
    case "enum":
    case "option_struct":
      return true;
    case "array":
    case "option":
      return typeSupportsToJson(t.inner);
    case "trait":
      return t.name === "ToJson";
    default:
      return false;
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
    case "bytes":
      return `js_from_bytes(${expr})`;
    case "string_map":
      return `string_map_to_js(${expr})`;
    case "headers_init":
      return `headers_init_to_js(${expr})`;
    case "data":
    case "enum":
      return `json_to_js(ToJson::to_json(${expr}))`;
    case "option_struct":
      return `${expr}.to_js_value()`;
    case "array":
      if (t.inner.kind === "handle") {
        return `js_array_from_values(${expr}.map(fn(__v) { ${t.inner.name}::as_js_value(__v) }))`;
      }
      if (t.inner.kind === "js_value") {
        return `js_array_from_values(${expr})`;
      }
      if (t.inner.kind === "option_struct") {
        return `js_array_from_values(${expr}.map((__v) => __v.to_js_value()))`;
      }
      if (t.inner.kind === "double") {
        return `js_array_from_values(${expr}.map(fn(__v) { js_from_double(__v) }))`;
      }
      if (t.inner.kind === "string") {
        return `js_array_from_values(${expr}.map(fn(__v) { js_from_string(__v) }))`;
      }
      if (t.inner.kind === "option") {
        const innerVal = valueToJsValueExpr("v", t.inner.inner);
        return `js_array_from_values(${expr}.map((__v) => match __v { Some(v) => ${innerVal}; None => js_null() }))`;
      }
      return `json_to_js(ToJson::to_json(${expr}))`;
    case "trait":
      if (t.name === "ToJson") return `json_to_js(ToJson::to_json(${expr}))`;
      return `${t.name}::${t.method || "to_js_attr"}(${expr})`;
    case "option": {
      const inner = t.inner;
      if (inner.kind === "json") return `json_opt_to_js(${expr})`;
      if (inner.kind === "bytes") {
        return `match ${expr} { Some(v) => js_from_bytes(v); None => js_undefined() }`;
      }
      if (inner.kind === "string") return `string_opt_to_js(${expr})`;
      if (inner.kind === "js_value") return `js_opt_to_js(${expr})`;
      if (inner.kind === "string_map") {
        return `match ${expr} { Some(v) => string_map_to_js(v); None => js_undefined() }`;
      }
      if (inner.kind === "headers_init") {
        return `match ${expr} { Some(v) => headers_init_to_js(v); None => js_undefined() }`;
      }
      if (inner.kind === "option_struct") {
        return `match ${expr} { Some(v) => v.to_js_value(); None => js_undefined() }`;
      }
      if (inner.kind === "data" || inner.kind === "enum") {
        return `match ${expr} { Some(v) => json_to_js(ToJson::to_json(v)); None => js_undefined() }`;
      }
      if (inner.kind === "array") {
        return `to_json_opt_to_js(${expr})`;
      }
      if (inner.kind === "bool" || inner.kind === "double" || inner.kind === "int") {
        return `to_json_opt_to_js(${expr})`;
      }
      if (inner.kind === "handle") {
        return `match ${expr} { Some(v) => ${inner.name}::as_js_value(v); None => js_undefined() }`;
      }
      if (inner.kind === "trait") {
        if (inner.name === "ToJson") {
          return `match ${expr} { Some(v) => json_to_js(ToJson::to_json(v)); None => js_undefined() }`;
        }
        return `match ${expr} { Some(v) => ${inner.name}::${inner.method || "to_js_attr"}(v); None => js_undefined() }`;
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
    case "bytes":
      return `js_as_bytes(${expr})`;
    case "json":
      return `js_to_json(${expr})`;
    case "js_value":
      return expr;
    case "handle":
      return `${t.name}::from_js_value(${expr})`;
    case "data":
    case "enum":
      return `decode_data_struct(js_to_json(${expr}))`;
    case "option_struct":
      return `js_to_json(${expr})`;
    case "array": {
      const innerExpr = unmarshalJsValue("__v", t.inner);
      return `{
  let __arr = ${expr}
  let __out : ${mbtType(t)} = []
  for __i = 0; __i < js_array_length(__arr); __i = __i + 1 {
    let __v = js_array_get(__arr, __i)
    __out.push(${innerExpr})
  }
  __out
}`;
    }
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

function buildJsCallArgs(m) {
  const jsCallArgs = [];
  let paramCursor = 0;
  for (let i = 0; i < m.totalJsArity; i++) {
    if (Object.prototype.hasOwnProperty.call(m.fixedArgs, String(i))) {
      jsCallArgs.push(m.fixedArgs[String(i)]);
    } else if (paramCursor < m.params.length) {
      const p = m.params[paramCursor];
      jsCallArgs.push(p.rest ? `...${p.mbtName}` : p.mbtName);
      paramCursor++;
    }
  }
  return jsCallArgs;
}

function buildJsInvokeExpr(callee, m) {
  const jsCallArgs = buildJsCallArgs(m);
  if (m.params.some((p) => p.optional)) {
    return `(() => { const __a = [${jsCallArgs.join(", ")}]; while (__a.length > 0 && __a[__a.length - 1] === undefined) __a.pop(); return ${callee}(...__a); })()`;
  }
  return `${callee}(${jsCallArgs.join(", ")})`;
}

function jsStaticCallee(typeName, jsName) {
  return `globalThis[${JSON.stringify(typeName)}][${JSON.stringify(jsName)}]`;
}

function jsCtorCallee(typeName) {
  return `new globalThis[${JSON.stringify(typeName)}]`;
}

function buildCtorInvokeExpr(typeName, c, { forWasmBridge = false } = {}) {
  if (!c.module) {
    return buildJsInvokeExpr(jsCtorCallee(typeName), c);
  }
  const exportName = c.exportName || typeName;
  const jsCallArgs = buildJsCallArgs(c);
  let modExpr;
  if (c.module === "cloudflare:email") {
    modExpr = forWasmBridge
      ? "((globalThis && globalThis.__mf_cf_email) || cfEmail)"
      : "(globalThis && globalThis.__mf_cf_email)";
  } else if (c.module === "cloudflare:workers") {
    modExpr = forWasmBridge
      ? "((globalThis && globalThis.__mf_cf_workers) || cfWorkers)"
      : "(globalThis && globalThis.__mf_cf_workers)";
  } else {
    throw new Error(`Unsupported constructor module: ${c.module}`);
  }
  const errMsg = JSON.stringify(`[cf_sys] ${c.module} export "${exportName}" is not available`);
  if (c.params.some((p) => p.optional)) {
    return `(() => { const __m = ${modExpr}; const __C = __m && __m[${JSON.stringify(exportName)}]; if (typeof __C !== "function") throw new Error(${errMsg}); const __a = [${jsCallArgs.join(", ")}]; while (__a.length > 0 && __a[__a.length - 1] === undefined) __a.pop(); return new __C(...__a); })()`;
  }
  return `(() => { const __m = ${modExpr}; const __C = __m && __m[${JSON.stringify(exportName)}]; if (typeof __C !== "function") throw new Error(${errMsg}); return new __C(${jsCallArgs.join(", ")}); })()`;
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

  // Typed enums for TypeScript string / numeric literal unions
  for (const en of ir.enums || []) {
    out.push(...emitDocLines(en.doc || `TypeScript literal union \`${en.name}\`.`));
    out.push("#derive(Eq, Debug)");
    out.push(`pub(all) enum ${en.name} {`);
    for (const m of en.members) {
      out.push(`  ${m.name}`);
    }
    out.push("}");
    out.push("");

    out.push(`///|`);
    out.push(`pub impl ToJson for ${en.name} with to_json(self) {`);
    out.push(`  match self {`);
    for (const m of en.members) {
      const jsonExpr =
        en.base === "string"
          ? `Json::string(${JSON.stringify(m.value)})`
          : `Json::number(${formatMbtDouble(m.value)})`;
      out.push(`    ${en.name}::${m.name} => ${jsonExpr}`);
    }
    out.push(`  }`);
    out.push(`}`);
    out.push("");

    out.push(`///|`);
    out.push(`pub impl @json.FromJson for ${en.name} with from_json(json, path) {`);
    out.push(`  match json {`);
    const first = en.members[0];
    if (en.base === "string") {
      out.push(`    String(s) => {`);
      out.push(`      if s == ${JSON.stringify(first.value)} {`);
      out.push(`        ${en.name}::${first.name}`);
      for (let i = 1; i < en.members.length; i++) {
        const m = en.members[i];
        out.push(`      } else if s == ${JSON.stringify(m.value)} {`);
        out.push(`        ${en.name}::${m.name}`);
      }
      out.push(`      } else {`);
      out.push(`        raise @json.JsonDecodeError((path, "Unknown ${en.name} value: \\{s}"))`);
      out.push(`      }`);
      out.push(`    }`);
      out.push(`    _ => raise @json.JsonDecodeError((path, "Expected string for ${en.name}"))`);
    } else {
      out.push(`    Number(n, ..) => {`);
      out.push(`      if n == ${formatMbtDouble(first.value)} {`);
      out.push(`        ${en.name}::${first.name}`);
      for (let i = 1; i < en.members.length; i++) {
        const m = en.members[i];
        out.push(`      } else if n == ${formatMbtDouble(m.value)} {`);
        out.push(`        ${en.name}::${m.name}`);
      }
      out.push(`      } else {`);
      out.push(`        raise @json.JsonDecodeError((path, "Unknown ${en.name} value: \\{n}"))`);
      out.push(`      }`);
      out.push(`    }`);
      out.push(`    _ => raise @json.JsonDecodeError((path, "Expected number for ${en.name}"))`);
    }
    out.push(`  }`);
    out.push(`}`);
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
    out.push(`pub impl @json.FromJson for ${st.name} with from_json(__json, __path) {`);
    out.push(`  match __json {`);
    out.push(`    Object(__m) => {`);
    for (const f of st.fields) {
      if (f.type.kind === "option") {
        out.push(`      let ${f.mbtName} : ${mbtType(f.type)} = match __m.get(${JSON.stringify(f.jsName)}) {`);
        out.push(`        Some(Null) | None => None`);
        out.push(`        Some(v) => Some(@json.from_json(v, path=__path.add_key(${JSON.stringify(f.jsName)})))`);
        out.push(`      }`);
      } else {
        out.push(`      let ${f.mbtName} : ${mbtType(f.type)} = match __m.get(${JSON.stringify(f.jsName)}) {`);
        out.push(`        Some(v) => @json.from_json(v, path=__path.add_key(${JSON.stringify(f.jsName)}))`);
        if (f.default !== undefined) {
          out.push(`        None => ${f.default}`);
        } else {
          out.push(`        None => raise @json.JsonDecodeError((__path, "Missing field '${f.jsName}' on ${st.name}"))`);
        }
        out.push(`      }`);
      }
    }
    const fieldInits = st.fields.map((f) => f.mbtName).join(", ");
    out.push(`      { ${fieldInits}, }`);
    out.push(`    }`);
    out.push(`    _ => raise @json.JsonDecodeError((__path, "Expected JSON object for ${st.name}"))`);
    out.push(`  }`);
    out.push(`}`);
    out.push("");
  }

  // Env binding constructors
  for (const eb of ir.envBindings) {
    out.push(...emitDocLines(eb.doc));
    out.push(`pub fn[E : EnvLike] ${eb.type}::${eb.ctorName}(`);
    out.push(`  env : E,`);
    out.push(`  binding : String,`);
    out.push(`) -> ${eb.type} raise CfError {`);
    out.push(`  ${eb.type}::from_js_value(env.get_binding_js(binding))`);
    out.push(`}`);
    out.push("");
  }

  // Typed option structs with labelled-optional ::new(...) and ToJson
  const raisingOptionStructs = computeRaisingOptionStructs(ir.optionStructs || []);
  for (const st of ir.optionStructs || []) {
    out.push(...emitDocLines(st.doc || `Cloudflare \`${st.name}\` options struct.`));
    out.push("pub(all) struct " + st.name + " {");
    for (const f of st.fields) {
      out.push(`  ${f.mbtName} : ${mbtType(f.type)}`);
    }
    out.push("}");
    out.push("");

    out.push(`///|`);
    if (st.fields.length === 0) {
      out.push(`pub fn ${st.name}::new() -> ${st.name} {`);
    } else {
      out.push(`pub fn ${st.name}::new(`);
      for (const f of st.fields) {
        if (f.required) {
          out.push(`  ${f.mbtName}~ : ${mbtType(f.type)},`);
        } else {
          const innerType = f.type.kind === "option" ? f.type.inner : f.type;
          out.push(`  ${f.mbtName}? : ${mbtType(innerType)},`);
        }
      }
      out.push(`) -> ${st.name} {`);
    }
    out.push(`  {`);
    for (const f of st.fields) {
      out.push(`    ${f.mbtName},`);
    }
    out.push(`  }`);
    out.push(`}`);
    out.push("");

    const canToJson = st.fields.every((f) => typeSupportsToJson(f.type));
    if (canToJson) {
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
    }

    const raisesClause = raisingOptionStructs.has(st.name) ? " raise CfError" : "";
    out.push(`///|`);
    out.push(`pub fn ${st.name}::to_js_value(self : ${st.name}) -> JsValue${raisesClause} {`);
    out.push(`  let obj = js_object_new()`);
    for (const f of st.fields) {
      if (f.type.kind === "option") {
        out.push(`  match self.${f.mbtName} {`);
        out.push(
          `    Some(v) => js_object_set(obj, ${JSON.stringify(f.jsName)}, ${valueToJsValueExpr("v", f.type.inner)})`,
        );
        out.push(`    None => ()`);
        out.push(`  }`);
      } else {
        out.push(
          `  js_object_set(obj, ${JSON.stringify(f.jsName)}, ${valueToJsValueExpr(`self.${f.mbtName}`, f.type)})`,
        );
      }
    }
    out.push(`  obj`);
    out.push(`}`);
    out.push("");
  }

  // Module singletons
  for (const s of ir.singletons) {
    out.push(...emitDocLines(s.doc));
    out.push(`pub fn ${s.moonbitName}() -> ${s.type} raise CfError {`);
    out.push(`  ${s.type}::from_js_value(cf_workers_export(${JSON.stringify(s.exportName)}))`);
    out.push(`}`);
    out.push("");
  }

  // Global singletons (e.g. globalThis.crypto, globalThis.caches)
  for (const g of ir.globalSingletons || []) {
    out.push(...emitDocLines(g.doc));
    out.push(`pub fn ${g.moonbitName}() -> ${g.type} raise CfError {`);
    out.push(`  ${g.type}::from_js_value(cf_global_get(${JSON.stringify(g.global)}))`);
    out.push(`}`);
    out.push("");
  }

  return `${out.join("\n")}\n`;
}

function emitJsExtern(out, ffiName, ffiParams, jsParamNames, callExpr, isAsync) {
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
}

function emitJsCallableBody(out, kw, signaturePrefix, params, callArgsMbt, ffiName, innerRet, isAsync, doc) {
  out.push(...emitDocLines(doc));
  if (isAsync) {
    out.push(
      `pub async fn${kw} ${signaturePrefix}(${params.join(", ")}) -> ${mbtType(innerRet)} raise CfError {`,
    );
    out.push(`  let raw = await_promise(${ffiName}(${callArgsMbt.join(", ")}))`);
    out.push(`  ${unmarshalJsValue("raw", innerRet)}`);
    out.push(`}`);
  } else {
    out.push(
      `pub fn${kw} ${signaturePrefix}(${params.join(", ")}) -> ${mbtType(innerRet)} raise CfError {`,
    );
    out.push(`  let raw = unwrap_sync_envelope(${ffiName}(${callArgsMbt.join(", ")}))`);
    out.push(`  ${unmarshalJsValue("raw", innerRet)}`);
    out.push(`}`);
  }
  out.push("");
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
      out.push(`pub fn ${typeName}::${prop.mbtName}(self : ${typeName}) -> ${mbtType(prop.type)} raise CfError {`);
      out.push(`  let raw = unwrap_sync_envelope(${ffiName}(self))`);
      out.push(`  ${unmarshalJsValue("raw", prop.type)}`);
      out.push(`}`);
      out.push("");
    }

    // Constructors
    for (const c of iface.constructors || []) {
      const ffiName = `js_${snakeType}_ctor_${c.mbtName}`;
      const ffiParams = c.params.map((p) => `${p.mbtName} : ${mbtFfiParamType(p.type)}`);
      const jsParamNames = c.params.map((p) => p.mbtName);
      const callExpr = buildCtorInvokeExpr(typeName, c, { forWasmBridge: false });
      emitJsExtern(out, ffiName, ffiParams, jsParamNames, callExpr, false);
      const pubParams = c.params.map(mbtParamDecl);
      const callArgsMbt = c.params.map((p) => marshalArgToJsValue(p.mbtName, p.type));
      const tp = mbtTypeParams(c.typeParams);
      out.push(...emitDocLines(c.doc || `Construct a new \`${typeName}\`.`));
      out.push(
        `pub fn${tp} ${typeName}::${c.mbtName}(${pubParams.join(", ")}) -> ${typeName} raise CfError {`,
      );
      out.push(`  let raw = unwrap_sync_envelope(${ffiName}(${callArgsMbt.join(", ")}))`);
      out.push(`  ${typeName}::from_js_value(raw)`);
      out.push(`}`);
      out.push("");
    }

    // Static methods
    for (const m of iface.staticMethods || []) {
      const isAsync = m.returnType.kind === "async";
      const innerRet = isAsync ? m.returnType.inner : m.returnType;
      const ffiName = `js_${snakeType}_static_${m.mbtName}`;
      const ffiParams = m.params.map((p) => `${p.mbtName} : ${mbtFfiParamType(p.type)}`);
      const jsParamNames = m.params.map((p) => p.mbtName);
      const callExpr = buildJsInvokeExpr(jsStaticCallee(typeName, m.jsName), m);
      emitJsExtern(out, ffiName, ffiParams, jsParamNames, callExpr, isAsync);
      const pubParams = m.params.map(mbtParamDecl);
      const callArgsMbt = m.params.map((p) => marshalArgToJsValue(p.mbtName, p.type));
      const tp = mbtTypeParams(m.typeParams);
      emitJsCallableBody(
        out,
        tp,
        `${typeName}::${m.mbtName}`,
        pubParams,
        callArgsMbt,
        ffiName,
        innerRet,
        isAsync,
        m.doc,
      );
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
      const callExpr = buildJsInvokeExpr(`self[${JSON.stringify(m.jsName)}]`, m);
      emitJsExtern(out, ffiName, ffiParams, jsParamNames, callExpr, isAsync);

      const pubParams = [`self : ${typeName}`, ...m.params.map(mbtParamDecl)];
      const callArgsMbt = [
        "self",
        ...m.params.map((p) => marshalArgToJsValue(p.mbtName, p.type)),
      ];
      const tp = mbtTypeParams(m.typeParams);
      emitJsCallableBody(
        out,
        tp,
        `${typeName}::${m.mbtName}`,
        pubParams,
        callArgsMbt,
        ffiName,
        innerRet,
        isAsync,
        m.doc,
      );
    }
  }

  // Global functions
  for (const g of ir.globalFunctions || []) {
    const isAsync = g.returnType.kind === "async";
    const innerRet = isAsync ? g.returnType.inner : g.returnType;
    const ffiName = `js_global_fn_${g.mbtName}`;
    const ffiParams = g.params.map((p) => `${p.mbtName} : ${mbtFfiParamType(p.type)}`);
    const jsParamNames = g.params.map((p) => p.mbtName);
    const callExpr = buildJsInvokeExpr(`globalThis[${JSON.stringify(g.jsName)}]`, g);
    emitJsExtern(out, ffiName, ffiParams, jsParamNames, callExpr, isAsync);
    const pubParams = g.params.map(mbtParamDecl);
    const callArgsMbt = g.params.map((p) => marshalArgToJsValue(p.mbtName, p.type));
    const tp = mbtTypeParams(g.typeParams);
    emitJsCallableBody(
      out,
      tp,
      g.mbtName,
      pubParams,
      callArgsMbt,
      ffiName,
      innerRet,
      isAsync,
      g.doc,
    );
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
      out.push(`pub fn ${typeName}::${prop.mbtName}(self : ${typeName}) -> ${mbtType(prop.type)} raise CfError {`);
      out.push(`  let raw = check_sync_result(${ffiName}(self))`);
      out.push(`  ${unmarshalJsValue("raw", prop.type)}`);
      out.push(`}`);
      out.push("");
    }

    // Constructors
    for (const c of iface.constructors || []) {
      const importName = `${typeName}_ctor_${c.mbtName}`;
      const ffiName = `wasm_${snakeType}_ctor_${c.mbtName}`;
      const ffiParams = c.params.map((p) => `${p.mbtName} : ${mbtFfiParamType(p.type)}`);
      out.push(`///|`);
      out.push(
        `fn ${ffiName}(${ffiParams.join(", ")}) -> JsValue = "cf_sys" ${JSON.stringify(importName)}`,
      );
      out.push("");
      const pubParams = c.params.map(mbtParamDecl);
      const callArgsMbt = c.params.map((p) => marshalArgToJsValue(p.mbtName, p.type));
      const tp = mbtTypeParams(c.typeParams);
      out.push(...emitDocLines(c.doc || `Construct a new \`${typeName}\`.`));
      out.push(
        `pub fn${tp} ${typeName}::${c.mbtName}(${pubParams.join(", ")}) -> ${typeName} raise CfError {`,
      );
      out.push(`  let raw = check_sync_result(${ffiName}(${callArgsMbt.join(", ")}))`);
      out.push(`  ${typeName}::from_js_value(raw)`);
      out.push(`}`);
      out.push("");
    }

    // Static methods
    for (const m of iface.staticMethods || []) {
      const isAsync = m.returnType.kind === "async";
      const innerRet = isAsync ? m.returnType.inner : m.returnType;
      const importName = `${typeName}_static_${m.mbtName}`;
      const ffiName = `wasm_${snakeType}_static_${m.mbtName}`;
      const ffiParams = m.params.map((p) => `${p.mbtName} : ${mbtFfiParamType(p.type)}`);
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
      const pubParams = m.params.map(mbtParamDecl);
      const callArgsMbt = m.params.map((p) => marshalArgToJsValue(p.mbtName, p.type));
      const tp = mbtTypeParams(m.typeParams);
      out.push(...emitDocLines(m.doc));
      if (isAsync) {
        out.push(
          `pub async fn${tp} ${typeName}::${m.mbtName}(${pubParams.join(", ")}) -> ${mbtType(innerRet)} raise CfError {`,
        );
        out.push(`  let raw = await_promise(${ffiName}(${callArgsMbt.join(", ")}))`);
        out.push(`  ${unmarshalJsValue("raw", innerRet)}`);
        out.push(`}`);
      } else {
        out.push(
          `pub fn${tp} ${typeName}::${m.mbtName}(${pubParams.join(", ")}) -> ${mbtType(innerRet)} raise CfError {`,
        );
        out.push(`  let raw = check_sync_result(${ffiName}(${callArgsMbt.join(", ")}))`);
        out.push(`  ${unmarshalJsValue("raw", innerRet)}`);
        out.push(`}`);
      }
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
      const tp = mbtTypeParams(m.typeParams);
      out.push(...emitDocLines(m.doc));
      if (isAsync) {
        out.push(
          `pub async fn${tp} ${typeName}::${m.mbtName}(${pubParams.join(", ")}) -> ${mbtType(innerRet)} raise CfError {`,
        );
        out.push(`  let raw = await_promise(${ffiName}(${callArgsMbt.join(", ")}))`);
        out.push(`  ${unmarshalJsValue("raw", innerRet)}`);
        out.push(`}`);
      } else {
        out.push(
          `pub fn${tp} ${typeName}::${m.mbtName}(${pubParams.join(", ")}) -> ${mbtType(innerRet)} raise CfError {`,
        );
        out.push(`  let raw = check_sync_result(${ffiName}(${callArgsMbt.join(", ")}))`);
        out.push(`  ${unmarshalJsValue("raw", innerRet)}`);
        out.push(`}`);
      }
      out.push("");
    }
  }

  // Global functions
  for (const g of ir.globalFunctions || []) {
    const isAsync = g.returnType.kind === "async";
    const innerRet = isAsync ? g.returnType.inner : g.returnType;
    const importName = `global_${g.mbtName}`;
    const ffiName = `wasm_global_fn_${g.mbtName}`;
    const ffiParams = g.params.map((p) => `${p.mbtName} : ${mbtFfiParamType(p.type)}`);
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
    const pubParams = g.params.map(mbtParamDecl);
    const callArgsMbt = g.params.map((p) => marshalArgToJsValue(p.mbtName, p.type));
    const tp = mbtTypeParams(g.typeParams);
    out.push(...emitDocLines(g.doc));
    if (isAsync) {
      out.push(`pub async fn${tp} ${g.mbtName}(${pubParams.join(", ")}) -> ${mbtType(innerRet)} raise CfError {`);
      out.push(`  let raw = await_promise(${ffiName}(${callArgsMbt.join(", ")}))`);
      out.push(`  ${unmarshalJsValue("raw", innerRet)}`);
      out.push(`}`);
    } else {
      out.push(`pub fn${tp} ${g.mbtName}(${pubParams.join(", ")}) -> ${mbtType(innerRet)} raise CfError {`);
      out.push(`  let raw = check_sync_result(${ffiName}(${callArgsMbt.join(", ")}))`);
      out.push(`  ${unmarshalJsValue("raw", innerRet)}`);
      out.push(`}`);
    }
    out.push("");
  }

  return `${out.join("\n")}\n`;
}

function emitBridgeEntry(importName, jsParamNames, invokeExpr, isAsync) {
  if (isAsync) {
    return `    ${JSON.stringify(importName)}(${jsParamNames.join(", ")}) {\n      try { return Promise.resolve(${invokeExpr}); } catch (err) { return Promise.reject(err); }\n    },`;
  }
  return `    ${JSON.stringify(importName)}(${jsParamNames.join(", ")}) {\n      return runSync(() => ${invokeExpr});\n    },`;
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
    for (const c of iface.constructors || []) {
      const importName = `${typeName}_ctor_${c.mbtName}`;
      const jsParamNames = c.params.map((p) => p.mbtName);
      const invokeExpr = buildCtorInvokeExpr(typeName, c, { forWasmBridge: true });
      methodEntries.push(emitBridgeEntry(importName, jsParamNames, invokeExpr, false));
    }
    for (const m of iface.staticMethods || []) {
      const isAsync = m.returnType.kind === "async";
      const importName = `${typeName}_static_${m.mbtName}`;
      const jsParamNames = m.params.map((p) => p.mbtName);
      const invokeExpr = buildJsInvokeExpr(jsStaticCallee(typeName, m.jsName), m);
      methodEntries.push(emitBridgeEntry(importName, jsParamNames, invokeExpr, isAsync));
    }
    for (const m of iface.methods) {
      const isAsync = m.returnType.kind === "async";
      const importName = `${typeName}_${m.mbtName}`;
      const jsParamNames = ["self", ...m.params.map((p) => p.mbtName)];
      const invokeExpr = buildJsInvokeExpr(`self[${JSON.stringify(m.jsName)}]`, m);
      methodEntries.push(emitBridgeEntry(importName, jsParamNames, invokeExpr, isAsync));
    }
  }

  for (const g of ir.globalFunctions || []) {
    const isAsync = g.returnType.kind === "async";
    const importName = `global_${g.mbtName}`;
    const jsParamNames = g.params.map((p) => p.mbtName);
    const invokeExpr = buildJsInvokeExpr(`globalThis[${JSON.stringify(g.jsName)}]`, g);
    methodEntries.push(emitBridgeEntry(importName, jsParamNames, invokeExpr, isAsync));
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
  runInContext = null,
  awaitPromise,
  resolvePromise,
  invokeCallback,
  onRegisterResolve = null,
  onRegisterInvokeCb = null,
  streamToHandle = null,
  handleToStream = null,
  retainHandleScope = null,
  releaseHandleScope = null,
  cfWorkers = null,
  cfEmail = null,
} = {}) {
  let lastError = null;
  const asyncCbSettlers = new Map();

  function retainActiveScope() {
    const ctx = typeof getContext === "function" ? getContext() : null;
    const scope = ctx && ctx.handleScope;
    if (scope && !scope.closed && typeof retainHandleScope === "function") {
      retainHandleScope(scope);
      return scope;
    }
    return null;
  }

  function releaseScope(scope) {
    if (scope && typeof releaseHandleScope === "function") {
      try {
        releaseHandleScope(scope);
      } catch {
        // ignore
      }
    }
  }

  function runSync(fn) {
    lastError = null;
    try {
      return fn();
    } catch (err) {
      lastError = errorMessage(err);
      return undefined;
    }
  }

  function getCfWorkersExport(exportName) {
    const mod = (globalThis && globalThis.__mf_cf_workers) || cfWorkers;
    if (!mod || mod[exportName] === undefined || mod[exportName] === null) {
      throw new Error(
        \`[moonflare/cf_sys] cloudflare:workers export "\${String(exportName)}" is not available\`,
      );
    }
    return mod[exportName];
  }

  function invokeScopedSync(cbId, arg) {
    const err = typeof invokeCallback === "function" ? invokeCallback(cbId, arg) : undefined;
    if (err !== null && err !== undefined) {
      throw new Error(String(err));
    }
  }

  function invokeScopedAsync(cbId, arg) {
    return new Promise((resolve, reject) => {
      asyncCbSettlers.set(cbId, { resolve, reject });
      try {
        const err = typeof invokeCallback === "function" ? invokeCallback(cbId, arg) : undefined;
        if (err !== null && err !== undefined) {
          asyncCbSettlers.delete(cbId);
          reject(new Error(String(err)));
        }
      } catch (e) {
        asyncCbSettlers.delete(cbId);
        reject(e);
      }
    });
  }

  return {
    // Core externref / primitive conversions
    identity(v) {
      return v;
    },
    js_undefined() {
      return undefined;
    },
    js_null() {
      return null;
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
    from_bool(v) {
      return Boolean(v);
    },
    from_int(v) {
      return Number(v) | 0;
    },
    from_double(v) {
      return Number(v);
    },
    bytes_from_latin1(s) {
      const str = String(s);
      const out = new Uint8Array(str.length);
      for (let i = 0; i < str.length; i++) {
        out[i] = str.charCodeAt(i) & 0xff;
      }
      return out;
    },
    bytes_to_latin1(v) {
      return runSync(() => {
        let bytes;
        if (v instanceof Uint8Array) {
          bytes = v;
        } else if (v instanceof ArrayBuffer) {
          bytes = new Uint8Array(v);
        } else if (ArrayBuffer.isView(v)) {
          bytes = new Uint8Array(v.buffer, v.byteOffset, v.byteLength);
        } else {
          throw new Error(
            "[cf_sys] value is not binary (expected Uint8Array, ArrayBuffer, or ArrayBufferView)",
          );
        }
        let out = "";
        const chunkSize = 8192;
        for (let i = 0; i < bytes.length; i += chunkSize) {
          const end = Math.min(i + chunkSize, bytes.length);
          out += String.fromCharCode.apply(null, bytes.subarray(i, end));
        }
        return out;
      });
    },
    bytes_to_stream(v) {
      return runSync(() => {
        const bytes =
          v instanceof Uint8Array
            ? v
            : v instanceof ArrayBuffer
              ? new Uint8Array(v)
              : ArrayBuffer.isView(v)
                ? new Uint8Array(v.buffer, v.byteOffset, v.byteLength)
                : new Uint8Array(0);
        return new ReadableStream({
          start(controller) {
            if (bytes.length > 0) controller.enqueue(bytes);
            controller.close();
          },
        });
      });
    },
    stream_to_handle(stream) {
      const id = runSync(() => {
        if (typeof streamToHandle !== "function") {
          throw new Error("[moonflare/cf_sys] streamToHandle bridge is not available");
        }
        return streamToHandle(stream);
      });
      return id | 0;
    },
    handle_to_stream(id) {
      return runSync(() => {
        if (typeof handleToStream !== "function") {
          throw new Error("[moonflare/cf_sys] handleToStream bridge is not available");
        }
        return handleToStream(id | 0);
      });
    },
    array_new() {
      return [];
    },
    array_push(arr, v) {
      arr.push(v);
    },
    array_length(arr) {
      return arr && typeof arr.length === "number" ? arr.length : 0;
    },
    array_get(arr, index) {
      return arr[index];
    },
    object_new() {
      return {};
    },
    object_set(obj, key, value) {
      if (obj !== null && obj !== undefined && (typeof obj === "object" || typeof obj === "function")) {
        obj[key] = value;
      }
    },
    object_get(obj, key) {
      return obj !== null && obj !== undefined && (typeof obj === "object" || typeof obj === "function")
        ? obj[key]
        : undefined;
    },
    global_get(name) {
      return runSync(() => {
        const value = globalThis ? globalThis[name] : undefined;
        if (value === undefined || value === null) {
          throw new Error(\`[moonflare/cf_sys] global "\${String(name)}" is not available\`);
        }
        return value;
      });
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
    js_binding(envObj, name) {
      return runSync(() => {
        if (!envObj || typeof envObj !== "object" || envObj[name] === undefined || envObj[name] === null) {
          throw new Error(\`[moonflare/cf_sys] Missing env binding "\${String(name)}"\`);
        }
        return envObj[name];
      });
    },
    cf_workers_export(exportName) {
      return runSync(() => getCfWorkersExport(exportName));
    },
    wait_until_promise(promise) {
      return runSync(() => {
        const waitUntil = getCfWorkersExport("waitUntil");
        const scope = retainActiveScope();
        const wrapped = Promise.resolve(promise).finally(() => releaseScope(scope));
        try {
          waitUntil(wrapped);
        } catch (err) {
          releaseScope(scope);
          throw err;
        }
        return undefined;
      });
    },
    wait_until_start(cbId) {
      return runSync(() => {
        const waitUntil = getCfWorkersExport("waitUntil");
        const savedCtx = typeof getContext === "function" ? getContext() : null;
        const scope = retainActiveScope();
        const promise = new Promise((resolve, reject) => {
          asyncCbSettlers.set(cbId, { resolve, reject, scope });
        });
        try {
          waitUntil(promise);
        } catch (err) {
          asyncCbSettlers.delete(cbId);
          releaseScope(scope);
          throw err;
        }
        Promise.resolve().then(() => {
          const start = () => {
            try {
              const err =
                typeof invokeCallback === "function"
                  ? invokeCallback(cbId, undefined)
                  : undefined;
              if (err !== null && err !== undefined) {
                const entry = asyncCbSettlers.get(cbId);
                if (entry) {
                  asyncCbSettlers.delete(cbId);
                  releaseScope(entry.scope);
                  entry.reject(new Error(String(err)));
                }
              }
            } catch (err) {
              const entry = asyncCbSettlers.get(cbId);
              if (entry) {
                asyncCbSettlers.delete(cbId);
                releaseScope(entry.scope);
                entry.reject(err);
              }
            }
          };
          if (typeof runInContext === "function") {
            runInContext(savedCtx, start);
          } else {
            start();
          }
        });
        return undefined;
      });
    },
    with_workers_scope_sync(exportName, arg1, arg2, arity, cbId) {
      return runSync(() => {
        const fn = getCfWorkersExport(exportName);
        if (arity === 2) {
          fn(arg1, arg2, () => invokeScopedSync(cbId, undefined));
        } else {
          fn(arg1, () => invokeScopedSync(cbId, undefined));
        }
        return undefined;
      });
    },
    with_workers_scope_async(exportName, arg1, arg2, arity, cbId) {
      return runSync(() => {
        const fn = getCfWorkersExport(exportName);
        if (arity === 2) {
          return Promise.resolve(fn(arg1, arg2, () => invokeScopedAsync(cbId, undefined)));
        }
        return Promise.resolve(fn(arg1, () => invokeScopedAsync(cbId, undefined)));
      });
    },
    rpc_stub_new(target) {
      return runSync(() => {
        const RpcStubCtor = getCfWorkersExport("RpcStub");
        return new RpcStubCtor(target);
      });
    },
    rpc_stub_dup(stub) {
      return runSync(() => stub.dup());
    },
    rpc_dispose(target) {
      return runSync(() => {
        if (target && typeof Symbol !== "undefined" && typeof target[Symbol.dispose] === "function") {
          target[Symbol.dispose]();
        }
        return undefined;
      });
    },
    rpc_stub_call(stub, methodName, args) {
      try {
        if (!stub || typeof stub[methodName] !== "function") {
          return Promise.reject(new Error(\`[cf_sys] RpcStub method "\${String(methodName)}" is not a function\`));
        }
        return Promise.resolve(stub[methodName](...(Array.isArray(args) ? args : [])));
      } catch (err) {
        return Promise.reject(err);
      }
    },
    rpc_target_is_instance(v) {
      const mod = (globalThis && globalThis.__mf_cf_workers) || cfWorkers;
      const RpcTargetCtor = mod && mod.RpcTarget;
      return typeof RpcTargetCtor === "function" && v instanceof RpcTargetCtor ? 1 : 0;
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
    register_resolve(fn) {
      if (typeof onRegisterResolve === "function") onRegisterResolve(fn);
    },
    register_invoke_cb(fn) {
      if (typeof onRegisterInvokeCb === "function") onRegisterInvokeCb(fn);
    },
    settle_async_cb(cbId, okFlag, errMsg) {
      const entry = asyncCbSettlers.get(cbId);
      if (!entry) return;
      asyncCbSettlers.delete(cbId);
      releaseScope(entry.scope);
      if (okFlag) {
        entry.resolve(undefined);
      } else {
        entry.reject(new Error(String(errMsg || "cf_sys async callback error")));
      }
    },
    tracing_enter_span_sync(self, name, cbId) {
      return runSync(() => {
        self.enterSpan(name, (span) => invokeScopedSync(cbId, span));
        return undefined;
      });
    },
    tracing_enter_span_async(self, name, cbId) {
      return runSync(() => {
        return Promise.resolve(self.enterSpan(name, (span) => invokeScopedAsync(cbId, span)));
      });
    },
    tracing_with_active_span_sync(self, span, cbId) {
      return runSync(() => {
        self.withActiveSpan(span, () => invokeScopedSync(cbId, undefined));
        return undefined;
      });
    },
    tracing_with_active_span_async(self, span, cbId) {
      return runSync(() => {
        return Promise.resolve(self.withActiveSpan(span, () => invokeScopedAsync(cbId, undefined)));
      });
    },

    // Generated Cloudflare binding & API methods
${methodEntries.join("\n")}
  };
}
`;
}

function emitMoonflareCfReexport(ir) {
  const typeNames = new Set([
    "JsValue",
    "JsPromise",
    "CfError",
    "D1BindValue",
    "RpcTarget",
    "RpcStub",
    ...ir.interfaces.map((i) => i.name),
    ...(ir.enums || []).map((e) => e.name),
    ...ir.dataStructs.map((s) => s.name),
    ...(ir.optionStructs || []).map((s) => s.name),
  ]);
  const traitNames = [
    "EnvLike",
    "SpanAttrValue",
    "CryptoAlgorithm",
    "EmailMessageBody",
    "SendEmailInput",
  ];
  const valueNames = new Set([
    ...(ir.singletons || []).map((s) => s.moonbitName),
    ...(ir.globalSingletons || []).map((s) => s.moonbitName),
    ...(ir.globalFunctions || []).map((g) => g.mbtName),
    "env",
    "exports",
    "wait_until",
    "wait_until_promise",
    "with_env",
    "with_env_async",
    "with_exports",
    "with_exports_async",
    "with_env_and_exports",
    "with_env_and_exports_async",
    "js_undefined",
    "js_null",
    "js_is_nullish",
    "js_as_string",
    "js_as_bool",
    "js_as_double",
    "js_as_int",
    "js_as_bytes",
    "js_from_string",
    "js_from_bool",
    "js_from_int",
    "js_from_double",
    "js_from_bytes",
    "js_array_from_values",
    "js_object_new",
    "js_object_set",
    "js_object_get",
    "json_to_js",
    "js_to_json",
    "string_map_to_js",
    "headers_init_to_js",
    "await_promise",
  ]);

  const items = [
    ...[...typeNames].sort().map((n) => `  type ${n},`),
    ...traitNames.map((n) => `  trait ${n},`),
    ...[...valueNames].sort().map((n) => `  ${n},`),
  ];

  return `// GENERATED BY tools/cf-sys-gen/generate.mjs — DO NOT EDIT BY HAND.
// Re-exports \`jmorrell/cf_sys\` inside \`jmorrell/moonflare/cf\` so Workers only
// need \`"jmorrell/moonflare@0.1.0"\` in \`moon.mod\`, while standalone libraries
// can still depend directly on \`jmorrell/cf_sys\` with zero MoonFlare dependency.

///|
pub using @cf_sys {
${items.join("\n")}
}
`;
}

function main() {
  const manifest = JSON.parse(fs.readFileSync(MANIFEST_PATH, "utf8"));
  const ir = extractIr(manifest);

  fs.writeFileSync(IR_PATH, `${JSON.stringify(ir, null, 2)}\n`, "utf8");

  const cfSysDir = path.join(ROOT, "packages", "cf_sys");
  fs.mkdirSync(cfSysDir, { recursive: true });
  fs.writeFileSync(path.join(cfSysDir, "types.generated.mbt"), emitSharedTypes(ir), "utf8");
  fs.writeFileSync(path.join(cfSysDir, "bindings_js.generated.mbt"), emitJsBindings(ir), "utf8");
  fs.writeFileSync(
    path.join(cfSysDir, "bindings_wasm_gc.generated.mbt"),
    emitWasmGcBindings(ir),
    "utf8",
  );
  const moonflareCfDir = path.join(ROOT, "packages", "moonflare", "cf");
  fs.mkdirSync(moonflareCfDir, { recursive: true });
  fs.writeFileSync(
    path.join(moonflareCfDir, "cf.generated.mbt"),
    emitMoonflareCfReexport(ir),
    "utf8",
  );
  fs.writeFileSync(
    path.join(ROOT, "runtime-js", "cf-sys-bridge.generated.mjs"),
    emitJsBridge(ir),
    "utf8",
  );

  const methodCount = ir.interfaces.reduce((sum, i) => sum + i.methods.length + i.properties.length, 0);
  console.log(
    `[cf-sys-gen] Extracted ${ir.interfaces.length} interfaces (${methodCount} methods/getters), ${(ir.enums || []).length} enum(s), ${ir.dataStructs.length} data structs, ${(ir.optionStructs || []).length} option structs, ${ir.singletons.length} singleton(s) -> packages/cf_sys/ + runtime-js/cf-sys-bridge.generated.mjs`,
  );
}

main();
