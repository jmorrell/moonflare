///|
/// A value in a parsed `FormData` body.
#derive(Eq, Debug)
pub(all) enum FormField {
  Text(String)
  File(name~ : String, content_type~ : String, data~ : Bytes)
}

///|
/// Parsed form data entries preserving document order, backed by V8's native
/// `Request.prototype.formData()` / `@cf_sys.FormData`.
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
/// Maximum multipart body size checked against `Content-Length` (16 MiB).
const MAX_MULTIPART_BYTES : Int64 = 16_777_216L

///|
extern "js" fn js_is_string(v : @cf_sys.JsValue) -> Bool =
  #| (v) => typeof v === "string"

///|
/// Convert a native `@cf_sys.FormData` into a MoonBit `FormData`, decoding
/// text fields and uploaded `File`/`Blob` payloads directly via V8.
pub async fn FormData::from_cf_sys(
  fd : @cf_sys.FormData,
) -> FormData raise @runtime.HostError {
  let raw_entries : Array[(String, @cf_sys.JsValue)] = []
  fd.for_each(fn(val, name, _parent) { raw_entries.push((name, val)) }) catch {
    @cf_sys.CfError(msg) => raise @runtime.HostError(msg)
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
/// `multipart/form-data` using V8's native `request.formData()`.
pub async fn Request::form_data(
  self : Request,
) -> FormData raise @runtime.HostError {
  if self.body_state == Streaming ||
    self.body_state == Reading ||
    self.body_state == Failed {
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
    Some(raw) if self.body_state == Unread => {
      self.body_state = Reading
      errdefer {
        self.body_state = Failed
      }
      let fd = @cf_sys.Request::from_js_value(raw).form_data() catch {
        @cf_sys.CfError(msg) => raise @runtime.HostError(msg)
      }
      self.body_state = Streaming
      fd
    }
    _ => {
      let bytes = self.bytes()
      if is_multipart && bytes.length().to_int64() > MAX_MULTIPART_BYTES {
        raise @runtime.HostError("Multipart body too large")
      }
      let init = @cf_sys.RequestInit::new(
        method_="POST",
        headers=@cf_sys.headers_init_to_js([("content-type", content_type)]),
        body=@cf_sys.js_from_bytes(bytes),
      )
      let native_req = @cf_sys.Request::new(
        @cf_sys.js_from_string("http://mf.local/"),
        init~,
      ) catch {
        @cf_sys.CfError(msg) => raise @runtime.HostError(msg)
      }
      native_req.form_data() catch {
        @cf_sys.CfError(msg) => raise @runtime.HostError(msg)
      }
    }
  }
  FormData::from_cf_sys(cf_fd)
}
