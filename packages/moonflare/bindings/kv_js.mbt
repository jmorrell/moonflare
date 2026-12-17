///|
extern "js" fn js_kv_get_text(ns : @runtime.JsAny, key : String) -> @runtime.JsAny =
  #| (ns, key) => ns.get(key)

///|
extern "js" fn js_kv_get_bytes(ns : @runtime.JsAny, key : String) -> @runtime.JsAny =
  #| (ns, key) => ns.get(key, "arrayBuffer")

///|
extern "js" fn js_kv_get_json(ns : @runtime.JsAny, key : String) -> @runtime.JsAny =
  #| (ns, key) => ns.get(key, "json")

///|
extern "js" fn js_kv_put_text(
  ns : @runtime.JsAny,
  key : String,
  value : String,
  opts : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (ns, key, val, opts) => opts ? ns.put(key, val, opts) : ns.put(key, val)

///|
extern "js" fn js_kv_put_bytes(
  ns : @runtime.JsAny,
  key : String,
  value : Bytes,
  opts : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (ns, key, val, opts) => opts ? ns.put(key, val, opts) : ns.put(key, val)

///|
extern "js" fn js_kv_delete(ns : @runtime.JsAny, key : String) -> @runtime.JsAny =
  #| (ns, key) => ns.delete(key)

///|
extern "js" fn js_kv_list(
  ns : @runtime.JsAny,
  opts : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (ns, opts) => ns.list(opts)

///|
pub struct KvNamespace {
  binding : String
  priv env : @runtime.Env
}

///|
pub fn KvNamespace::new(binding : String) -> KvNamespace {
  { binding, env: @runtime.Env::new(), }
}

///|
pub fn kv(env : @runtime.Env, binding : String) -> KvNamespace {
  { binding, env, }
}

///|
fn kv_build_put_opts(
  expiration_ttl : Int32?,
  expiration : Int64?,
  metadata : Json?,
) -> @runtime.JsAny {
  match (expiration_ttl, expiration, metadata) {
    (None, None, None) => @runtime.js_undefined()
    _ => {
      let opts = js_obj_new()
      match expiration_ttl {
        Some(ttl) => js_obj_set(opts, "expirationTtl", js_from_int(ttl))
        None => ()
      }
      match expiration {
        Some(exp) => js_obj_set(opts, "expiration", js_from_double(exp.to_double()))
        None => ()
      }
      match metadata {
        Some(meta) => js_obj_set(opts, "metadata", @runtime.json_to_js_val(meta))
        None => ()
      }
      opts
    }
  }
}

///|
pub async fn KvNamespace::get(
  self : KvNamespace,
  key : String,
) -> String? raise @runtime.HostError {
  let ns = self.env.js_binding(self.binding)
  let v = @runtime.await_js(js_kv_get_text(ns, key))
  if @runtime.js_is_nullish(v) {
    None
  } else {
    Some(@runtime.js_as_string(v))
  }
}

///|
pub async fn KvNamespace::get_bytes(
  self : KvNamespace,
  key : String,
) -> Bytes? raise @runtime.HostError {
  let ns = self.env.js_binding(self.binding)
  let v = @runtime.await_js(js_kv_get_bytes(ns, key))
  if @runtime.js_is_nullish(v) {
    None
  } else {
    Some(@runtime.js_as_bytes(v))
  }
}

///|
pub async fn KvNamespace::get_json(
  self : KvNamespace,
  key : String,
) -> Json? raise @runtime.HostError {
  let ns = self.env.js_binding(self.binding)
  let v = @runtime.await_js(js_kv_get_json(ns, key))
  if @runtime.js_is_nullish(v) {
    None
  } else {
    Some(@runtime.js_val_to_json(v))
  }
}

///|
pub async fn KvNamespace::put(
  self : KvNamespace,
  key : String,
  value : String,
  expiration_ttl? : Int32,
  expiration? : Int64,
  metadata? : Json,
) -> Unit raise @runtime.HostError {
  let ns = self.env.js_binding(self.binding)
  let opts = kv_build_put_opts(expiration_ttl, expiration, metadata)
  let _ = @runtime.await_js(js_kv_put_text(ns, key, value, opts))
  ()
}

///|
pub async fn KvNamespace::put_bytes(
  self : KvNamespace,
  key : String,
  value : Bytes,
  expiration_ttl? : Int32,
  expiration? : Int64,
  metadata? : Json,
) -> Unit raise @runtime.HostError {
  let ns = self.env.js_binding(self.binding)
  let opts = kv_build_put_opts(expiration_ttl, expiration, metadata)
  let _ = @runtime.await_js(js_kv_put_bytes(ns, key, value, opts))
  ()
}

///|
pub async fn KvNamespace::delete(
  self : KvNamespace,
  key : String,
) -> Unit raise @runtime.HostError {
  let ns = self.env.js_binding(self.binding)
  let _ = @runtime.await_js(js_kv_delete(ns, key))
  ()
}

///|
pub async fn KvNamespace::list(
  self : KvNamespace,
  prefix? : String,
  limit? : Int32,
  cursor? : String,
) -> KvListResult raise @runtime.HostError {
  let ns = self.env.js_binding(self.binding)
  let opts = js_obj_new()
  match prefix {
    Some(p) => js_obj_set(opts, "prefix", js_from_string(p))
    None => ()
  }
  match limit {
    Some(l) => js_obj_set(opts, "limit", js_from_int(l))
    None => ()
  }
  match cursor {
    Some(c) => js_obj_set(opts, "cursor", js_from_string(c))
    None => ()
  }
  let res = @runtime.await_js(js_kv_list(ns, opts))
  let js_keys = js_obj_prop(res, "keys")
  let keys : Array[KvKeyInfo] = []
  let len = js_array_len(js_keys)
  for i = 0; i < len; i = i + 1 {
    let item = js_array_get(js_keys, i)
    let name = js_prop_str_or(item, "name", "")
    let exp_v = js_obj_prop(item, "expiration")
    let expiration = if @runtime.js_is_nullish(exp_v) {
      None
    } else {
      Some(@runtime.js_as_double(exp_v).to_int64())
    }
    let meta_v = js_obj_prop(item, "metadata")
    let metadata = if @runtime.js_is_nullish(meta_v) {
      None
    } else {
      Some(@runtime.js_val_to_json(meta_v))
    }
    keys.push({ name, expiration, metadata, })
  }
  {
    keys,
    list_complete: js_prop_bool_or(res, "list_complete", true),
    cursor: js_prop_str_opt(res, "cursor"),
  }
}
