/**
 * Core type definitions for the `cf_sys` binding generator.
 *
 * Pipeline:
 *   1. `manifest.json` (`Manifest`) — pure allowlist of interfaces, structs, and entrypoints.
 *   2. In-memory IR (`Ir`, dumpable via `--dump-ir`) — language-neutral IR extracted from `.d.ts` files.
 *   3. Emitters — JS-only MoonBit types, direct JS bindings, and `moonflare/cf` re-exports.
 */

export interface ExtraSourceDtsSpec {
  path: string;
  only?: string[];
}

export interface GlobalSingletonSpec {
  global: string;
  moonbitName: string;
  type: string;
  doc: string;
}

export interface ParamSpec {
  name: string;
  type: string;
  optional?: boolean;
}

export interface GlobalFunctionSpec {
  global: string;
  moonbitName: string;
  doc: string;
  params: ParamSpec[];
  returnType: string;
}

export interface SingletonIr {
  module: string;
  exportName: string;
  moonbitName: string;
  type: string;
  doc: string;
}

export interface EnvBindingIr {
  type: string;
  ctorName: string;
  doc: string;
}

export interface OptionFieldTraitSpec {
  trait: string;
  method: string;
  isArray?: boolean;
}

/** Shape of `tools/cf-sys-gen/manifest.json`. */
export interface Manifest {
  $comment?: string;
  sourceDts: string;
  extraSourceDts?: ExtraSourceDtsSpec[];
  enumNames?: Record<string, string>;
  enumVariants?: Record<string, Record<string, string>>;
  customEnums?: string[];
  optionFieldTraits?: Record<string, OptionFieldTraitSpec>;
  methodParamTraits?: Record<string, OptionFieldTraitSpec>;
  typeOverrides?: Record<string, string>;
  requiredParams?: string[];
  singletons?: SingletonIr[];
  globalSingletons?: GlobalSingletonSpec[];
  globalFunctions?: GlobalFunctionSpec[];
  envBindings?: EnvBindingIr[];
  dataStructs?: string[];
  jsonDataStructs?: string[];
  partialDataStructs?: string[];
  optionStructs?: string[];
  fluentVoidInterfaces?: string[];
  interfaces: string[];
}

/** Discriminated union for every type representable in the IR and emitters. */
export type IrType =
  | { kind: "void" | "string" | "bool" | "double" | "int" | "int64" | "bytes" | "date" | "json" | "js_value" | "string_map" }
  | { kind: "handle" | "data" | "enum" | "option_struct"; name: string }
  | { kind: "array" | "option" | "async"; inner: IrType }
  | { kind: "fn"; params: IrType[]; ret: IrType };

export interface ParamIr {
  jsName: string;
  mbtName: string;
  optional: boolean;
  rest: boolean;
  type: IrType;
  inputTrait?: OptionFieldTraitSpec;
}

export interface CallableIr {
  jsName: string;
  mbtName: string;
  doc: string;
  params: ParamIr[];
  returnType: IrType;
}

export interface GlobalSingletonIr {
  global: string;
  moonbitName: string;
  type: string;
  doc: string;
}

export interface EnumIr {
  name: string;
  base: "string" | "number";
  doc: string;
  members: Array<{ name: string; value: string | number }>;
}

export interface DataStructIr {
  name: string;
  doc: string;
  deriveToJson?: boolean;
  fields: Array<{ jsName: string; mbtName: string; optional: boolean; type: IrType }>;
}

export interface OptionStructIr {
  name: string;
  doc: string;
  fields: Array<{ jsName: string; mbtName: string; required: boolean; type: IrType; inputTrait?: OptionFieldTraitSpec }>;
}

export interface GetterIr {
  jsName: string;
  mbtName: string;
  doc: string;
  type: IrType;
}

export interface InterfaceIr {
  name: string;
  doc: string;
  properties: GetterIr[];
  ctors?: CallableIr[];
  staticMethods?: CallableIr[];
  methods: CallableIr[];
}

/** Root shape of the extracted IR (available via `--dump-ir`). */
export interface Ir {
  version: 1;
  sourceDts: string;
  singletons: SingletonIr[];
  globalSingletons: GlobalSingletonIr[];
  globalFunctions: CallableIr[];
  envBindings: EnvBindingIr[];
  enums: EnumIr[];
  dataStructs: DataStructIr[];
  optionStructs: OptionStructIr[];
  interfaces: InterfaceIr[];
}
