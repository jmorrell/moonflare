///|
/// Opaque JavaScript value handle (`any` on `--target js`, native Wasm `externref` on `--target wasm-gc`).
#external
pub type JsValue

///|
/// Opaque JavaScript `Promise` handle (`externref` on `--target wasm-gc`).
#external
pub type JsPromise

///|
fn[T : @json.FromJson] decode_data_struct(j : Json) -> T raise @runtime.HostError {
  @json.from_json(j) catch {
    err => raise @runtime.HostError("cf_sys JSON decode error: \{err}")
  }
}

///|
pub fn json_opt_to_js(opt : Json?) -> JsValue raise @runtime.HostError {
  match opt {
    Some(j) => json_to_js(j)
    None => js_undefined()
  }
}

///|
pub fn string_opt_to_js(opt : String?) -> JsValue {
  match opt {
    Some(s) => js_from_string(s)
    None => js_undefined()
  }
}

///|
pub fn js_opt_to_js(opt : JsValue?) -> JsValue {
  match opt {
    Some(v) => v
    None => js_undefined()
  }
}
