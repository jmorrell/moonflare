#!/usr/bin/env node
/**
 * MoonFlare CLI — SharpFlare-style interface for MoonBit Cloudflare Workers.
 */

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { buildWorker, findProjectRoot } from "../src/build.mjs";
import { scaffoldProject, TEMPLATES } from "../src/scaffold.mjs";
import { devWorker } from "../src/dev.mjs";
import { deployWorker } from "../src/deploy.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(__dirname, "../..");

function readVersion() {
  try {
    const pkg = JSON.parse(
      fs.readFileSync(path.join(REPO_ROOT, "package.json"), "utf8"),
    );
    return pkg.version || "0.0.0";
  } catch {
    return "0.0.0";
  }
}

function helpText() {
  return `moonflare — write Cloudflare Workers in MoonBit (js / wasm-gc / wasm)

Usage:
  moonflare new <dir> [--name <n>] [--template minimal|api|full]
  moonflare build [--pkg <dir>] [--target js|wasm-gc|wasm|all] [--out <dir>]
                  [--do Class1,Class2] [--server-timing]
  moonflare dev [--pkg <dir>] [--target js|wasm-gc|wasm] [--port <p>]
  moonflare deploy [--pkg <dir>] [--target js|wasm-gc|wasm] [--dry-run]
                   [--cli wrangler|cf]
  moonflare --help
  moonflare --version

Commands:
  new      Scaffold a new MoonBit worker project
  build    Compile with MoonBit and bundle a Cloudflare Worker output directory
  dev      Build, watch .mbt files, and start wrangler dev
  deploy   Build and deploy with wrangler (or cf)

Options:
  --pkg <dir>          Package directory to build (default: current directory)
  --target <target>    js, wasm-gc, wasm, or all (build default: js)
  --out <dir>          Output directory (default: <project>/dist)
  --do <Class1,...>    Durable Object class names to export and bind
  --server-timing      Add a Server-Timing header to HTTP responses
  --name <n>           Project name (new default: directory basename)
  --template <t>       Project template: minimal, api, or full (default: minimal)
  --port <p>           Port for wrangler dev
  --dry-run            Validate deploy without publishing
  --cli <wrangler|cf>  Deploy CLI to use (default: wrangler)
`;
}

function parseOptions(args, spec, { allowPositionals = false } = {}) {
  const options = {};
  const positionals = [];

  const setOption = (name, value) => {
    const kind = spec[name];
    if (!kind) {
      throw new Error(`Unknown option "--${name}"`);
    }
    if (kind === "boolean") {
      options[name] = value === undefined ? true : value !== "false";
    } else {
      if (value === undefined) {
        throw new Error(`Option "--${name}" requires a value`);
      }
      options[name] = value;
    }
  };

  for (let i = 0; i < args.length; i++) {
    const arg = args[i];
    if (arg === "--") {
      positionals.push(...args.slice(i + 1));
      break;
    }
    if (arg.startsWith("--")) {
      const eq = arg.indexOf("=");
      if (eq !== -1) {
        setOption(arg.slice(2, eq), arg.slice(eq + 1));
      } else {
        const name = arg.slice(2);
        const kind = spec[name];
        if (kind === "boolean") {
          setOption(name, undefined);
        } else {
          if (i + 1 >= args.length) {
            throw new Error(`Option "--${name}" requires a value`);
          }
          setOption(name, args[++i]);
        }
      }
    } else if (arg === "-h") {
      options.help = true;
    } else if (arg === "-v" || arg === "-V") {
      options.version = true;
    } else if (arg.startsWith("-")) {
      throw new Error(`Unknown option "${arg}"`);
    } else if (allowPositionals) {
      positionals.push(arg);
    } else {
      throw new Error(`Unexpected argument "${arg}"`);
    }
  }

  return { options, positionals };
}

function parseDurableObjects(value) {
  if (!value) return [];
  return String(value)
    .split(",")
    .map((s) => s.trim())
    .filter(Boolean);
}

function printErrorAndExit(err) {
  console.error(err && err.message ? err.message : String(err));
  process.exitCode = 1;
}

async function main(argv) {
  if (argv.length === 0 || argv[0] === "--help" || argv[0] === "-h" || argv[0] === "help") {
    process.stdout.write(helpText());
    return;
  }
  if (
    argv[0] === "--version" ||
    argv[0] === "-v" ||
    argv[0] === "-V" ||
    argv[0] === "version"
  ) {
    console.log(readVersion());
    return;
  }

  const [command, ...rest] = argv;

  if (command === "new") {
    const { options, positionals } = parseOptions(
      rest,
      {
        name: "string",
        template: "string",
        help: "boolean",
      },
      { allowPositionals: true },
    );
    if (options.help) {
      process.stdout.write(helpText());
      return;
    }
    if (positionals.length === 0) {
      throw new Error("Usage: moonflare new <dir> [--name <n>] [--template minimal|api|full]");
    }
    const template = options.template || "minimal";
    if (!TEMPLATES.includes(template)) {
      throw new Error(
        `Unknown template "${template}". Expected one of: ${TEMPLATES.join(", ")}`,
      );
    }
    const result = scaffoldProject({
      targetDir: path.resolve(positionals[0]),
      name: options.name,
      template,
      moonflarePath: REPO_ROOT,
    });
    console.log(
      `Created ${result.template} MoonFlare project "${result.name}" in ${result.targetDir}`,
    );
    console.log(`  cd ${path.relative(process.cwd(), result.targetDir) || "."}`);
    console.log(`  moonflare dev`);
    return;
  }

  if (command === "build") {
    const { options } = parseOptions(rest, {
      pkg: "string",
      target: "string",
      out: "string",
      do: "string",
      "server-timing": "boolean",
      help: "boolean",
    });
    if (options.help) {
      process.stdout.write(helpText());
      return;
    }
    const pkgDir = path.resolve(options.pkg || ".");
    await buildWorker({
      pkgDir,
      target: options.target || "js",
      outDir: options.out ? path.resolve(options.out) : undefined,
      durableObjects: parseDurableObjects(options.do),
      addServerTiming: options["server-timing"] === true,
    });
    return;
  }

  if (command === "dev") {
    const { options } = parseOptions(rest, {
      pkg: "string",
      target: "string",
      port: "string",
      out: "string",
      do: "string",
      "server-timing": "boolean",
      help: "boolean",
    });
    if (options.help) {
      process.stdout.write(helpText());
      return;
    }
    const pkgDir = path.resolve(options.pkg || ".");
    const handle = await devWorker({
      pkgDir,
      target: options.target || "js",
      port: options.port,
      outDir: options.out ? path.resolve(options.out) : undefined,
      durableObjects: parseDurableObjects(options.do),
      addServerTiming: options["server-timing"] === true,
      moonModRoot: findProjectRoot(pkgDir),
    });
    const shutdown = () => handle.close();
    process.once("SIGINT", () => {
      shutdown();
      process.exit(0);
    });
    process.once("SIGTERM", () => {
      shutdown();
      process.exit(0);
    });
    handle.child.on("exit", (code) => {
      shutdown();
      process.exitCode = code ?? 0;
    });
    return;
  }

  if (command === "deploy") {
    const { options } = parseOptions(rest, {
      pkg: "string",
      target: "string",
      out: "string",
      do: "string",
      "server-timing": "boolean",
      "dry-run": "boolean",
      cli: "string",
      help: "boolean",
    });
    if (options.help) {
      process.stdout.write(helpText());
      return;
    }
    const pkgDir = path.resolve(options.pkg || ".");
    await deployWorker({
      pkgDir,
      target: options.target || "js",
      dryRun: options["dry-run"] === true,
      cli: options.cli || "wrangler",
      outDir: options.out ? path.resolve(options.out) : undefined,
      durableObjects: parseDurableObjects(options.do),
      addServerTiming: options["server-timing"] === true,
      moonModRoot: findProjectRoot(pkgDir),
    });
    return;
  }

  throw new Error(`Unknown command "${command}". Run "moonflare --help".`);
}

main(process.argv.slice(2)).catch(printErrorAndExit);
