///|
/// Encode the 8-byte PostgreSQL v3 `SSLRequest` message (`00 00 00 08 04 d2 16 2f`).
fn encode_ssl_request() -> Bytes {
  b"\x00\x00\x00\x08\x04\xd2\x16\x2f"
}

///|
/// Encode a PostgreSQL v3 `StartupMessage` (protocol 3.0).
fn encode_startup_message(
  user~ : String,
  database~ : String,
  application_name~ : String,
) -> Bytes {
  let body = ByteWriter::new(capacity=96)
  body.write_i32_be(196608) // 3.0 = (3 << 16) | 0
  body.write_cstr("user")
  body.write_cstr(user)
  body.write_cstr("database")
  body.write_cstr(database)
  body.write_cstr("client_encoding")
  body.write_cstr("UTF8")
  if application_name.length() > 0 {
    body.write_cstr("application_name")
    body.write_cstr(application_name)
  }
  body.write_byte(b'\x00')
  let out = ByteWriter::new(capacity=body.len() + 4)
  out.write_i32_be(body.len() + 4)
  for b in body.buf {
    out.write_byte(b)
  }
  out.to_bytes()
}

///|
/// Encode a `PasswordMessage` ('p') used by Cleartext and MD5 authentication.
fn encode_password_message(password : String) -> Bytes {
  let body = ByteWriter::new(capacity=password.length() + 1)
  body.write_cstr(password)
  let out = ByteWriter::new(capacity=body.len() + 5)
  out.write_framed(b'p', body)
  out.to_bytes()
}

///|
/// Encode a `SASLInitialResponse` ('p') message.
fn encode_sasl_initial_response(
  mechanism : String,
  initial_data : Bytes,
) -> Bytes {
  let body = ByteWriter::new(
    capacity=mechanism.length() + 5 + initial_data.length(),
  )
  body.write_cstr(mechanism)
  body.write_i32_be(initial_data.length())
  body.write_bytes(initial_data)
  let out = ByteWriter::new(capacity=body.len() + 5)
  out.write_framed(b'p', body)
  out.to_bytes()
}

///|
/// Encode a `SASLResponse` ('p') message.
fn encode_sasl_response(data : Bytes) -> Bytes {
  let body = ByteWriter::new(capacity=data.length())
  body.write_bytes(data)
  let out = ByteWriter::new(capacity=body.len() + 5)
  out.write_framed(b'p', body)
  out.to_bytes()
}

///|
/// Encode a single-round-trip Extended Query Protocol pipeline using the
/// unnamed prepared statement `""` and unnamed portal `""` (stateless and safe
/// with Hyperdrive / PgBouncer transaction pooling):
/// `Parse` ('P') + `Bind` ('B') + `Describe` ('D' portal) + `Execute` ('E') +
/// `Sync` ('S').
fn encode_extended_query_pipeline(
  sql : String,
  params : Array[@cf_sys.SqlValue],
) -> Bytes {
  let out = ByteWriter::new(capacity=sql.length() + 64)

  // 1. Parse ('P'): unnamed statement "", query sql, 0 explicit param OIDs
  let parse_body = ByteWriter::new(capacity=sql.length() + 4)
  parse_body.write_byte(b'\x00') // statement name = ""
  parse_body.write_cstr(sql)
  parse_body.write_i16_be(0) // let PostgreSQL infer parameter OIDs
  out.write_framed(b'P', parse_body)

  // 2. Bind ('B'): unnamed portal "", unnamed statement "", text format
  let bind_body = ByteWriter::new(capacity=params.length() * 16 + 10)
  bind_body.write_byte(b'\x00') // portal = ""
  bind_body.write_byte(b'\x00') // statement = ""
  bind_body.write_i16_be(0) // all parameters in text format (0)
  bind_body.write_i16_be(params.length())
  for p in params {
    match encode_sql_value(p) {
      None => bind_body.write_i32_be(-1)
      Some(bytes) => {
        bind_body.write_i32_be(bytes.length())
        bind_body.write_bytes(bytes)
      }
    }
  }
  bind_body.write_i16_be(0) // all result columns in text format (0)
  out.write_framed(b'B', bind_body)

  // 3. Describe ('D'): portal ""
  let desc_body = ByteWriter::new(capacity=2)
  desc_body.write_byte(b'P')
  desc_body.write_byte(b'\x00')
  out.write_framed(b'D', desc_body)

  // 4. Execute ('E'): portal "", max_rows = 0 (unlimited)
  let exec_body = ByteWriter::new(capacity=5)
  exec_body.write_byte(b'\x00')
  exec_body.write_i32_be(0)
  out.write_framed(b'E', exec_body)

  // 5. Sync ('S')
  out.write_byte(b'S')
  out.write_i32_be(4)

  out.to_bytes()
}

///|
/// Encode a `Terminate` ('X') message.
fn encode_terminate() -> Bytes {
  b"X\x00\x00\x00\x04"
}

///|
priv enum AuthRequest {
  Ok
  CleartextPassword
  Md5Password(Bytes)
  Sasl(Array[String])
  SaslContinue(String)
  SaslFinal(String)
  Unsupported(Int32)
}

///|
fn decode_auth_message(payload : Bytes) -> AuthRequest raise @cf_sys.CfError {
  let r = PayloadReader::new(payload)
  let code = r.read_i32_be()
  match code {
    0 => AuthRequest::Ok
    3 => AuthRequest::CleartextPassword
    5 => AuthRequest::Md5Password(r.read_bytes(4))
    10 => {
      let mechs : Array[String] = []
      while r.remaining() > 0 {
        let name = r.read_cstr()
        if name.length() == 0 {
          break
        }
        mechs.push(name)
      }
      AuthRequest::Sasl(mechs)
    }
    11 => AuthRequest::SaslContinue(@cf_sys.decode_utf8_lossy(r.read_rest()))
    12 => AuthRequest::SaslFinal(@cf_sys.decode_utf8_lossy(r.read_rest()))
    other => AuthRequest::Unsupported(other)
  }
}

///|
fn decode_row_description(
  payload : Bytes,
) -> Array[PgColumn] raise @cf_sys.CfError {
  let r = PayloadReader::new(payload)
  let count = r.read_i16_be()
  if count < 0 {
    raise @cf_sys.CfError::from_message(
      "Invalid negative column count in RowDescription: \{count}",
    )
  }
  let cols : Array[PgColumn] = Array(capacity=count)
  for _i = 0; _i < count; _i = _i + 1 {
    let name = r.read_cstr()
    let table_oid = r.read_i32_be()
    let column_attr = r.read_i16_be()
    let type_oid = r.read_i32_be()
    let type_size = r.read_i16_be()
    let type_modifier = r.read_i32_be()
    let format_code = r.read_i16_be()
    cols.push({
      name,
      table_oid,
      column_attr,
      type_oid,
      type_size,
      type_modifier,
      format_code,
    })
  }
  cols
}

///|
fn decode_data_row(
  payload : Bytes,
  columns : Array[PgColumn],
) -> Array[@json.Json] raise @cf_sys.CfError {
  let r = PayloadReader::new(payload)
  let count = r.read_i16_be()
  if count < 0 {
    raise @cf_sys.CfError::from_message(
      "Invalid negative column count in DataRow: \{count}",
    )
  }
  let row : Array[@json.Json] = Array(capacity=count)
  for i = 0; i < count; i = i + 1 {
    let cell_len = r.read_i32_be()
    if cell_len == -1 {
      row.push(Json::null())
    } else {
      let raw = r.read_bytes(cell_len)
      let oid = if i < columns.length() { columns[i].type_oid } else { 25 }
      row.push(decode_pg_value(oid, raw))
    }
  }
  row
}

///|
fn decode_error_response(payload : Bytes) -> PgError {
  let r = PayloadReader::new(payload)
  let mut severity = "ERROR"
  let mut has_non_localized_severity = false
  let mut code = ""
  let mut message = "PostgreSQL error"
  let mut detail : String? = None
  let mut hint : String? = None
  let mut constraint : String? = None
  let mut schema : String? = None
  let mut table : String? = None
  let mut column : String? = None
  let mut datatype : String? = None
  while r.remaining() > 0 {
    let field = r.read_byte() catch { _ => break }
    if field == b'\x00' {
      break
    }
    let val = r.read_cstr() catch { _ => break }
    match field {
      b'V' => {
        severity = val
        has_non_localized_severity = true
      }
      b'S' => if !has_non_localized_severity { severity = val }
      b'C' => code = val
      b'M' => message = val
      b'D' => detail = Some(val)
      b'H' => hint = Some(val)
      b'n' => constraint = Some(val)
      b's' => schema = Some(val)
      b't' => table = Some(val)
      b'c' => column = Some(val)
      b'd' => datatype = Some(val)
      _ => ()
    }
  }
  PgError(
    message~,
    code~,
    severity~,
    detail~,
    hint~,
    constraint~,
    schema~,
    table~,
    column~,
    datatype~,
  )
}

///|
fn decode_parameter_status(
  payload : Bytes,
) -> (String, String) raise @cf_sys.CfError {
  let r = PayloadReader::new(payload)
  let name = r.read_cstr()
  let value = r.read_cstr()
  (name, value)
}

///|
fn decode_backend_key_data(
  payload : Bytes,
) -> (Int32, Int32) raise @cf_sys.CfError {
  let r = PayloadReader::new(payload)
  let pid = r.read_i32_be()
  let secret = r.read_i32_be()
  (pid, secret)
}

///|
fn decode_command_complete(payload : Bytes) -> String raise @cf_sys.CfError {
  let r = PayloadReader::new(payload)
  r.read_cstr()
}

///|
fn decode_ready_for_query(payload : Bytes) -> Byte raise @cf_sys.CfError {
  let r = PayloadReader::new(payload)
  r.read_byte()
}
