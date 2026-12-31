///|
/// A value in a parsed `FormData` body.
#derive(Eq, Debug)
pub(all) enum FormField {
  Text(String)
  File(name~ : String, content_type~ : String, data~ : Bytes)
}

///|
/// Parsed form data entries preserving document order, backed by V8's native
/// `Response.prototype.formData()` / `@cf_sys.FormData`.
pub(all) struct FormData {
  entries : Array[(String, FormField)]
}

///|
/// Return the first field with `name`.
pub fn FormData::get(self : FormData, name : String) -> FormField? {
  for pair in self.entries {
    if pair.0 == name {
      return Some(pair.1)
    }
  }
  None
}

///|
/// Return the text value of the first matching field, if it is textual.
pub fn FormData::get_text(self : FormData, name : String) -> String? {
  match self.get(name) {
    Some(FormField::Text(text)) => Some(text)
    _ => None
  }
}

///|
/// Return all fields matching `name` in order.
pub fn FormData::get_all(self : FormData, name : String) -> Array[FormField] {
  let out : Array[FormField] = []
  for pair in self.entries {
    if pair.0 == name {
      out.push(pair.1)
    }
  }
  out
}

///|
/// Return a copy of all `(name, field)` entries in document order.
pub fn FormData::entries(self : FormData) -> Array[(String, FormField)] {
  self.entries.copy()
}

///|
/// Maximum multipart body size enforced on both `Content-Length` and chunked
/// streaming reads (16 MiB).
const MAX_MULTIPART_BYTES : Int64 = 16_777_216L

///|
/// Maximum number of form parts accepted by `FormData::from_cf_sys` / `form_data()`.
const MAX_MULTIPART_PARTS : Int = 1000

///|
/// Maximum RFC 2046 multipart boundary length (70 bytes).
const MAX_BOUNDARY_LEN : Int = 70

///|
extern "js" fn js_is_string(v : @cf_sys.JsValue) -> Bool =
  #| (v) => typeof v === "string"

///|
extern "js" fn js_read_bounded_form_data(
  raw : @cf_sys.JsValue,
  content_type : String,
  max_bytes : Double,
) -> @cf_sys.JsValue =
  #| (raw, contentType, maxBytes) => (async () => {
  #|   if (raw && raw.body != null && typeof raw.body.getReader === "function") {
  #|     const reader = raw.body.getReader();
  #|     const chunks = [];
  #|     let total = 0;
  #|     try {
  #|       while (true) {
  #|         const { done, value } = await reader.read();
  #|         if (done) break;
  #|         const bytes = value instanceof Uint8Array
  #|           ? value
  #|           : ArrayBuffer.isView(value)
  #|             ? new Uint8Array(value.buffer, value.byteOffset, value.byteLength)
  #|             : new Uint8Array(value);
  #|         total += bytes.byteLength;
  #|         if (total > maxBytes) {
  #|           try { await reader.cancel(); } catch (_) {}
  #|           throw new Error("Multipart body too large");
  #|         }
  #|         chunks.push(bytes);
  #|       }
  #|     } finally {
  #|       try { reader.releaseLock(); } catch (_) {}
  #|     }
  #|     const merged = new Uint8Array(total);
  #|     let offset = 0;
  #|     for (let i = 0; i < chunks.length; i++) {
  #|       merged.set(chunks[i], offset);
  #|       offset += chunks[i].byteLength;
  #|     }
  #|     return await new Response(merged, {
  #|       headers: { "content-type": contentType },
  #|     }).formData();
  #|   }
  #|   if (raw && typeof raw.arrayBuffer === "function") {
  #|     const buf = await raw.arrayBuffer();
  #|     if (buf.byteLength > maxBytes) {
  #|       throw new Error("Multipart body too large");
  #|     }
  #|     return await new Response(buf, {
  #|       headers: { "content-type": contentType },
  #|     }).formData();
  #|   }
  #|   return await raw.formData();
  #| })()

///|
extern "js" fn js_parse_form_data_bytes(
  bytes : Bytes,
  content_type : String,
) -> @cf_sys.JsValue =
  #| (bytes, contentType) => {
  #|   try {
  #|     return new Response(bytes, { headers: { "content-type": contentType } }).formData();
  #|   } catch (err) {
  #|     return Promise.reject(err);
  #|   }
  #| }

///|
fn extract_multipart_boundary(content_type : String) -> String? {
  for raw_seg in content_type.split(";") {
    let seg = raw_seg.to_owned().trim().to_owned()
    if seg.to_lower().has_prefix("boundary=") {
      let mut value = seg[9:].to_owned().trim().to_owned()
      if value.length() >= 2 &&
        value.has_prefix("\"") &&
        value.has_suffix("\"") {
        value = value[1:value.length() - 1].to_owned()
      }
      return Some(value)
    }
  }
  None
}

///|
/// Convert a native `@cf_sys.FormData` into a MoonBit `FormData`, decoding
/// text fields and uploaded `File`/`Blob` payloads directly via V8.
///
/// Enforces a maximum of 1,000 parts to bound memory and CPU usage.
pub async fn FormData::from_cf_sys(
  fd : @cf_sys.FormData,
) -> FormData raise @runtime.HostError {
  let raw_entries : Array[(String, @cf_sys.JsValue)] = []
  let exceeded : Ref[Bool] = { val: false }
  fd.for_each(fn(val, name, _parent) {
    if raw_entries.length() >= MAX_MULTIPART_PARTS {
      exceeded.val = true
    } else {
      raw_entries.push((name, val))
    }
  }) catch {
    @cf_sys.CfError(msg) => raise @runtime.HostError(msg)
  }
  if exceeded.val {
    raise @runtime.HostError(
      "Multipart form exceeds maximum of \{MAX_MULTIPART_PARTS} parts",
    )
  }
  let entries : Array[(String, FormField)] = Array(
    capacity=raw_entries.length(),
  )
  for pair in raw_entries {
    let (name, val) = pair
    if js_is_string(val) {
      entries.push((name, FormField::Text(@cf_sys.js_as_string(val))))
    } else {
      let blob = @cf_sys.Blob::from_js_value(val)
      let raw_name = @cf_sys.js_object_get(val, "name")
      let file_name = if @cf_sys.js_is_nullish(raw_name) {
        ""
      } else {
        @cf_sys.js_as_string(raw_name)
      }
      let raw_ct = blob.type_() catch { _ => "" }
      let content_type = if raw_ct.length() == 0 {
        "application/octet-stream"
      } else {
        raw_ct
      }
      let data = blob.array_buffer() catch {
        @cf_sys.CfError(msg) => raise @runtime.HostError(msg)
      }
      entries.push(
        (name, FormField::File(name=file_name, content_type~, data~)),
      )
    }
  }
  { entries, }
}

///|
/// Parse the request body as `application/x-www-form-urlencoded` or
/// `multipart/form-data` using V8's native `FormData` parser.
///
/// Enforces:
/// - 16 MiB multipart body size cap (both on `Content-Length` and via bounded
///   streaming reads for chunked requests without `Content-Length`)
/// - 70-byte RFC 2046 multipart boundary length cap
/// - 1,000-part maximum entry count
pub async fn Request::form_data(
  self : Request,
) -> FormData raise @runtime.HostError {
  if self.body_cell.state == Streaming ||
    self.body_cell.state == Reading ||
    self.body_cell.state == Failed {
    raise @runtime.HostError("Body already used")
  }
  let content_type = self.header("content-type").unwrap_or("")
  let lower = content_type.to_lower()
  let is_multipart = lower.has_prefix("multipart/form-data")
  let is_urlencoded = lower.has_prefix("application/x-www-form-urlencoded")
  if !is_multipart && !is_urlencoded {
    return { entries: [], }
  }
  if is_multipart {
    match extract_multipart_boundary(content_type) {
      Some(b) if b.length() == 0 || b.length() > MAX_BOUNDARY_LEN =>
        raise @runtime.HostError("Invalid multipart boundary length")
      _ => ()
    }
    match self.header("content-length") {
      Some(cl) => {
        let trimmed = cl.trim().to_owned()
        let parsed : Int64? = Some(@string.parse_int64(trimmed, radix=10)) catch {
          _ => None
        }
        match parsed {
          Some(n) if n > MAX_MULTIPART_BYTES =>
            raise @runtime.HostError("Multipart body too large")
          _ => ()
        }
      }
      None => ()
    }
  }
  let cf_fd = match self.raw_req {
    Some(raw) if self.body_cell.state == Unread => {
      self.body_cell.state = Reading
      errdefer {
        self.body_cell.state = Failed
      }
      let fd = if is_multipart {
        let raw_fd = @runtime.await_js(
          js_read_bounded_form_data(
            raw,
            content_type,
            MAX_MULTIPART_BYTES.to_double(),
          ),
        )
        @cf_sys.FormData::from_js_value(raw_fd)
      } else {
        @cf_sys.Request::from_js_value(raw).form_data() catch {
          @cf_sys.CfError(msg) => raise @runtime.HostError(msg)
        }
      }
      self.body_cell.state = Streaming
      fd
    }
    _ => {
      let bytes = self.bytes()
      if is_multipart && bytes.length().to_int64() > MAX_MULTIPART_BYTES {
        raise @runtime.HostError("Multipart body too large")
      }
      let raw_fd = @runtime.await_js(
        js_parse_form_data_bytes(bytes, content_type),
      )
      @cf_sys.FormData::from_js_value(raw_fd)
    }
  }
  FormData::from_cf_sys(cf_fd)
}
