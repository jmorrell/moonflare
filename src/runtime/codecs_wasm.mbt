///|
/// Decode UTF-8 bytes into a String (empty on malformed input).
pub fn decode_utf8_lossy(bytes : Bytes) -> String {
  @utf8.decode(bytes) catch {
    _ => ""
  }
}

///|
/// Encode a String into UTF-8 Bytes.
pub fn encode_utf8(s : String) -> Bytes {
  @utf8.encode(s)
}

///|
/// Parse JSON using `moonbitlang/core/json` on Wasm/WasmGC.
pub fn parse_json(raw : String) -> Json raise HostError {
  @json.parse(raw) catch {
    err => raise HostError("Invalid JSON: \{err}")
  }
}

///|
/// Serialize JSON using `Json::stringify` on Wasm/WasmGC.
pub fn stringify_json(value : Json) -> String {
  value.stringify()
}
