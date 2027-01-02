///|
/// Pure-MoonBit RFC 1321 MD5 digest for PostgreSQL `AuthenticationMD5Password`.
fn md5(data : Bytes) -> Bytes {
  let k : FixedArray[UInt32] = [
    0xd76aa478U, 0xe8c7b756U, 0x242070dbU, 0xc1bdceeeU, 0xf57c0fafU, 0x4787c62aU,
    0xa8304613U, 0xfd469501U, 0x698098d8U, 0x8b44f7afU, 0xffff5bb1U, 0x895cd7beU,
    0x6b901122U, 0xfd987193U, 0xa679438eU, 0x49b40821U, 0xf61e2562U, 0xc040b340U,
    0x265e5a51U, 0xe9b6c7aaU, 0xd62f105dU, 0x02441453U, 0xd8a1e681U, 0xe7d3fbc8U,
    0x21e1cde6U, 0xc33707d6U, 0xf4d50d87U, 0x455a14edU, 0xa9e3e905U, 0xfcefa3f8U,
    0x676f02d9U, 0x8d2a4c8aU, 0xfffa3942U, 0x8771f681U, 0x6d9d6122U, 0xfde5380cU,
    0xa4beea44U, 0x4bdecfa9U, 0xf6bb4b60U, 0xbebfbc70U, 0x289b7ec6U, 0xeaa127faU,
    0xd4ef3085U, 0x04881d05U, 0xd9d4d039U, 0xe6db99e5U, 0x1fa27cf8U, 0xc4ac5665U,
    0xf4292244U, 0x432aff97U, 0xab9423a7U, 0xfc93a039U, 0x655b59c3U, 0x8f0ccc92U,
    0xffeff47dU, 0x85845dd1U, 0x6fa87e4fU, 0xfe2ce6e0U, 0xa3014314U, 0x4e0811a1U,
    0xf7537e82U, 0xbd3af235U, 0x2ad7d2bbU, 0xeb86d391U,
  ]
  let s : FixedArray[Int32] = [
    7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 5, 9, 14, 20, 5,
    9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16,
    23, 4, 11, 16, 23, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
  ]
  let orig_len = data.length()
  let rem = (orig_len + 1) % 64
  let pad_zeros = if rem <= 56 { 56 - rem } else { 120 - rem }
  let total_len = orig_len + 1 + pad_zeros + 8
  let msg : FixedArray[Byte] = FixedArray::make(total_len, b'\x00')
  for i = 0; i < orig_len; i = i + 1 {
    msg[i] = data[i]
  }
  msg[orig_len] = b'\x80'
  let bit_len : UInt64 = orig_len.to_uint64() * 8UL
  for i = 0; i < 8; i = i + 1 {
    msg[total_len - 8 + i] = ((bit_len >> (i * 8)) & 0xffUL).to_byte()
  }
  let mut a0 : UInt32 = 0x67452301U
  let mut b0 : UInt32 = 0xefcdab89U
  let mut c0 : UInt32 = 0x98badcfeU
  let mut d0 : UInt32 = 0x10325476U
  let m : FixedArray[UInt32] = FixedArray::make(16, 0U)
  let mut offset = 0
  while offset < total_len {
    for j = 0; j < 16; j = j + 1 {
      let idx = offset + j * 4
      m[j] = msg[idx].to_uint() |
        (msg[idx + 1].to_uint() << 8) |
        (msg[idx + 2].to_uint() << 16) |
        (msg[idx + 3].to_uint() << 24)
    }
    let mut a = a0
    let mut b = b0
    let mut c = c0
    let mut d = d0
    for i = 0; i < 64; i = i + 1 {
      let (f, g) = if i < 16 {
        ((b & c) | (b.lnot() & d), i)
      } else if i < 32 {
        ((d & b) | (d.lnot() & c), (5 * i + 1) % 16)
      } else if i < 48 {
        (b ^ c ^ d, (3 * i + 5) % 16)
      } else {
        (c ^ (b | d.lnot()), 7 * i % 16)
      }
      let temp = d
      d = c
      c = b
      let x = a + f + k[i] + m[g]
      let shift = s[i]
      let rot = (x << shift) | (x >> (32 - shift))
      b = b + rot
      a = temp
    }
    a0 = a0 + a
    b0 = b0 + b
    c0 = c0 + c
    d0 = d0 + d
    offset = offset + 64
  }
  let out : FixedArray[Byte] = FixedArray::make(16, b'\x00')
  let words : FixedArray[UInt32] = [a0, b0, c0, d0]
  for w = 0; w < 4; w = w + 1 {
    let v = words[w]
    out[w * 4] = (v & 0xffU).to_byte()
    out[w * 4 + 1] = ((v >> 8) & 0xffU).to_byte()
    out[w * 4 + 2] = ((v >> 16) & 0xffU).to_byte()
    out[w * 4 + 3] = ((v >> 24) & 0xffU).to_byte()
  }
  Bytes::makei(16, fn(i) { out[i] })
}

///|
fn bytes_to_hex_lower(b : Bytes) -> String {
  let digits = "0123456789abcdef"
  let buf = StringBuilder()
  for i = 0; i < b.length(); i = i + 1 {
    let v = b[i].to_int()
    buf.write_char(Int32::unsafe_to_char(digits[(v >> 4) & 0x0f].to_int()))
    buf.write_char(Int32::unsafe_to_char(digits[v & 0x0f].to_int()))
  }
  buf.to_string()
}

///|
/// Compute PostgreSQL `AuthenticationMD5Password` response string:
/// `"md5" + hex(md5(hex(md5(password + user)) + salt))`.
fn pg_md5_password(user~ : String, password~ : String, salt~ : Bytes) -> String {
  let inner = bytes_to_hex_lower(md5(@cf_sys.encode_utf8(password + user)))
  let inner_bytes = @cf_sys.encode_utf8(inner)
  let combined = ByteWriter::new(capacity=inner_bytes.length() + salt.length())
  combined.write_bytes(inner_bytes)
  combined.write_bytes(salt)
  "md5" + bytes_to_hex_lower(md5(combined.to_bytes()))
}

///|
/// Standard Base64 encoder (RFC 4648).
fn base64_encode(data : Bytes) -> String {
  let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  let len = data.length()
  let buf = StringBuilder()
  let mut i = 0
  while i < len {
    let b0 = data[i].to_int() & 0xff
    let has1 = i + 1 < len
    let has2 = i + 2 < len
    let b1 = if has1 { data[i + 1].to_int() & 0xff } else { 0 }
    let b2 = if has2 { data[i + 2].to_int() & 0xff } else { 0 }
    let triple = (b0 << 16) | (b1 << 8) | b2
    buf.write_char(
      Int32::unsafe_to_char(alphabet[(triple >> 18) & 0x3f].to_int()),
    )
    buf.write_char(
      Int32::unsafe_to_char(alphabet[(triple >> 12) & 0x3f].to_int()),
    )
    if has1 {
      buf.write_char(
        Int32::unsafe_to_char(alphabet[(triple >> 6) & 0x3f].to_int()),
      )
    } else {
      buf.write_char('=')
    }
    if has2 {
      buf.write_char(Int32::unsafe_to_char(alphabet[triple & 0x3f].to_int()))
    } else {
      buf.write_char('=')
    }
    i = i + 3
  }
  buf.to_string()
}

///|
fn base64_char_val(ch : UInt16) -> Int32 {
  if ch >= 'A' && ch <= 'Z' {
    ch.to_int() - 65
  } else if ch >= 'a' && ch <= 'z' {
    ch.to_int() - 71
  } else if ch >= '0' && ch <= '9' {
    ch.to_int() + 4
  } else if ch == '+' {
    62
  } else if ch == '/' {
    63
  } else {
    -1
  }
}

///|
/// Decode a standard Base64 string (RFC 4648) into raw `Bytes`.
/// Useful for decoding `BYTEA` cells returned in `PgResult`.
pub fn decode_base64(input : String) -> Bytes raise @cf_sys.CfError {
  let clean : Array[UInt16] = Array(capacity=input.length())
  for i = 0; i < input.length(); i = i + 1 {
    let ch = input[i]
    if ch != ' ' && ch != '\n' && ch != '\r' && ch != '\t' {
      clean.push(ch)
    }
  }
  let len = clean.length()
  if len == 0 {
    return b""
  }
  if len % 4 != 0 {
    raise @cf_sys.CfError::from_message(
      "Invalid Base64 length: expected multiple of 4",
    )
  }
  let out : Array[Byte] = Array(capacity=len / 4 * 3)
  let mut i = 0
  while i < len {
    let c0 = clean[i]
    let c1 = clean[i + 1]
    let c2 = clean[i + 2]
    let c3 = clean[i + 3]
    let v0 = base64_char_val(c0)
    let v1 = base64_char_val(c1)
    if v0 < 0 || v1 < 0 {
      raise @cf_sys.CfError::from_message("Invalid Base64 character")
    }
    let pad2 = c2 == '='
    let pad3 = c3 == '='
    if pad2 && !pad3 {
      raise @cf_sys.CfError::from_message("Invalid Base64 padding")
    }
    let v2 = if pad2 { 0 } else { base64_char_val(c2) }
    let v3 = if pad3 { 0 } else { base64_char_val(c3) }
    if v2 < 0 || v3 < 0 {
      raise @cf_sys.CfError::from_message("Invalid Base64 character")
    }
    let triple = (v0 << 18) | (v1 << 12) | (v2 << 6) | v3
    out.push(((triple >> 16) & 0xff).to_byte())
    if !pad2 {
      out.push(((triple >> 8) & 0xff).to_byte())
    }
    if !pad3 {
      out.push((triple & 0xff).to_byte())
    }
    i = i + 4
  }
  Bytes::from_array(out)
}

///|
fn constant_time_eq(a : Bytes, b : Bytes) -> Bool {
  if a.length() != b.length() {
    return false
  }
  let mut diff = 0
  for i = 0; i < a.length(); i = i + 1 {
    diff = diff | (a[i].to_int() ^ b[i].to_int())
  }
  diff == 0
}

///|
fn xor_bytes(a : Bytes, b : Bytes) -> Bytes raise @cf_sys.CfError {
  if a.length() != b.length() {
    raise @cf_sys.CfError::from_message("SCRAM XOR byte length mismatch")
  }
  Bytes::makei(a.length(), fn(i) { (a[i].to_int() ^ b[i].to_int()).to_byte() })
}

///|
fn sasl_escape_username(user : String) -> String {
  let buf = StringBuilder()
  let len = user.length()
  let mut start = 0
  for i = 0; i < len; i = i + 1 {
    let ch = user[i]
    if ch == '=' || ch == ',' {
      if i > start {
        buf.write_stringview(user[start:i])
      }
      if ch == '=' {
        buf.write_string("=3D")
      } else {
        buf.write_string("=2C")
      }
      start = i + 1
    }
  }
  if start < len {
    buf.write_stringview(user[start:len])
  }
  buf.to_string()
}

///|
/// Generate a cryptographically random SCRAM client nonce (18 random bytes ->
/// 24-char Base64 string) using WebCrypto `crypto.getRandomValues`.
fn scram_generate_nonce() -> String raise @cf_sys.CfError {
  let raw = @cf_sys.js_from_bytes(Bytes::make(18, b'\x00'))
  let filled = @cf_sys.crypto().get_random_values(raw)
  base64_encode(@cf_sys.js_as_bytes(filled))
}

///|
fn scram_client_first(user : String, nonce : String) -> (String, String) {
  let bare = "n=" + sasl_escape_username(user) + ",r=" + nonce
  (bare, "n,," + bare)
}

///|
priv struct ScramServerFirst {
  nonce : String
  salt : Bytes
  iterations : Int32
}

///|
fn parse_scram_server_first(
  msg : String,
  client_nonce : String,
) -> ScramServerFirst raise @cf_sys.CfError {
  let mut server_nonce : String? = None
  let mut salt_b64 : String? = None
  let mut iterations : Int32? = None
  for part in msg.split(",") {
    let s = part.to_owned()
    if s.length() >= 2 && s[1] == '=' {
      let key = s[0]
      let val = s[2:s.length()].to_owned()
      match key {
        'r' => server_nonce = Some(val)
        's' => salt_b64 = Some(val)
        'i' => iterations = @cf_sys.parse_int(val)
        'm' =>
          raise @cf_sys.CfError::from_message(
            "Unsupported mandatory SCRAM extension: \{val}",
          )
        _ => ()
      }
    }
  }
  let nonce = match server_nonce {
    Some(n) => n
    None =>
      raise @cf_sys.CfError::from_message(
        "SCRAM server-first-message missing nonce (r=)",
      )
  }
  if !nonce.has_prefix(client_nonce) || nonce.length() <= client_nonce.length() {
    raise @cf_sys.CfError::from_message(
      "SCRAM server nonce does not extend client nonce",
    )
  }
  let salt = match salt_b64 {
    Some(s) => decode_base64(s)
    None =>
      raise @cf_sys.CfError::from_message(
        "SCRAM server-first-message missing salt (s=)",
      )
  }
  let iters = match iterations {
    Some(n) if n >= 1 => n
    _ =>
      raise @cf_sys.CfError::from_message(
        "SCRAM server-first-message has invalid iteration count",
      )
  }
  { nonce, salt, iterations: iters, }
}

///|
async fn subtle_hmac_sha256(
  subtle : @cf_sys.SubtleCrypto,
  key_bytes : Bytes,
  data : Bytes,
) -> Bytes raise @cf_sys.CfError {
  let algo = @cf_sys.js_object_new()
  @cf_sys.js_object_set(algo, "name", @cf_sys.js_from_string("HMAC"))
  @cf_sys.js_object_set(algo, "hash", @cf_sys.js_from_string("SHA-256"))
  let key = subtle.import_key(
    "raw",
    @cf_sys.js_from_bytes(key_bytes),
    algo,
    false,
    ["sign"],
  )
  subtle.sign("HMAC", key, @cf_sys.js_from_bytes(data))
}

///|
async fn subtle_sha256(
  subtle : @cf_sys.SubtleCrypto,
  data : Bytes,
) -> Bytes raise @cf_sys.CfError {
  subtle.digest("SHA-256", @cf_sys.js_from_bytes(data))
}

///|
async fn subtle_pbkdf2_sha256(
  subtle : @cf_sys.SubtleCrypto,
  password : Bytes,
  salt : Bytes,
  iterations : Int32,
) -> Bytes raise @cf_sys.CfError {
  let key = subtle.import_key(
    "raw",
    @cf_sys.js_from_bytes(password),
    "PBKDF2",
    false,
    ["deriveBits"],
  )
  let algo = @cf_sys.js_object_new()
  @cf_sys.js_object_set(algo, "name", @cf_sys.js_from_string("PBKDF2"))
  @cf_sys.js_object_set(algo, "salt", @cf_sys.js_from_bytes(salt))
  @cf_sys.js_object_set(algo, "iterations", @cf_sys.js_from_int(iterations))
  @cf_sys.js_object_set(algo, "hash", @cf_sys.js_from_string("SHA-256"))
  subtle.derive_bits(algo, key, length=256)
}

///|
/// Compute the SCRAM-SHA-256 `client-final-message` and the expected
/// `ServerSignature` bytes via WebCrypto `crypto.subtle`.
async fn scram_compute_client_final(
  password~ : String,
  client_first_bare~ : String,
  server_first_raw~ : String,
  server_first~ : ScramServerFirst,
) -> (String, Bytes) raise @cf_sys.CfError {
  let subtle = @cf_sys.crypto().subtle()
  let salted_password = subtle_pbkdf2_sha256(
    subtle,
    @cf_sys.encode_utf8(password),
    server_first.salt,
    server_first.iterations,
  )
  let client_key = subtle_hmac_sha256(
    subtle,
    salted_password,
    @cf_sys.encode_utf8("Client Key"),
  )
  let stored_key = subtle_sha256(subtle, client_key)
  let client_final_without_proof = "c=biws,r=" + server_first.nonce
  let auth_message = client_first_bare +
    "," +
    server_first_raw +
    "," +
    client_final_without_proof
  let auth_bytes = @cf_sys.encode_utf8(auth_message)
  let client_sig = subtle_hmac_sha256(subtle, stored_key, auth_bytes)
  let client_proof = xor_bytes(client_key, client_sig)
  let client_final_msg = client_final_without_proof +
    ",p=" +
    base64_encode(client_proof)
  let server_key = subtle_hmac_sha256(
    subtle,
    salted_password,
    @cf_sys.encode_utf8("Server Key"),
  )
  let expected_server_sig = subtle_hmac_sha256(subtle, server_key, auth_bytes)
  (client_final_msg, expected_server_sig)
}

///|
/// Verify the SCRAM-SHA-256 `server-final-message` (`v=<base64>`) against the
/// expected server signature in constant time.
fn verify_scram_server_final(
  server_final_msg : String,
  expected_server_sig : Bytes,
) -> Unit raise @cf_sys.CfError {
  let mut verifier_b64 : String? = None
  for part in server_final_msg.split(",") {
    let s = part.to_owned()
    if s.length() >= 2 && s[1] == '=' {
      match s[0] {
        'e' => {
          let err_val = s[2:s.length()].to_owned()
          raise @cf_sys.CfError::from_message(
            "SCRAM-SHA-256 server error: \{err_val}",
          )
        }
        'v' => verifier_b64 = Some(s[2:s.length()].to_owned())
        _ => ()
      }
    }
  }
  let v_b64 = match verifier_b64 {
    Some(v) => v
    None =>
      raise @cf_sys.CfError::from_message(
        "SCRAM-SHA-256 server-final-message missing verifier (v=)",
      )
  }
  let received_sig = decode_base64(v_b64)
  if !constant_time_eq(received_sig, expected_server_sig) {
    raise @cf_sys.CfError::from_message(
      "SCRAM-SHA-256 server signature verification failed",
    )
  }
}
