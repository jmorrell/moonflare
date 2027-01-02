/**
 * Stage 1 & 2: Load `.d.ts` files via the TypeScript Compiler API and extract
 * the language-neutral `Ir` governed by the allowlist in `manifest.json`.
 */

import fs from "node:fs";
import path from "node:path";
import ts from "typescript";
import type {
  CallableIr,
  DataStructIr,
  EnumIr,
  GetterIr,
  InterfaceIr,
  Ir,
  IrType,
  Manifest,
  OptionFieldTraitSpec,
  OptionStructIr,
  ParamIr,
} from "./types.ts";

const RESERVED_MBT_IDENTS = new Set([
  "type", "fn", "let", "mut", "pub", "priv", "struct", "enum", "trait", "impl",
  "match", "if", "else", "for", "while", "in", "loop", "break", "continue",
  "return", "raise", "try", "catch", "async", "self", "true", "false", "as",
  "is", "test", "extern", "import", "using", "resume", "method", "default",
  "namespace", "include", "ref",
]);

const SCALAR_KINDS = new Set([
  "void", "string", "bool", "double", "int", "int64", "bytes", "date", "json", "js_value", "string_map",
]);

type DeclNode = ts.InterfaceDeclaration | ts.ClassDeclaration;
type DeclMap = Map<string, DeclNode[]>;
type VarDeclMap = Map<string, ts.VariableDeclaration[]>;
type TypeAliasMap = Map<string, ts.TypeAliasDeclaration>;
type MethodLike = ts.MethodSignature | ts.MethodDeclaration | ts.ConstructSignatureDeclaration | ts.ConstructorDeclaration;

interface LiteralUnionInfo {
  base: "string" | "number";
  values: Array<string | number>;
  nullish: boolean;
}

interface BranchEntry {
  member: ts.TypeElement | ts.ClassElement;
  forceOptional?: boolean;
}

interface ExtractContext {
  declMap: DeclMap;
  varDeclMap: VarDeclMap;
  globalClassSet: ReadonlySet<string>;
  typeAliasMap: TypeAliasMap;
  handleSet: ReadonlySet<string>;
  dataStructSet: ReadonlySet<string>;
  jsonDataStructSet: ReadonlySet<string>;
  partialDataStructSet: ReadonlySet<string>;
  optionStructSet: ReadonlySet<string>;
  enumMap: Map<string, EnumIr>;
  customEnumSet: ReadonlySet<string>;
  enumNames: Record<string, string>;
  enumVariants: Record<string, Record<string, string>>;
  optionFieldTraits: Record<string, OptionFieldTraitSpec>;
  methodParamTraits: Record<string, OptionFieldTraitSpec>;
  typeOverrides: Record<string, string>;
  requiredParams: ReadonlySet<string>;
  matchedOverrides: Set<string>;
  matchedParamTraits: Set<string>;
  matchedRequiredParams: Set<string>;
  fluentVoidInterfaces: ReadonlySet<string>;
}

// ---------------------------------------------------------------------------
// Naming & AST helpers
// ---------------------------------------------------------------------------

export function toSnakeCase(name: string): string {
  return name
    .replace(/([a-z0-9])([A-Z])/g, "$1_$2")
    .replace(/([A-Z]+)([A-Z][a-z])/g, "$1_$2")
    .toLowerCase();
}

export function safeMbtIdent(name: string): string {
  const s = toSnakeCase(name).replace(/[^a-z0-9_]/g, "_");
  if (!s || /^[0-9]/.test(s)) return `p_${s}`;
  return RESERVED_MBT_IDENTS.has(s) ? `${s}_` : s;
}

function pascalCaseIdent(text: string): string {
  const out = text.split(/[^A-Za-z0-9]+/).filter(Boolean).map((t) => t[0].toUpperCase() + t.slice(1)).join("");
  return !out ? "Value" : /^[0-9]/.test(out) ? `V${out}` : out;
}

function extractJsDoc(node: ts.Node): string {
  for (const doc of ts.getJSDocCommentsAndTags(node)) {
    if (!ts.isJSDoc(doc) || !doc.comment) continue;
    const text = typeof doc.comment === "string"
      ? doc.comment
      : doc.comment.map((c) => (typeof c.text === "string" ? c.text : "")).join("");
    return text.replace(/\s+/g, " ").trim();
  }
  return "";
}

function getPropertyNameText(nameNode: ts.PropertyName | ts.BindingName | undefined): string | null {
  return nameNode && (ts.isIdentifier(nameNode) || ts.isStringLiteral(nameNode)) ? nameNode.text : null;
}

const EVENT_LISTENER_TYPE_NAMES = new Set([
  "EventListener",
  "EventListenerOrEventListenerObject",
]);

const ITERATOR_TYPE_NAMES = new Set([
  "Iterable",
  "IterableIterator",
  "AsyncIterableIterator",
  "Iterator",
]);

const MAX_LITERAL_ENUM_VALUES = 32;

const DOUBLE_ARRAY_TYPE_NAMES = new Set([
  "VectorFloatArray",
  "Float32Array",
  "Float64Array",
]);

function hasModifier(node: ts.Node, kind: ts.SyntaxKind): boolean {
  return ts.canHaveModifiers(node) && Boolean(ts.getModifiers(node)?.some((m) => m.kind === kind));
}

function isIgnorableIntersectionMember(node: ts.TypeNode): boolean {
  if (node.kind === ts.SyntaxKind.UnknownKeyword) return true;
  if (ts.isTypeLiteralNode(node)) return node.members.every((m) => ts.isIndexSignatureDeclaration(m));
  return ts.isTypeReferenceNode(node) && ts.isIdentifier(node.typeName) && node.typeName.text === "Record";
}

function isIteratorReturnType(
  typeNode: ts.TypeNode | undefined,
  aliasMap: TypeAliasMap,
  visited = new Set<string>(),
): boolean {
  const { members } = splitNullableUnion(typeNode);
  if (members.length !== 1) return false;
  const node = unwrapTypeNode(members[0]);
  if (!node || !ts.isTypeReferenceNode(node) || !ts.isIdentifier(node.typeName)) return false;
  const name = node.typeName.text;
  if (name === "Promise" && node.typeArguments?.length === 1) {
    return isIteratorReturnType(node.typeArguments[0], aliasMap, visited);
  }
  if (ITERATOR_TYPE_NAMES.has(name)) return true;
  if (visited.has(name)) return false;
  const alias = aliasMap.get(name);
  return Boolean(alias && !alias.typeParameters?.length && isIteratorReturnType(alias.type, aliasMap, new Set([...visited, name])));
}

function unwrapTypeNode(typeNode: ts.TypeNode | undefined): ts.TypeNode | undefined {
  let t = typeNode;
  while (t && (ts.isParenthesizedTypeNode(t) || ts.isTypeOperatorNode(t))) t = t.type;
  return t;
}

function isDirectJsRepr(t: IrType): boolean {
  return t.kind === "string" || t.kind === "bool" || t.kind === "double" || t.kind === "int" || t.kind === "handle" || t.kind === "js_value";
}

function mapCallbackType(
  typeNode: ts.TypeNode | undefined,
  ownerName: string,
  ctx: ExtractContext,
  methodTypeParams?: readonly ts.TypeParameterDeclaration[],
  visited = new Set<string>(),
): IrType | null {
  const t = unwrapTypeNode(typeNode);
  if (!t) return null;
  if (ts.isFunctionTypeNode(t)) {
    if (t.parameters.some((p) => Boolean(p.dotDotDotToken) || Boolean(p.questionToken))) return null;
    const params: IrType[] = [];
    for (const p of t.parameters) {
      if (getPropertyNameText(p.name) === "this") continue;
      const pt = mapTsTypeNode(p.type, ownerName, ctx, methodTypeParams, visited);
      if (!isDirectJsRepr(pt)) return null;
      params.push(pt);
    }
    const ret = mapTsTypeNode(t.type, ownerName, ctx, methodTypeParams, visited);
    if (ret.kind !== "void" && !isDirectJsRepr(ret)) return null;
    return { kind: "fn", params, ret };
  }
  if (ts.isTypeReferenceNode(t) && ts.isIdentifier(t.typeName)) {
    const name = t.typeName.text;
    if (EVENT_LISTENER_TYPE_NAMES.has(name)) {
      return { kind: "fn", params: [{ kind: "js_value" }], ret: { kind: "void" } };
    }
    if (visited.has(name)) return null;
    const alias = ctx.typeAliasMap.get(name);
    if (alias) {
      return mapCallbackType(alias.type, ownerName, ctx, methodTypeParams, new Set([...visited, name]));
    }
  }
  return null;
}

function containsCallbackType(
  typeNode: ts.TypeNode | undefined,
  aliasMap: TypeAliasMap,
  visited = new Set<string>(),
): boolean {
  const t = unwrapTypeNode(typeNode);
  if (!t) return false;
  if (ts.isFunctionTypeNode(t)) return true;
  if (ts.isUnionTypeNode(t) || ts.isIntersectionTypeNode(t)) {
    return t.types.some((m) => containsCallbackType(m, aliasMap, visited));
  }
  if (ts.isTypeReferenceNode(t) && ts.isIdentifier(t.typeName)) {
    const name = t.typeName.text;
    if (EVENT_LISTENER_TYPE_NAMES.has(name)) return true;
    if (visited.has(name)) return false;
    const alias = aliasMap.get(name);
    if (alias) {
      return containsCallbackType(alias.type, aliasMap, new Set([...visited, name]));
    }
  }
  return false;
}

function hasUnsupportedCallbackType(
  typeNode: ts.TypeNode | undefined,
  ownerName: string,
  ctx: ExtractContext,
  methodTypeParams?: readonly ts.TypeParameterDeclaration[],
): boolean {
  if (!containsCallbackType(typeNode, ctx.typeAliasMap)) return false;
  return mapCallbackType(typeNode, ownerName, ctx, methodTypeParams) === null;
}

function isNullishTypeNode(typeNode: ts.TypeNode | undefined): boolean {
  const t = unwrapTypeNode(typeNode);
  return Boolean(
    t && (
      t.kind === ts.SyntaxKind.UndefinedKeyword ||
      t.kind === ts.SyntaxKind.NullKeyword ||
      (ts.isLiteralTypeNode(t) && t.literal.kind === ts.SyntaxKind.NullKeyword)
    ),
  );
}

function splitNullableUnion(typeNode: ts.TypeNode | undefined): { nullish: boolean; members: ts.TypeNode[] } {
  const t = unwrapTypeNode(typeNode);
  if (!t) return { nullish: false, members: [] };
  if (ts.isUnionTypeNode(t)) {
    const members: ts.TypeNode[] = [];
    let nullish = false;
    for (const raw of t.types) {
      if (isNullishTypeNode(raw)) nullish = true;
      else {
        const u = unwrapTypeNode(raw);
        if (u) members.push(u);
      }
    }
    return { nullish, members };
  }
  return isNullishTypeNode(t) ? { nullish: true, members: [] } : { nullish: false, members: [t] };
}

function extractLiteralUnionValues(typeNode: ts.TypeNode | undefined): LiteralUnionInfo | null {
  const { nullish, members } = splitNullableUnion(typeNode);
  if (members.length === 0) return null;
  let base: "string" | "number" | null = null;
  const values: Array<string | number> = [];
  for (const member of members) {
    const t = unwrapTypeNode(member);
    if (!t || !ts.isLiteralTypeNode(t)) return null;
    const lit = t.literal;
    const entry = ts.isStringLiteral(lit)
      ? { base: "string" as const, value: lit.text }
      : ts.isNumericLiteral(lit)
        ? { base: "number" as const, value: Number(lit.text) }
        : ts.isPrefixUnaryExpression(lit) && lit.operator === ts.SyntaxKind.MinusToken && ts.isNumericLiteral(lit.operand)
          ? { base: "number" as const, value: -Number(lit.operand.text) }
          : null;
    if (!entry || (base !== null && base !== entry.base)) return null;
    base = entry.base;
    values.push(entry.value);
  }
  return base ? { base, values, nullish } : null;
}

function extractNamedLiteralUnion(name: string, aliasMap: TypeAliasMap, visited = new Set<string>()): LiteralUnionInfo | null {
  if (visited.has(name)) return null;
  const decl = aliasMap.get(name);
  if (!decl) return null;
  visited.add(name);
  const direct = extractLiteralUnionValues(decl.type);
  if (direct) return direct;
  const { nullish, members } = splitNullableUnion(decl.type);
  const only = members.length === 1 ? unwrapTypeNode(members[0]) : undefined;
  if (only && ts.isTypeReferenceNode(only) && ts.isIdentifier(only.typeName)) {
    const inner = extractNamedLiteralUnion(only.typeName.text, aliasMap, visited);
    if (inner) return { ...inner, nullish: inner.nullish || nullish };
  }
  return null;
}

function registerLiteralEnum(
  ctx: ExtractContext,
  union: LiteralUnionInfo,
  opts: { key: string; defaultName: string; fieldJsName: string; doc: string },
): IrType {
  const name = ctx.enumNames[opts.key] || opts.defaultName;
  if (ctx.enumMap.has(name)) return { kind: "enum", name };
  const overrides = ctx.enumVariants[name] || ctx.enumVariants[opts.key] || {};
  const used = new Set<string>();
  const members = union.values.map((value) => {
    const raw = overrides[String(value)] || (
      union.base === "number"
        ? `${/rotate|angle/i.test(opts.fieldJsName) ? "Deg" : "N"}${String(value).replace(/^-/, "Neg").replace(/[^A-Za-z0-9_]/g, "_")}`
        : pascalCaseIdent(String(value).replace(/^image\//, ""))
    );
    const variant = /^[A-Za-z_][A-Za-z0-9_]*$/.test(raw) ? raw : pascalCaseIdent(raw);
    let unique = variant;
    for (let suffix = 2; used.has(unique); suffix++) unique = `${variant}${suffix}`;
    used.add(unique);
    return { name: unique, value };
  });
  ctx.enumMap.set(name, { name, base: union.base, doc: opts.doc || `TypeScript literal union \`${name}\`.`, members });
  return { kind: "enum", name };
}

// ---------------------------------------------------------------------------
// Type mapping
// ---------------------------------------------------------------------------

function parseSimpleType(spec: string, ctx: ExtractContext): IrType {
  if (spec.startsWith("async:")) return { kind: "async", inner: parseSimpleType(spec.slice(6), ctx) };
  if (spec.endsWith("?")) return { kind: "option", inner: parseSimpleType(spec.slice(0, -1), ctx) };
  if (spec.endsWith("[]")) return { kind: "array", inner: parseSimpleType(spec.slice(0, -2), ctx) };
  if (SCALAR_KINDS.has(spec)) return { kind: spec as Extract<IrType, { inner?: never; name?: never }>["kind"] };
  if (ctx.enumMap.has(spec) || ctx.customEnumSet.has(spec)) return { kind: "enum", name: spec };
  if (ctx.handleSet.has(spec)) return { kind: "handle", name: spec };
  if (ctx.dataStructSet.has(spec)) return { kind: "data", name: spec };
  if (ctx.optionStructSet.has(spec)) return { kind: "option_struct", name: spec };
  return { kind: "js_value" };
}

function applyTypeOverride(key: string, current: IrType, ctx: ExtractContext): IrType {
  const spec = ctx.typeOverrides[key];
  if (!spec) return current;
  ctx.matchedOverrides.add(key);
  const parsed = parseSimpleType(spec, ctx);
  if (parsed.kind === "js_value" && spec !== "js_value") {
    throw new Error(`[cf-sys-gen] Unknown typeOverride "${spec}" for "${key}"`);
  }
  return current.kind === "option" && parsed.kind !== "option"
    ? { kind: "option", inner: parsed }
    : parsed;
}

function containsJsValue(t: IrType): boolean {
  if (t.kind === "js_value") return true;
  if (t.kind === "fn") return false;
  return "inner" in t ? containsJsValue(t.inner) : false;
}

function asOption(t: IrType): IrType {
  if (t.kind !== "option") return { kind: "option", inner: t };
  return t.inner.kind === "option" ? t.inner : t;
}

/** Option structs only emit `to_js_value`, and JS callbacks only appear in parameter position. */
function widenOutputType(t: IrType): IrType {
  if (t.kind === "option_struct" || t.kind === "fn") return { kind: "js_value" };
  if (t.kind === "array" || t.kind === "async") return { kind: t.kind, inner: widenOutputType(t.inner) };
  if (t.kind === "option") {
    const inner = widenOutputType(t.inner);
    return inner.kind === "js_value" ? inner : { kind: "option", inner };
  }
  return t;
}

function irTypesEqual(a: IrType, b: IrType): boolean {
  if (a.kind !== b.kind) return false;
  if (a.kind === "fn" && b.kind === "fn") {
    return a.params.length === b.params.length &&
      a.params.every((p, i) => irTypesEqual(p, b.params[i])) &&
      irTypesEqual(a.ret, b.ret);
  }
  if ("name" in a && "name" in b) return a.name === b.name;
  if ("inner" in a && "inner" in b) return irTypesEqual(a.inner, b.inner);
  return true;
}

function isStringGenericParam(
  ownerName: string,
  paramName: string,
  declMap: DeclMap,
  methodTypeParams?: readonly ts.TypeParameterDeclaration[],
): boolean {
  if (
    (methodTypeParams || []).some((tp) => {
      if (tp.name.text !== paramName) return false;
      const c = tp.constraint;
      if (!c) return false;
      if (unwrapTypeNode(c)?.kind === ts.SyntaxKind.StringKeyword) return true;
      return ts.isTypeOperatorNode(c) && c.operator === ts.SyntaxKind.KeyOfKeyword;
    })
  ) {
    return true;
  }
  return (declMap.get(ownerName) || []).some((decl) =>
    (decl.typeParameters || []).some(
      (tp) => tp.name.text === paramName && unwrapTypeNode(tp.constraint)?.kind === ts.SyntaxKind.StringKeyword,
    ),
  );
}

function mapTsTypeNode(
  typeNode: ts.TypeNode | undefined,
  ownerName: string,
  ctx: ExtractContext,
  methodTypeParams?: readonly ts.TypeParameterDeclaration[],
  visited = new Set<string>(),
): IrType {
  const node = unwrapTypeNode(typeNode);
  if (!node) return { kind: "js_value" };
  if (ts.isFunctionTypeNode(node)) {
    return mapCallbackType(node, ownerName, ctx, methodTypeParams, visited) ?? { kind: "js_value" };
  }
  if (node.kind === ts.SyntaxKind.VoidKeyword || node.kind === ts.SyntaxKind.UndefinedKeyword) return { kind: "void" };
  if (node.kind === ts.SyntaxKind.StringKeyword) return { kind: "string" };
  if (node.kind === ts.SyntaxKind.BooleanKeyword) return { kind: "bool" };
  if (node.kind === ts.SyntaxKind.NumberKeyword) return { kind: "double" };
  if (node.kind === ts.SyntaxKind.BigIntKeyword) return { kind: "int64" };
  if (node.kind === ts.SyntaxKind.ThisType) return { kind: "handle", name: ownerName };
  if (ts.isLiteralTypeNode(node)) {
    if (ts.isStringLiteral(node.literal)) return { kind: "string" };
    if (ts.isNumericLiteral(node.literal)) return { kind: "double" };
    if (node.literal.kind === ts.SyntaxKind.TrueKeyword || node.literal.kind === ts.SyntaxKind.FalseKeyword) {
      return { kind: "bool" };
    }
    return { kind: "js_value" };
  }
  if (ts.isArrayTypeNode(node)) {
    return { kind: "array", inner: mapTsTypeNode(node.elementType, ownerName, ctx, methodTypeParams, visited) };
  }
  if (ts.isIntersectionTypeNode(node)) {
    const meaningful = node.types
      .map((m) => unwrapTypeNode(m))
      .filter((m): m is ts.TypeNode => m !== undefined && !isIgnorableIntersectionMember(m));
    if (meaningful.length === 1) {
      const mapped = mapTsTypeNode(meaningful[0], ownerName, ctx, methodTypeParams, visited);
      if (mapped.kind === "data" || mapped.kind === "handle" || mapped.kind === "option_struct") return mapped;
    }
    return { kind: "js_value" };
  }
  if (ts.isUnionTypeNode(node)) {
    const { nullish, members } = splitNullableUnion(node);
    if (members.length === 0) return { kind: "void" };
    if (
      members.length === 2 &&
      members.some((m) => m.kind === ts.SyntaxKind.NumberKeyword) &&
      members.some((m) => m.kind === ts.SyntaxKind.BigIntKeyword)
    ) {
      return nullish ? { kind: "option", inner: { kind: "int64" } } : { kind: "int64" };
    }
    if (members.length > 1) {
      const mapped = members.map((m) => mapTsTypeNode(m, ownerName, ctx, methodTypeParams, visited));
      if (mapped.every((m) => m.kind === "string")) {
        return nullish ? { kind: "option", inner: { kind: "string" } } : { kind: "string" };
      }
      if (mapped.every((m) => m.kind === "array" && m.inner.kind === "double")) {
        const arr: IrType = { kind: "array", inner: { kind: "double" } };
        return nullish ? { kind: "option", inner: arr } : arr;
      }
      return { kind: "js_value" };
    }
    const inner = mapTsTypeNode(members[0], ownerName, ctx, methodTypeParams, visited);
    return inner.kind === "void" || inner.kind === "js_value" ? inner : nullish ? { kind: "option", inner } : inner;
  }
  if (ts.isTypeReferenceNode(node) && ts.isIdentifier(node.typeName)) {
    const name = node.typeName.text;
    if (EVENT_LISTENER_TYPE_NAMES.has(name)) {
      return { kind: "fn", params: [{ kind: "js_value" }], ret: { kind: "void" } };
    }
    if (name === "Promise" && node.typeArguments?.length === 1) {
      return { kind: "async", inner: mapTsTypeNode(node.typeArguments[0], ownerName, ctx, methodTypeParams, visited) };
    }
    if ((name === "Array" || name === "ReadonlyArray") && node.typeArguments?.length === 1) {
      return { kind: "array", inner: mapTsTypeNode(node.typeArguments[0], ownerName, ctx, methodTypeParams, visited) };
    }
    if (name === "ArrayBuffer" || name === "Uint8Array" || name === "ArrayBufferView") return { kind: "bytes" };
    if (name === "Date") return { kind: "date" };
    if (DOUBLE_ARRAY_TYPE_NAMES.has(name)) return { kind: "array", inner: { kind: "double" } };
    if (name === "Record") {
      const ok = node.typeArguments?.length === 2 &&
        unwrapTypeNode(node.typeArguments[0])?.kind === ts.SyntaxKind.StringKeyword &&
        unwrapTypeNode(node.typeArguments[1])?.kind === ts.SyntaxKind.StringKeyword;
      return ok ? { kind: "string_map" } : { kind: "js_value" };
    }
    if (ctx.handleSet.has(name)) return { kind: "handle", name };
    if (ctx.dataStructSet.has(name)) return { kind: "data", name };
    if (ctx.optionStructSet.has(name)) return { kind: "option_struct", name };
    if (ctx.enumMap.has(name)) return { kind: "enum", name };
    if (isStringGenericParam(ownerName, name, ctx.declMap, methodTypeParams)) return { kind: "string" };
    const alias = ctx.typeAliasMap.get(name);
    if (alias && !alias.typeParameters?.length && !visited.has(name)) {
      return mapTsTypeNode(alias.type, ownerName, ctx, methodTypeParams, new Set([...visited, name]));
    }
  }
  return { kind: "js_value" };
}

function resolveTypeNode(
  typeNode: ts.TypeNode | undefined,
  ownerName: string,
  ctx: ExtractContext,
  inlineEnumKey?: string,
  methodTypeParams?: readonly ts.TypeParameterDeclaration[],
): IrType {
  const split = splitNullableUnion(typeNode);
  const only = split.members.length === 1 ? unwrapTypeNode(split.members[0]) : undefined;
  if (only && ts.isTypeReferenceNode(only) && ts.isIdentifier(only.typeName)) {
    const aliasName = only.typeName.text;
    const mappedName = ctx.enumNames[aliasName] || aliasName;
    if (ctx.enumMap.has(mappedName)) {
      const en: IrType = { kind: "enum", name: mappedName };
      return split.nullish ? { kind: "option", inner: en } : en;
    }
    const aliasUnion = extractNamedLiteralUnion(aliasName, ctx.typeAliasMap);
    if (aliasUnion && aliasUnion.values.length <= MAX_LITERAL_ENUM_VALUES) {
      const decl = ctx.typeAliasMap.get(aliasName);
      const en = registerLiteralEnum(ctx, aliasUnion, {
        key: aliasName,
        defaultName: aliasName,
        fieldJsName: inlineEnumKey ?? aliasName,
        doc: decl ? extractJsDoc(decl) : "",
      });
      return split.nullish || aliasUnion.nullish ? { kind: "option", inner: en } : en;
    }
  }
  if (inlineEnumKey !== undefined) {
    const inline = extractLiteralUnionValues(typeNode);
    const enumKey = `${ownerName}.${inlineEnumKey}`;
    if (
      inline &&
      inline.values.length <= MAX_LITERAL_ENUM_VALUES &&
      (inline.values.length > 1 || Boolean(ctx.enumNames[enumKey]))
    ) {
      const en = registerLiteralEnum(ctx, inline, {
        key: enumKey,
        defaultName: `${ownerName}${pascalCaseIdent(inlineEnumKey)}`,
        fieldJsName: inlineEnumKey,
        doc: "",
      });
      return inline.nullish ? { kind: "option", inner: en } : en;
    }
  }
  return mapTsTypeNode(typeNode, ownerName, ctx, methodTypeParams);
}

function normalizeStructFieldType(t: IrType, preserveJsValue: boolean): IrType {
  if (t.kind === "fn") return preserveJsValue ? { kind: "js_value" } : { kind: "json" };
  if (t.kind === "js_value" && !preserveJsValue) return { kind: "json" };
  if (t.kind === "option") {
    const inner = normalizeStructFieldType(t.inner, preserveJsValue);
    return inner.kind === "option" ? inner : { kind: "option", inner };
  }
  if (t.kind === "array") {
    return { kind: "array", inner: normalizeStructFieldType(t.inner, preserveJsValue) };
  }
  return t;
}

// ---------------------------------------------------------------------------
// `.d.ts` loader
// ---------------------------------------------------------------------------

function resolveRelativeDtsPath(fromFile: string, specifier: string): string | null {
  if (!specifier.startsWith(".")) return null;
  const base = path.resolve(path.dirname(fromFile), specifier);
  const candidates = [
    base,
    base.replace(/\.mjs$/, ".d.mts"),
    base.replace(/\.js$/, ".d.ts"),
    base.replace(/\.cjs$/, ".d.cts"),
    `${base}.d.mts`,
    `${base}.d.ts`,
  ];
  return candidates.find((c) => fs.existsSync(c) && fs.statSync(c).isFile()) ?? null;
}

function loadDtsDeclarations(
  entryPath: string,
  declMap: DeclMap,
  varDeclMap: VarDeclMap,
  globalClassSet: Set<string>,
  aliasMap: TypeAliasMap,
  opts: { only?: string[]; allowOverwrite: boolean },
): void {
  const visited = new Set<string>();
  const onlySet = opts.only ? new Set(opts.only) : null;
  if (!fs.existsSync(entryPath)) throw new Error(`[cf-sys-gen] Missing declaration file: ${entryPath}`);

  function visit(filePath: string, canOverwrite: boolean): void {
    const resolved = path.resolve(filePath);
    if (visited.has(resolved) || !fs.existsSync(resolved)) return;
    visited.add(resolved);
    const sf = ts.createSourceFile(resolved, fs.readFileSync(resolved, "utf8"), ts.ScriptTarget.Latest, true, ts.ScriptKind.TS);
    const refs: string[] = [];
    const allow = (name: string) => (!onlySet || onlySet.has(name)) && (canOverwrite || (!declMap.has(name) && !aliasMap.has(name)));
    const collect = (node: ts.Node, inModule: boolean): void => {
      if ((ts.isImportDeclaration(node) || ts.isExportDeclaration(node)) && node.moduleSpecifier && ts.isStringLiteral(node.moduleSpecifier)) {
        const next = resolveRelativeDtsPath(resolved, node.moduleSpecifier.text);
        if (next) refs.push(next);
      }
      if ((ts.isInterfaceDeclaration(node) || ts.isClassDeclaration(node)) && node.name && allow(node.name.text)) {
        const list = declMap.get(node.name.text) || [];
        list.push(node);
        declMap.set(node.name.text, list);
        if (ts.isClassDeclaration(node) && !inModule) globalClassSet.add(node.name.text);
      } else if (ts.isTypeAliasDeclaration(node) && allow(node.name.text)) {
        aliasMap.set(node.name.text, node);
      } else if (!inModule && ts.isVariableStatement(node)) {
        for (const decl of node.declarationList.declarations) {
          if (ts.isIdentifier(decl.name) && (!onlySet || onlySet.has(decl.name.text))) {
            const list = varDeclMap.get(decl.name.text) || [];
            list.push(decl);
            varDeclMap.set(decl.name.text, list);
          }
        }
      }
      const nextInModule = inModule || (ts.isModuleDeclaration(node) && ts.isStringLiteral(node.name));
      ts.forEachChild(node, (child) => collect(child, nextInModule));
    };
    collect(sf, false);
    for (const next of refs) visit(next, false);
  }
  visit(entryPath, opts.allowOverwrite);
}

// ---------------------------------------------------------------------------
// Member & branch collection
// ---------------------------------------------------------------------------

function collectTypeNodeMembers(typeNode: ts.TypeNode | undefined): ts.TypeElement[] {
  const t = unwrapTypeNode(typeNode);
  if (!t) return [];
  if (ts.isTypeLiteralNode(t)) return Array.from(t.members);
  if (ts.isIntersectionTypeNode(t)) return t.types.flatMap(collectTypeNodeMembers);
  return [];
}

function resolveDeclMembers(decl: DeclNode, declMap: DeclMap, aliasMap: TypeAliasMap, visited: Set<string>): Array<ts.TypeElement | ts.ClassElement> {
  const out: Array<ts.TypeElement | ts.ClassElement> = [];
  for (const clause of decl.heritageClauses || []) {
    if (clause.token !== ts.SyntaxKind.ExtendsKeyword) continue;
    for (const expr of clause.types) {
      const name = ts.isIdentifier(expr.expression)
        ? expr.expression.text
        : ts.isPropertyAccessExpression(expr.expression) ? expr.expression.name.text : null;
      if (!name || visited.has(name)) continue;
      visited.add(name);
      for (const base of declMap.get(name) || []) out.push(...resolveDeclMembers(base, declMap, aliasMap, visited));
      const alias = aliasMap.get(name);
      if (alias) out.push(...collectTypeNodeMembers(alias.type));
    }
  }
  return [...out, ...decl.members];
}

function extractLiteralKeys(typeNode: ts.TypeNode | undefined): Set<string> | null {
  const t = unwrapTypeNode(typeNode);
  if (!t) return null;
  if (ts.isLiteralTypeNode(t) && ts.isStringLiteral(t.literal)) return new Set([t.literal.text]);
  if (!ts.isUnionTypeNode(t)) return null;
  const keys = new Set<string>();
  for (const m of t.types) {
    const u = unwrapTypeNode(m);
    if (!u || !ts.isLiteralTypeNode(u) || !ts.isStringLiteral(u.literal)) return null;
    keys.add(u.literal.text);
  }
  return keys;
}

function collectTypeNodeBranches(typeNode: ts.TypeNode | undefined, declMap: DeclMap, aliasMap: TypeAliasMap, visited: Set<string>): BranchEntry[][] {
  const t = unwrapTypeNode(typeNode);
  if (!t) return [];
  if (ts.isUnionTypeNode(t)) {
    return t.types.filter((m) => !isNullishTypeNode(m)).flatMap((m) => collectTypeNodeBranches(m, declMap, aliasMap, visited));
  }
  if (ts.isIntersectionTypeNode(t)) {
    let branches: BranchEntry[][] = [[]];
    for (const part of t.types) {
      const pb = collectTypeNodeBranches(part, declMap, aliasMap, visited);
      if (pb.length > 0) branches = branches.flatMap((b) => pb.map((p) => [...b, ...p]));
    }
    return branches;
  }
  if (ts.isTypeLiteralNode(t)) return [Array.from(t.members).map((member) => ({ member }))];
  if (ts.isTypeReferenceNode(t) && ts.isIdentifier(t.typeName)) {
    const name = t.typeName.text;
    if ((name === "Partial" || name === "Pick" || name === "Omit") && t.typeArguments?.length) {
      const branches = collectTypeNodeBranches(t.typeArguments[0], declMap, aliasMap, visited);
      if (name === "Partial") return branches.map((b) => b.map((e) => ({ ...e, forceOptional: true })));
      const keys = extractLiteralKeys(t.typeArguments[1]);
      if (!keys) return branches;
      return branches.map((b) => b.filter((e) => {
        const jsName = ts.isPropertySignature(e.member) ? getPropertyNameText(e.member.name) : null;
        return jsName !== null && (name === "Pick" ? keys.has(jsName) : !keys.has(jsName));
      }));
    }
    if (name === "Record" || visited.has(name)) return [];
    const next = new Set([...visited, name]);
    const decls = declMap.get(name) || [];
    const alias = aliasMap.get(name);
    const branches: BranchEntry[][] = [];
    if (decls.length > 0) {
      branches.push(decls.flatMap((d) => resolveDeclMembers(d, declMap, aliasMap, new Set(next))).map((member) => ({ member })));
    }
    if (alias) branches.push(...collectTypeNodeBranches(alias.type, declMap, aliasMap, next));
    return branches;
  }
  return [];
}

function mergeDataFieldTypes(a: IrType | null, b: IrType): IrType {
  if (!a) return b;
  if (irTypesEqual(a, b)) return a;
  if (a.kind === "js_value" || b.kind === "js_value") return { kind: "js_value" };
  if (a.kind === "option" && b.kind === "option") return { kind: "option", inner: mergeDataFieldTypes(a.inner, b.inner) };
  if (a.kind === "option") return { kind: "option", inner: mergeDataFieldTypes(a.inner, b) };
  if (b.kind === "option") return { kind: "option", inner: mergeDataFieldTypes(a, b.inner) };
  if (a.kind === "array" && b.kind === "array") return { kind: "array", inner: mergeDataFieldTypes(a.inner, b.inner) };
  if (a.kind === b.kind) return "name" in a && "name" in b && a.name !== b.name ? { kind: "js_value" } : a;
  if ((a.kind === "string" && b.kind === "enum") || (a.kind === "enum" && b.kind === "string")) return { kind: "string" };
  return { kind: "js_value" };
}

// ---------------------------------------------------------------------------
// Struct & interface extraction
// ---------------------------------------------------------------------------

function extractDataStruct(name: string, sourceDts: string, ctx: ExtractContext): DataStructIr {
  const decls = ctx.declMap.get(name) || [];
  const aliasDecl = ctx.typeAliasMap.get(name);
  if (decls.length === 0 && !aliasDecl) throw new Error(`Data struct "${name}" not found in ${sourceDts}`);

  const branches: BranchEntry[][] = [];
  if (decls.length > 0) {
    branches.push(decls.flatMap((d) => resolveDeclMembers(d, ctx.declMap, ctx.typeAliasMap, new Set([name]))).map((member) => ({ member })));
  }
  if (aliasDecl) branches.push(...collectTypeNodeBranches(aliasDecl.type, ctx.declMap, ctx.typeAliasMap, new Set([name])));
  if (branches.length === 0) branches.push([]);

  const order: string[] = [];
  const occsByName = new Map<string, Array<{ member: ts.PropertySignature; forceOptional?: boolean }>>();
  for (const branch of branches) {
    const seen = new Set<string>();
    for (const entry of branch) {
      if (!ts.isPropertySignature(entry.member)) continue;
      const jsName = getPropertyNameText(entry.member.name);
      if (!jsName || seen.has(jsName)) continue;
      seen.add(jsName);
      if (!occsByName.has(jsName)) {
        order.push(jsName);
        occsByName.set(jsName, []);
      }
      occsByName.get(jsName)!.push({ member: entry.member, forceOptional: entry.forceOptional });
    }
  }

  const forceAllOptional = ctx.partialDataStructSet.has(name);
  const fields = order.map((jsName) => {
    const occs = occsByName.get(jsName)!;
    let optional = forceAllOptional || occs.length < branches.length;
    let merged: IrType | null = null;
    for (const occ of occs) {
      if (occ.member.questionToken) optional = true;
      if (occ.forceOptional !== undefined) optional = forceAllOptional || occ.forceOptional;
      merged = mergeDataFieldTypes(merged, normalizeStructFieldType(resolveTypeNode(occ.member.type, name, ctx, jsName), true));
    }
    const base = applyTypeOverride(
      `${name}.${jsName}`,
      normalizeStructFieldType(merged ?? { kind: "js_value" }, true),
      ctx,
    );
    return { jsName, mbtName: safeMbtIdent(jsName), optional, type: optional ? asOption(base) : base };
  });
  const deriveToJson = ctx.jsonDataStructSet.has(name);
  return { name, doc: extractJsDoc(decls[0] || aliasDecl!), ...(deriveToJson ? { deriveToJson } : {}), fields };
}

function extractOptionStruct(name: string, sourceDts: string, ctx: ExtractContext): OptionStructIr {
  const decls = ctx.declMap.get(name) || [];
  const aliasDecl = ctx.typeAliasMap.get(name);
  if (decls.length === 0 && !aliasDecl) throw new Error(`Option struct "${name}" not found in ${sourceDts}`);

  const visited = new Set([name]);
  const members = [
    ...decls.flatMap((d) => resolveDeclMembers(d, ctx.declMap, ctx.typeAliasMap, visited)),
    ...(aliasDecl ? collectTypeNodeMembers(aliasDecl.type) : []),
  ];
  const seen = new Set<string>();
  const fields: OptionStructIr["fields"] = [];
  for (const member of members) {
    if (!ts.isPropertySignature(member)) continue;
    const jsName = getPropertyNameText(member.name);
    if (!jsName || seen.has(jsName)) continue;
    seen.add(jsName);
    let type = applyTypeOverride(
      `${name}.${jsName}`,
      normalizeStructFieldType(resolveTypeNode(member.type, name, ctx, jsName), true),
      ctx,
    );
    if (member.questionToken) type = asOption(type);
    const inputTrait = ctx.optionFieldTraits[`${name}.${jsName}`];
    fields.push({
      jsName,
      mbtName: safeMbtIdent(jsName),
      required: type.kind !== "option",
      type,
      ...(inputTrait ? { inputTrait } : {}),
    });
  }
  const deriveToJson = ctx.jsonDataStructSet.has(name);
  return { name, doc: extractJsDoc(decls[0] || aliasDecl!), ...(deriveToJson ? { deriveToJson } : {}), fields };
}

function attachParamTraits(
  ifaceName: string,
  jsName: string,
  params: ParamIr[],
  ctx: ExtractContext,
): ParamIr[] {
  return params.map((p) => {
    const key = `${ifaceName}.${jsName}.${p.jsName}`;
    const inputTrait = ctx.methodParamTraits[key];
    if (!inputTrait) return p;
    ctx.matchedParamTraits.add(key);
    return { ...p, inputTrait };
  });
}

function extractMethodGroup(
  ifaceName: string,
  jsName: string,
  sigs: MethodLike[],
  ctx: ExtractContext,
  overrideReturnType?: IrType,
): CallableIr {
  const seenKeys = new Set<string>();
  const mapped: Array<{ params: ParamIr[]; returnType: IrType; doc: string }> = [];
  for (const sig of sigs) {
    const params: ParamIr[] = sig.parameters.map((p, idx) => {
      const pName = getPropertyNameText(p.name) || `arg${idx}`;
      const paramKey = `${ifaceName}.${jsName}.${pName}`;
      const forceRequired = ctx.requiredParams.has(paramKey);
      if (forceRequired) ctx.matchedRequiredParams.add(paramKey);
      const optional = forceRequired ? false : Boolean(p.questionToken);
      const raw = applyTypeOverride(
        paramKey,
        resolveTypeNode(p.type, ifaceName, ctx, undefined, sig.typeParameters),
        ctx,
      );
      return { jsName: pName, mbtName: safeMbtIdent(pName), optional, rest: Boolean(p.dotDotDotToken), type: optional ? asOption(raw) : raw };
    });
    const returnType = overrideReturnType ?? (
      ctx.fluentVoidInterfaces.has(ifaceName) &&
      unwrapTypeNode(sig.type)?.kind === ts.SyntaxKind.ThisType
        ? { kind: "void" }
        : widenOutputType(resolveTypeNode(sig.type, ifaceName, ctx, undefined, sig.typeParameters))
    );
    const entry = { params, returnType, doc: extractJsDoc(sig) };
    const key = JSON.stringify({ params: params.map((p) => [p.optional, p.rest, p.type]), returnType: entry.returnType });
    if (!seenKeys.has(key)) {
      seenKeys.add(key);
      mapped.push(entry);
    }
  }

  // Single overload with zero degraded `js_value` types -> emit directly.
  if (mapped.length === 1 && !mapped[0].params.some((p) => containsJsValue(p.type)) && !containsJsValue(mapped[0].returnType)) {
    return {
      jsName,
      mbtName: safeMbtIdent(jsName),
      ...mapped[0],
      params: attachParamTraits(ifaceName, jsName, mapped[0].params, ctx),
    };
  }

  // Multiple overloads or any `js_value` degradation -> collapse to one method keeping its canonical name.
  const maxArity = Math.max(0, ...mapped.map((s) => s.params.length));
  const usedNames = new Set<string>();
  const params: ParamIr[] = Array.from({ length: maxArity }, (_, i) => {
    const present = mapped.filter((s) => i < s.params.length).map((s) => s.params[i]);
    const allHave = present.length === mapped.length;
    const paramKey = `${ifaceName}.${jsName}.${present[0].jsName}`;
    const forceRequired = ctx.requiredParams.has(paramKey);
    if (forceRequired) ctx.matchedRequiredParams.add(paramKey);
    const optional = forceRequired ? false : (!allHave || present.some((p) => p.optional));
    const rest = allHave && i === maxArity - 1 && present.every((p) => p.rest);
    const bases = present.map((p) => (p.optional && p.type.kind === "option" ? p.type.inner : p.type));
    const agree = allHave && !containsJsValue(bases[0]) && bases.every((t) => irTypesEqual(t, bases[0]));
    let type: IrType = agree ? bases[0] : rest && bases.every((t) => t.kind === "array") ? { kind: "array", inner: { kind: "js_value" } } : { kind: "js_value" };
    type = applyTypeOverride(paramKey, type, ctx);
    if (optional) type = asOption(type);
    let mbtName = safeMbtIdent(present[0].jsName);
    if (usedNames.has(mbtName)) mbtName = `${mbtName}_${i}`;
    usedNames.add(mbtName);
    return { jsName: present[0].jsName, mbtName, optional, rest, type };
  });

  const allAsync = mapped.every((s) => s.returnType.kind === "async");
  const returnType: IrType = allAsync
    ? (() => {
        const inners = mapped.map((s) => (s.returnType as { kind: "async"; inner: IrType }).inner);
        return { kind: "async", inner: !containsJsValue(inners[0]) && inners.every((t) => irTypesEqual(t, inners[0])) ? inners[0] : { kind: "js_value" } };
      })()
    : !containsJsValue(mapped[0].returnType) && mapped.every((s) => irTypesEqual(s.returnType, mapped[0].returnType))
      ? mapped[0].returnType
      : { kind: "js_value" };

  return {
    jsName,
    mbtName: safeMbtIdent(jsName),
    doc: mapped.find((s) => s.doc)?.doc || "",
    params: attachParamTraits(ifaceName, jsName, params, ctx),
    returnType,
  };
}

function extractInterface(ifaceName: string, sourceDts: string, ctx: ExtractContext): InterfaceIr {
  const decls = ctx.declMap.get(ifaceName) || [];
  const aliasDecl = ctx.typeAliasMap.get(ifaceName);
  if (decls.length === 0 && !aliasDecl) throw new Error(`Interface/class "${ifaceName}" not found in ${sourceDts}`);

  const visited = new Set([ifaceName]);
  const allMembers = [
    ...decls.flatMap((d) => resolveDeclMembers(d, ctx.declMap, ctx.typeAliasMap, visited)),
    ...(aliasDecl ? collectTypeNodeMembers(aliasDecl.type) : []),
  ];
  const properties: GetterIr[] = [];
  const seenProps = new Set<string>();
  const methodsByJsName = new Map<string, MethodLike[]>();
  const staticMethodsByJsName = new Map<string, MethodLike[]>();
  const ctorSigs: MethodLike[] = [];
  for (const member of allMembers) {
    if (hasModifier(member, ts.SyntaxKind.StaticKeyword)) {
      if (ctx.globalClassSet.has(ifaceName) && ts.isMethodDeclaration(member)) {
        const jsName = getPropertyNameText(member.name);
        if (!jsName || jsName.startsWith("Symbol.")) continue;
        const list = staticMethodsByJsName.get(jsName) || [];
        list.push(member);
        staticMethodsByJsName.set(jsName, list);
      }
      continue;
    }
    if (ts.isConstructorDeclaration(member)) continue;
    if (ts.isPropertySignature(member) || ts.isPropertyDeclaration(member) || ts.isGetAccessorDeclaration(member)) {
      const jsName = getPropertyNameText(member.name);
      if (!jsName || seenProps.has(jsName)) continue;
      seenProps.add(jsName);
      let propType = applyTypeOverride(
        `${ifaceName}.${jsName}`,
        widenOutputType(resolveTypeNode(member.type, ifaceName, ctx)),
        ctx,
      );
      if (
        (ts.isPropertySignature(member) || ts.isPropertyDeclaration(member)) &&
        member.questionToken &&
        propType.kind !== "js_value" &&
        propType.kind !== "void" &&
        propType.kind !== "async"
      ) {
        propType = asOption(propType);
      }
      properties.push({ jsName, mbtName: safeMbtIdent(jsName), doc: extractJsDoc(member), type: propType });
    } else if (ts.isMethodSignature(member) || ts.isMethodDeclaration(member)) {
      const jsName = getPropertyNameText(member.name);
      if (!jsName || jsName.startsWith("Symbol.")) continue;
      const list = methodsByJsName.get(jsName) || [];
      list.push(member);
      methodsByJsName.set(jsName, list);
    }
  }
  if (ctx.globalClassSet.has(ifaceName)) {
    for (const decl of decls) {
      if (!ts.isClassDeclaration(decl) || hasModifier(decl, ts.SyntaxKind.AbstractKeyword)) continue;
      for (const member of decl.members) {
        if (ts.isConstructorDeclaration(member)) ctorSigs.push(member);
      }
    }
  }
  for (const varDecl of ctx.varDeclMap.get(ifaceName) || []) {
    const varType = unwrapTypeNode(varDecl.type);
    if (!varType || !ts.isTypeLiteralNode(varType)) continue;
    for (const member of varType.members) {
      if (ts.isConstructSignatureDeclaration(member)) {
        ctorSigs.push(member);
      } else if (ts.isMethodSignature(member)) {
        const jsName = getPropertyNameText(member.name);
        if (!jsName || jsName.startsWith("Symbol.")) continue;
        const list = staticMethodsByJsName.get(jsName) || [];
        list.push(member);
        staticMethodsByJsName.set(jsName, list);
      }
    }
  }
  const filterUsable = (sigs: MethodLike[]) =>
    sigs.filter(
      (sig) =>
        !sig.parameters.some((p) => hasUnsupportedCallbackType(p.type, ifaceName, ctx, sig.typeParameters)) &&
        !isIteratorReturnType(sig.type, ctx.typeAliasMap),
    );
  const methods = Array.from(methodsByJsName.entries()).flatMap(([jsName, sigs]) => {
    const usable = filterUsable(sigs);
    return usable.length === 0 ? [] : [extractMethodGroup(ifaceName, jsName, usable, ctx)];
  });
  const usableCtors = filterUsable(ctorSigs);
  const ctors = usableCtors.length > 0
    ? [extractMethodGroup(ifaceName, "new", usableCtors, ctx, { kind: "handle", name: ifaceName })]
    : undefined;
  const usedNames = new Set([
    ...properties.map((p) => p.mbtName),
    ...methods.map((m) => m.mbtName),
    ...(ctors || []).map((c) => c.mbtName),
  ]);
  const staticMethodsList = Array.from(staticMethodsByJsName.entries()).flatMap(([jsName, sigs]) => {
    const usable = filterUsable(sigs);
    if (usable.length === 0) return [];
    const callable = extractMethodGroup(ifaceName, jsName, usable, ctx);
    if (usedNames.has(callable.mbtName)) callable.mbtName = `static_${callable.mbtName}`;
    usedNames.add(callable.mbtName);
    return [callable];
  });
  const staticMethods = staticMethodsList.length > 0 ? staticMethodsList : undefined;
  return { name: ifaceName, doc: extractJsDoc(decls[0] || aliasDecl!), properties, ctors, staticMethods, methods };
}

// ---------------------------------------------------------------------------
// Entrypoint
// ---------------------------------------------------------------------------

export function extractIr(manifest: Manifest, rootDir: string): Ir {
  const declMap: DeclMap = new Map();
  const varDeclMap: VarDeclMap = new Map();
  const globalClassSet = new Set<string>();
  const typeAliasMap: TypeAliasMap = new Map();
  loadDtsDeclarations(path.resolve(rootDir, manifest.sourceDts), declMap, varDeclMap, globalClassSet, typeAliasMap, { allowOverwrite: true });
  for (const extra of manifest.extraSourceDts || []) {
    loadDtsDeclarations(path.resolve(rootDir, extra.path), declMap, varDeclMap, globalClassSet, typeAliasMap, { only: extra.only, allowOverwrite: false });
  }

  const ctx: ExtractContext = {
    declMap,
    varDeclMap,
    globalClassSet,
    typeAliasMap,
    handleSet: new Set(manifest.interfaces),
    dataStructSet: new Set(manifest.dataStructs || []),
    jsonDataStructSet: new Set(manifest.jsonDataStructs || []),
    partialDataStructSet: new Set(manifest.partialDataStructs || []),
    optionStructSet: new Set(manifest.optionStructs || []),
    enumMap: new Map(),
    customEnumSet: new Set(manifest.customEnums || []),
    enumNames: manifest.enumNames || {},
    enumVariants: manifest.enumVariants || {},
    optionFieldTraits: manifest.optionFieldTraits || {},
    methodParamTraits: manifest.methodParamTraits || {},
    typeOverrides: manifest.typeOverrides || {},
    requiredParams: new Set(manifest.requiredParams || []),
    matchedOverrides: new Set(),
    matchedParamTraits: new Set(),
    matchedRequiredParams: new Set(),
    fluentVoidInterfaces: new Set(manifest.fluentVoidInterfaces || []),
  };

  const dataStructs = (manifest.dataStructs || []).map((n) => extractDataStruct(n, manifest.sourceDts, ctx));
  const optionStructs = (manifest.optionStructs || []).map((n) => extractOptionStruct(n, manifest.sourceDts, ctx));
  const interfaces = manifest.interfaces.map((n) => extractInterface(n, manifest.sourceDts, ctx));
  for (const key of Object.keys(ctx.typeOverrides)) {
    if (!ctx.matchedOverrides.has(key)) {
      throw new Error(`[cf-sys-gen] Unused typeOverrides entry in manifest.json: "${key}"`);
    }
  }
  for (const key of Object.keys(ctx.methodParamTraits)) {
    if (!ctx.matchedParamTraits.has(key)) {
      throw new Error(`[cf-sys-gen] Unused methodParamTraits entry in manifest.json: "${key}"`);
    }
  }
  for (const key of ctx.requiredParams) {
    if (!ctx.matchedRequiredParams.has(key)) {
      throw new Error(`[cf-sys-gen] Unused requiredParams entry in manifest.json: "${key}"`);
    }
  }
  const globalFunctions: CallableIr[] = (manifest.globalFunctions || []).map((g) => ({
    jsName: g.global,
    mbtName: safeMbtIdent(g.moonbitName),
    doc: g.doc,
    params: g.params.map((p) => {
      const optional = Boolean(p.optional) || p.type.endsWith("?");
      const raw = parseSimpleType(p.type, ctx);
      return { jsName: p.name, mbtName: safeMbtIdent(p.name), optional, rest: false, type: optional ? asOption(raw) : raw };
    }),
    returnType: parseSimpleType(g.returnType, ctx),
  }));

  return {
    version: 1,
    sourceDts: manifest.sourceDts,
    singletons: manifest.singletons || [],
    globalSingletons: (manifest.globalSingletons || []).map((g) => ({ ...g, moonbitName: safeMbtIdent(g.moonbitName) })),
    globalFunctions,
    envBindings: manifest.envBindings || [],
    enums: Array.from(ctx.enumMap.values()),
    dataStructs,
    optionStructs,
    interfaces,
  };
}
