/**
 * Core type definitions for the `cf_sys` binding generator.
 *
 * The generator runs a three-stage pipeline:
 *   1. `manifest.json` (`Manifest`) — allowlist, renames, and disambiguation rules.
 *   2. `ir.json` (`Ir`) — language-neutral intermediate representation extracted
 *      from `@cloudflare/workers-types` (and optional extra `.d.ts` files).
 *   3. Emitters — generate MoonBit types/bindings and the WasmGC JS bridge.
 */

// ---------------------------------------------------------------------------
// Manifest (`tools/cf-sys-gen/manifest.json`)
// ---------------------------------------------------------------------------

/** Top-level shape of `tools/cf-sys-gen/manifest.json`. */
export interface Manifest {
  $comment?: string;
  /** Primary `.d.ts` entry path, relative to the repository root. */
  sourceDts: string;
  /** Additional `.d.ts` files to load without overwriting primary declarations. */
  extraSourceDts?: Array<string | ExtraSourceDtsSpec>;
  /** Override generated enum type names keyed by `<Alias>` or `<Struct>.<field>`. */
  enumNames?: Record<string, string>;
  /** Override enum variant identifiers keyed by enum name or `<Struct>.<field>`. */
  enumVariants?: Record<string, Record<string, string>>;
  /** Hand-declared enums not extracted from a `.d.ts` literal union. */
  extraEnums?: Record<string, ExtraEnumSpec>;
  /** Module-exported singletons (e.g. `import { tracing } from "cloudflare:workers"`). */
  singletons?: SingletonIr[];
  /** Global singletons on `globalThis` (e.g. `crypto`, `caches`). */
  globalSingletons?: GlobalSingletonSpec[];
  /** Global functions on `globalThis` (e.g. `fetch`). */
  globalFunctions?: GlobalFunctionSpec[];
  /** Bindings exposed as `<Type>::from_env(env, binding)`. */
  envBindings?: EnvBindingIr[];
  /** Return/data structs extracted as `pub(all) struct` with `ToJson` + `FromJson`. */
  dataStructs?: string[];
  /** Hand-declared data structs appended after extracted `dataStructs`. */
  extraDataStructs?: ExtraDataStructSpec[];
  /** Per-struct field overrides for `dataStructs`. */
  dataStructOverrides?: Record<string, Record<string, FieldOverrideSpec>>;
  /** Input option structs extracted as `pub(all) struct` with `::new(...)` + `to_js_value`. */
  optionStructs?: Array<string | { name: string }>;
  /** Hand-declared option structs appended after extracted `optionStructs`. */
  extraOptionStructs?: ExtraOptionStructSpec[];
  /** Per-struct field overrides for `optionStructs`. */
  optionStructOverrides?: Record<string, Record<string, FieldOverrideSpec>>;
  /** Opaque handle interfaces/classes keyed by TypeScript declaration name. */
  interfaces: Record<string, InterfaceSpec>;
}

/** Entry in `manifest.extraSourceDts`. */
export interface ExtraSourceDtsSpec {
  path: string;
  /** Optional allowlist of declaration names to import from this file. */
  only?: string[];
}

/** Value-based trait override, e.g. `{ "trait": "SpanAttrValue" }`. */
export interface TraitOverrideSpec {
  trait: string;
  /** Conversion method on the trait (defaults to `"to_js_attr"`). */
  method?: string;
}

/**
 * Override type specification accepted anywhere a manifest field expects a type.
 *
 * String shorthand supports:
 * - Scalars: `"void"`, `"string"`, `"bool"`, `"double"`, `"int"`, `"bytes"`, `"json"`, `"js_value"`, `"string_map"`, `"headers_init"`
 * - Named IR types: handle, enum, data struct, or option struct names
 * - Prefixes/suffixes: `"async:<T>"`, `"trait:<Name>"`, `"<T>[]"`, `"<T>?"`
 */
export type TypeOverrideSpec = string | TraitOverrideSpec | { type?: string };

/** Field-level override for a `dataStructs` or `optionStructs` member. */
export type FieldOverrideSpec =
  | string
  | {
      skip?: boolean;
      type?: string;
      trait?: string;
      method?: string;
      optional?: boolean;
      mbtName?: string;
      name?: string;
      /** Fallback MoonBit literal expression used by `FromJson` when absent. */
      default?: string;
    };

export interface ExtraEnumMemberSpec {
  name: string;
  value: string | number;
}

export interface ExtraEnumSpec {
  base?: "string" | "number";
  doc?: string;
  members?: Array<string | ExtraEnumMemberSpec> | Record<string, string>;
}

export interface GlobalSingletonSpec {
  global: string;
  moonbitName?: string;
  name?: string;
  type: string;
  doc?: string;
}

export interface ParamSpec {
  jsName?: string;
  name?: string;
  moonbitName?: string;
  type?: TypeOverrideSpec;
  optional?: boolean;
}

export interface GlobalFunctionSpec {
  global?: string;
  jsName?: string;
  moonbitName?: string;
  name?: string;
  doc?: string;
  params?: ParamSpec[];
  fixedArgs?: Record<string, string>;
  totalJsArity?: number;
  returnType?: TypeOverrideSpec;
}

export interface ExtraDataStructFieldSpec {
  jsName?: string;
  name?: string;
  mbtName?: string;
  type?: TypeOverrideSpec;
  optional?: boolean;
  default?: string;
}

export interface ExtraDataStructSpec {
  name: string;
  doc?: string;
  fields?: ExtraDataStructFieldSpec[];
}

export interface ExtraOptionStructFieldSpec {
  jsName?: string;
  name?: string;
  mbtName?: string;
  type?: TypeOverrideSpec;
  required?: boolean;
}

export interface ExtraOptionStructSpec {
  name: string;
  doc?: string;
  fields?: ExtraOptionStructFieldSpec[];
}

export interface PropertySpec {
  name?: string;
  type?: TypeOverrideSpec;
}

export interface MethodSpec {
  name?: string;
  overloadIndex?: number;
  paramTypes?: Record<string, TypeOverrideSpec>;
  paramNames?: Record<string, string>;
  returnType?: TypeOverrideSpec;
}

export interface OverloadMatchSpec {
  paramIndex: number;
  literal: string;
  firstParamNotArray?: boolean;
}

export interface OverloadRuleSpec {
  name: string;
  doc?: string;
  match?: OverloadMatchSpec;
  overloadIndex?: number;
  fixedArgs?: Record<string, string>;
  paramTypes?: Record<string, TypeOverrideSpec>;
  paramNames?: Record<string, string>;
  returnType?: TypeOverrideSpec;
}

export interface ConstructorSpec {
  name?: string;
  doc?: string;
  /** Optional runtime module specifier (e.g. `"cloudflare:email"`). */
  module?: string;
  exportName?: string;
  params?: ParamSpec[];
}

export interface StaticMethodSpec {
  jsName?: string;
  name: string;
  moonbitName?: string;
  doc?: string;
  params?: ParamSpec[];
  fixedArgs?: Record<string, string>;
  totalJsArity?: number;
  returnType?: TypeOverrideSpec;
}

export interface InterfaceSpec {
  skipMethods?: string[];
  skipProperties?: string[];
  properties?: Record<string, PropertySpec>;
  methods?: Record<string, MethodSpec>;
  overloads?: Record<string, OverloadRuleSpec[]>;
  constructors?: ConstructorSpec[];
  staticMethods?: StaticMethodSpec[];
}

// ---------------------------------------------------------------------------
// Intermediate Representation (`tools/cf-sys-gen/ir.json`)
// ---------------------------------------------------------------------------

/** Discriminated union for every type representable in `ir.json` and emitters. */
export type IrType =
  | { kind: "void" }
  | { kind: "string" }
  | { kind: "bool" }
  | { kind: "double" }
  | { kind: "int" }
  | { kind: "bytes" }
  | { kind: "json" }
  | { kind: "js_value" }
  | { kind: "string_map" }
  | { kind: "headers_init" }
  | { kind: "handle"; name: string }
  | { kind: "data"; name: string }
  | { kind: "enum"; name: string }
  | { kind: "option_struct"; name: string }
  | { kind: "array"; inner: IrType }
  | { kind: "option"; inner: IrType }
  | { kind: "async"; inner: IrType }
  | { kind: "trait"; name: string; method: string; symbol?: string };

/** Discriminant string union for `IrType`. */
export type IrTypeKind = IrType["kind"];

/** Generic type parameter synthesized for a `trait` parameter bound. */
export interface TraitTypeParamIr {
  symbol: string;
  trait: string;
}

/** Shared shape for any callable emitted into JS/WasmGC bindings. */
export interface CallableIr {
  params: ParamIr[];
  fixedArgs: Record<string, string>;
  totalJsArity: number;
}

export interface ParamIr {
  jsName: string;
  mbtName: string;
  optional: boolean;
  rest: boolean;
  type: IrType;
  jsIndex: number;
}

export interface SingletonIr {
  module: string;
  exportName: string;
  moonbitName: string;
  type: string;
  doc: string;
}

export interface GlobalSingletonIr {
  global: string;
  moonbitName: string;
  type: string;
  doc: string;
}

export interface EnvBindingIr {
  type: string;
  ctorName: string;
  doc: string;
}

export interface GlobalFnIr extends CallableIr {
  jsName: string;
  mbtName: string;
  doc: string;
  typeParams: TraitTypeParamIr[];
  returnType: IrType;
}

export interface EnumMemberIr {
  name: string;
  value: string | number;
}

export interface EnumIr {
  name: string;
  base: "string" | "number";
  doc: string;
  members: EnumMemberIr[];
}

export interface DataStructFieldIr {
  jsName: string;
  mbtName: string;
  optional: boolean;
  type: IrType;
  default: string | undefined;
}

export interface DataStructIr {
  name: string;
  doc: string;
  fields: DataStructFieldIr[];
}

export interface OptionStructFieldIr {
  jsName: string;
  mbtName: string;
  required: boolean;
  type: IrType;
}

export interface OptionStructIr {
  name: string;
  doc: string;
  fields: OptionStructFieldIr[];
}

export interface GetterIr {
  jsName: string;
  mbtName: string;
  doc: string;
  type: IrType;
}

export interface MethodIr extends CallableIr {
  jsName: string;
  mbtName: string;
  doc: string;
  typeParams: TraitTypeParamIr[];
  returnType: IrType;
}

export interface ConstructorIr extends CallableIr {
  jsName: "constructor";
  mbtName: string;
  doc: string;
  module: string | null;
  exportName: string;
  typeParams: TraitTypeParamIr[];
  returnType: IrType;
}

export interface StaticMethodIr extends CallableIr {
  jsName: string;
  mbtName: string;
  doc: string;
  typeParams: TraitTypeParamIr[];
  returnType: IrType;
}

export interface InterfaceIr {
  name: string;
  doc: string;
  properties: GetterIr[];
  methods: MethodIr[];
  constructors: ConstructorIr[];
  staticMethods: StaticMethodIr[];
}

/** Root shape of `tools/cf-sys-gen/ir.json`. */
export interface Ir {
  version: 1;
  sourceDts: string;
  singletons: SingletonIr[];
  globalSingletons: GlobalSingletonIr[];
  globalFunctions: GlobalFnIr[];
  envBindings: EnvBindingIr[];
  enums: EnumIr[];
  dataStructs: DataStructIr[];
  optionStructs: OptionStructIr[];
  interfaces: InterfaceIr[];
}
