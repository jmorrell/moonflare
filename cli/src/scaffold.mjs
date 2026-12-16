/**
 * Project scaffolding for `moonflare new`.
 */

import fs from "node:fs";
import path from "node:path";

export const TEMPLATES = ["minimal", "api", "full"];

function minimalWorker() {
  return `///|
/// Minimal MoonFlare worker: one fetch handler compiled to JS, WasmGC, and Wasm.
#export_name("mf_init")
pub fn mf_init() -> Unit {
  @host_ffi.install()
  @http.on_fetch(fn(req, _env, _ctx) {
    match req.url.pathname {
      "/" => @http.Response::text("Hello from MoonFlare!")
      "/json" => {
        let body : Map[String, Json] = Map([])
        body.set("framework", Json::string("moonflare"))
        body.set("ok", Json::boolean(true))
        @http.Response::json(Json::object(body))
      }
      _ => @http.Response::not_found()
    }
  })
}

///|
#export_name("mf_dispatch")
pub fn mf_dispatch(task_id : Int32, kind : Int32) -> Unit {
  @runtime.dispatch(task_id, kind)
}

///|
#export_name("mf_resolve")
pub fn mf_resolve(call_id : Int32, ok : Int32) -> Unit {
  @runtime.resolve(call_id, ok)
}
`;
}

function apiWorker() {
  return `///|
/// MoonFlare API template: router, KV counter, and outbound fetch.
fn register_api() -> Unit {
  let router = @router.Router::new()
  let _ = router.get("/", fn(_req, _env, _ctx) {
    @http.Response::text("MoonFlare API")
  })
  let _ = router.get("/users/:id", fn(req, _env, _ctx) {
    let id = match req.param("id") {
      Some(value) => value
      None => "unknown"
    }
    let body : Map[String, Json] = Map([])
    body.set("id", Json::string(id))
    @http.Response::json(Json::object(body))
  })
  let _ = router.post("/echo", fn(req, _env, _ctx) {
    @http.Response::json_str(req.text())
  })
  let _ = router.get("/counter", async fn(_req, env, _ctx) {
    let kv = @bindings.kv(env, "MY_KV")
    let stored = kv.get("count") catch { _ => None }
    let current = match stored {
      Some(value) => value
      None => "0"
    }
    let n = @string.parse_int(current) catch { _ => 0 }
    let next = n + 1
    kv.put("count", next.to_string()) catch { _ => () }
    let body : Map[String, Json] = Map([])
    body.set("count", Json::number(next.to_double()))
    @http.Response::json(Json::object(body))
  })
  let _ = router.get("/fetch", async fn(_req, _env, _ctx) {
    let upstream : @bindings.FetchResponse = @bindings.fetch(
      "https://example.com/",
    ) catch {
      _ => {
        status: 502,
        headers: [],
        body: @runtime.encode_utf8("upstream fetch failed"),
      }
    }
    let body : Map[String, Json] = Map([])
    body.set("status", Json::number(upstream.status.to_double()))
    body.set("body", Json::string(upstream.text()))
    @http.Response::json(Json::object(body))
  })
  router.register()
}

///|
#export_name("mf_init")
pub fn mf_init() -> Unit {
  @host_ffi.install()
  register_api()
}

///|
#export_name("mf_dispatch")
pub fn mf_dispatch(task_id : Int32, kind : Int32) -> Unit {
  @runtime.dispatch(task_id, kind)
}

///|
#export_name("mf_resolve")
pub fn mf_resolve(call_id : Int32, ok : Int32) -> Unit {
  @runtime.resolve(call_id, ok)
}
`;
}

function fullWorker() {
  return `///|
/// MoonFlare full template: Router + KV + D1 + R2 + Durable Object + Queue + Cron.
fn register_worker() -> Unit {
  let router = @router.Router::new()
  let _ = router.get("/", fn(_req, _env, _ctx) {
    @http.Response::text("MoonFlare full-stack worker")
  })
  let _ = router.get("/kv/:key", async fn(req, env, _ctx) {
    let key = match req.param("key") {
      Some(value) => value
      None => "missing"
    }
    let kv = @bindings.kv(env, "MY_KV")
    let value = kv.get(key) catch { _ => None }
    let body : Map[String, Json] = Map([])
    body.set("key", Json::string(key))
    body.set(
      "value",
      match value {
        Some(v) => Json::string(v)
        None => Json::null()
      },
    )
    @http.Response::json(Json::object(body))
  })
  let _ = router.put("/kv/:key", async fn(req, env, _ctx) {
    let key = match req.param("key") {
      Some(value) => value
      None => "missing"
    }
    let kv = @bindings.kv(env, "MY_KV")
    kv.put(key, req.text()) catch { _ => () }
    @http.Response::text("stored")
  })
  let _ = router.get("/db", async fn(_req, env, _ctx) {
    let db = @bindings.d1(env, "DB")
    let row = db.prepare("SELECT 1 AS ok").first() catch { _ => None }
    let body : Map[String, Json] = Map([])
    body.set(
      "row",
      match row {
        Some(value) => value
        None => Json::null()
      },
    )
    @http.Response::json(Json::object(body))
  })
  let _ = router.put("/files/:key", async fn(req, env, _ctx) {
    let key = match req.param("key") {
      Some(value) => value
      None => "missing"
    }
    let bucket = @bindings.r2(env, "BUCKET")
    try {
      let _ = bucket.put(key, req.bytes())
    } catch {
      _ => ()
    }
    @http.Response::text("stored")
  })
  let _ = router.get("/files/:key", async fn(req, env, _ctx) {
    let key = match req.param("key") {
      Some(value) => value
      None => "missing"
    }
    let bucket = @bindings.r2(env, "BUCKET")
    let text = bucket.get_text(key) catch { _ => None }
    match text {
      Some(value) => @http.Response::text(value)
      None => @http.Response::not_found()
    }
  })
  let _ = router.post("/do/:name", async fn(req, env, _ctx) {
    let name = match req.param("name") {
      Some(value) => value
      None => "default"
    }
    let stub = @bindings.durable_object(env, "COUNTER").get_by_name(name)
    let response : @bindings.FetchResponse = stub.fetch(
      "https://do/increment",
      http_method="POST",
    ) catch {
      _ => {
        status: 502,
        headers: [],
        body: @runtime.encode_utf8("durable object unavailable"),
      }
    }
    @http.Response::bytes(
      response.body,
      status=response.status,
      content_type="application/json",
    )
  })
  let _ = router.post("/queue", async fn(req, env, _ctx) {
    let producer = @bindings.queue(env, "MY_QUEUE")
    producer.send(Json::string(req.text())) catch { _ => () }
    @http.Response::text("queued")
  })
  router.register()

  @bindings.on_scheduled(fn(event, _env, _ctx) {
    let _cron = event.cron
    ()
  })
  @bindings.on_queue(fn(batch, _env, _ctx) {
    batch.ack_all()
  })
  @bindings.on_durable_object_fetch("Counter", async fn(ctx, _req) {
    let stored = ctx.storage.get("count") catch { _ => None }
    let current = match stored {
      Some(Number(n, ..)) => n.to_int()
      _ => 0
    }
    let next = current + 1
    ctx.storage.put("count", Json::number(next.to_double())) catch { _ => () }
    let headers : Array[(String, String)] = [("content-type", "application/json")]
    let body = @runtime.encode_utf8("{\\"count\\":" + next.to_string() + "}")
    let response : @bindings.DurableObjectResponse = { status: 200, headers, body }
    response
  })
  @bindings.on_durable_object_alarm("Counter", fn(ctx) {
    let _ = ctx.do_id
    ()
  })
}

///|
#export_name("mf_init")
pub fn mf_init() -> Unit {
  @host_ffi.install()
  register_worker()
}

///|
#export_name("mf_dispatch")
pub fn mf_dispatch(task_id : Int32, kind : Int32) -> Unit {
  @runtime.dispatch(task_id, kind)
}

///|
#export_name("mf_resolve")
pub fn mf_resolve(call_id : Int32, ok : Int32) -> Unit {
  @runtime.resolve(call_id, ok)
}
`;
}

const MOON_PKG_IMPORTS = {
  minimal: `import {
  "jmorrell/moonflare/src/runtime",
  "jmorrell/moonflare/src/host_ffi",
  "jmorrell/moonflare/src/http",
}`,
  api: `import {
  "jmorrell/moonflare/src/runtime",
  "jmorrell/moonflare/src/host_ffi",
  "jmorrell/moonflare/src/http",
  "jmorrell/moonflare/src/router",
  "jmorrell/moonflare/src/bindings",
  "moonbitlang/core/string",
}`,
  full: `import {
  "jmorrell/moonflare/src/runtime",
  "jmorrell/moonflare/src/host_ffi",
  "jmorrell/moonflare/src/http",
  "jmorrell/moonflare/src/router",
  "jmorrell/moonflare/src/bindings",
}`,
};

function moonPkg(template) {
  return `${MOON_PKG_IMPORTS[template]}

pkgtype(kind: "foreign_library")

options(
  link: { "js": { "format": "esm" } },
)
`;
}

function wranglerToml(template, projectName) {
  const lines = [
    `name = ${JSON.stringify(projectName)}`,
    `main = "dist/js/worker.mjs"`,
    `compatibility_date = "2026-03-01"`,
    "",
  ];
  if (template === "api") {
    lines.push(
      "[[kv_namespaces]]",
      `binding = "MY_KV"`,
      `id = "replace-with-your-kv-namespace-id"`,
      "",
    );
  }
  if (template === "full") {
    lines.push(
      "[[kv_namespaces]]",
      `binding = "MY_KV"`,
      `id = "replace-with-your-kv-namespace-id"`,
      "",
      "[[d1_databases]]",
      `binding = "DB"`,
      `database_name = ${JSON.stringify(`${projectName}-db`)}`,
      `database_id = "replace-with-your-d1-database-id"`,
      "",
      "[[r2_buckets]]",
      `binding = "BUCKET"`,
      `bucket_name = ${JSON.stringify(`${projectName}-bucket`)}`,
      "",
      "[[durable_objects.bindings]]",
      `name = "COUNTER"`,
      `class_name = "Counter"`,
      "",
      "[[migrations]]",
      `tag = "v1"`,
      `new_classes = ["Counter"]`,
      "",
      "[[queues.producers]]",
      `binding = "MY_QUEUE"`,
      `queue = ${JSON.stringify(`${projectName}-queue`)}`,
      "",
      "[[queues.consumers]]",
      `queue = ${JSON.stringify(`${projectName}-queue`)}`,
      "",
      "[triggers]",
      `crons = ["*/5 * * * *"]`,
      "",
    );
  }
  return lines.join("\n");
}

function packageJson(projectName) {
  return `${JSON.stringify(
    {
      name: projectName,
      version: "0.1.0",
      private: true,
      type: "module",
      scripts: {
        build: "moonflare build",
        dev: "moonflare dev",
        deploy: "moonflare deploy",
      },
    },
    null,
    2,
  )}\n`;
}

function moonMod(projectName) {
  return `name = ${JSON.stringify(projectName)}
version = "0.1.0"
preferred_target = "js"
description = "A Cloudflare Worker written in MoonBit with MoonFlare"

import {
  "jmorrell/moonflare@0.1.0",
}
`;
}

function moonWork(moonflarePath) {
  return `members = [
  ${JSON.stringify(path.resolve(moonflarePath))},
  ".",
]
`;
}

export function scaffoldProject({
  targetDir,
  name,
  template = "minimal",
  moonflarePath,
} = {}) {
  if (!targetDir) {
    throw new Error("[moonflare] scaffoldProject requires targetDir");
  }
  if (!TEMPLATES.includes(template)) {
    throw new Error(
      `[moonflare] Unknown template "${template}". Expected one of: ${TEMPLATES.join(", ")}`,
    );
  }

  const absTarget = path.resolve(targetDir);
  const projectName = name || path.basename(absTarget);

  fs.mkdirSync(absTarget, { recursive: true });

  const files = new Map();
  files.set("moon.mod", moonMod(projectName));
  files.set("moon.pkg", moonPkg(template));
  files.set(
    "worker.mbt",
    template === "minimal"
      ? minimalWorker()
      : template === "api"
        ? apiWorker()
        : fullWorker(),
  );
  files.set("wrangler.toml", wranglerToml(template, projectName));
  files.set("package.json", packageJson(projectName));
  files.set(
    ".gitignore",
    ["node_modules/", "_build/", "dist/", ".wrangler/", ".DS_Store", "*.log", ""].join(
      "\n",
    ),
  );
  if (moonflarePath) {
    files.set("moon.work", moonWork(moonflarePath));
  }

  const written = [];
  for (const [relativePath, contents] of files) {
    const filePath = path.join(absTarget, relativePath);
    fs.mkdirSync(path.dirname(filePath), { recursive: true });
    fs.writeFileSync(filePath, contents, "utf8");
    written.push(filePath);
  }

  return {
    targetDir: absTarget,
    name: projectName,
    template,
    files: written,
  };
}
