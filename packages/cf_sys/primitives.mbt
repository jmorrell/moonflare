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

///|
extern "js" fn js_encode_hex(b : Bytes) -> String =
  #| (b) => {
  #|   const u = b instanceof Uint8Array ? b : new Uint8Array(b);
  #|   let out = "";
  #|   for (let i = 0; i < u.length; i++) {
  #|     out += u[i].toString(16).padStart(2, "0");
  #|   }
  #|   return out;
  #| }

///|
/// Encode `Bytes` as lowercase hexadecimal string.
pub fn encode_hex(bytes : Bytes) -> String {
  if bytes.length() == 0 {
    return ""
  }
  js_encode_hex(bytes)
}

///|
fn hex_nibble(code : Int) -> Int? {
  if code >= '0'.to_int() && code <= '9'.to_int() {
    Some(code - '0'.to_int())
  } else if code >= 'a'.to_int() && code <= 'f'.to_int() {
    Some(code - 'a'.to_int() + 10)
  } else if code >= 'A'.to_int() && code <= 'F'.to_int() {
    Some(code - 'A'.to_int() + 10)
  } else {
    None
  }
}

///|
/// Decode a hexadecimal string (upper or lower case) into `Bytes`.
/// Returns `None` if the length is odd or any character is not valid hex.
pub fn decode_hex(hex : String) -> Bytes? {
  let len = hex.length()
  if len % 2 != 0 {
    return None
  }
  if len == 0 {
    return Some(b"")
  }
  let out = FixedArray::make(len / 2, b'\x00')
  let mut i = 0
  while i < len {
    let hi = match hex_nibble(hex[i].to_int()) {
      Some(v) => v
      None => return None
    }
    let lo = match hex_nibble(hex[i + 1].to_int()) {
      Some(v) => v
      None => return None
    }
    out[i / 2] = ((hi << 4) | lo).to_byte()
    i = i + 2
  }
  Some(Bytes::from_array(out))
}

///|
extern "js" fn js_encode_base64(b : Bytes) -> String =
  #| (b) => {
  #|   const u = b instanceof Uint8Array ? b : new Uint8Array(b);
  #|   const CHUNK = 0x8000;
  #|   let bin = "";
  #|   for (let i = 0; i < u.length; i += CHUNK) {
  #|     bin += String.fromCharCode.apply(null, u.subarray(i, i + CHUNK));
  #|   }
  #|   return btoa(bin);
  #| }

///|
extern "js" fn js_decode_base64_try(s : String) -> JsValue =
  #| (s) => {
  #|   try {
  #|     const bin = atob(s);
  #|     const out = new Uint8Array(bin.length);
  #|     for (let i = 0; i < bin.length; i++) {
  #|       out[i] = bin.charCodeAt(i);
  #|     }
  #|     return { ok: true, value: out };
  #|   } catch (e) {
  #|     return { ok: false, error: e };
  #|   }
  #| }

///|
/// Encode `Bytes` as standard Base64 (RFC 4648 with `=` padding).
pub fn encode_base64(bytes : Bytes) -> String {
  if bytes.length() == 0 {
    return ""
  }
  js_encode_base64(bytes)
}

///|
/// Decode a standard Base64 string into `Bytes`.
pub fn decode_base64(b64 : String) -> Bytes raise CfError {
  if b64.length() == 0 {
    return b""
  }
  js_as_bytes(unwrap_sync_envelope(js_decode_base64_try(b64)))
}

///|
/// Encode `Bytes` as URL-safe Base64url (RFC 4648 §5, without `=` padding).
pub fn encode_base64url(bytes : Bytes) -> String {
  if bytes.length() == 0 {
    return ""
  }
  let std = js_encode_base64(bytes)
  let buf = StringBuilder()
  for i = 0; i < std.length(); i = i + 1 {
    let ch = std[i]
    if ch == '+' {
      buf.write_char('-')
    } else if ch == '/' {
      buf.write_char('_')
    } else if ch == '=' {
      break
    } else {
      buf.write_char(Int32::unsafe_to_char(ch.to_int()))
    }
  }
  buf.to_string()
}

///|
/// Decode a URL-safe Base64url string (with or without `=` padding) into `Bytes`.
pub fn decode_base64url(b64 : String) -> Bytes raise CfError {
  if b64.length() == 0 {
    return b""
  }
  let buf = StringBuilder()
  let mut unpadded_len = 0
  for i = 0; i < b64.length(); i = i + 1 {
    let ch = b64[i]
    if ch == '-' {
      buf.write_char('+')
      unpadded_len = unpadded_len + 1
    } else if ch == '_' {
      buf.write_char('/')
      unpadded_len = unpadded_len + 1
    } else if ch == '=' {
      ()
    } else if ch == '+' || ch == '/' {
      raise CfError::from_message(
        "Invalid Base64url character (found '+' or '/')",
      )
    } else {
      buf.write_char(Int32::unsafe_to_char(ch.to_int()))
      unpadded_len = unpadded_len + 1
    }
  }
  let rem = unpadded_len % 4
  if rem == 1 {
    raise CfError::from_message("Invalid Base64url length")
  }
  if rem == 2 {
    buf.write_string("==")
  } else if rem == 3 {
    buf.write_char('=')
  }
  decode_base64(buf.to_string())
}

///|
/// Parse a base-10 signed `Int64` string (trimming surrounding whitespace),
/// delegating to `@string.parse_int64`.
pub fn parse_int64(s : String) -> Int64? {
  let trimmed = s.trim()
  if trimmed.length() == 0 {
    return None
  }
  Some(@string.parse_int64(trimmed, radix=10)) catch {
    _ => None
  }
}

///|
/// Streaming UTF-8 decoder wrapping JS `new TextDecoder("utf-8", { fatal: false })`
/// so multi-byte code points split across chunk boundaries decode cleanly.
#external
pub type Utf8StreamDecoder

///|
extern "js" fn js_utf8_stream_decoder_new() -> Utf8StreamDecoder =
  #| () => new TextDecoder("utf-8", { fatal: false })

///|
extern "js" fn js_utf8_stream_decoder_decode(
  self : Utf8StreamDecoder,
  chunk : Bytes,
) -> String =
  #| (self, chunk) => self.decode(chunk, { stream: true })

///|
extern "js" fn js_utf8_stream_decoder_flush(
  self : Utf8StreamDecoder,
) -> String =
  #| (self) => self.decode(undefined, { stream: false })

///|
/// Create a new streaming UTF-8 decoder (`fatal: false`).
pub fn Utf8StreamDecoder::new() -> Utf8StreamDecoder {
  js_utf8_stream_decoder_new()
}

///|
/// Decode the next chunk of UTF-8 bytes with `{ stream: true }`.
pub fn Utf8StreamDecoder::decode(
  self : Utf8StreamDecoder,
  chunk : Bytes,
) -> String {
  if chunk.length() == 0 {
    return ""
  }
  js_utf8_stream_decoder_decode(self, chunk)
}

///|
/// Flush any trailing buffered bytes with `{ stream: false }`.
pub fn Utf8StreamDecoder::flush(self : Utf8StreamDecoder) -> String {
  js_utf8_stream_decoder_flush(self)
}
