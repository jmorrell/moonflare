///|
#derive(ToJson, FromJson, Eq, Debug)
struct TestUserRow {
  id : Int32
  big_id : Int64
  name : String
  active : Bool
  bio : String?
  score : Double
  exact_price : String
  meta : @json.Json
}

///|
#derive(ToJson, FromJson, Eq, Debug)
struct TestCountRow {
  total : Int32
  max_snowflake : Int64
  amount : Double
}

///|
test "SQL placeholder rewriter skips quotes, escapes, identifiers, comments, and dollar-quotes" {
  let sql =
    #|SELECT 'what''s up?', E'it\'s ok? \\', "col?name", "q""?id",
    #|       $$dollar ? quote$$, $fn$nested $$ ? $$ body$fn$, $1
    #|FROM items -- line comment ? ignored
    #|/* block ? /* nested ? */ comment ? */
    #|WHERE a = ? AND b = ? AND c = ?
  let (out, count) = rewrite_sql_placeholders(sql)
  assert_eq(count, 3)
  let expected =
    #|SELECT 'what''s up?', E'it\'s ok? \\', "col?name", "q""?id",
    #|       $$dollar ? quote$$, $fn$nested $$ ? $$ body$fn$, $1
    #|FROM items -- line comment ? ignored
    #|/* block ? /* nested ? */ comment ? */
    #|WHERE a = $1 AND b = $2 AND c = $3
  assert_eq(out, expected)
}

///|
test "SQL placeholder rewriter handles SqlQuery <+ with write_in (non-empty and empty) and emoji" {
  let ids : Array[Int32] = [10, 20, 30]
  let empty_tags : Array[String] = []
  let q = @workers.SqlQuery::new()
  q <+
    $|SELECT id, '🔥?' AS badge
    $|FROM users
    $|WHERE org = \{"acme"}
    $|  AND id IN (\{q => q.write_in(ids)})
    $|  AND tag NOT IN (\{q => q.write_in(empty_tags)})
    $|  AND active = \{true}
  q.validate()
  let (pg_sql, count) = rewrite_sql_placeholders(q.sql())
  assert_eq(count, 5)
  let expected =
    #|SELECT id, '🔥?' AS badge
    #|FROM users
    #|WHERE org = $1
    #|  AND id IN ($2, $3, $4)
    #|  AND tag <> ALL('{}')
    #|  AND active = $5
  assert_eq(pg_sql, expected)
  assert_eq(q.params().length(), 5)
}

///|
test "SQL placeholder rewriter converts empty IN/NOT IN to polymorphic PostgreSQL empty-array checks" {
  let (s1, c1) = rewrite_sql_placeholders(
    "SELECT * FROM t WHERE id IN (SELECT NULL WHERE 0) AND active = ?",
  )
  assert_eq(s1, "SELECT * FROM t WHERE id = ANY('{}') AND active = $1")
  assert_eq(c1, 1)

  let (s2, c2) = rewrite_sql_placeholders(
    "SELECT * FROM t WHERE id not  in ( SELECT NULL WHERE 0 ) AND name in (SELECT NULL WHERE 0)",
  )
  assert_eq(s2, "SELECT * FROM t WHERE id <> ALL('{}') AND name = ANY('{}')")
  assert_eq(c2, 0)

  // Standalone subquery outside IN / NOT IN still falls back to FALSE.
  let (s3, _) = rewrite_sql_placeholders(
    "SELECT * FROM t JOIN (SELECT NULL WHERE 0) s ON TRUE",
  )
  assert_eq(s3, "SELECT * FROM t JOIN (SELECT NULL WHERE FALSE) s ON TRUE")

  // Quoted literals are never rewritten.
  let (s4, _) = rewrite_sql_placeholders(
    "SELECT 'IN (SELECT NULL WHERE 0)' AS literal",
  )
  assert_eq(s4, "SELECT 'IN (SELECT NULL WHERE 0)' AS literal")
}

///|
test "normalize_raw_sql preserves Postgres $1 with JSONB ? operator and rewrites SQLite-style ?" {
  assert_eq(
    normalize_raw_sql("SELECT data ? 'key' FROM docs WHERE id = $1", [
      @workers.SqlValue::from_int(7),
    ]),
    "SELECT data ? 'key' FROM docs WHERE id = $1",
  )
  assert_eq(
    normalize_raw_sql("SELECT data ? 'key' FROM docs", []),
    "SELECT data ? 'key' FROM docs",
  )
  assert_eq(
    normalize_raw_sql("SELECT * FROM users WHERE org = ? AND id = ?", [
      @workers.SqlValue::Text("acme"),
      @workers.SqlValue::from_int(9),
    ]),
    "SELECT * FROM users WHERE org = $1 AND id = $2",
  )
}

///|
test "extract_sql_operation handles comments, whitespace, CTEs, and empty strings" {
  assert_eq(extract_sql_operation("select * from t"), "SELECT")
  assert_eq(
    extract_sql_operation(
      "  -- lead\n  /* nested /* c */ */ insert into t values ($1)",
    ),
    "INSERT",
  )
  assert_eq(
    extract_sql_operation("WITH recent AS (SELECT 1) SELECT * FROM recent"),
    "WITH",
  )
  assert_eq(extract_sql_operation("UPDATE users SET a = $1"), "UPDATE")
  assert_eq(extract_sql_operation("DELETE FROM users"), "DELETE")
  assert_eq(extract_sql_operation("BEGIN"), "BEGIN")
  assert_eq(extract_sql_operation("   -- only comment"), "QUERY")
}

///|
test "extract_sql_collection extracts primary table across DML/DDL, quotes, schemas, comments, and ONLY" {
  // SELECT
  assert_eq(
    extract_sql_collection("SELECT * FROM bookmarks"),
    Some("bookmarks"),
  )
  assert_eq(
    extract_sql_collection(
      "  -- lead\n  /* nested /* c */ */ select id, 'from fake' from public.bookmarks where id = $1",
    ),
    Some("public.bookmarks"),
  )
  assert_eq(
    extract_sql_collection("SELECT * FROM \"bookmarks\" WHERE id = $1"),
    Some("bookmarks"),
  )
  assert_eq(
    extract_sql_collection("SELECT * FROM \"public\".\"my\"\"tbl\", other"),
    Some("public.my\"tbl"),
  )
  assert_eq(
    extract_sql_collection("SELECT * FROM ONLY public.items;"),
    Some("public.items"),
  )
  assert_eq(
    extract_sql_collection("SELECT (SELECT count(*) FROM inner_t) FROM outer_t"),
    Some("outer_t"),
  )
  assert_eq(
    extract_sql_collection("SELECT a AS from FROM real_tbl"),
    Some("real_tbl"),
  )
  assert_eq(
    extract_sql_collection("SELECT * FROM only_table"),
    Some("only_table"),
  )
  // INSERT
  assert_eq(
    extract_sql_collection("INSERT INTO jobs(id, payload) VALUES ($1, $2)"),
    Some("jobs"),
  )
  assert_eq(
    extract_sql_collection(
      "/* c */ insert into \"public\".\"jobs\" values ($1)",
    ),
    Some("public.jobs"),
  )
  // UPDATE
  assert_eq(
    extract_sql_collection("UPDATE users SET active = true WHERE id = $1"),
    Some("users"),
  )
  assert_eq(
    extract_sql_collection("UPDATE ONLY \"public\".sessions SET seen = now()"),
    Some("public.sessions"),
  )
  // DELETE
  assert_eq(
    extract_sql_collection("DELETE FROM sessions WHERE id = $1"),
    Some("sessions"),
  )
  assert_eq(
    extract_sql_collection("DELETE FROM ONLY \"audit\".\"events\""),
    Some("audit.events"),
  )
  // TRUNCATE
  assert_eq(extract_sql_collection("TRUNCATE logs"), Some("logs"))
  assert_eq(
    extract_sql_collection("TRUNCATE TABLE public.logs"),
    Some("public.logs"),
  )
  assert_eq(
    extract_sql_collection("TRUNCATE TABLE ONLY \"public\".\"logs\";"),
    Some("public.logs"),
  )
  // Non-extractable cases -> None
  assert_eq(extract_sql_collection("SELECT 1"), None)
  assert_eq(extract_sql_collection("SELECT * FROM (SELECT 1) sub"), None)
  assert_eq(extract_sql_collection("SELECT * FROM ONLY (SELECT 1) sub"), None)
  assert_eq(extract_sql_collection("BEGIN"), None)
  assert_eq(extract_sql_collection("COMMIT"), None)
  assert_eq(
    extract_sql_collection("WITH recent AS (SELECT 1) SELECT * FROM recent"),
    None,
  )
  assert_eq(extract_sql_collection("   -- comment only"), None)
  assert_eq(extract_sql_collection("SELECT * FROM )"), None)
}

///|
test "build_query_summary and build_span_name follow stable OTel DB semconv" {
  assert_eq(
    build_query_summary("SELECT", Some("bookmarks")),
    Some("SELECT bookmarks"),
  )
  assert_eq(build_query_summary("BEGIN", None), Some("BEGIN"))
  assert_eq(build_query_summary("COMMIT", None), Some("COMMIT"))
  assert_eq(build_query_summary("QUERY", Some("bookmarks")), None)
  assert_eq(build_query_summary("QUERY", None), None)
  assert_eq(build_query_summary("", None), None)

  assert_eq(
    build_span_name(Some("SELECT bookmarks"), "SELECT", "appdb"),
    "SELECT bookmarks",
  )
  assert_eq(build_span_name(None, "TRANSACTION", "appdb"), "TRANSACTION appdb")
  assert_eq(build_span_name(None, "TRANSACTION", ""), "TRANSACTION")
  assert_eq(build_span_name(None, "", "appdb"), "postgresql")
}

///|
test "truncate_sql caps long strings without splitting UTF-16 surrogate pairs" {
  let s = "abc🔥def" // 'a'(0) 'b'(1) 'c'(2) high(3) low(4) 'd'(5) 'e'(6) 'f'(7)
  assert_eq(truncate_sql(s, 4), "abc")
  assert_eq(truncate_sql(s, 5), "abc🔥")
  assert_eq(truncate_sql(s, 100), s)
}

///|
test "MD5 matches RFC 1321 test vectors and PostgreSQL md5 password hashing" {
  assert_eq(bytes_to_hex_lower(md5(b"")), "d41d8cd98f00b204e9800998ecf8427e")
  assert_eq(bytes_to_hex_lower(md5(b"a")), "0cc175b9c0f1b6a831c399e269772661")
  assert_eq(bytes_to_hex_lower(md5(b"abc")), "900150983cd24fb0d6963f7d28e17f72")
  assert_eq(
    bytes_to_hex_lower(md5(b"message digest")),
    "f96b697d7cb7938d525a2f31aaf161d0",
  )
  assert_eq(
    bytes_to_hex_lower(md5(b"abcdefghijklmnopqrstuvwxyz")),
    "c3fcd3d76192e4007dfb496cca67e13b",
  )
  // PostgreSQL MD5: "md5" + md5(md5(password + user) + salt)
  let salt = b"\x01\x02\x03\x04"
  let expected_inner = bytes_to_hex_lower(md5(b"secretpostgres"))
  let combined = ByteWriter::new()
  combined.write_bytes(@cf_sys.encode_utf8(expected_inner))
  combined.write_bytes(salt)
  let expected = "md5" + bytes_to_hex_lower(md5(combined.to_bytes()))
  assert_eq(
    pg_md5_password(user="postgres", password="secret", salt~),
    expected,
  )
}

///|
test "Base64 encode and decode round-trips binary payloads and rejects invalid input" {
  assert_eq(base64_encode(b""), "")
  assert_eq(base64_encode(b"f"), "Zg==")
  assert_eq(base64_encode(b"fo"), "Zm8=")
  assert_eq(base64_encode(b"foo"), "Zm9v")
  assert_eq(base64_encode(b"foobar"), "Zm9vYmFy")
  assert_eq(decode_base64(""), b"")
  assert_eq(decode_base64("Zg=="), b"f")
  assert_eq(decode_base64("Zm8="), b"fo")
  assert_eq(decode_base64("Zm9vYmFy"), b"foobar")
  assert_eq(decode_base64("3q2+7w=="), b"\xde\xad\xbe\xef")
  let bad = try {
    let _ = decode_base64("abc")
    false
  } catch {
    _ => true
  }
  assert_eq(bad, true)
}

///|
async test "SCRAM-SHA-256 matches official RFC 7677 Section 3 test vector" {
  let client_nonce = "rOprNGfwEbeRWgbNEkqO"
  let (bare, client_first) = scram_client_first("user", client_nonce)
  assert_eq(bare, "n=user,r=rOprNGfwEbeRWgbNEkqO")
  assert_eq(client_first, "n,,n=user,r=rOprNGfwEbeRWgbNEkqO")

  let server_first_raw = "r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096"
  let parsed = parse_scram_server_first(server_first_raw, client_nonce)
  assert_eq(parsed.iterations, 4096)
  assert_eq(parsed.salt.length(), 16)

  let (client_final, expected_server_sig) = scram_compute_client_final(
    password="pencil",
    client_first_bare=bare,
    server_first_raw~,
    server_first=parsed,
  )
  assert_eq(
    client_final, "c=biws,r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,p=dHzbZapWIk4jUhN+Ute9ytag9zjfMHgsqmmiz7AndVQ=",
  )

  // Valid server-final-message from RFC 7677
  verify_scram_server_final(
    "v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4=", expected_server_sig,
  )

  // Tampered server signature MUST fail
  let tampered_rejected = try {
    verify_scram_server_final(
      "v=7rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4=", expected_server_sig,
    )
    false
  } catch {
    _ => true
  }
  assert_eq(tampered_rejected, true)

  // Server nonce that does not start with client nonce MUST fail
  let bad_nonce_rejected = try {
    let _ = parse_scram_server_first(
      "r=wrongnonce,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096", client_nonce,
    )
    false
  } catch {
    _ => true
  }
  assert_eq(bad_nonce_rejected, true)
}

///|
test "Wire encoders build valid SSLRequest, StartupMessage, and Extended Query pipeline" {
  assert_eq(encode_ssl_request(), b"\x00\x00\x00\x08\x04\xd2\x16\x2f")
  assert_eq(encode_terminate(), b"X\x00\x00\x00\x04")

  let startup = encode_startup_message(
    user="alice",
    database="app",
    application_name="moonflare",
  )
  let r = PayloadReader::new(startup)
  assert_eq(r.read_i32_be(), startup.length())
  assert_eq(r.read_i32_be(), 196608)
  assert_eq(r.read_cstr(), "user")
  assert_eq(r.read_cstr(), "alice")
  assert_eq(r.read_cstr(), "database")
  assert_eq(r.read_cstr(), "app")
  assert_eq(r.read_cstr(), "client_encoding")
  assert_eq(r.read_cstr(), "UTF8")
  assert_eq(r.read_cstr(), "application_name")
  assert_eq(r.read_cstr(), "moonflare")
  assert_eq(r.read_byte(), b'\x00')

  // Extended query pipeline: Parse + Bind + Describe + Execute + Sync
  let wire = encode_extended_query_pipeline(
    "INSERT INTO t VALUES ($1, $2, $3, $4, $5)",
    [
      @workers.SqlValue::Null,
      @workers.SqlValue::Int(42L),
      @workers.SqlValue::Real(3.5),
      @workers.SqlValue::Text("hi"),
      @workers.SqlValue::Blob(b"\xde\xad"),
    ],
  )
  let pr = PayloadReader::new(wire)
  // Parse
  assert_eq(pr.read_byte(), b'P')
  let p_len = pr.read_i32_be()
  let p_body = PayloadReader::new(pr.read_bytes(p_len - 4))
  assert_eq(p_body.read_cstr(), "")
  assert_eq(p_body.read_cstr(), "INSERT INTO t VALUES ($1, $2, $3, $4, $5)")
  assert_eq(p_body.read_i16_be(), 0)
  // Bind
  assert_eq(pr.read_byte(), b'B')
  let b_len = pr.read_i32_be()
  let b_body = PayloadReader::new(pr.read_bytes(b_len - 4))
  assert_eq(b_body.read_cstr(), "")
  assert_eq(b_body.read_cstr(), "")
  assert_eq(b_body.read_i16_be(), 0) // param format codes
  assert_eq(b_body.read_i16_be(), 5) // 5 params
  assert_eq(b_body.read_i32_be(), -1) // NULL
  assert_eq(b_body.read_bytes(b_body.read_i32_be()), b"42")
  assert_eq(b_body.read_bytes(b_body.read_i32_be()), b"3.5")
  assert_eq(b_body.read_bytes(b_body.read_i32_be()), b"hi")
  assert_eq(b_body.read_bytes(b_body.read_i32_be()), b"\\xdead")
  assert_eq(b_body.read_i16_be(), 0) // result format codes
  // Describe
  assert_eq(pr.read_byte(), b'D')
  let d_len = pr.read_i32_be()
  let d_body = PayloadReader::new(pr.read_bytes(d_len - 4))
  assert_eq(d_body.read_byte(), b'P')
  assert_eq(d_body.read_cstr(), "")
  // Execute
  assert_eq(pr.read_byte(), b'E')
  let e_len = pr.read_i32_be()
  let e_body = PayloadReader::new(pr.read_bytes(e_len - 4))
  assert_eq(e_body.read_cstr(), "")
  assert_eq(e_body.read_i32_be(), 0)
  // Sync
  assert_eq(pr.read_byte(), b'S')
  assert_eq(pr.read_i32_be(), 4)
  assert_eq(pr.remaining(), 0)
}

///|
fn build_framed_msg(tag : Byte, payload : Bytes) -> Bytes {
  let w = ByteWriter::new(capacity=payload.length() + 5)
  w.write_byte(tag)
  w.write_i32_be(payload.length() + 4)
  w.write_bytes(payload)
  w.to_bytes()
}

///|
fn build_row_desc_payload(cols : Array[(String, Int32)]) -> Bytes {
  let w = ByteWriter::new()
  w.write_i16_be(cols.length())
  for col in cols {
    w.write_cstr(col.0)
    w.write_i32_be(0) // table_oid
    w.write_i16_be(0) // column_attr
    w.write_i32_be(col.1) // type_oid
    w.write_i16_be(-1) // type_size
    w.write_i32_be(-1) // type_modifier
    w.write_i16_be(0) // text format
  }
  w.to_bytes()
}

///|
fn build_data_row_payload(cells : Array[String?]) -> Bytes {
  let w = ByteWriter::new()
  w.write_i16_be(cells.length())
  for cell in cells {
    match cell {
      None => w.write_i32_be(-1)
      Some(s) => {
        let bs = @cf_sys.encode_utf8(s)
        w.write_i32_be(bs.length())
        w.write_bytes(bs)
      }
    }
  }
  w.to_bytes()
}

///|
fn build_error_payload(
  severity~ : String,
  code~ : String,
  message~ : String,
  detail? : String,
  hint? : String,
  constraint? : String,
  schema? : String,
  table? : String,
  column? : String,
  datatype? : String,
) -> Bytes {
  let w = ByteWriter::new()
  w.write_byte(b'V')
  w.write_cstr(severity)
  w.write_byte(b'S')
  w.write_cstr("LOCALIZED")
  w.write_byte(b'C')
  w.write_cstr(code)
  w.write_byte(b'M')
  w.write_cstr(message)
  match detail {
    Some(d) => {
      w.write_byte(b'D')
      w.write_cstr(d)
    }
    None => ()
  }
  match hint {
    Some(h) => {
      w.write_byte(b'H')
      w.write_cstr(h)
    }
    None => ()
  }
  match constraint {
    Some(c) => {
      w.write_byte(b'n')
      w.write_cstr(c)
    }
    None => ()
  }
  match schema {
    Some(s) => {
      w.write_byte(b's')
      w.write_cstr(s)
    }
    None => ()
  }
  match table {
    Some(t) => {
      w.write_byte(b't')
      w.write_cstr(t)
    }
    None => ()
  }
  match column {
    Some(c) => {
      w.write_byte(b'c')
      w.write_cstr(c)
    }
    None => ()
  }
  match datatype {
    Some(d) => {
      w.write_byte(b'd')
      w.write_cstr(d)
    }
    None => ()
  }
  w.write_byte(b'\x00')
  w.to_bytes()
}

///|
async test "ByteReader handles 1-byte TCP chunks, empty chunks, coalesced frames, and compaction" {
  let m1 = build_framed_msg(b'1', b"")
  let m2 = build_framed_msg(b'C', b"SELECT 2\x00")
  let m3 = build_framed_msg(b'Z', b"I")
  let big_payload = Bytes::make(6000, b'a')
  let m4 = build_framed_msg(b'D', big_payload)

  // Split m1 + m2 into 1-byte chunks with occasional empty chunks, coalesce m3 + m4
  let chunks : Array[Bytes] = []
  let combined12 = ByteWriter::new()
  combined12.write_bytes(m1)
  combined12.write_bytes(m2)
  let raw12 = combined12.to_bytes()
  for i = 0; i < raw12.length(); i = i + 1 {
    if i % 3 == 0 {
      chunks.push(b"")
    }
    chunks.push(Bytes::make(1, raw12[i]))
  }
  let combined34 = ByteWriter::new()
  combined34.write_bytes(m3)
  combined34.write_bytes(m4)
  chunks.push(combined34.to_bytes())
  // Trigger compaction path by sending another frame right after a large unaligned read
  let m5 = build_framed_msg(b'Z', b"T")
  chunks.push(m5)

  let idx : Ref[Int32] = { val: 0, }
  let reader = ByteReader::new(fn() {
    if idx.val >= chunks.length() {
      None
    } else {
      let c = chunks[idx.val]
      idx.val = idx.val + 1
      Some(c)
    }
  })

  assert_eq(reader.read_message(), (b'1', b""))
  assert_eq(reader.read_message(), (b'C', b"SELECT 2\x00"))
  assert_eq(reader.read_message(), (b'Z', b"I"))
  let (t4, p4) = reader.read_message()
  assert_eq(t4, b'D')
  assert_eq(p4.length(), 6000)
  assert_eq(reader.read_message(), (b'Z', b"T"))
}

///|
test "OID decoding and PgResult::rows_as / first_as decode all Postgres types cleanly" {
  let cols = decode_row_description(
    build_row_desc_payload([
      ("id", OID_INT4),
      ("big_id", OID_INT8),
      ("name", 25),
      ("active", OID_BOOL),
      ("bio", 25),
      ("score", OID_FLOAT8),
      ("exact_price", OID_NUMERIC),
      ("meta", OID_JSONB),
    ]),
  )
  let r1 = decode_data_row(
    build_data_row_payload([
      Some("7"),
      Some("9223372036854775807"),
      Some("alice"),
      Some("t"),
      None,
      Some("98.5"),
      Some("19.9500"),
      Some("{\"role\":\"admin\",\"flags\":[1,2]}"),
    ]),
    cols,
  )
  let r2 = decode_data_row(
    build_data_row_payload([
      Some("8"),
      Some("42"),
      Some("bob"),
      Some("f"),
      Some("hello"),
      Some("12.25"),
      Some("0.50"),
      Some("{\"role\":\"member\"}"),
    ]),
    cols,
  )
  let res : PgResult = {
    columns: cols,
    rows: [r1, r2],
    row_count: 2,
    command_tag: "SELECT 2",
  }
  let users : Array[TestUserRow] = res.rows_as()
  assert_eq(users.length(), 2)
  assert_eq(users[0].id, 7)
  assert_eq(users[0].big_id, 9223372036854775807L)
  assert_eq(users[0].name, "alice")
  assert_eq(users[0].active, true)
  assert_eq(users[0].bio, None)
  assert_eq(users[0].score, 98.5)
  assert_eq(users[0].exact_price, "19.9500")
  assert_eq(users[0].meta, { "role": "admin", "flags": [1, 2] })
  // Second row has small INT8 ("42") decoded into Int64 AND NUMERIC ("0.50") decoded into String
  assert_eq(users[1].big_id, 42L)
  assert_eq(users[1].bio, Some("hello"))
  assert_eq(users[1].exact_price, "0.50")

  let first : TestUserRow? = res.first_as()
  assert_eq(first, Some(users[0]))

  // Verify INT8 decoded as Int (e.g. COUNT(*)) alongside INT8 as Int64 and NUMERIC as Double
  let cols2 = decode_row_description(
    build_row_desc_payload([
      ("total", OID_INT8),
      ("max_snowflake", OID_INT8),
      ("amount", OID_NUMERIC),
    ]),
  )
  let row2 = decode_data_row(
    build_data_row_payload([Some("15"), Some("99"), Some("42.75")]),
    cols2,
  )
  let res2 : PgResult = {
    columns: cols2,
    rows: [row2],
    row_count: 1,
    command_tag: "SELECT 1",
  }
  let decoded2 : TestCountRow? = res2.first_as()
  assert_eq(decoded2, Some({ total: 15, max_snowflake: 99L, amount: 42.75, }))

  // BYTEA decoding: hex format and legacy escape format -> base64 -> decode_base64
  assert_eq(
    decode_pg_value(OID_BYTEA, b"\\xdeadbeef"),
    Json::string("3q2+7w=="),
  )
  assert_eq(decode_base64("3q2+7w=="), b"\xde\xad\xbe\xef")
  assert_eq(decode_bytea("\\\\\\000\\377A"), b"\\\x00\xffA")

  // ErrorResponse prefers non-localized V over localized S and preserves SQLSTATE + diagnostic fields
  let pg_err = decode_error_response(
    build_error_payload(
      severity="ERROR",
      code="23505",
      message="duplicate key value violates unique constraint",
      detail="Key (email)=(a@b.com) already exists.",
      hint="Use ON CONFLICT",
      constraint="users_email_key",
      schema="public",
      table="users",
      column="email",
      datatype="text",
    ),
  )
  assert_eq(pg_err.code(), "23505")
  assert_eq(pg_err.kind(), PgErrorKind::UniqueViolation)
  assert_eq(pg_err.severity(), "ERROR")
  assert_eq(pg_err.detail(), Some("Key (email)=(a@b.com) already exists."))
  assert_eq(pg_err.hint(), Some("Use ON CONFLICT"))
  assert_eq(pg_err.constraint(), Some("users_email_key"))
  assert_eq(pg_err.schema(), Some("public"))
  assert_eq(pg_err.table(), Some("users"))
  assert_eq(pg_err.column(), Some("email"))
  assert_eq(pg_err.datatype(), Some("text"))
}

///|
test "parse_postgres_url parses schemes, credentials, IPv6, sslmode, and application_name" {
  let c1 = parse_postgres_url(
    "postgres://admin:p%40ss%3Aword@db.example.com:6432/mydb?sslmode=disable&application_name=worker-1",
  )
  assert_eq(c1.host, "db.example.com")
  assert_eq(c1.port, 6432)
  assert_eq(c1.user, "admin")
  assert_eq(c1.password, "p@ss:word")
  assert_eq(c1.database, "mydb")
  assert_eq(c1.ssl, SslMode::Off)
  assert_eq(c1.application_name, "worker-1")

  let c2 = parse_postgres_url(
    "postgresql://u@[::1]:5433/app?sslmode=require&sslnegotiation=direct",
  )
  assert_eq(c2.host, "::1")
  assert_eq(c2.port, 5433)
  assert_eq(c2.user, "u")
  assert_eq(c2.password, "")
  assert_eq(c2.database, "app")
  assert_eq(c2.ssl, SslMode::On)

  let c3 = parse_postgres_url("postgres://alice@localhost")
  assert_eq(c3.host, "localhost")
  assert_eq(c3.port, 5432)
  assert_eq(c3.database, "alice")
  assert_eq(c3.ssl, SslMode::StartTls)

  // Invalid scheme error does not leak password
  let err_msg = try {
    let _ = parse_postgres_url("mysql://u:supersecret@host/db")
    ""
  } catch {
    err => err.message()
  }
  assert_eq(err_msg.contains("postgres://"), true)
  assert_eq(err_msg.contains("supersecret"), false)
}

///|
extern "js" fn install_mock_pg_tracing() -> Unit =
  #| () => {
  #|   const spans = [];
  #|   globalThis.__mf_pg_trace_spans = spans;
  #|   globalThis.__mf_cf_workers = {
  #|     tracing: {
  #|       startActiveSpan(name, fn) {
  #|         const rec = { name, attrs: {}, statuses: [], exceptions: [], ended: false };
  #|         spans.push(rec);
  #|         const span = {
  #|           setAttribute(k, v) { rec.attrs[k] = v; return span; },
  #|           setStatus(s) { rec.statuses.push(s); return span; },
  #|           recordException(e) { rec.exceptions.push(e); return span; },
  #|           end() { rec.ended = true; },
  #|         };
  #|         return Promise.resolve(fn(span)).finally(() => { rec.ended = true; });
  #|       },
  #|     },
  #|   };
  #| }

///|
extern "js" fn clear_mock_pg_tracing() -> Unit =
  #| () => {
  #|   delete globalThis.__mf_pg_trace_spans;
  #|   delete globalThis.__mf_cf_workers;
  #| }

///|
extern "js" fn read_mock_pg_trace_spans_json() -> String =
  #| () => JSON.stringify(globalThis.__mf_pg_trace_spans || [])

///|
/// Build an in-memory mock `PgTransport` that scripts server replies per write.
fn make_scripted_transport(
  on_write : (Bytes) -> Array[Bytes],
) -> (PgTransport, Ref[Array[Bytes]], Ref[Bool]) {
  let writes : Ref[Array[Bytes]] = { val: [], }
  let queue : Array[Bytes] = []
  let closed : Ref[Bool] = { val: false, }
  let transport : PgTransport = {
    write: fn(data) {
      writes.val.push(data)
      for reply in on_write(data) {
        queue.push(reply)
      }
    },
    read: fn() {
      if queue.length() == 0 {
        None
      } else {
        Some(queue.remove(0))
      }
    },
    close: fn() { closed.val = true },
  }
  (transport, writes, closed)
}

///|
async test "Client auto-instruments OTel spans with sanitized SQL, row counts, and SQLSTATE on error" {
  install_mock_pg_tracing()
  let step : Ref[Int32] = { val: 0, }
  let (transport, writes, closed) = make_scripted_transport(fn(_data) {
    let s = step.val
    step.val = s + 1
    match s {
      0 => {
        // Startup -> AuthOk + ParamStatus + BackendKey + ReadyForQuery
        let w = ByteWriter::new()
        let auth = ByteWriter::new()
        auth.write_i32_be(0)
        w.write_framed(b'R', auth)
        let ps = ByteWriter::new()
        ps.write_cstr("server_version")
        ps.write_cstr("16.4")
        w.write_framed(b'S', ps)
        let bk = ByteWriter::new()
        bk.write_i32_be(1234)
        bk.write_i32_be(5678)
        w.write_framed(b'K', bk)
        w.write_bytes(build_framed_msg(b'Z', b"I"))
        [w.to_bytes()]
      }
      1 => {
        // Query 1: SELECT returning 1 row
        let w = ByteWriter::new()
        w.write_bytes(build_framed_msg(b'1', b""))
        w.write_bytes(build_framed_msg(b'2', b""))
        w.write_bytes(
          build_framed_msg(
            b'T',
            build_row_desc_payload([("id", OID_INT4), ("name", 25)]),
          ),
        )
        w.write_bytes(
          build_framed_msg(
            b'D',
            build_data_row_payload([Some("1"), Some("alice")]),
          ),
        )
        w.write_bytes(build_framed_msg(b'C', b"SELECT 1\x00"))
        w.write_bytes(build_framed_msg(b'Z', b"I"))
        [w.to_bytes()]
      }
      2 => {
        // Query 2: INSERT failing with SQLSTATE 23505 + ReadyForQuery
        let w = ByteWriter::new()
        w.write_bytes(
          build_framed_msg(
            b'E',
            build_error_payload(
              severity="ERROR",
              code="23505",
              message="duplicate email",
              constraint="users_email_key",
            ),
          ),
        )
        w.write_bytes(build_framed_msg(b'Z', b"I"))
        [w.to_bytes()]
      }
      3 => {
        // Query 3: connection still healthy after 23505 error!
        let w = ByteWriter::new()
        w.write_bytes(build_framed_msg(b'1', b""))
        w.write_bytes(build_framed_msg(b'2', b""))
        w.write_bytes(build_framed_msg(b'n', b""))
        w.write_bytes(build_framed_msg(b'C', b"UPDATE 3\x00"))
        w.write_bytes(build_framed_msg(b'Z', b"I"))
        [w.to_bytes()]
      }
      _ => []
    }
  })

  let client = Client::connect_with_transport(
    transport,
    host="pg.internal",
    port=5432,
    user="app",
    password="",
    database="prod_db",
    application_name="moonflare",
    trace=true,
  )
  assert_eq(client.server_param("server_version"), Some("16.4"))
  assert_eq(client.backend_pid(), 1234)

  // Sensitive parameter MUST NOT appear in db.query.text!
  let secret_val = "TOP_SECRET_VALUE_999"
  let q1 = @workers.SqlQuery::new()
  q1 <+ "SELECT id, name FROM users WHERE secret = \{secret_val}"
  let r1 = client.query(q1)
  assert_eq(r1.row_count, 1)

  let q2 = @workers.SqlQuery::new()
  q2 <+ "INSERT INTO users (email) VALUES (\{"dup@example.com"})"
  let dup_code = try {
    let _ = client.exec(q2)
    ""
  } catch {
    PgError(code~, ..) => code
    _ => "other"
  }
  assert_eq(dup_code, "23505")

  // Connection remains healthy after PgError
  let r3 = client.exec_sql("UPDATE users SET active = true")
  assert_eq(r3.row_count, 3)

  client.close()
  client.close() // idempotent
  assert_eq(client.is_closed(), true)
  assert_eq(closed.val, true)
  assert_eq(writes.val[writes.val.length() - 1], b"X\x00\x00\x00\x04")

  let spans_raw = read_mock_pg_trace_spans_json()
  clear_mock_pg_tracing()

  // Verify raw parameter values NEVER leak into trace spans
  assert_eq(spans_raw.contains(secret_val), false)
  assert_eq(spans_raw.contains("dup@example.com"), false)

  let spans = @json.parse(spans_raw)
  match spans {
    Array(arr) => {
      assert_eq(arr.length(), 3)
      // Span 0: SELECT users
      match arr[0] {
        Object(s0) => {
          assert_eq(s0.get("name"), Some(Json::string("SELECT users")))
          assert_eq(s0.get("ended"), Some(Json::boolean(true)))
          match s0.get("attrs") {
            Some(Object(a)) => {
              assert_eq(a.get("db.system"), None)
              assert_eq(
                a.get("db.system.name"),
                Some(Json::string("postgresql")),
              )
              assert_eq(a.get("db.namespace"), Some(Json::string("prod_db")))
              assert_eq(
                a.get("db.operation.name"),
                Some(Json::string("SELECT")),
              )
              assert_eq(
                a.get("db.collection.name"),
                Some(Json::string("users")),
              )
              assert_eq(
                a.get("db.query.summary"),
                Some(Json::string("SELECT users")),
              )
              assert_eq(
                a.get("db.query.text"),
                Some(
                  Json::string("SELECT id, name FROM users WHERE secret = $1"),
                ),
              )
              assert_eq(
                a.get("server.address"),
                Some(Json::string("pg.internal")),
              )
              assert_eq(a.get("server.port"), Some(Json::number(5432.0)))
              assert_eq(
                a.get("db.response.returned_rows"),
                Some(Json::number(1.0)),
              )
            }
            _ => fail("expected attrs")
          }
        }
        _ => fail("expected span object")
      }
      // Span 1: failed INSERT users with SQLSTATE 23505
      match arr[1] {
        Object(s1) => {
          assert_eq(s1.get("name"), Some(Json::string("INSERT users")))
          match s1.get("attrs") {
            Some(Object(a)) => {
              assert_eq(a.get("db.system"), None)
              assert_eq(
                a.get("db.system.name"),
                Some(Json::string("postgresql")),
              )
              assert_eq(
                a.get("db.collection.name"),
                Some(Json::string("users")),
              )
              assert_eq(
                a.get("db.query.summary"),
                Some(Json::string("INSERT users")),
              )
              assert_eq(
                a.get("db.response.status_code"),
                Some(Json::string("23505")),
              )
              assert_eq(a.get("error.type"), Some(Json::string("23505")))
            }
            _ => fail("expected attrs")
          }
          match s1.get("exceptions") {
            Some(Array(excs)) => assert_eq(excs.length(), 1)
            _ => fail("expected recorded exception")
          }
          match s1.get("statuses") {
            Some(Array(sts)) => assert_eq(sts.length(), 1)
            _ => fail("expected error status")
          }
        }
        _ => fail("expected span object")
      }
      // Span 2: UPDATE users returning row_count 3
      match arr[2] {
        Object(s2) => {
          assert_eq(s2.get("name"), Some(Json::string("UPDATE users")))
          match s2.get("attrs") {
            Some(Object(a)) => {
              assert_eq(a.get("db.system"), None)
              assert_eq(
                a.get("db.system.name"),
                Some(Json::string("postgresql")),
              )
              assert_eq(
                a.get("db.collection.name"),
                Some(Json::string("users")),
              )
              assert_eq(
                a.get("db.query.summary"),
                Some(Json::string("UPDATE users")),
              )
              assert_eq(
                a.get("db.response.returned_rows"),
                Some(Json::number(3.0)),
              )
            }
            _ => fail("expected attrs")
          }
        }
        _ => fail("expected span object")
      }
    }
    _ => fail("expected spans array")
  }

  // Part 2: transaction() records parent "TRANSACTION orders" span + child BEGIN/INSERT orders/COMMIT spans
  clear_mock_pg_tracing()
  install_mock_pg_tracing()
  let tx_handshake_done : Ref[Bool] = { val: false, }
  let tx_status : Ref[Byte] = { val: b'I', }
  let (tx_transport, _, _) = make_scripted_transport(fn(data) {
    if !tx_handshake_done.val {
      tx_handshake_done.val = true
      let w = ByteWriter::new()
      let ok = ByteWriter::new()
      ok.write_i32_be(0)
      w.write_framed(b'R', ok)
      w.write_bytes(build_framed_msg(b'Z', b"I"))
      return [w.to_bytes()]
    }
    let mut cmd_tag = "OK"
    if data.length() > 6 && data[0] == b'P' {
      let r = PayloadReader::new(data)
      let _ = r.read_byte() catch { _ => b'\x00' }
      let _ = r.read_i32_be() catch { _ => 0 }
      let _ = r.read_cstr() catch { _ => "" }
      let sql = r.read_cstr() catch { _ => "" }
      if sql == "BEGIN" {
        cmd_tag = "BEGIN"
        tx_status.val = b'T'
      } else if sql == "COMMIT" {
        cmd_tag = "COMMIT"
        tx_status.val = b'I'
      } else if sql == "ROLLBACK" {
        cmd_tag = "ROLLBACK"
        tx_status.val = b'I'
      }
    }
    let w = ByteWriter::new()
    w.write_bytes(build_framed_msg(b'1', b""))
    w.write_bytes(build_framed_msg(b'2', b""))
    w.write_bytes(build_framed_msg(b'n', b""))
    w.write_bytes(
      build_framed_msg(b'C', @cf_sys.encode_utf8(cmd_tag + "\u0000")),
    )
    w.write_bytes(build_framed_msg(b'Z', Bytes::make(1, tx_status.val)))
    [w.to_bytes()]
  })
  let tx_client = Client::connect_with_transport(
    tx_transport,
    host="db.edge",
    port=5432,
    user="app",
    password="",
    database="orders",
    application_name="moonflare",
    trace=true,
  )
  let _ = tx_client.transaction(async fn(tx) {
    let _ = tx.exec_sql("INSERT INTO orders (id) VALUES ($1)", params=[
      @workers.SqlValue::from_int(1),
    ])
  })
  tx_client.close()

  let tx_spans_raw = read_mock_pg_trace_spans_json()
  clear_mock_pg_tracing()
  match @json.parse(tx_spans_raw) {
    Array(arr) => {
      assert_eq(arr.length(), 4)
      let names = arr.map(fn(s) {
        match s {
          Object(m) =>
            match m.get("name") {
              Some(String(n)) => n
              _ => ""
            }
          _ => ""
        }
      })
      assert_eq(names, [
        "TRANSACTION orders", "BEGIN", "INSERT orders", "COMMIT",
      ])
      match arr[0] {
        Object(s0) =>
          match s0.get("attrs") {
            Some(Object(a)) => {
              assert_eq(a.get("db.system"), None)
              assert_eq(
                a.get("db.system.name"),
                Some(Json::string("postgresql")),
              )
              assert_eq(a.get("db.query.summary"), None)
              assert_eq(a.get("db.collection.name"), None)
              assert_eq(
                a.get("db.operation.name"),
                Some(Json::string("TRANSACTION")),
              )
              assert_eq(a.get("db.namespace"), Some(Json::string("orders")))
            }
            _ => fail("expected attrs")
          }
        _ => fail("expected span object")
      }
      match arr[1] {
        Object(s1) =>
          match s1.get("attrs") {
            Some(Object(a)) => {
              assert_eq(a.get("db.collection.name"), None)
              assert_eq(a.get("db.query.summary"), Some(Json::string("BEGIN")))
            }
            _ => fail("expected attrs")
          }
        _ => fail("expected span object")
      }
    }
    _ => fail("expected tx spans array")
  }

  // Part 3: error.type fallback for PgError without SQLSTATE, CfError, and generic Error
  clear_mock_pg_tracing()
  install_mock_pg_tracing()
  let _ = with_pg_span(
    true,
    "db.edge",
    5432,
    "orders",
    "SELECT",
    Some("SELECT 1"),
    fn(_s, _r : Unit) { () },
    () => {
      raise PgError(
        message="no code",
        code="",
        severity="ERROR",
        detail=None,
        hint=None,
        constraint=None,
        schema=None,
        table=None,
        column=None,
        datatype=None,
      )
    },
  ) catch {
    _ => ()
  }
  let _ = with_pg_span(
    true,
    "db.edge",
    5432,
    "orders",
    "SELECT",
    Some("SELECT 1"),
    fn(_s, _r : Unit) { () },
    () => raise @cf_sys.CfError::from_message("socket closed"),
  ) catch {
    _ => ()
  }
  let _ = with_pg_span(
    true,
    "db.edge",
    5432,
    "orders",
    "SELECT",
    Some("SELECT 1"),
    fn(_s, _r : Unit) { () },
    () => fail("boom"),
  ) catch {
    _ => ()
  }
  let err_spans_raw = read_mock_pg_trace_spans_json()
  clear_mock_pg_tracing()
  match @json.parse(err_spans_raw) {
    Array(arr) => {
      assert_eq(arr.length(), 3)
      let get_err_type = fn(idx : Int32) -> (Json?, Json?) {
        match arr[idx] {
          Object(s) =>
            match s.get("attrs") {
              Some(Object(a)) =>
                (a.get("error.type"), a.get("db.response.status_code"))
              _ => (None, None)
            }
          _ => (None, None)
        }
      }
      assert_eq(get_err_type(0), (Some(Json::string("PgError")), None))
      assert_eq(get_err_type(1), (Some(Json::string("CfError")), None))
      assert_eq(get_err_type(2), (Some(Json::string("Error")), None))
    }
    _ => fail("expected err spans array")
  }

  // Part 4: TRANSACTION span behavior for silent COMMIT->ROLLBACK (25P02),
  // nested DomainAbort rollback (NOT an OTel error), PgError (40P01), CfError,
  // and generic Failure rollback (NOT an OTel error).
  install_mock_pg_tracing()
  let p4_handshake_done : Ref[Bool] = { val: false, }
  let p4_tx_status : Ref[Byte] = { val: b'I', }
  let (p4_transport, _, _) = make_scripted_transport(fn(data) {
    if !p4_handshake_done.val {
      p4_handshake_done.val = true
      let w = ByteWriter::new()
      let auth = ByteWriter::new()
      auth.write_i32_be(0)
      w.write_framed(b'R', auth)
      w.write_bytes(build_framed_msg(b'Z', b"I"))
      return [w.to_bytes()]
    }
    let sql = extract_parse_sql(data)
    if sql == "INSERT INTO dup VALUES (1)" {
      if p4_tx_status.val == b'T' {
        p4_tx_status.val = b'E'
      }
      let w = ByteWriter::new()
      w.write_bytes(
        build_framed_msg(
          b'E',
          build_error_payload(
            severity="ERROR",
            code="23505",
            message="duplicate key",
          ),
        ),
      )
      w.write_bytes(build_framed_msg(b'Z', Bytes::make(1, p4_tx_status.val)))
      return [w.to_bytes()]
    }
    let cmd_tag = if sql == "BEGIN" {
      p4_tx_status.val = b'T'
      "BEGIN"
    } else if sql == "COMMIT" {
      if p4_tx_status.val == b'E' {
        p4_tx_status.val = b'I'
        "ROLLBACK"
      } else {
        p4_tx_status.val = b'I'
        "COMMIT"
      }
    } else if sql == "ROLLBACK" {
      p4_tx_status.val = b'I'
      "ROLLBACK"
    } else if sql.has_prefix("SAVEPOINT ") {
      "SAVEPOINT"
    } else if sql.has_prefix("RELEASE SAVEPOINT ") {
      "RELEASE"
    } else if sql.has_prefix("ROLLBACK TO SAVEPOINT ") {
      if p4_tx_status.val == b'E' {
        p4_tx_status.val = b'T'
      }
      "ROLLBACK"
    } else {
      "INSERT 0 1"
    }
    let w = ByteWriter::new()
    w.write_bytes(build_framed_msg(b'1', b""))
    w.write_bytes(build_framed_msg(b'2', b""))
    w.write_bytes(build_framed_msg(b'n', b""))
    w.write_bytes(
      build_framed_msg(b'C', @cf_sys.encode_utf8(cmd_tag + "\u0000")),
    )
    w.write_bytes(build_framed_msg(b'Z', Bytes::make(1, p4_tx_status.val)))
    [w.to_bytes()]
  })
  let p4_client = Client::connect_with_transport(
    p4_transport,
    host="pg.local",
    port=5432,
    user="app",
    password="",
    database="appdb",
    application_name="moonflare",
    trace=true,
  )
  // [0] Silent COMMIT -> ROLLBACK after caught PgError -> 25P02 Error span
  let _ = p4_client.transaction(async fn(tx) {
    let _ = tx.exec_sql("INSERT INTO dup VALUES (1)") catch {
      _ => { columns: [], rows: [], row_count: 0, command_tag: "", }
    }
  }) catch {
    _ => ()
  }
  // [1] Outer committed tx containing [2] nested DomainAbort -> NOT an OTel error
  let _ = p4_client.transaction(async fn(tx) {
    let _ = tx.transaction(_inner => raise DomainAbort("intentional 4xx")) catch {
      DomainAbort(_) => ()
      err => raise err
    }
  })
  // [3] PgError 40P01 -> Error span
  let _ = p4_client.transaction(_tx => {
    raise PgError(
      message="deadlock",
      code="40P01",
      severity="ERROR",
      detail=None,
      hint=None,
      constraint=None,
      schema=None,
      table=None,
      column=None,
      datatype=None,
    )
  }) catch {
    _ => ()
  }
  // [4] CfError -> Error span
  let _ = p4_client.transaction(_tx => {
    raise @cf_sys.CfError::from_message("socket lost")
  }) catch {
    _ => ()
  }
  // [5] generic Failure -> NOT an OTel error
  let _ = p4_client.transaction(_tx => fail("user rollback")) catch { _ => () }
  p4_client.close()

  let p4_spans_raw = read_mock_pg_trace_spans_json()
  clear_mock_pg_tracing()
  match @json.parse(p4_spans_raw) {
    Array(arr) => {
      let tx_spans : Array[Map[String, @json.Json]] = []
      for s in arr {
        match s {
          Object(m) if m.get("name") == Some(Json::string("TRANSACTION appdb")) =>
            tx_spans.push(m)
          _ => ()
        }
      }
      assert_eq(tx_spans.length(), 6)
      // [0] silent COMMIT -> ROLLBACK (25P02)
      match tx_spans[0].get("attrs") {
        Some(Object(a)) => {
          assert_eq(
            a.get("db.transaction.rolled_back"),
            Some(Json::boolean(true)),
          )
          assert_eq(
            a.get("db.response.status_code"),
            Some(Json::string("25P02")),
          )
          assert_eq(a.get("error.type"), Some(Json::string("25P02")))
        }
        _ => fail("expected attrs on silent rollback tx span")
      }
      match tx_spans[0].get("statuses") {
        Some(Array(sts)) => assert_eq(sts.length(), 1)
        _ => fail("expected error status on silent rollback tx span")
      }
      match tx_spans[0].get("exceptions") {
        Some(Array(excs)) => assert_eq(excs.length(), 1)
        _ => fail("expected exception event on silent rollback tx span")
      }
      // [2] DomainAbort nested tx span: NOT marked as OTel error!
      match tx_spans[2].get("attrs") {
        Some(Object(a)) => {
          assert_eq(
            a.get("db.transaction.rolled_back"),
            Some(Json::boolean(true)),
          )
          assert_eq(a.get("error.type"), None)
          assert_eq(a.get("db.response.status_code"), None)
        }
        _ => fail("expected attrs on DomainAbort tx span")
      }
      match tx_spans[2].get("statuses") {
        Some(Array(sts)) => assert_eq(sts.length(), 0)
        _ => fail("expected empty statuses on DomainAbort tx span")
      }
      match tx_spans[2].get("exceptions") {
        Some(Array(excs)) => assert_eq(excs.length(), 0)
        _ => fail("expected empty exceptions on DomainAbort tx span")
      }
      // [3] PgError 40P01
      match tx_spans[3].get("attrs") {
        Some(Object(a)) => {
          assert_eq(
            a.get("db.transaction.rolled_back"),
            Some(Json::boolean(true)),
          )
          assert_eq(
            a.get("db.response.status_code"),
            Some(Json::string("40P01")),
          )
          assert_eq(a.get("error.type"), Some(Json::string("40P01")))
        }
        _ => fail("expected attrs on 40P01 tx span")
      }
      match tx_spans[3].get("statuses") {
        Some(Array(sts)) => assert_eq(sts.length(), 1)
        _ => fail("expected error status on 40P01 tx span")
      }
      // [4] CfError
      match tx_spans[4].get("attrs") {
        Some(Object(a)) => {
          assert_eq(
            a.get("db.transaction.rolled_back"),
            Some(Json::boolean(true)),
          )
          assert_eq(a.get("error.type"), Some(Json::string("CfError")))
        }
        _ => fail("expected attrs on CfError tx span")
      }
      match tx_spans[4].get("statuses") {
        Some(Array(sts)) => assert_eq(sts.length(), 1)
        _ => fail("expected error status on CfError tx span")
      }
      // [5] generic Failure (non-DB rollback)
      match tx_spans[5].get("attrs") {
        Some(Object(a)) => {
          assert_eq(
            a.get("db.transaction.rolled_back"),
            Some(Json::boolean(true)),
          )
          assert_eq(a.get("error.type"), None)
        }
        _ => fail("expected attrs on Failure tx span")
      }
      match tx_spans[5].get("statuses") {
        Some(Array(sts)) => assert_eq(sts.length(), 0)
        _ => fail("expected no error status on Failure tx span")
      }
      match tx_spans[5].get("exceptions") {
        Some(Array(excs)) => assert_eq(excs.length(), 0)
        _ => fail("expected no exception event on Failure tx span")
      }
    }
    _ => fail("expected spans array")
  }
}

///|
async test "Client::transaction issues BEGIN/COMMIT on success and BEGIN/ROLLBACK on error" {
  let sql_log : Array[String] = []
  let handshake_done : Ref[Bool] = { val: false, }
  let tx_status : Ref[Byte] = { val: b'I', }
  let (transport, _, _) = make_scripted_transport(fn(data) {
    if !handshake_done.val {
      handshake_done.val = true
      let w = ByteWriter::new()
      let auth = ByteWriter::new()
      auth.write_i32_be(0)
      w.write_framed(b'R', auth)
      w.write_bytes(build_framed_msg(b'Z', b"I"))
      return [w.to_bytes()]
    }
    // Extract Parse query string from data
    let mut cmd_tag = "OK"
    if data.length() > 6 && data[0] == b'P' {
      let r = PayloadReader::new(data)
      let _ = r.read_byte() catch { _ => b'\x00' }
      let _ = r.read_i32_be() catch { _ => 0 }
      let _ = r.read_cstr() catch { _ => "" }
      let sql = r.read_cstr() catch { _ => "" }
      sql_log.push(sql)
      if sql == "BEGIN" {
        cmd_tag = "BEGIN"
        tx_status.val = b'T'
      } else if sql == "COMMIT" {
        cmd_tag = "COMMIT"
        tx_status.val = b'I'
      } else if sql == "ROLLBACK" {
        cmd_tag = "ROLLBACK"
        tx_status.val = b'I'
      }
    }
    let w = ByteWriter::new()
    w.write_bytes(build_framed_msg(b'1', b""))
    w.write_bytes(build_framed_msg(b'2', b""))
    w.write_bytes(build_framed_msg(b'n', b""))
    w.write_bytes(
      build_framed_msg(b'C', @cf_sys.encode_utf8(cmd_tag + "\u0000")),
    )
    w.write_bytes(build_framed_msg(b'Z', Bytes::make(1, tx_status.val)))
    [w.to_bytes()]
  })

  let client = Client::connect_with_transport(
    transport,
    host="localhost",
    port=5432,
    user="postgres",
    password="",
    database="test",
    application_name="moonflare",
    trace=false,
  )

  let v = client.transaction(async fn(tx) {
    let _ = tx.exec_sql("INSERT INTO a VALUES (1)")
    99
  })
  assert_eq(v, 99)

  let failed = try {
    let _ : Int32 = client.transaction(async fn(tx) {
      let _ = tx.exec_sql("INSERT INTO a VALUES (2)")
      fail("abort tx")
    })
    false
  } catch {
    _ => true
  }
  assert_eq(failed, true)
  client.close()

  assert_eq(sql_log, [
    "BEGIN", "INSERT INTO a VALUES (1)", "COMMIT", "BEGIN", "INSERT INTO a VALUES (2)",
    "ROLLBACK",
  ])
}

///|
async test "Client handshake completes Cleartext and MD5 authentication and validates SqlQuery" {
  // 1. Cleartext password auth
  let ct_step : Ref[Int32] = { val: 0, }
  let seen_ct_pass : Ref[String] = { val: "", }
  let (ct_transport, _, _) = make_scripted_transport(fn(data) {
    let s = ct_step.val
    ct_step.val = s + 1
    match s {
      0 => {
        let auth = ByteWriter::new()
        auth.write_i32_be(3)
        let w = ByteWriter::new()
        w.write_framed(b'R', auth)
        [w.to_bytes()]
      }
      1 => {
        let r = PayloadReader::new(data)
        let _ = r.read_byte() catch { _ => b'\x00' }
        let _ = r.read_i32_be() catch { _ => 0 }
        seen_ct_pass.val = r.read_cstr() catch { _ => "" }
        let w = ByteWriter::new()
        let ok = ByteWriter::new()
        ok.write_i32_be(0)
        w.write_framed(b'R', ok)
        w.write_bytes(build_framed_msg(b'Z', b"I"))
        [w.to_bytes()]
      }
      _ => []
    }
  })
  let ct_client = Client::connect_with_transport(
    ct_transport,
    host="localhost",
    port=5432,
    user="alice",
    password="clear-password",
    database="app",
    application_name="moonflare",
    trace=false,
  )
  assert_eq(seen_ct_pass.val, "clear-password")
  // SqlQuery interpolation inside single quotes is rejected before touching wire
  let bad_q = @workers.SqlQuery::new()
  let term = "oops"
  bad_q <+ "SELECT * FROM t WHERE name LIKE '%\{term}%'"
  let quote_rejected = try {
    let _ = ct_client.query(bad_q)
    false
  } catch {
    @cf_sys.CfError::_ => true
    _ => false
  }
  assert_eq(quote_rejected, true)
  ct_client.close()

  // 2. MD5 password auth
  let salt = b"\xaa\xbb\xcc\xdd"
  let md5_step : Ref[Int32] = { val: 0, }
  let seen_md5_pass : Ref[String] = { val: "", }
  let (md5_transport, _, _) = make_scripted_transport(fn(data) {
    let s = md5_step.val
    md5_step.val = s + 1
    match s {
      0 => {
        let auth = ByteWriter::new()
        auth.write_i32_be(5)
        auth.write_bytes(salt)
        let w = ByteWriter::new()
        w.write_framed(b'R', auth)
        [w.to_bytes()]
      }
      1 => {
        let r = PayloadReader::new(data)
        let _ = r.read_byte() catch { _ => b'\x00' }
        let _ = r.read_i32_be() catch { _ => 0 }
        seen_md5_pass.val = r.read_cstr() catch { _ => "" }
        let w = ByteWriter::new()
        let ok = ByteWriter::new()
        ok.write_i32_be(0)
        w.write_framed(b'R', ok)
        w.write_bytes(build_framed_msg(b'Z', b"I"))
        [w.to_bytes()]
      }
      _ => []
    }
  })
  let md5_client = Client::connect_with_transport(
    md5_transport,
    host="localhost",
    port=5432,
    user="bob",
    password="secret",
    database="app",
    application_name="moonflare",
    trace=false,
  )
  assert_eq(
    seen_md5_pass.val,
    pg_md5_password(user="bob", password="secret", salt~),
  )
  md5_client.close()
}

///|
#derive(ToJson, FromJson, Eq, Debug)
struct ByteaTestRow {
  payload : Bytea
}

///|
test "Bytea round-trips Base64, \\x hex, ToJson, ToSqlValue, and OID_BYTEA rows_as" {
  let raw = b"\x00\xde\xad\xbe\xef\xff"
  let wrapped = Bytea(raw)
  assert_eq(wrapped.to_bytes(), raw)
  assert_eq(
    @cf_sys.ToSqlValue::to_sql_value(wrapped),
    @cf_sys.SqlValue::Blob(raw),
  )

  let encoded_json = @json.ToJson::to_json(wrapped)
  assert_eq(encoded_json, Json::string(base64_encode(raw)))

  let from_b64 : Bytea = @json.from_json(encoded_json)
  assert_eq(from_b64, wrapped)

  let from_hex_lower : Bytea = @json.from_json(Json::string("\\x00deadbeefff"))
  assert_eq(from_hex_lower, wrapped)

  let from_hex_upper : Bytea = @json.from_json(Json::string("\\X00DEADBEEFFF"))
  assert_eq(from_hex_upper, wrapped)

  let from_empty_hex : Bytea = @json.from_json(Json::string("\\x"))
  assert_eq(from_empty_hex, Bytea(b""))

  let from_empty_b64 : Bytea = @json.from_json(Json::string(""))
  assert_eq(from_empty_b64, Bytea(b""))

  let bad_json = try {
    let _ : Bytea = @json.from_json(Json::number(1.0))
    false
  } catch {
    @json.JsonDecodeError(_) => true
  }
  assert_eq(bad_json, true)

  let bad_b64 = try {
    let _ : Bytea = @json.from_json(Json::string("abc"))
    false
  } catch {
    @json.JsonDecodeError(_) => true
  }
  assert_eq(bad_b64, true)

  let cols = decode_row_description(
    build_row_desc_payload([("payload", OID_BYTEA)]),
  )
  let row = decode_data_row(
    build_data_row_payload([Some("\\x00deadbeefff")]),
    cols,
  )
  let res : PgResult = {
    columns: cols,
    rows: [row],
    row_count: 1,
    command_tag: "SELECT 1",
  }
  let decoded : ByteaTestRow? = res.first_as()
  assert_eq(decoded, Some({ payload: wrapped, }))
}

///|
suberror DomainAbort {
  DomainAbort(String)
}

///|
fn extract_parse_sql(data : Bytes) -> String {
  if data.length() > 6 && data[0] == b'P' {
    let r = PayloadReader::new(data)
    let _ = r.read_byte() catch { _ => b'\x00' }
    let _ = r.read_i32_be() catch { _ => 0 }
    let _ = r.read_cstr() catch { _ => "" }
    r.read_cstr() catch {
      _ => ""
    }
  } else {
    ""
  }
}

///|
async fn close_without_raise(c : Client) -> Unit noraise {
  c.close()
}

///|
async test "Client::transaction raises PgError(25P02) on COMMIT -> ROLLBACK and uses SAVEPOINTs when nested" {
  let sql_log : Array[String] = []
  let handshake_done : Ref[Bool] = { val: false, }
  let tx_status : Ref[Byte] = { val: b'I', }
  let (transport, _, _) = make_scripted_transport(fn(data) {
    if !handshake_done.val {
      handshake_done.val = true
      let w = ByteWriter::new()
      let auth = ByteWriter::new()
      auth.write_i32_be(0)
      w.write_framed(b'R', auth)
      w.write_bytes(build_framed_msg(b'Z', b"I"))
      return [w.to_bytes()]
    }
    let sql = extract_parse_sql(data)
    if sql.length() > 0 {
      sql_log.push(sql)
    }
    if sql == "INSERT INTO dup VALUES (1)" {
      if tx_status.val == b'T' {
        tx_status.val = b'E'
      }
      let w = ByteWriter::new()
      w.write_bytes(
        build_framed_msg(
          b'E',
          build_error_payload(
            severity="ERROR",
            code="23505",
            message="duplicate key",
          ),
        ),
      )
      w.write_bytes(build_framed_msg(b'Z', Bytes::make(1, tx_status.val)))
      return [w.to_bytes()]
    }
    let cmd_tag = if sql == "BEGIN" {
      tx_status.val = b'T'
      "BEGIN"
    } else if sql == "COMMIT" {
      if tx_status.val == b'E' {
        tx_status.val = b'I'
        "ROLLBACK"
      } else {
        tx_status.val = b'I'
        "COMMIT"
      }
    } else if sql == "ROLLBACK" {
      tx_status.val = b'I'
      "ROLLBACK"
    } else if sql.has_prefix("SAVEPOINT ") {
      "SAVEPOINT"
    } else if sql.has_prefix("RELEASE SAVEPOINT ") {
      "RELEASE"
    } else if sql.has_prefix("ROLLBACK TO SAVEPOINT ") {
      if tx_status.val == b'E' {
        tx_status.val = b'T'
      }
      "ROLLBACK"
    } else {
      "INSERT 0 1"
    }
    let w = ByteWriter::new()
    w.write_bytes(build_framed_msg(b'1', b""))
    w.write_bytes(build_framed_msg(b'2', b""))
    w.write_bytes(build_framed_msg(b'n', b""))
    w.write_bytes(
      build_framed_msg(b'C', @cf_sys.encode_utf8(cmd_tag + "\u0000")),
    )
    w.write_bytes(build_framed_msg(b'Z', Bytes::make(1, tx_status.val)))
    [w.to_bytes()]
  })

  let client = Client::connect_with_transport(
    transport,
    host="pg.local",
    port=5432,
    user="app",
    password="",
    database="appdb",
    application_name="moonflare",
    trace=false,
  )

  // 1. Silent COMMIT -> ROLLBACK after caught PgError raises PgError(25P02)
  let silent_rb_res : (String, String) = try {
    let _ = client.transaction(async fn(tx) {
      let _ = tx.exec_sql("INSERT INTO dup VALUES (1)") catch {
        _ => { columns: [], rows: [], row_count: 0, command_tag: "", }
      }
      42
    })
    ("", "")
  } catch {
    PgError(code~, message~, ..) => (code, message)
    _ => ("other", "")
  }
  assert_eq(silent_rb_res.0, "25P02")
  assert_eq(silent_rb_res.1.contains("ROLLBACK"), true)

  // 2. Nested transactions use unique SAVEPOINT / RELEASE / ROLLBACK TO SAVEPOINT
  sql_log.clear()
  let nested_val = client.transaction(async fn(tx) {
    let _ = tx.exec_sql("INSERT INTO t VALUES (1)")
    let a = tx.transaction(async fn(inner) {
      let _ = inner.exec_sql("INSERT INTO t VALUES (2)")
      10
    })
    let b = tx.transaction(async fn(inner) {
      let _ = inner.exec_sql("INSERT INTO t VALUES (3)")
      raise DomainAbort("intentional 4xx")
    }) catch {
      DomainAbort(_) => 0
      err => raise err
    }
    a + b
  })
  assert_eq(nested_val, 10)
  assert_eq(sql_log, [
    "BEGIN", "INSERT INTO t VALUES (1)", "SAVEPOINT mf_sp_1", "INSERT INTO t VALUES (2)",
    "RELEASE SAVEPOINT mf_sp_1", "SAVEPOINT mf_sp_2", "INSERT INTO t VALUES (3)",
    "ROLLBACK TO SAVEPOINT mf_sp_2", "COMMIT",
  ])

  close_without_raise(client)
  assert_eq(client.is_closed(), true)
}

///|
let counted_decode_calls : Ref[Int32] = { val: 0, }

///|
priv struct CountedCoercedRow {
  small_i64 : Int64
  int_i64 : Int64
  opt_i64 : Int64?
  price_str : String
  rate_num : Double
}

///|
impl @json.FromJson for CountedCoercedRow with fn from_json(json, path) {
  counted_decode_calls.val = counted_decode_calls.val + 1
  match json {
    Object(obj) => {
      let small_i64 : Int64 = match obj.get("small_i64") {
        Some(v) => @json.FromJson::from_json(v, path.add_key("small_i64"))
        None => raise @json.JsonDecodeError((path, "missing small_i64"))
      }
      let int_i64 : Int64 = match obj.get("int_i64") {
        Some(v) => @json.FromJson::from_json(v, path.add_key("int_i64"))
        None => raise @json.JsonDecodeError((path, "missing int_i64"))
      }
      let opt_i64 : Int64? = match obj.get("opt_i64") {
        Some(v) => Some(@json.FromJson::from_json(v, path.add_key("opt_i64")))
        None => None
      }
      let price_str : String = match obj.get("price_str") {
        Some(v) => @json.FromJson::from_json(v, path.add_key("price_str"))
        None => raise @json.JsonDecodeError((path, "missing price_str"))
      }
      let rate_num : Double = match obj.get("rate_num") {
        Some(v) => @json.FromJson::from_json(v, path.add_key("rate_num"))
        None => raise @json.JsonDecodeError((path, "missing rate_num"))
      }
      { small_i64, int_i64, opt_i64, price_str, rate_num, }
    }
    _ => raise @json.JsonDecodeError((path, "expected object"))
  }
}

///|
test "PgResult::rows_as caches column coercions so subsequent rows decode in a single pass" {
  counted_decode_calls.val = 0
  let cols = decode_row_description(
    build_row_desc_payload([
      ("small_i64", OID_INT2),
      ("int_i64", OID_INT4),
      ("opt_i64", OID_INT4),
      ("price_str", OID_NUMERIC),
      ("rate_num", OID_NUMERIC),
    ]),
  )
  let res : PgResult = {
    columns: cols,
    rows: [
      // Row 0: opt_i64 is NULL, other 4 columns trigger coercion learning (1 + 4 = 5 calls)
      [
        Json::number(1.0),
        Json::number(10.0),
        Json::null(),
        Json::number(9.99, repr="9.99"),
        Json::string("1.25"),
      ],
      // Row 1: opt_i64 is non-NULL -> learns ToString once (1 + 1 = 2 calls)
      [
        Json::number(2.0),
        Json::number(20.0),
        Json::number(200.0),
        Json::number(19.5, repr="19.50"),
        Json::string("2.50"),
      ],
      // Rows 2, 3, 4: all 5 coercions cached -> exactly 1 call each!
      [
        Json::number(3.0),
        Json::number(30.0),
        Json::number(300.0),
        Json::number(30.0, repr="30.00"),
        Json::string("3.75"),
      ],
      [
        Json::number(4.0),
        Json::number(40.0),
        Json::number(400.0),
        Json::number(40.0, repr="40.00"),
        Json::string("4.00"),
      ],
      [
        Json::number(5.0),
        Json::number(50.0),
        Json::number(500.0),
        Json::number(50.0, repr="50.00"),
        Json::string("5.25"),
      ],
    ],
    row_count: 5,
    command_tag: "SELECT 5",
  }

  let decoded : Array[CountedCoercedRow] = res.rows_as()
  assert_eq(decoded.length(), 5)
  assert_eq(decoded[0].small_i64, 1L)
  assert_eq(decoded[0].int_i64, 10L)
  assert_eq(decoded[0].opt_i64, None)
  assert_eq(decoded[0].price_str, "9.99")
  assert_eq(decoded[0].rate_num, 1.25)

  assert_eq(decoded[1].opt_i64, Some(200L))
  assert_eq(decoded[1].price_str, "19.50")
  assert_eq(decoded[4].small_i64, 5L)
  assert_eq(decoded[4].int_i64, 50L)
  assert_eq(decoded[4].opt_i64, Some(500L))
  assert_eq(decoded[4].price_str, "50.00")
  assert_eq(decoded[4].rate_num, 5.25)

  // 6 calls (row 0: 5 coercions incl. SkipNull) + 2 calls (row 1: opt_i64 ToString) + 1 + 1 + 1 calls (rows 2..4) = 11 total
  // Without caching this would be 6 + 6 + 6 + 6 + 6 = 30 calls!
  assert_eq(counted_decode_calls.val, 11)
}

///|
#derive(ToJson, FromJson, Eq, Debug)
struct DupColRow {
  x : Int64
}

///|
#derive(ToJson, FromJson, Eq, Debug)
struct DupOptColRow {
  x : Int64?
}

///|
test "decode_pg_row handles duplicate column names using last column OID" {
  let cols = decode_row_description(
    build_row_desc_payload([("x", 25), ("x", OID_INT4)]),
  )
  let res : PgResult = {
    columns: cols,
    rows: [[Json::string("ignored"), Json::number(77.0)]],
    row_count: 1,
    command_tag: "SELECT 1",
  }
  let decoded : Array[DupColRow] = res.rows_as()
  assert_eq(decoded, [{ x: 77L, }])

  let res_opt : PgResult = {
    columns: cols,
    rows: [
      [Json::string("ignored"), Json::null()],
      [Json::string("ignored"), Json::number(77.0)],
      [Json::string("ignored"), Json::null()],
    ],
    row_count: 3,
    command_tag: "SELECT 3",
  }
  let decoded_opt : Array[DupOptColRow] = res_opt.rows_as()
  assert_eq(decoded_opt, [{ x: None, }, { x: Some(77L), }, { x: None, }])
}

///|
test "decode_error_response leaves omitted diagnostic fields as None and classifies PgErrorKind" {
  let err = decode_error_response(
    build_error_payload(
      severity="ERROR",
      code="40001",
      message="could not serialize",
    ),
  )
  assert_eq(err.kind(), PgErrorKind::SerializationFailure)
  assert_eq(err.schema(), None)
  assert_eq(err.table(), None)
  assert_eq(err.column(), None)
  assert_eq(err.datatype(), None)
}

///|
async test "Client::one_as returns first row or raises PgError(P0002) and Client::execute returns row_count" {
  let step : Ref[Int32] = { val: 0, }
  let (transport, _, _) = make_scripted_transport(fn(_data) {
    let s = step.val
    step.val = s + 1
    match s {
      0 => {
        let w = ByteWriter::new()
        let auth = ByteWriter::new()
        auth.write_i32_be(0)
        w.write_framed(b'R', auth)
        w.write_bytes(build_framed_msg(b'Z', b"I"))
        [w.to_bytes()]
      }
      1 => {
        // one_as hit: 1 row returned
        let w = ByteWriter::new()
        w.write_bytes(build_framed_msg(b'1', b""))
        w.write_bytes(build_framed_msg(b'2', b""))
        w.write_bytes(
          build_framed_msg(b'T', build_row_desc_payload([("x", OID_INT2)])),
        )
        w.write_bytes(
          build_framed_msg(b'D', build_data_row_payload([Some("12")])),
        )
        w.write_bytes(build_framed_msg(b'C', b"SELECT 1\x00"))
        w.write_bytes(build_framed_msg(b'Z', b"I"))
        [w.to_bytes()]
      }
      2 => {
        // one_as miss: 0 rows returned
        let w = ByteWriter::new()
        w.write_bytes(build_framed_msg(b'1', b""))
        w.write_bytes(build_framed_msg(b'2', b""))
        w.write_bytes(
          build_framed_msg(b'T', build_row_desc_payload([("x", OID_INT2)])),
        )
        w.write_bytes(build_framed_msg(b'C', b"SELECT 0\x00"))
        w.write_bytes(build_framed_msg(b'Z', b"I"))
        [w.to_bytes()]
      }
      3 => {
        // execute UPDATE affecting 4 rows
        let w = ByteWriter::new()
        w.write_bytes(build_framed_msg(b'1', b""))
        w.write_bytes(build_framed_msg(b'2', b""))
        w.write_bytes(build_framed_msg(b'n', b""))
        w.write_bytes(build_framed_msg(b'C', b"UPDATE 4\x00"))
        w.write_bytes(build_framed_msg(b'Z', b"I"))
        [w.to_bytes()]
      }
      _ => []
    }
  })

  let client = Client::connect_with_transport(
    transport,
    host="pg.local",
    port=5432,
    user="app",
    password="",
    database="appdb",
    application_name="moonflare",
    trace=false,
  )

  let q1 = @workers.SqlQuery::new()
  q1 <+ "SELECT 12::int2 AS x"
  let row : DupColRow = client.one_as(q1)
  assert_eq(row, { x: 12L, })

  let q2 = @workers.SqlQuery::new()
  q2 <+ "SELECT x FROM t WHERE id = \{999}"
  let miss = try {
    let _ : DupColRow = client.one_as(q2)
    ("", PgErrorKind::Other("unexpected"))
  } catch {
    PgError(_) as e => (e.code(), e.kind())
    _ => ("other", PgErrorKind::Other("other"))
  }
  assert_eq(miss, ("P0002", PgErrorKind::Other("P0002")))

  let q3 = @workers.SqlQuery::new()
  q3 <+ "UPDATE t SET x = \{1}"
  let affected = client.execute(q3)
  assert_eq(affected, 4)

  close_without_raise(client)
}

///|
test "encode_sql_value encodes Bool as true/false and Json via stringify" {
  assert_eq(
    encode_sql_value(@cf_sys.SqlValue::Bool(true)),
    Some(@cf_sys.encode_utf8("true")),
  )
  assert_eq(
    encode_sql_value(@cf_sys.SqlValue::Bool(false)),
    Some(@cf_sys.encode_utf8("false")),
  )
  assert_eq(
    encode_sql_value(@cf_sys.SqlValue::Json({ "ok": true, "n": 42 })),
    Some(@cf_sys.encode_utf8("{\"ok\":true,\"n\":42}")),
  )
}
