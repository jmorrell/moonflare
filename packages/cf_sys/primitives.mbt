///|
extern "js" fn js_encode_utf8(s : String) -> Bytes =
  #| (s) => {
  #|   const enc = (globalThis.__mf_te ||= new TextEncoder());
  #|   return enc.encode(s);
  #| }

///|
extern "js" fn js_decode_utf8(b : Bytes) -> String =
  #| (b) => {
  #|   const dec = (globalThis.__mf_td ||= new TextDecoder());
  #|   return dec.decode(b);
  #| }

///|
extern "js" fn js_stringify(v : JsValue) -> String =
  #| (v) => JSON.stringify(v)

///|
extern "js" fn js_json_parse_try(raw : String) -> JsValue =
  #| (raw) => {
  #|   try {
  #|     return { ok: true, value: JSON.parse(raw) };
  #|   } catch (e) {
  #|     return { ok: false, error: e };
  #|   }
  #| }

///|
extern "js" fn js_new_promise(
  executor : ((JsValue) -> Unit, (JsValue) -> Unit) -> Unit,
) -> JsValue =
  #| (exec) => new Promise((resolve, reject) => exec(
  #|   resolve,
  #|   (e) => reject(e instanceof Error ? e : new Error(String(e))),
  #| ))

///|
/// Decode UTF-8 bytes into a String using V8's native `TextDecoder` on JS.
pub fn decode_utf8_lossy(bytes : Bytes) -> String {
  if bytes.length() == 0 {
    return ""
  }
  js_decode_utf8(bytes)
}

///|
/// Encode a String into UTF-8 Bytes using V8's native `TextEncoder` on JS.
pub fn encode_utf8(s : String) -> Bytes {
  if s.length() == 0 {
    return b""
  }
  js_encode_utf8(s)
}

///|
/// Parse JSON using V8's native `JSON.parse` on JS.
pub fn parse_json(raw : String) -> Json raise CfError {
  let env = js_json_parse_try(raw)
  if !js_as_bool(js_object_get(env, "ok")) {
    let parsed_err = CfError::from_js(js_object_get(env, "error"))
    raise CfError::new(
      "Invalid JSON: \{parsed_err.message()}",
      name?=parsed_err.name(),
      stack?=parsed_err.stack(),
      retryable=parsed_err.is_retryable(),
      overloaded=parsed_err.is_overloaded(),
      cause?=parsed_err.cause(),
      raw?=parsed_err.raw(),
    )
  }
  js_to_json_lossy(js_object_get(env, "value"))
}

///|
/// Serialize JSON using V8's native `JSON.stringify` on JS.
pub fn stringify_json(value : Json) -> String {
  js_stringify(json_to_js_value(value))
}

///|
/// Lightweight ASCII base-10 signed integer parser (avoids pulling in strconv tables).
pub fn parse_int(raw : String) -> Int? {
  let s = raw.trim()
  let len = s.length()
  if len == 0 {
    return None
  }
  let mut idx = 0
  let mut neg = false
  let first = s[0]
  if first == '-' {
    neg = true
    idx = 1
  } else if first == '+' {
    idx = 1
  }
  if idx >= len {
    return None
  }
  let mut acc : Int64 = 0L
  while idx < len {
    let ch = s[idx]
    if ch < '0' || ch > '9' {
      return None
    }
    acc = acc * 10L + (ch.to_int() - 48).to_int64()
    if !neg && acc > 2147483647L {
      return None
    }
    if neg && acc > 2147483648L {
      return None
    }
    idx = idx + 1
  }
  if neg {
    Some((-acc).to_int())
  } else {
    Some(acc.to_int())
  }
}

///|
/// Run a MoonBit async function on the JS microtask loop.
/// Wrapped in a regular function so `%async.run` is never inlined directly
/// into an outer `async` state machine.
pub fn run_async(f : async () -> Unit noraise) -> Unit {
  cf_sys_run_async(f)
}

///|
/// Run a MoonBit async function and expose its completion as a native JS Promise.
pub fn run_js_promise(
  work : async () -> JsValue raise Error,
) -> JsValue {
  js_new_promise(fn(resolve, reject) {
    run_with_reject_scope(reject, fn() {
      run_async(async fn() noraise {
        try {
          let v = work()
          resolve(v)
        } catch {
          CfError(_, ..) as err => reject(err.to_js_error())
          err => reject(js_from_string("\{err}"))
        }
      })
    })
  })
}

///|
/// Run `f` as a detached background task on the native JS target.
pub fn spawn_background(f : async () -> Unit raise Error) -> Unit {
  run_async(async fn() noraise { let _ = f() catch { _ => () } })
}
