///|
let cached_runtime_tag : Ref[String?] = { val: None, }

///|
async fn runtime_tag(env : @runtime.Env) -> String {
  match cached_runtime_tag.val {
    Some(tag) => tag
    None => {
      let fetched = env.var_opt("RUNTIME_NAME") catch { _ => None }
      let tag = match fetched {
        Some(name) => if name.length() > 0 { name } else { "moonbit" }
        None => "moonbit"
      }
      cached_runtime_tag.val = Some(tag)
      tag
    }
  }
}

///|
async fn route_fetch(
  req : @http.Request,
  env : @runtime.Env,
) -> @http.Response raise Error {
  let verb = req.http_method
  let path = req.url.pathname

  if verb == @http.Method::Get && path == "/plaintext" {
    return @http.Response::text("Hello, World!")
  }

  if verb == @http.Method::Post && path == "/json" {
    let tag = runtime_tag(env)
    let body = @workloads.transform_json(req.text(), tag) catch {
      err => return @http.Response::error("Bad Request: \{err}", status=400)
    }
    return @http.Response::json_str(body)
  }

  if verb == @http.Method::Get && path == "/compute" {
    let raw = req.query("n")
    let requested = match raw {
      Some(value) => @workloads.parse_limit(value)
      None => 50000
    }
    let tag = runtime_tag(env)
    return @http.Response::json_str(@workloads.compute_json(requested, tag))
  }

  if path.has_prefix("/kv/") {
    let key = @http.percent_decode(path[5:].to_owned())
    if verb == @http.Method::Put {
      let value = req.text()
      let kv = @cf_sys.KVNamespace::from_env(env, "BENCH_KV")
      kv.put_text(key, value) catch {
        _ => return @http.Response::error("KV put failed", status=500)
      }
      return @http.Response::text("OK")
    }
    if verb == @http.Method::Get {
      let kv = @cf_sys.KVNamespace::from_env(env, "BENCH_KV")
      let value = kv.get_text(key) catch {
        _ => return @http.Response::error("KV get failed", status=500)
      }
      match value {
        Some(text) => return @http.Response::text(text)
        None => return @http.Response::not_found()
      }
    }
  }

  if verb == @http.Method::Post && path == "/markdown" {
    let html = @workloads.render_markdown(req.text())
    return @http.Response::html(html)
  }

  if verb == @http.Method::Post && path == "/echo" {
    return @http.Response::bytes(req.bytes())
  }

  @http.Response::not_found()
}

///|
async fn handle_fetch(
  req : @http.Request,
  env : @runtime.Env,
  ctx : @runtime.ExecutionContext,
) -> @http.Response raise Error {
  let _ = ctx
  let resp = route_fetch(req, env)
  resp.with_header("server-timing", "handler;dur=0.000")
}

///|
#export_name("mf_init")
pub fn mf_init() -> Unit {
  @host_ffi.install()
  @http.on_fetch(handle_fetch)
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

///|
#export_name("mf_cf_sys_resolve")
pub fn mf_cf_sys_resolve(
  call_id : Int32,
  ok : Int32,
  val : @cf_sys.JsValue,
) -> Unit {
  @cf_sys.resolve_promise(call_id, ok, val)
}
