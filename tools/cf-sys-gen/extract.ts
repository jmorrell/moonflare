/**
 * Stage 1 & 2: Load `.d.ts` files via the TypeScript Compiler API and extract
 * the language-neutral `Ir` governed by `manifest.json`.
 */

import fs from "node:fs";
import path from "node:path";
import ts from "typescript";
import type {
  ConstructorIr,
  DataStructFieldIr,
  DataStructIr,
  EnumIr,
  EnumMemberIr,
  FieldOverrideSpec,
  GetterIr,
  GlobalFnIr,
  GlobalSingletonIr,
  InterfaceIr,
  Ir,
  IrType,
  Manifest,
  MethodIr,
  OptionStructFieldIr,
  OptionStructIr,
  ParamIr,
  ParamSpec,
  StaticMethodIr,
  TraitTypeParamIr,
  TypeOverrideSpec,
} from "./types.ts";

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

type DeclNode = ts.InterfaceDeclaration | ts.ClassDeclaration;
type DeclMap = Map<string, DeclNode[]>;
type TypeAliasMap = Map<string, ts.TypeAliasDeclaration>;
type MethodLike = ts.MethodSignature | ts.MethodDeclaration;

interface LiteralUnionInfo {
  base: "string" | "number";
  values: Array<string | number>;
  nullish: boolean;
}

interface BranchEntry {
  member: ts.TypeElement | ts.ClassElement;
  forceOptional?: boolean;
  sourceName?: string;
}

interface FieldOccurrence {
  member: ts.PropertySignature;
  forceOptional?: boolean;
  sourceName?: string;
  branchIndex: number;
}

// ---------------------------------------------------------------------------
// Naming & AST helpers
// ---------------------------------------------------------------------------

export function toSnakeCase(name: string): string {
  return String(name)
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
  const tokens = String(text)
    .split(/[^A-Za-z0-9]+/)
    .filter(Boolean);
  let out = tokens.map((tok) => tok.charAt(0).toUpperCase() + tok.slice(1)).join("");
  if (!out) out = "Value";
  if (/^[0-9]/.test(out)) out = `V${out}`;
  return out;
}

function extractJsDoc(node: ts.Node): string {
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
  return "";
}

function getPropertyNameText(nameNode: ts.PropertyName | ts.BindingName | undefined): string | null {
  if (!nameNode) return null;
  if (ts.isIdentifier(nameNode)) return nameNode.text;
  if (ts.isStringLiteral(nameNode)) return nameNode.text;
  return null;
}

function getStringLiteralType(typeNode: ts.TypeNode | undefined): string | null {
  if (!typeNode) return null;
  if (ts.isLiteralTypeNode(typeNode) && ts.isStringLiteral(typeNode.literal)) {
    return typeNode.literal.text;
  }
  return null;
}

function isArrayTypeNode(typeNode: ts.TypeNode | undefined): boolean {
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

function unwrapTypeNode(typeNode: ts.TypeNode | undefined): ts.TypeNode | undefined {
  let t = typeNode;
  while (t && (ts.isParenthesizedTypeNode(t) || ts.isTypeOperatorNode(t))) {
    t = t.type;
  }
  return t;
}

function isNullishTypeNode(typeNode: ts.TypeNode | undefined): boolean {
  const t = unwrapTypeNode(typeNode);
  if (!t) return false;
  return (
    t.kind === ts.SyntaxKind.UndefinedKeyword ||
    t.kind === ts.SyntaxKind.NullKeyword ||
    (ts.isLiteralTypeNode(t) && t.literal.kind === ts.SyntaxKind.NullKeyword)
  );
}

function splitNullableUnion(typeNode: ts.TypeNode | undefined): {
  nullish: boolean;
  members: ts.TypeNode[];
} {
  const t = unwrapTypeNode(typeNode);
  if (!t) return { nullish: false, members: [] };
  if (ts.isUnionTypeNode(t)) {
    const members: ts.TypeNode[] = [];
    let nullish = false;
    for (const raw of t.types) {
      if (isNullishTypeNode(raw)) {
        nullish = true;
      } else {
        const unwrapped = unwrapTypeNode(raw);
        if (unwrapped) members.push(unwrapped);
      }
    }
    return { nullish, members };
  }
  if (isNullishTypeNode(t)) return { nullish: true, members: [] };
  return { nullish: false, members: [t] };
}

function literalValueFromTypeNode(
  typeNode: ts.TypeNode | undefined,
): { base: "string" | "number"; value: string | number } | null {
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

function extractLiteralUnionValues(typeNode: ts.TypeNode | undefined): LiteralUnionInfo | null {
  const { nullish, members } = splitNullableUnion(typeNode);
  if (members.length === 0) return null;
  let base: "string" | "number" | null = null;
  const values: Array<string | number> = [];
  for (const member of members) {
    const lit = literalValueFromTypeNode(member);
    if (!lit) return null;
    if (base === null) base = lit.base;
    else if (base !== lit.base) return null;
    values.push(lit.value);
  }
  return base === null ? null : { base, values, nullish };
}

function extractNamedLiteralUnion(
  name: string,
  typeAliasMap: TypeAliasMap,
  visited: Set<string> = new Set(),
): LiteralUnionInfo | null {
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
    if (only && ts.isTypeReferenceNode(only) && ts.isIdentifier(only.typeName)) {
      const inner = extractNamedLiteralUnion(only.typeName.text, typeAliasMap, visited);
      if (inner) {
        return { ...inner, nullish: inner.nullish || nullish };
      }
    }
  }
  return null;
}

function defaultEnumVariantName(
  value: string | number,
  base: "string" | "number",
  fieldJsName: string,
): string {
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

function registerLiteralEnum(
  enumMap: Map<string, EnumIr>,
  enumNames: Record<string, string>,
  enumVariants: Record<string, Record<string, string>>,
  union: LiteralUnionInfo,
  opts: { key: string; defaultName: string; fieldJsName: string; doc: string },
): IrType {
  const name = enumNames[opts.key] || opts.defaultName;
  if (enumMap.has(name)) return { kind: "enum", name };
  const overrides = enumVariants[name] || enumVariants[opts.key] || {};
  const used = new Set<string>();
  const members: EnumMemberIr[] = union.values.map((value) => {
    let variant =
      overrides[String(value)] || defaultEnumVariantName(value, union.base, opts.fieldJsName);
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

// ---------------------------------------------------------------------------
// Type parsing & mapping
// ---------------------------------------------------------------------------

export function parseOverrideType(
  spec: TypeOverrideSpec | FieldOverrideSpec,
  handleSet: ReadonlySet<string>,
  dataStructSet: ReadonlySet<string>,
  optionStructSet: ReadonlySet<string> = new Set(),
  enumMap?: ReadonlyMap<string, EnumIr>,
): IrType {
  if (spec && typeof spec === "object") {
    if ("trait" in spec && typeof spec.trait === "string") {
      return {
        kind: "trait",
        name: spec.trait,
        method: typeof spec.method === "string" ? spec.method : "to_js_attr",
      };
    }
    if ("type" in spec && typeof spec.type === "string") {
      return parseOverrideType(spec.type, handleSet, dataStructSet, optionStructSet, enumMap);
    }
    return { kind: "js_value" };
  }
  const s = String(spec);
  if (s.startsWith("trait:")) {
    return { kind: "trait", name: s.slice(6), method: "to_js_attr" };
  }
  if (s.startsWith("async:")) {
    return {
      kind: "async",
      inner: parseOverrideType(s.slice(6), handleSet, dataStructSet, optionStructSet, enumMap),
    };
  }
  if (s.endsWith("?")) {
    return {
      kind: "option",
      inner: parseOverrideType(s.slice(0, -1), handleSet, dataStructSet, optionStructSet, enumMap),
    };
  }
  if (s.endsWith("[]")) {
    return {
      kind: "array",
      inner: parseOverrideType(s.slice(0, -2), handleSet, dataStructSet, optionStructSet, enumMap),
    };
  }
  switch (s) {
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
      return { kind: s };
    default:
      if (enumMap && enumMap.has(s)) return { kind: "enum", name: s };
      if (handleSet.has(s)) return { kind: "handle", name: s };
      if (dataStructSet.has(s)) return { kind: "data", name: s };
      if (optionStructSet.has(s)) return { kind: "option_struct", name: s };
      return { kind: "js_value" };
  }
}

function containsJsValue(t: IrType): boolean {
  switch (t.kind) {
    case "js_value":
      return true;
    case "array":
    case "option":
    case "async":
      return containsJsValue(t.inner);
    default:
      return false;
  }
}

function widenOptionStructsToJsValue(t: IrType): IrType {
  switch (t.kind) {
    case "option_struct":
      return { kind: "js_value" };
    case "array":
      return { kind: "array", inner: widenOptionStructsToJsValue(t.inner) };
    case "option": {
      const inner = widenOptionStructsToJsValue(t.inner);
      return inner.kind === "js_value" ? inner : { kind: "option", inner };
    }
    case "async":
      return { kind: "async", inner: widenOptionStructsToJsValue(t.inner) };
    default:
      return t;
  }
}

function irTypesEqual(a: IrType, b: IrType): boolean {
  if (a.kind !== b.kind) return false;
  switch (a.kind) {
    case "handle":
    case "data":
    case "enum":
    case "option_struct":
      return a.name === (b as typeof a).name;
    case "trait": {
      const bt = b as typeof a;
      return a.name === bt.name && a.method === bt.method;
    }
    case "array":
    case "option":
    case "async":
      return irTypesEqual(a.inner, (b as typeof a).inner);
    default:
      return true;
  }
}

function toRawMethodName(jsName: string): string {
  const base = toSnakeCase(jsName).replace(/[^a-z0-9_]/g, "_");
  if (base === "raw" || base.endsWith("_raw")) {
    return base;
  }
  return `${base}_raw`;
}

function isStringGenericParam(ownerName: string, paramName: string, declMap: DeclMap): boolean {
  const decls = declMap.get(ownerName) || [];
  for (const decl of decls) {
    if (!decl.typeParameters) continue;
    for (const tp of decl.typeParameters) {
      if (
        tp.name.text === paramName &&
        tp.constraint &&
        unwrapTypeNode(tp.constraint)?.kind === ts.SyntaxKind.StringKeyword
      ) {
        return true;
      }
    }
  }
  return false;
}

function isRecordStringString(typeNode: ts.TypeReferenceNode): boolean {
  if (!typeNode.typeArguments || typeNode.typeArguments.length !== 2) return false;
  const k = unwrapTypeNode(typeNode.typeArguments[0]);
  const v = unwrapTypeNode(typeNode.typeArguments[1]);
  return k?.kind === ts.SyntaxKind.StringKeyword && v?.kind === ts.SyntaxKind.StringKeyword;
}

export function mapTsTypeNode(
  typeNode: ts.TypeNode | undefined,
  ownerName: string,
  handleSet: ReadonlySet<string>,
  dataStructSet: ReadonlySet<string>,
  typeAliasMap: TypeAliasMap | undefined,
  optionStructSet: ReadonlySet<string> = new Set(),
  enumMap?: ReadonlyMap<string, EnumIr>,
  declMap?: DeclMap,
  visitedAliases: ReadonlySet<string> = new Set(),
): IrType {
  if (!typeNode) return { kind: "js_value" };
  if (ts.isParenthesizedTypeNode(typeNode) || ts.isTypeOperatorNode(typeNode)) {
    return mapTsTypeNode(
      typeNode.type,
      ownerName,
      handleSet,
      dataStructSet,
      typeAliasMap,
      optionStructSet,
      enumMap,
      declMap,
      visitedAliases,
    );
  }
  switch (typeNode.kind) {
    case ts.SyntaxKind.VoidKeyword:
    case ts.SyntaxKind.UndefinedKeyword:
      return { kind: "void" };
    case ts.SyntaxKind.StringKeyword:
      return { kind: "string" };
    case ts.SyntaxKind.BooleanKeyword:
      return { kind: "bool" };
    case ts.SyntaxKind.NumberKeyword:
      return { kind: "double" };
    case ts.SyntaxKind.ThisType:
      return { kind: "handle", name: ownerName };
    case ts.SyntaxKind.AnyKeyword:
    case ts.SyntaxKind.UnknownKeyword:
    case ts.SyntaxKind.ObjectKeyword:
    case ts.SyntaxKind.NeverKeyword:
    case ts.SyntaxKind.SymbolKeyword:
    case ts.SyntaxKind.BigIntKeyword:
      return { kind: "js_value" };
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
    return { kind: "js_value" };
  }
  if (ts.isArrayTypeNode(typeNode)) {
    const inner = mapTsTypeNode(
      typeNode.elementType,
      ownerName,
      handleSet,
      dataStructSet,
      typeAliasMap,
      optionStructSet,
      enumMap,
      declMap,
      visitedAliases,
    );
    return { kind: "array", inner };
  }
  if (
    ts.isTypeLiteralNode(typeNode) ||
    ts.isIntersectionTypeNode(typeNode) ||
    ts.isFunctionTypeNode(typeNode) ||
    ts.isConstructorTypeNode(typeNode) ||
    ts.isTupleTypeNode(typeNode) ||
    ts.isConditionalTypeNode(typeNode) ||
    ts.isIndexedAccessTypeNode(typeNode) ||
    ts.isMappedTypeNode(typeNode) ||
    ts.isTemplateLiteralTypeNode(typeNode)
  ) {
    return { kind: "js_value" };
  }
  if (ts.isUnionTypeNode(typeNode)) {
    const nonNull: ts.TypeNode[] = [];
    let nullable = false;
    for (const member of typeNode.types) {
      if (isNullishTypeNode(member)) {
        nullable = true;
      } else {
        nonNull.push(member);
      }
    }
    if (nonNull.length === 0) return { kind: "void" };
    if (nonNull.length === 1) {
      const inner = mapTsTypeNode(
        nonNull[0],
        ownerName,
        handleSet,
        dataStructSet,
        typeAliasMap,
        optionStructSet,
        enumMap,
        declMap,
        visitedAliases,
      );
      if (inner.kind === "void") return { kind: "void" };
      if (inner.kind === "js_value") return { kind: "js_value" };
      return nullable ? { kind: "option", inner } : inner;
    }
    // Non-literal or mixed unions degrade losslessly to JsValue (never coerce to Json).
    return { kind: "js_value" };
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
          enumMap,
          declMap,
          visitedAliases,
        ),
      };
    }
    if (
      (name === "Array" || name === "ReadonlyArray") &&
      typeNode.typeArguments &&
      typeNode.typeArguments.length === 1
    ) {
      const inner = mapTsTypeNode(
        typeNode.typeArguments[0],
        ownerName,
        handleSet,
        dataStructSet,
        typeAliasMap,
        optionStructSet,
        enumMap,
        declMap,
        visitedAliases,
      );
      return { kind: "array", inner };
    }
    if (name === "ArrayBuffer" || name === "Uint8Array" || name === "ArrayBufferView") {
      return { kind: "bytes" };
    }
    if (name === "Record") {
      return isRecordStringString(typeNode) ? { kind: "string_map" } : { kind: "js_value" };
    }
    if (handleSet.has(name)) return { kind: "handle", name };
    if (dataStructSet.has(name)) return { kind: "data", name };
    if (optionStructSet.has(name)) return { kind: "option_struct", name };
    if (enumMap && enumMap.has(name)) return { kind: "enum", name };
    if (declMap && isStringGenericParam(ownerName, name, declMap)) return { kind: "string" };
    if (typeAliasMap && typeAliasMap.has(name) && !visitedAliases.has(name)) {
      const alias = typeAliasMap.get(name)!;
      if (!alias.typeParameters || alias.typeParameters.length === 0) {
        const nextVisited = new Set(visitedAliases);
        nextVisited.add(name);
        return mapTsTypeNode(
          alias.type,
          ownerName,
          handleSet,
          dataStructSet,
          typeAliasMap,
          optionStructSet,
          enumMap,
          declMap,
          nextVisited,
        );
      }
    }
    return { kind: "js_value" };
  }
  return { kind: "js_value" };
}

function collectTypeNodeMembers(typeNode: ts.TypeNode | undefined): ts.TypeElement[] {
  if (!typeNode) return [];
  if (ts.isParenthesizedTypeNode(typeNode)) return collectTypeNodeMembers(typeNode.type);
  if (ts.isTypeLiteralNode(typeNode)) return Array.from(typeNode.members);
  if (ts.isIntersectionTypeNode(typeNode)) {
    return typeNode.types.flatMap((t) => collectTypeNodeMembers(t));
  }
  return [];
}

function resolveDeclMembers(
  decl: DeclNode,
  declMap: DeclMap,
  typeAliasMap: TypeAliasMap,
  visited: Set<string>,
): Array<ts.TypeElement | ts.ClassElement> {
  const out: Array<ts.TypeElement | ts.ClassElement> = [];
  if (decl.heritageClauses) {
    for (const clause of decl.heritageClauses) {
      if (clause.token !== ts.SyntaxKind.ExtendsKeyword) continue;
      for (const expr of clause.types) {
        let name: string | null = null;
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
  return out;
}

function normalizeStructFieldType(
  t: IrType | undefined,
  opts: { preserveJsValue?: boolean } = {},
): IrType {
  const preserveJsValue = opts.preserveJsValue ?? false;
  if (!t) return { kind: "json" };
  if (t.kind === "js_value" && !preserveJsValue) return { kind: "json" };
  if (t.kind === "option") {
    const inner = normalizeStructFieldType(t.inner, { preserveJsValue });
    if (inner.kind === "option") return inner;
    return { kind: "option", inner };
  }
  if (t.kind === "array") {
    return { kind: "array", inner: normalizeStructFieldType(t.inner, { preserveJsValue }) };
  }
  return t;
}

// ---------------------------------------------------------------------------
// `.d.ts` loader
// ---------------------------------------------------------------------------

function resolveRelativeDtsPath(fromFile: string, specifier: string): string | null {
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

function loadDtsDeclarations(
  entryPath: string,
  declMap: DeclMap,
  typeAliasMap: TypeAliasMap,
  opts: { only?: string[] | null; allowOverwrite?: boolean } = {},
): void {
  const visitedFiles = new Set<string>();
  const onlySet = Array.isArray(opts.only) ? new Set(opts.only) : null;
  const resolvedEntry = path.resolve(entryPath);
  if (!fs.existsSync(resolvedEntry)) {
    throw new Error(`[cf-sys-gen] Missing declaration file: ${entryPath}`);
  }

  function visitFile(filePath: string, canOverwrite: boolean): void {
    const resolved = path.resolve(filePath);
    if (visitedFiles.has(resolved) || !fs.existsSync(resolved)) return;
    visitedFiles.add(resolved);
    const sourceText = fs.readFileSync(resolved, "utf8");
    const sf = ts.createSourceFile(
      resolved,
      sourceText,
      ts.ScriptTarget.Latest,
      true,
      ts.ScriptKind.TS,
    );

    const referencedFiles: string[] = [];
    function collect(node: ts.Node): void {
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
          if (
            (!onlySet || onlySet.has(name)) &&
            (canOverwrite || (!declMap.has(name) && !typeAliasMap.has(name)))
          ) {
            const list = declMap.get(name) || [];
            list.push(node);
            declMap.set(name, list);
          }
        }
      } else if (ts.isTypeAliasDeclaration(node)) {
        const name = node.name.text;
        if (
          (!onlySet || onlySet.has(name)) &&
          (canOverwrite || (!declMap.has(name) && !typeAliasMap.has(name)))
        ) {
          typeAliasMap.set(name, node);
        }
      }
      ts.forEachChild(node, collect);
    }
    collect(sf);

    for (const nextFile of referencedFiles) {
      visitFile(nextFile, false);
    }
  }

  visitFile(resolvedEntry, opts.allowOverwrite ?? true);
}

// ---------------------------------------------------------------------------
// Data struct branch resolution
// ---------------------------------------------------------------------------

function extractLiteralKeysFromTypeNode(typeNode: ts.TypeNode | undefined): Set<string> | null {
  const t = unwrapTypeNode(typeNode);
  if (!t) return null;
  if (ts.isLiteralTypeNode(t) && ts.isStringLiteral(t.literal)) {
    return new Set([t.literal.text]);
  }
  if (ts.isUnionTypeNode(t)) {
    const keys = new Set<string>();
    for (const member of t.types) {
      const m = unwrapTypeNode(member);
      if (m && ts.isLiteralTypeNode(m) && ts.isStringLiteral(m.literal)) {
        keys.add(m.literal.text);
      } else {
        return null;
      }
    }
    return keys;
  }
  return null;
}

function collectTypeNodeBranches(
  typeNode: ts.TypeNode | undefined,
  declMap: DeclMap,
  typeAliasMap: TypeAliasMap,
  visited: Set<string>,
): BranchEntry[][] {
  const t = unwrapTypeNode(typeNode);
  if (!t) return [];
  if (ts.isUnionTypeNode(t)) {
    const branches: BranchEntry[][] = [];
    for (const member of t.types) {
      if (isNullishTypeNode(member)) continue;
      branches.push(...collectTypeNodeBranches(member, declMap, typeAliasMap, visited));
    }
    return branches;
  }
  if (ts.isIntersectionTypeNode(t)) {
    let branches: BranchEntry[][] = [[]];
    for (const part of t.types) {
      const partBranches = collectTypeNodeBranches(part, declMap, typeAliasMap, visited);
      if (partBranches.length === 0) continue;
      const next: BranchEntry[][] = [];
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
      const branches = collectTypeNodeBranches(t.typeArguments[0], declMap, typeAliasMap, visited);
      if (name === "Partial") {
        return branches.map((branch) => branch.map((entry) => ({ ...entry, forceOptional: true })));
      }
      if (name === "Required") {
        return branches.map((branch) =>
          branch.map((entry) => ({ ...entry, forceOptional: false })),
        );
      }
      const keys = t.typeArguments[1] ? extractLiteralKeysFromTypeNode(t.typeArguments[1]) : null;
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
    const branches: BranchEntry[][] = [];
    if (decls.length > 0) {
      const members: Array<ts.TypeElement | ts.ClassElement> = [];
      for (const decl of decls) {
        members.push(...resolveDeclMembers(decl, declMap, typeAliasMap, new Set(nextVisited)));
      }
      branches.push(members.map((member) => ({ member, sourceName: name })));
    }
    if (alias) {
      branches.push(...collectTypeNodeBranches(alias.type, declMap, typeAliasMap, nextVisited));
    }
    return branches;
  }
  return [];
}

function mergeDataFieldTypes(a: IrType | null, b: IrType | null): IrType | null {
  if (!a) return b;
  if (!b) return a;
  if (JSON.stringify(a) === JSON.stringify(b)) return a;
  if (a.kind === "js_value") return b;
  if (b.kind === "js_value") return a;
  if (a.kind === "option" && b.kind === "option") {
    return { kind: "option", inner: mergeDataFieldTypes(a.inner, b.inner) || { kind: "json" } };
  }
  if (a.kind === "option") {
    const merged = mergeDataFieldTypes(a.inner, b) || { kind: "json" };
    return merged === a.inner ? a : { kind: "option", inner: merged };
  }
  if (b.kind === "option") {
    const merged = mergeDataFieldTypes(a, b.inner) || { kind: "json" };
    return merged === b.inner ? b : { kind: "option", inner: merged };
  }
  if (a.kind === "array" && b.kind === "array") {
    return { kind: "array", inner: mergeDataFieldTypes(a.inner, b.inner) || { kind: "json" } };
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
      return a.name === (b as typeof a).name ? a : { kind: "json" };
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

function hasExplicitTypeOverride(override: FieldOverrideSpec | undefined): override is FieldOverrideSpec {
  return (
    override !== undefined &&
    override !== null &&
    (typeof override === "string" ||
      (typeof override === "object" &&
        (override.type !== undefined || override.trait !== undefined)))
  );
}

// ---------------------------------------------------------------------------
// Main IR extraction entrypoint
// ---------------------------------------------------------------------------

/** Extract the complete language-neutral IR from `.d.ts` files and `manifest`. */
export function extractIr(manifest: Manifest, rootDir: string): Ir {
  const dtsPath = path.resolve(rootDir, manifest.sourceDts);
  const declMap: DeclMap = new Map();
  const typeAliasMap: TypeAliasMap = new Map();
  loadDtsDeclarations(dtsPath, declMap, typeAliasMap, { allowOverwrite: true });

  for (const extra of manifest.extraSourceDts || []) {
    const extraPath = path.resolve(rootDir, typeof extra === "string" ? extra : extra.path);
    const only = typeof extra === "object" && extra ? extra.only ?? null : null;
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

  const enumMap = new Map<string, EnumIr>();
  const enumNames = manifest.enumNames || {};
  const enumVariants = manifest.enumVariants || {};

  for (const [enumName, cfg] of Object.entries(manifest.extraEnums || {})) {
    const base = cfg.base || "string";
    const members: EnumMemberIr[] = [];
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

  function classifyStructFieldType(
    typeNode: ts.TypeNode | undefined,
    ownerName: string,
    fieldJsName: string,
  ): IrType {
    const split = splitNullableUnion(typeNode);
    if (split.members.length === 1) {
      const only = unwrapTypeNode(split.members[0]);
      if (only && ts.isTypeReferenceNode(only) && ts.isIdentifier(only.typeName)) {
        const aliasName = only.typeName.text;
        const aliasUnion = extractNamedLiteralUnion(aliasName, typeAliasMap);
        if (aliasUnion) {
          const aliasDecl = typeAliasMap.get(aliasName);
          const doc = aliasDecl ? extractJsDoc(aliasDecl) : "";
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
      enumMap,
      declMap,
    );
  }

  function assignTraitTypeParams(params: ParamIr[]): TraitTypeParamIr[] {
    const symbols = ["V", "W", "X", "Y", "Z"];
    const typeParams: TraitTypeParamIr[] = [];
    const visit = (t: IrType): void => {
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

  function buildSpecParams(paramSpecs: ParamSpec[] | undefined): ParamIr[] {
    const params: ParamIr[] = [];
    const specs = paramSpecs || [];
    for (let idx = 0; idx < specs.length; idx++) {
      const p = specs[idx];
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

  function resolveTypeNode(typeNode: ts.TypeNode | undefined, ifaceName: string): IrType {
    const split = splitNullableUnion(typeNode);
    if (split.members.length === 1) {
      const only = unwrapTypeNode(split.members[0]);
      if (only && ts.isTypeReferenceNode(only) && ts.isIdentifier(only.typeName)) {
        const aliasName = only.typeName.text;
        const mappedEnumName = enumNames[aliasName] || aliasName;
        if (enumMap.has(mappedEnumName)) {
          const enumType: IrType = { kind: "enum", name: mappedEnumName };
          return split.nullish ? { kind: "option", inner: enumType } : enumType;
        }
        const aliasUnion = extractNamedLiteralUnion(aliasName, typeAliasMap);
        if (aliasUnion) {
          const aliasDecl = typeAliasMap.get(aliasName);
          const doc = aliasDecl ? extractJsDoc(aliasDecl) : "";
          const enumType = registerLiteralEnum(enumMap, enumNames, enumVariants, aliasUnion, {
            key: aliasName,
            defaultName: aliasName,
            fieldJsName: aliasName,
            doc,
          });
          const isOption = split.nullish || aliasUnion.nullish;
          return isOption ? { kind: "option", inner: enumType } : enumType;
        }
      }
    }
    return mapTsTypeNode(
      typeNode,
      ifaceName,
      handleSet,
      dataStructSet,
      typeAliasMap,
      optionStructSet,
      enumMap,
      declMap,
    );
  }

  function buildParams(
    sig: MethodLike,
    ifaceName: string,
    paramTypeOverrides: Record<string, TypeOverrideSpec>,
    fixedArgs: Record<string, string>,
    paramNameOverrides: Record<string, string>,
  ): ParamIr[] {
    const params: ParamIr[] = [];
    sig.parameters.forEach((p, idx) => {
      if (Object.prototype.hasOwnProperty.call(fixedArgs, String(idx))) return;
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
        : resolveTypeNode(p.type, ifaceName);
      if (optional && t.kind !== "option") t = { kind: "option", inner: t };
      const mbtNameOverride =
        paramNameOverrides[pName] !== undefined
          ? paramNameOverrides[pName]
          : paramNameOverrides[String(idx)];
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
  const dataStructs: DataStructIr[] = [];
  for (const structName of manifest.dataStructs || []) {
    const decls = declMap.get(structName) || [];
    const aliasDecl = typeAliasMap.get(structName);
    if (decls.length === 0 && !aliasDecl) {
      throw new Error(`Data struct "${structName}" not found in ${manifest.sourceDts}`);
    }
    const overrides = dataStructOverrides[structName] || {};
    let branches: BranchEntry[][] = [];
    if (decls.length > 0) {
      const members: Array<ts.TypeElement | ts.ClassElement> = [];
      for (const decl of decls) {
        members.push(...resolveDeclMembers(decl, declMap, typeAliasMap, new Set([structName])));
      }
      branches.push(members.map((member) => ({ member, sourceName: structName })));
    }
    if (aliasDecl) {
      branches.push(
        ...collectTypeNodeBranches(aliasDecl.type, declMap, typeAliasMap, new Set([structName])),
      );
    }
    if (branches.length === 0) branches = [[]];
    const totalBranches = branches.length;
    const order: string[] = [];
    const occurrences = new Map<string, FieldOccurrence[]>();
    for (let bIdx = 0; bIdx < branches.length; bIdx++) {
      const seenInBranch = new Set<string>();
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
        occurrences.get(jsName)!.push({
          member,
          forceOptional: entry.forceOptional,
          sourceName: entry.sourceName,
          branchIndex: bIdx,
        });
      }
    }
    const fields: DataStructFieldIr[] = [];
    for (const jsName of order) {
      const occs = occurrences.get(jsName) || [];
      let override: FieldOverrideSpec | undefined = overrides[jsName];
      if (override === undefined) {
        for (const occ of occs) {
          const srcOverrides = occ.sourceName ? dataStructOverrides[occ.sourceName] : undefined;
          if (srcOverrides && srcOverrides[jsName] !== undefined) {
            override = srcOverrides[jsName];
            break;
          }
        }
      }
      if (override === "skip") continue;
      if (override && typeof override === "object" && override.skip === true) continue;
      let optional = occs.length < totalBranches;
      let baseType: IrType | null = null;
      const hasTypeOverride = hasExplicitTypeOverride(override);
      for (const occ of occs) {
        if (occ.member.questionToken) optional = true;
        if (occ.forceOptional === true) optional = true;
        if (occ.forceOptional === false) optional = false;
        let t: IrType;
        if (hasTypeOverride) {
          t = parseOverrideType(override, handleSet, dataStructSet, optionStructSet, enumMap);
        } else {
          t = classifyStructFieldType(occ.member.type, structName, jsName);
        }
        t = normalizeStructFieldType(t);
        baseType = mergeDataFieldTypes(baseType, t);
      }
      if (override && typeof override === "object" && override.optional === true) {
        optional = true;
      }
      if (override && typeof override === "object" && override.optional === false) {
        optional = false;
      }
      if (!baseType) baseType = { kind: "json" };
      baseType = normalizeStructFieldType(baseType);
      if (optional) {
        if (baseType.kind !== "option") {
          baseType = { kind: "option", inner: baseType };
        } else if (baseType.inner.kind === "option") {
          baseType = baseType.inner;
        }
      }
      const mbtName =
        override && typeof override === "object" && (override.mbtName || override.name)
          ? safeMbtIdent((override.mbtName || override.name)!)
          : safeMbtIdent(jsName);
      fields.push({
        jsName,
        mbtName,
        optional,
        type: baseType,
        default:
          override && typeof override === "object" && typeof override.default === "string"
            ? override.default
            : undefined,
      });
    }
    dataStructs.push({
      name: structName,
      doc: extractJsDoc(decls[0] || aliasDecl!),
      fields,
    });
  }

  for (const extra of extraDataStructs) {
    const fields: DataStructFieldIr[] = [];
    const seen = new Set<string>();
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
      fieldType = normalizeStructFieldType(fieldType);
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
  const optionStructs: OptionStructIr[] = [];
  const optionStructOverrides = manifest.optionStructOverrides || {};
  for (const structName of optionStructNames) {
    const decls = declMap.get(structName) || [];
    const aliasDecl = typeAliasMap.get(structName);
    if (decls.length === 0 && !aliasDecl) {
      throw new Error(`Option struct "${structName}" not found in ${manifest.sourceDts}`);
    }
    const members: Array<ts.TypeElement | ts.ClassElement> = [];
    const visited = new Set([structName]);
    for (const decl of decls) {
      members.push(...resolveDeclMembers(decl, declMap, typeAliasMap, visited));
    }
    if (aliasDecl) members.push(...collectTypeNodeMembers(aliasDecl.type));
    const fields: OptionStructFieldIr[] = [];
    const seen = new Set<string>();
    const overrides = optionStructOverrides[structName] || {};
    for (const member of members) {
      if (!ts.isPropertySignature(member)) continue;
      const jsName = getPropertyNameText(member.name);
      if (!jsName || seen.has(jsName)) continue;
      seen.add(jsName);
      const override = overrides[jsName];
      if (override === "skip") continue;
      if (override && typeof override === "object" && override.skip === true) continue;
      const hasTypeOverride = hasExplicitTypeOverride(override);
      let optional = Boolean(member.questionToken);
      if (override && typeof override === "object" && override.optional === true) {
        optional = true;
      }
      if (override && typeof override === "object" && override.optional === false) {
        optional = false;
      }
      let fieldType: IrType;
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
      fieldType = normalizeStructFieldType(fieldType, {
        preserveJsValue: true,
      });
      if (optional) {
        if (fieldType.kind !== "option") {
          fieldType = { kind: "option", inner: fieldType };
        } else if (fieldType.inner.kind === "option") {
          fieldType = fieldType.inner;
        }
      }
      const mbtName =
        override && typeof override === "object" && (override.mbtName || override.name)
          ? safeMbtIdent((override.mbtName || override.name)!)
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
      doc: extractJsDoc(decls[0] || aliasDecl!),
      fields,
    });
  }

  for (const extra of extraOptionStructs) {
    const fields: OptionStructFieldIr[] = [];
    const seen = new Set<string>();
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
      fieldType = normalizeStructFieldType(fieldType, {
        preserveJsValue: true,
      });
      const required = f.required !== undefined ? Boolean(f.required) : fieldType.kind !== "option";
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
  const interfaces: InterfaceIr[] = [];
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

    const properties: GetterIr[] = [];
    const methods: MethodIr[] = [];
    const seenProps = new Set<string>();
    const seenMethods = new Set<string>();
    const methodsByJsName = new Map<string, MethodLike[]>();
    const allMembers: Array<ts.TypeElement | ts.ClassElement> = [];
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
          ? parseOverrideType(pCfg.type, handleSet, dataStructSet, optionStructSet, enumMap)
          : widenOptionStructsToJsValue(resolveTypeNode(member.type, ifaceName));
        properties.push({
          jsName,
          mbtName: pCfg.name || safeMbtIdent(jsName),
          doc: extractJsDoc(member),
          type: retType,
        });
      } else if (ts.isMethodSignature(member) || ts.isMethodDeclaration(member)) {
        const jsName = getPropertyNameText(member.name);
        if (!jsName || jsName.startsWith("Symbol.") || skipMethods.has(jsName)) continue;
        const list = methodsByJsName.get(jsName) || [];
        list.push(member);
        methodsByJsName.set(jsName, list);
      }
    }

    for (const [jsName, sigs] of methodsByJsName.entries()) {
      if (seenMethods.has(jsName)) continue;
      seenMethods.add(jsName);

      // Map every overload using direct lossless inference.
      const mappedRaw = sigs.map((sig) => ({
        sig,
        params: buildParams(sig, ifaceName, {}, {}, {}),
        returnType: widenOptionStructsToJsValue(resolveTypeNode(sig.type, ifaceName)),
        doc: extractJsDoc(sig),
      }));

      // Deduplicate identical merged/re-declared signatures.
      const seenSigKeys = new Set<string>();
      const mappedSigs: typeof mappedRaw = [];
      for (const entry of mappedRaw) {
        const key = JSON.stringify({
          params: entry.params.map((p) => ({
            optional: p.optional,
            rest: p.rest,
            type: p.type,
          })),
          returnType: entry.returnType,
        });
        if (!seenSigKeys.has(key)) {
          seenSigKeys.add(key);
          mappedSigs.push(entry);
        }
      }

      // Single overload with zero degraded js_value types -> emit directly as <snake_name>.
      if (mappedSigs.length === 1) {
        const only = mappedSigs[0];
        const hasDegraded =
          only.params.some((p) => containsJsValue(p.type)) || containsJsValue(only.returnType);
        if (!hasDegraded) {
          const typeParams = assignTraitTypeParams(only.params);
          methods.push({
            jsName,
            mbtName: safeMbtIdent(jsName),
            doc: only.doc,
            params: only.params,
            typeParams,
            fixedArgs: {},
            totalJsArity: only.params.length,
            returnType: only.returnType,
          });
          continue;
        }
      }

      // Multiple overloads OR any js_value degradation -> collapse to ONE <snake_name>_raw method.
      const maxArity = mappedSigs.reduce((max, s) => Math.max(max, s.params.length), 0);
      const usedParamNames = new Set<string>();
      const collapsedParams: ParamIr[] = [];

      for (let i = 0; i < maxArity; i++) {
        const present = mappedSigs.filter((s) => i < s.params.length).map((s) => s.params[i]);
        const allHaveSlot = present.length === mappedSigs.length;
        const anyMissing = !allHaveSlot;
        const anyOptional = anyMissing || present.some((p) => p.optional);
        const allRest = allHaveSlot && i === maxArity - 1 && present.every((p) => p.rest);

        const baseTypes = present.map((p) =>
          p.optional && p.type.kind === "option" ? p.type.inner : p.type,
        );
        const firstBase = baseTypes[0];
        const allAgree =
          allHaveSlot &&
          !containsJsValue(firstBase) &&
          baseTypes.every((t) => irTypesEqual(t, firstBase));

        let finalType: IrType;
        if (allAgree) {
          finalType = firstBase;
        } else if (allRest && baseTypes.every((t) => t.kind === "array")) {
          finalType = { kind: "array", inner: { kind: "js_value" } };
        } else {
          finalType = { kind: "js_value" };
        }

        if (anyOptional) {
          if (finalType.kind !== "option") {
            finalType = { kind: "option", inner: finalType };
          }
        }

        const firstParam = present[0];
        let mbtName = safeMbtIdent(firstParam.jsName);
        if (usedParamNames.has(mbtName)) {
          mbtName = `${mbtName}_${i}`;
        }
        usedParamNames.add(mbtName);

        collapsedParams.push({
          jsName: firstParam.jsName,
          mbtName,
          optional: anyOptional,
          rest: allRest,
          type: finalType,
          jsIndex: i,
        });
      }

      const allAsync = mappedSigs.every((s) => s.returnType.kind === "async");
      let collapsedReturn: IrType;
      if (allAsync) {
        const inners = mappedSigs.map((s) => (s.returnType as { kind: "async"; inner: IrType }).inner);
        const firstInner = inners[0];
        if (!containsJsValue(firstInner) && inners.every((t) => irTypesEqual(t, firstInner))) {
          collapsedReturn = { kind: "async", inner: firstInner };
        } else {
          collapsedReturn = { kind: "async", inner: { kind: "js_value" } };
        }
      } else {
        const firstRet = mappedSigs[0].returnType;
        if (
          !containsJsValue(firstRet) &&
          mappedSigs.every((s) => irTypesEqual(s.returnType, firstRet))
        ) {
          collapsedReturn = firstRet;
        } else {
          collapsedReturn = { kind: "js_value" };
        }
      }

      const firstDoc = mappedSigs.find((s) => s.doc)?.doc || "";
      methods.push({
        jsName,
        mbtName: toRawMethodName(jsName),
        doc: firstDoc,
        params: collapsedParams,
        typeParams: [],
        fixedArgs: {},
        totalJsArity: maxArity,
        returnType: collapsedReturn,
      });
    }

    const constructors: ConstructorIr[] = (cfg.constructors || []).map((c) => {
      const params = buildSpecParams(c.params);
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

    const staticMethods: StaticMethodIr[] = (cfg.staticMethods || []).map((m) => {
      const params = buildSpecParams(m.params);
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
          ? parseOverrideType(m.returnType, handleSet, dataStructSet, optionStructSet, enumMap)
          : { kind: "js_value" },
      };
    });

    interfaces.push({
      name: ifaceName,
      doc: extractJsDoc(decls[0] || aliasDecl!),
      properties,
      methods,
      constructors,
      staticMethods,
    });
  }

  const globalFunctions: GlobalFnIr[] = (manifest.globalFunctions || []).map((g) => {
    const params = buildSpecParams(g.params);
    const typeParams = assignTraitTypeParams(params);
    const fixedArgs = g.fixedArgs || {};
    let totalJsArity = params.length;
    for (const key of Object.keys(fixedArgs)) {
      totalJsArity = Math.max(totalJsArity, Number(key) + 1);
    }
    if (typeof g.totalJsArity === "number") totalJsArity = g.totalJsArity;
    return {
      jsName: (g.global || g.jsName)!,
      mbtName: safeMbtIdent((g.moonbitName || g.name)!),
      doc: g.doc || "",
      params,
      typeParams,
      fixedArgs,
      totalJsArity,
      returnType: g.returnType
        ? parseOverrideType(g.returnType, handleSet, dataStructSet, optionStructSet, enumMap)
        : { kind: "js_value" },
    };
  });

  const globalSingletons: GlobalSingletonIr[] = (manifest.globalSingletons || []).map((g) => ({
    global: g.global,
    moonbitName: safeMbtIdent(g.moonbitName || g.global || g.name || ""),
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
