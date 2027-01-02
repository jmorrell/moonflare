import { spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, "..");
const CLI_PATH = path.join(ROOT, "packages", "create-moonflare", "index.mjs");
const VITE_PLUGIN_PATH = path.join(ROOT, "vite-plugin", "index.mjs");
const VITE_BIN = path.join(ROOT, "node_modules", ".bin", "vite");
const TEMPLATES = ["starter", "router", "durable-object"];

const BASE_REQUIRED_FILES = [
  "package.json",
  "moon.mod",
  "src/moon.pkg",
  "src/worker.mbt",
  "src/moonflare.generated.mbt",
  "vite.config.ts",
  "cloudflare.config.ts",
  "AGENTS.md",
  ".gitignore",
];

function toolEnv() {
  const home = process.env.HOME || "";
  const extra = [
    path.join(home, ".moon", "bin"),
    path.join(ROOT, "node_modules", ".bin"),
    "/opt/homebrew/bin",
    process.env.PATH || "",
  ];
  return {
    ...process.env,
    PATH: extra.filter(Boolean).join(path.delimiter),
  };
}

function runCmd(cmd, args, cwd, label) {
  const res = spawnSync(cmd, args, {
    cwd,
    env: toolEnv(),
    encoding: "utf8",
    maxBuffer: 16 * 1024 * 1024,
  });
  if (res.status !== 0) {
    throw new Error(
      `${label} failed (exit ${res.status}):\nSTDOUT:\n${res.stdout}\nSTDERR:\n${res.stderr}`,
    );
  }
  return `${res.stdout}\n${res.stderr}`;
}

function walkFiles(dir) {
  const out = [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    if (entry.name === "node_modules" || entry.name === "_build" || entry.name === "dist" || entry.name === ".cloudflare") {
      continue;
    }
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      out.push(...walkFiles(full));
    } else {
      out.push(full);
    }
  }
  return out;
}

describe("create-moonflare CLI & templates", () => {
  let tmpRoot;

  beforeAll(() => {
    const parent = fs.existsSync("/Volumes/Work/caches")
      ? "/Volumes/Work/caches"
      : path.join(ROOT, "node_modules", ".cache");
    fs.mkdirSync(parent, { recursive: true });
    tmpRoot = fs.mkdtempSync(path.join(parent, "tmp-create-moonflare-"));
  });

  afterAll(() => {
    if (tmpRoot && fs.existsSync(tmpRoot)) {
      fs.rmSync(tmpRoot, { recursive: true, force: true });
    }
  });

  it("prints help and rejects invalid templates / non-empty directories", () => {
    const helpOut = runCmd(process.execPath, [CLI_PATH, "--help"], tmpRoot, "create-moonflare --help");
    expect(helpOut).toContain("npm create moonflare");
    expect(helpOut).toContain("starter");
    expect(helpOut).toContain("router");
    expect(helpOut).toContain("durable-object");

    const badTpl = spawnSync(
      process.execPath,
      [CLI_PATH, path.join(tmpRoot, "bad-tpl"), "--template", "unknown", "--no-install"],
      { encoding: "utf8" },
    );
    expect(badTpl.status).not.toBe(0);
    expect(badTpl.stderr).toContain("Unknown template");

    const nonEmpty = path.join(tmpRoot, "non-empty");
    fs.mkdirSync(nonEmpty, { recursive: true });
    fs.writeFileSync(path.join(nonEmpty, "keep.txt"), "hello");
    const refuse = spawnSync(
      process.execPath,
      [CLI_PATH, nonEmpty, "--no-install"],
      { encoding: "utf8" },
    );
    expect(refuse.status).not.toBe(0);
    expect(refuse.stderr).toContain("not empty");
  });

  for (const template of TEMPLATES) {
    it(
      `scaffolds, checks, and builds the "${template}" template cleanly with zero lint warnings`,
      () => {
        const wsDir = path.join(tmpRoot, `${template}-ws`);
        fs.mkdirSync(wsDir, { recursive: true });
        fs.writeFileSync(
          path.join(wsDir, "moon.work"),
          [
            "members = [",
            `  ${JSON.stringify(path.join(ROOT, "packages", "cf_sys"))},`,
            `  ${JSON.stringify(path.join(ROOT, "packages", "moonflare"))},`,
            `  ${JSON.stringify(`./${template}`)},`,
            "]",
            "",
          ].join("\n"),
        );

        const projectDir = path.join(wsDir, template);
        const scaffoldOut = runCmd(
          process.execPath,
          [CLI_PATH, projectDir, "--template", template, "--no-install"],
          wsDir,
          `scaffold ${template}`,
        );
        expect(scaffoldOut).toContain("npm install");
        expect(scaffoldOut).toContain("npm run dev");
        expect(scaffoldOut).toContain("npm run deploy");

        const required =
          template === "durable-object"
            ? [...BASE_REQUIRED_FILES, "entry.mjs"]
            : BASE_REQUIRED_FILES;

        for (const rel of required) {
          const full = path.join(projectDir, rel);
          expect(fs.existsSync(full), `${template}: missing ${rel}`).toBe(true);
        }

        // Verify zero unresolved template placeholders remain anywhere.
        for (const file of walkFiles(projectDir)) {
          const text = fs.readFileSync(file, "utf8");
          expect(text, `${template}: unresolved placeholder in ${path.relative(projectDir, file)}`).not.toMatch(
            /\{\{[A-Z0-9_]+\}\}/,
          );
        }

        const pkg = JSON.parse(
          fs.readFileSync(path.join(projectDir, "package.json"), "utf8"),
        );
        expect(pkg.name).toBe(template);
        expect(pkg.type).toBe("module");
        expect(pkg.devDependencies?.moonflare).toBeTruthy();

        const moonMod = fs.readFileSync(path.join(projectDir, "moon.mod"), "utf8");
        expect(moonMod).toContain(`name = "my/${template}"`);
        expect(moonMod).toContain('"jmorrell/moonflare@0.1.0"');

        const agents = fs.readFileSync(path.join(projectDir, "AGENTS.md"), "utf8");
        expect(agents).toContain("node_modules/moonflare/skills/moonflare/SKILL.md");

        // Run MoonBit typecheck with --deny-warn against the offline workspace
        // BEFORE vite build to prove the scaffolded files check out of the box.
        runCmd(
          "moon",
          ["check", "--deny-warn", "--target", "js"],
          projectDir,
          `moon check (${template})`,
        );

        // Rewrite vite.config.ts to point at the local repo plugin and symlink
        // node_modules so `vite build` + MoonFlare lints run fully offline.
        const viteConfigPath = path.join(projectDir, "vite.config.ts");
        const viteConfig = fs.readFileSync(viteConfigPath, "utf8");
        fs.writeFileSync(
          viteConfigPath,
          viteConfig.replaceAll(
            '"moonflare/vite"',
            JSON.stringify(VITE_PLUGIN_PATH),
          ),
          "utf8",
        );
        fs.symlinkSync(
          path.join(ROOT, "node_modules"),
          path.join(projectDir, "node_modules"),
          "dir",
        );

        const generatedBefore = fs.readFileSync(
          path.join(projectDir, "src/moonflare.generated.mbt"),
          "utf8",
        );
        const buildOut = runCmd(
          VITE_BIN,
          ["build"],
          projectDir,
          `vite build (${template})`,
        );
        expect(buildOut).not.toMatch(/\[moonflare\/vite\]\s+(?:warning|error)/i);
        const generatedAfter = fs.readFileSync(
          path.join(projectDir, "src/moonflare.generated.mbt"),
          "utf8",
        );
        expect(
          generatedAfter,
          `${template}: src/moonflare.generated.mbt should match vite build output verbatim`,
        ).toBe(generatedBefore);

        // Re-check generated types haven't broken `moon check --deny-warn`.
        runCmd(
          "moon",
          ["check", "--deny-warn", "--target", "js"],
          projectDir,
          `post-build moon check (${template})`,
        );
      },
      120_000,
    );
  }
});
