///|
/// A value in a parsed `FormData` body.
pub(all) enum FormField {
  Text(String)
  File(name~ : String, content_type~ : String, data~ : Bytes)
}

///|
/// Parsed form data entries preserving document order.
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
/// Maximum number of parts accepted from a multipart body.
const MAX_MULTIPART_PARTS : Int32 = 1000

///|
/// Maximum multipart body size (16MB).
const MAX_MULTIPART_BYTES : Int32 = 16 * 1024 * 1024

///|
/// Maximum boundary length per RFC 2046.
const MAX_BOUNDARY_LEN : Int32 = 70

///|
fn parse_urlencoded_entries(raw : String) -> Array[(String, FormField)] {
  let entries : Array[(String, FormField)] = []
  if raw.length() == 0 {
    return entries
  }
  for raw_seg in raw.split("&") {
    let seg = raw_seg.to_owned()
    if seg.length() > 0 {
      match seg.split_once("=") {
        Some((raw_name, raw_value)) => {
          let name = percent_decode(raw_name.to_owned())
          let value = percent_decode(raw_value.to_owned())
          entries.push((name, FormField::Text(value)))
        }
        None => {
          let name = percent_decode(seg)
          entries.push((name, FormField::Text("")))
        }
      }
    }
  }
  entries
}

///|
fn extract_multipart_boundary(content_type : String) -> String? {
  for raw_seg in content_type.split(";") {
    let seg = raw_seg.to_owned().trim().to_owned()
    if seg.to_lower().has_prefix("boundary=") {
      let mut value = seg[9:].to_owned().trim().to_owned()
      if value.length() >= 2 && value.has_prefix("\"") && value.has_suffix("\"") {
        value = value[1:value.length() - 1].to_owned()
      }
      if value.length() > 0 {
        return Some(value)
      }
    }
  }
  None
}

///|
fn bytes_find_from(
  haystack : Bytes,
  needle : Bytes,
  start : Int32,
) -> Int32? {
  let hlen = haystack.length()
  let nlen = needle.length()
  if nlen == 0 {
    return Some(start)
  }
  let mut i = if start < 0 { 0 } else { start }
  while i + nlen <= hlen {
    let mut j = 0
    let mut matched = true
    while j < nlen {
      if haystack[i + j].to_int() != needle[j].to_int() {
        matched = false
        break
      }
      j = j + 1
    }
    if matched {
      return Some(i)
    }
    i = i + 1
  }
  None
}

///|
fn bytes_match_at(haystack : Bytes, needle : Bytes, pos : Int32) -> Bool {
  let nlen = needle.length()
  if pos + nlen > haystack.length() {
    return false
  }
  let mut i = 0
  while i < nlen {
    if haystack[pos + i].to_int() != needle[i].to_int() {
      return false
    }
    i = i + 1
  }
  true
}

///|
/// Find `delimiter` only at the start of a line (position 0 or preceded by
/// `\r\n`), so a boundary appearing mid-line inside part content is ignored.
fn find_delimiter_at_line_start(
  haystack : Bytes,
  delimiter : Bytes,
  start : Int32,
) -> Int32? {
  let hlen = haystack.length()
  let dlen = delimiter.length()
  let mut i = start
  while i + dlen <= hlen {
    let at_line_start =
      i == 0 ||
      (i >= 2 &&
        haystack[i - 2].to_int() == 13 &&
        haystack[i - 1].to_int() == 10)
    if at_line_start && bytes_match_at(haystack, delimiter, i) {
      return Some(i)
    }
    i = i + 1
  }
  None
}

///|
fn unquote_param(raw : String) -> String {
  let mut value = raw.trim().to_owned()
  if value.length() >= 2 && value.has_prefix("\"") && value.has_suffix("\"") {
    value = value[1:value.length() - 1].to_owned()
  }
  value
}

///|
/// Split a `Content-Disposition` header into parameters, honoring quoted
/// strings so `filename="a;b.txt"` is not split on the `;` inside quotes.
fn split_content_disposition_params(raw : String) -> Array[String] {
  let chars = raw.to_array()
  let out : Array[String] = []
  let buf = StringBuilder()
  let mut in_quotes = false
  let mut i = 0
  let len = chars.length()
  while i < len {
    let c = chars[i]
    if c == '\\' && i + 1 < len && chars[i + 1] == '"' {
      buf.write_char('"')
      i = i + 2
    } else if c == '"' {
      in_quotes = !in_quotes
      buf.write_char(c)
      i = i + 1
    } else if c == ';' && !in_quotes {
      out.push(buf.to_string())
      buf.reset()
      i = i + 1
    } else {
      buf.write_char(c)
      i = i + 1
    }
  }
  out.push(buf.to_string())
  out
}

///|
fn parse_content_disposition(raw : String) -> (String?, String?) {
  let mut name : String? = None
  let mut filename : String? = None
  for raw_seg in split_content_disposition_params(raw) {
    let seg = raw_seg.trim().to_owned()
    match seg.split_once("=") {
      Some((raw_key, raw_value)) => {
        let key = raw_key.to_owned().trim().to_owned().to_lower()
        let value = unquote_param(raw_value.to_owned())
        if key == "name" {
          name = Some(value)
        } else if key == "filename" {
          filename = Some(value)
        }
      }
      None => ()
    }
  }
  (name, filename)
}

///|
fn parse_part_headers(
  raw : String,
) -> (String?, String?, String) {
  let mut field_name : String? = None
  let mut filename : String? = None
  let mut content_type = "application/octet-stream"
  let mut has_content_type = false
  for raw_line in raw.split("\r\n") {
    let line = raw_line.to_owned()
    match line.find(":") {
      Some(colon) => {
        let key = line[:colon].to_owned().trim().to_owned().to_lower()
        let value = line[colon + 1:].to_owned().trim().to_owned()
        if key == "content-disposition" {
          let (parsed_name, parsed_filename) = parse_content_disposition(value)
          field_name = parsed_name
          filename = parsed_filename
        } else if key == "content-type" {
          content_type = value
          has_content_type = true
        }
      }
      None => ()
    }
  }
  let ct = if has_content_type {
    content_type
  } else {
    "application/octet-stream"
  }
  (field_name, filename, ct)
}

///|
fn parse_multipart_entries(
  body : Bytes,
  boundary : String,
) -> Result[Array[(String, FormField)], String] {
  let entries : Array[(String, FormField)] = []
  let delimiter = @runtime.encode_utf8("--" + boundary)
  let closing = @runtime.encode_utf8("--" + boundary + "--")
  let crlfcrlf = @runtime.encode_utf8("\r\n\r\n")
  let body_len = body.length()
  // Locate the opening delimiter, allowing an optional RFC 2046 preamble. A
  // missing opening delimiter is an error (never an empty FormData).
  let first = match find_delimiter_at_line_start(body, delimiter, 0) {
    None => return Err("multipart body missing opening boundary")
    Some(f) => {
      if bytes_match_at(body, closing, f) {
        return Err("multipart body missing opening boundary")
      }
      f
    }
  }
  let mut pos = first + delimiter.length()
  let mut keep_going = true
  while keep_going {
    if pos + 2 <= body_len && body[pos].to_int() == 45 && body[pos + 1].to_int() == 45 {
      // Closing delimiter `--boundary--`. Only optional linear whitespace and a
      // CRLF/EOF may follow; reject `--boundary--junk`.
      let mut tail = pos + 2
      while tail < body_len &&
        (body[tail].to_int() == 32 || body[tail].to_int() == 9) {
        tail = tail + 1
      }
      if tail + 1 < body_len &&
        body[tail].to_int() == 13 &&
        body[tail + 1].to_int() == 10 {
        tail = tail + 2
      } else if tail < body_len &&
        (body[tail].to_int() == 13 || body[tail].to_int() == 10) {
        tail = tail + 1
      }
      if tail != body_len {
        return Err("malformed multipart closing boundary")
      }
      keep_going = false
    } else {
      // Opening a part: allow optional RFC 2046 linear whitespace before CRLF.
      while (
        pos < body_len &&
        (body[pos].to_int() == 32 || body[pos].to_int() == 9)
      ) {
        pos = pos + 1
      }
      if pos + 2 <= body_len &&
        body[pos].to_int() == 13 &&
        body[pos + 1].to_int() == 10 {
        pos = pos + 2
      } else {
        return Err("malformed multipart delimiter")
      }
      // Find the end of the part headers. Empty headers (`\r\n` immediately
      // after the delimiter) are allowed.
      let (headers_end, content_start) =
        if pos + 2 <= body_len &&
          body[pos].to_int() == 13 &&
          body[pos + 1].to_int() == 10 {
          (pos, pos + 2)
        } else {
          match bytes_find_from(body, crlfcrlf, pos) {
            None => return Err("truncated multipart part headers")
            Some(headers_end) => (headers_end, headers_end + 4)
          }
        }
      match find_delimiter_at_line_start(body, delimiter, content_start) {
        None => return Err("multipart body missing closing boundary")
        Some(next_delim) => {
          if entries.length() >= MAX_MULTIPART_PARTS {
            return Err("too many multipart parts")
          }
          let mut content_end = next_delim
          if content_end >= content_start + 2 &&
            body[content_end - 2].to_int() == 13 &&
            body[content_end - 1].to_int() == 10 {
            content_end = content_end - 2
          }
          let headers_text = @runtime.decode_utf8_lossy(
            body[pos:headers_end].to_owned(),
          )
          let (field_name, filename, content_type) = parse_part_headers(
            headers_text,
          )
          let name = match field_name {
            Some(n) => n
            None => ""
          }
          let content = body[content_start:content_end].to_owned()
          let field = match filename {
            Some(file_name) =>
              FormField::File(
                name=file_name,
                content_type=content_type,
                data=content,
              )
            None => FormField::Text(@runtime.decode_utf8_lossy(content))
          }
          entries.push((name, field))
          pos = next_delim + delimiter.length()
        }
      }
    }
  }
  Ok(entries)
}

///|
fn parse_content_length_i64(raw : String) -> Int64? {
  let trimmed = raw.trim()
  if trimmed.length() == 0 {
    return None
  }
  let mut acc : Int64 = 0L
  let limit : Int64 = 922337203685477580L // Int64::MAX / 10
  for c in trimmed {
    let code = c.to_int()
    if code < 48 || code > 57 {
      return None
    }
    let digit = (code - 48).to_int64()
    if acc > limit || (acc == limit && digit > 7L) {
      // Overflow (> Int64::MAX): definitely exceeds MAX_MULTIPART_BYTES.
      return Some(9223372036854775807L)
    }
    acc = acc * 10L + digit
  }
  Some(acc)
}

///|
/// Read a request body incrementally with a hard byte cap, cancelling the
/// underlying stream immediately if the cumulative size exceeds `max_bytes`.
async fn read_body_bounded(
  req : Request,
  max_bytes : Int32,
) -> Bytes raise @runtime.HostError {
  if req.has_buffered_body() {
    let body = req.bytes()
    if body.length() > max_bytes {
      raise @runtime.HostError("Multipart body too large")
    }
    return body
  }
  match req.body_stream() {
    Some(stream) => {
      let chunks : Array[Bytes] = []
      let mut total : Int32 = 0
      while true {
        match stream.read() {
          None => break
          Some(chunk) => {
            if chunk.length() > max_bytes - total {
              stream.cancel() catch { _ => () }
              raise @runtime.HostError("Multipart body too large")
            }
            total = total + chunk.length()
            chunks.push(chunk)
          }
        }
      }
      let assembled = if chunks.length() == 0 {
        b""
      } else if chunks.length() == 1 {
        chunks[0]
      } else {
        let out = FixedArray::make(total, b'\x00')
        let mut offset = 0
        for chunk in chunks {
          for i in 0..<chunk.length() {
            out[offset + i] = chunk[i]
          }
          offset = offset + chunk.length()
        }
        Bytes::from_array(out)
      }
      req.cache_buffered_body(assembled)
      assembled
    }
    None => {
      let body = req.bytes()
      if body.length() > max_bytes {
        raise @runtime.HostError("Multipart body too large")
      }
      body
    }
  }
}

///|
/// Parse the request body as `application/x-www-form-urlencoded` or
/// `multipart/form-data`.
pub async fn Request::form_data(
  self : Request,
) -> FormData raise @runtime.HostError {
  let content_type = match self.header("content-type") {
    Some(v) => v
    None => ""
  }
  let lower = content_type.to_lower()
  if lower.has_prefix("multipart/form-data") {
    let boundary = match extract_multipart_boundary(content_type) {
      Some(b) => b
      None => raise @runtime.HostError("Missing multipart boundary")
    }
    if boundary.length() > MAX_BOUNDARY_LEN {
      raise @runtime.HostError("Multipart boundary too long")
    }
    // Reject an oversized body from the Content-Length header before reading
    // any body bytes (using Int64 parsing so >2 GiB values never bypass).
    match self.header("content-length") {
      Some(cl) =>
        match parse_content_length_i64(cl) {
          Some(n) =>
            if n > MAX_MULTIPART_BYTES.to_int64() {
              raise @runtime.HostError("Multipart body too large")
            }
          None => ()
        }
      None => ()
    }
    let body = read_body_bounded(self, MAX_MULTIPART_BYTES)
    let entries = match parse_multipart_entries(body, boundary) {
      Ok(parsed) => parsed
      Err(msg) => raise @runtime.HostError(msg)
    }
    { entries, }
  } else if lower.has_prefix("application/x-www-form-urlencoded") {
    let raw = self.text()
    { entries: parse_urlencoded_entries(raw) }
  } else {
    let entries : Array[(String, FormField)] = []
    { entries, }
  }
}
