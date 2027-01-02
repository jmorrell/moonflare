#!/usr/bin/env node
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import process from "node:process";
import { createInterface } from "node:readline/promises";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const TEMPLATES_DIR = path.join(__dirname, "templates");
const VALID_TEMPLATES = ["starter", "router", "durable-object"];
const DEFAULT_DIR = "my-moonflare-worker";
const DEFAULT_TEMPLATE = "starter";

const HELP_TEXT = `Usage: npm create moonflare [project-dir] [options]

Options:
  -t, --template <name>   Template: starter | router | durable-object (default: starter)
      --name <pkg>        Package / Worker name (default: derived from directory)
      --no-install        Skip running \`npm install\`
  -y, --yes               Accept defaults without prompting
  -f, --force             Allow scaffolding into a non-empty directory
  -h, --help              Show this help message
`;

/**
 * Normalize a string into a safe lowercase slug for Worker names and
 * MoonBit module segments.
 */
function sanitizeSlug(raw, fallback = DEFAULT_DIR) {
  const slug = String(raw ?? "")
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9-]+/g, "-")
    .replace(/-+/g, "-")
    .replace(/^-+|-+$/g, "");
  return slug || fallback;
}

/**
 * Derive package name, Worker name, and MoonBit module name (`<owner>/<slug>`).
 */
function deriveNames(targetDir, explicitName) {
  const baseName =
    path.basename(path.resolve(targetDir)) || DEFAULT_DIR;
  const raw = explicitName ? String(explicitName).trim() : baseName;

  if (raw.includes("/")) {
    const parts = raw.split("/").filter(Boolean);
    const rawOwner = parts.length >= 2 ? parts[parts.length - 2] : "my";
    const rawPkg = parts[parts.length - 1] ?? baseName;
    const owner = sanitizeSlug(rawOwner.replace(/^@/, ""), "my");
    const slug = sanitizeSlug(rawPkg, DEFAULT_DIR);
    return {
      packageName: raw.startsWith("@") ? `@${owner}/${slug}` : `${owner}/${slug}`,
      workerName: slug,
      moonModuleName: `${owner}/${slug}`,
    };
  }

  const slug = sanitizeSlug(raw, DEFAULT_DIR);
  return {
    packageName: slug,
    workerName: slug,
    moonModuleName: `my/${slug}`,
  };
}

function parseArgs(argv) {
  const opts = {
    projectDir: undefined,
    template: undefined,
    name: undefined,
    install: true,
    yes: false,
    force: false,
    help: false,
  };

  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === "--") continue;
    if (arg === "-h" || arg === "--help") {
      opts.help = true;
    } else if (arg === "-y" || arg === "--yes") {
      opts.yes = true;
    } else if (arg === "-f" || arg === "--force") {
      opts.force = true;
    } else if (arg === "--no-install") {
      opts.install = false;
    } else if (arg === "-t" || arg === "--template") {
      const next = argv[++i];
      if (!next) {
        throw new Error(`Missing value for ${arg}`);
      }
      opts.template = next;
    } else if (arg.startsWith("--template=")) {
      opts.template = arg.slice("--template=".length);
    } else if (arg === "--name") {
      const next = argv[++i];
      if (!next) {
        throw new Error(`Missing value for ${arg}`);
      }
      opts.name = next;
    } else if (arg.startsWith("--name=")) {
      opts.name = arg.slice("--name=".length);
    } else if (arg.startsWith("-")) {
      throw new Error(`Unknown option: ${arg}`);
    } else if (opts.projectDir === undefined) {
      opts.projectDir = arg;
    } else {
      throw new Error(`Unexpected positional argument: ${arg}`);
    }
  }

  return opts;
}

function assertValidTemplate(template) {
  if (!VALID_TEMPLATES.includes(template)) {
    throw new Error(
      `Unknown template "${template}". Expected one of: ${VALID_TEMPLATES.join(", ")}.`,
    );
  }
}

function renderTemplate(content, vars) {
  return content
    .replaceAll("{{WORKER_NAME}}", vars.workerName)
    .replaceAll("{{PACKAGE_NAME}}", vars.packageName)
    .replaceAll("{{MOON_MODULE_NAME}}", vars.moonModuleName);
}

function copyTemplateDir(srcDir, destDir, vars) {
  fs.mkdirSync(destDir, { recursive: true });
  for (const entry of fs.readdirSync(srcDir, { withFileTypes: true })) {
    const srcPath = path.join(srcDir, entry.name);
    const outName = entry.name === "_gitignore" ? ".gitignore" : entry.name;
    const destPath = path.join(destDir, outName);

    if (entry.isDirectory()) {
      copyTemplateDir(srcPath, destPath, vars);
    } else {
      const raw = fs.readFileSync(srcPath, "utf8");
      const rendered = renderTemplate(raw, vars);
      fs.writeFileSync(destPath, rendered, "utf8");
    }
  }
}

async function promptOptions(initial) {
  const rl = createInterface({
    input: process.stdin,
    output: process.stdout,
  });
  try {
    const dirAnswer = (
      await rl.question(`Project directory (${DEFAULT_DIR}): `)
    ).trim();
    const projectDir = dirAnswer || DEFAULT_DIR;

    const templatePrompt = `Template (${VALID_TEMPLATES.join(" / ")}) [${initial.template ?? DEFAULT_TEMPLATE}]: `;
    const templateAnswer = (await rl.question(templatePrompt)).trim();
    const template = templateAnswer || initial.template || DEFAULT_TEMPLATE;
    assertValidTemplate(template);

    let install = initial.install;
    if (initial.install) {
      const installAnswer = (await rl.question("Run npm install? [Y/n]: "))
        .trim()
        .toLowerCase();
      if (installAnswer === "n" || installAnswer === "no") {
        install = false;
      }
    }

    return { ...initial, projectDir, template, install };
  } finally {
    rl.close();
  }
}

function formatNextSteps(displayDir, ranInstall, template) {
  const lines = ["", `Scaffolded Moonflare (${template}) project in ${displayDir}`, "", "Next steps:"];
  if (displayDir !== "." && displayDir !== "") {
    lines.push(`  cd ${displayDir}`);
  }
  if (!ranInstall) {
    lines.push("  npm install");
  }
  lines.push("  npm run dev");
  lines.push("  npm run deploy");
  lines.push("");
  return lines.join("\n");
}

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  if (opts.help) {
    process.stdout.write(HELP_TEXT);
    return;
  }

  const interactive = opts.projectDir === undefined && !opts.yes;
  if (opts.template !== undefined) {
    assertValidTemplate(opts.template);
  }

  const resolved = interactive
    ? await promptOptions(opts)
    : {
        ...opts,
        projectDir: opts.projectDir ?? DEFAULT_DIR,
        template: opts.template ?? DEFAULT_TEMPLATE,
      };

  assertValidTemplate(resolved.template);

  const targetDir = path.resolve(process.cwd(), resolved.projectDir);
  if (fs.existsSync(targetDir)) {
    const stat = fs.statSync(targetDir);
    if (!stat.isDirectory()) {
      throw new Error(`Target path exists and is not a directory: ${resolved.projectDir}`);
    }
    const existing = fs.readdirSync(targetDir);
    if (existing.length > 0 && !resolved.force) {
      throw new Error(
        `Target directory is not empty: ${resolved.projectDir}. Pass --force to overwrite files.`,
      );
    }
  }

  const templateDir = path.join(TEMPLATES_DIR, resolved.template);
  if (!fs.existsSync(templateDir)) {
    throw new Error(`Template directory not found: ${templateDir}`);
  }

  const vars = deriveNames(targetDir, resolved.name);
  copyTemplateDir(templateDir, targetDir, vars);

  let ranInstall = false;
  if (resolved.install) {
    process.stdout.write("\nInstalling dependencies with npm install...\n");
    const npmCmd = process.platform === "win32" ? "npm.cmd" : "npm";
    const result = spawnSync(npmCmd, ["install"], {
      cwd: targetDir,
      stdio: "inherit",
    });
    if (result.status !== 0) {
      process.stderr.write(
        `\nnpm install failed (exit ${result.status ?? "unknown"}). Run \`npm install\` manually.\n`,
      );
    } else {
      ranInstall = true;
    }
  }

  const displayDir = path.relative(process.cwd(), targetDir) || ".";
  process.stdout.write(formatNextSteps(displayDir, ranInstall, resolved.template));
}

main().catch((err) => {
  const message = err instanceof Error ? err.message : String(err);
  process.stderr.write(`create-moonflare: ${message}\n`);
  process.exit(1);
});
