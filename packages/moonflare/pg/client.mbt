///|
priv struct PgTransport {
  write : async (Bytes) -> Unit raise Error
  read : async () -> Bytes? raise Error
  close : async () -> Unit raise Error
}

///|
fn tcp_socket_transport(sock : @workers.TcpSocket) -> PgTransport {
  {
    write: async fn(data) { sock.write(data) },
    read: async fn() { sock.read() },
    close: async fn() { sock.close() },
  }
}

///|
/// Pure-MoonBit PostgreSQL v3 wire-protocol client for Cloudflare Workers.
struct Client {
  transport : PgTransport
  reader : ByteReader
  host : String
  port : Int32
  database : String
  trace : Bool
  mut closed : Bool
  mut tx_status : Byte
  mut backend_pid : Int32
  mut savepoint_seq : Int32
  server_params : Map[String, String]
}

///|
pub fn Client::host(self : Client) -> String {
  self.host
}

///|
pub fn Client::port(self : Client) -> Int32 {
  self.port
}

///|
pub fn Client::database(self : Client) -> String {
  self.database
}

///|
pub fn Client::is_closed(self : Client) -> Bool {
  self.closed
}

///|
/// Return the PostgreSQL backend process ID reported in `BackendKeyData`.
pub fn Client::backend_pid(self : Client) -> Int32 {
  self.backend_pid
}

///|
/// Return `true` when the last `ReadyForQuery` status indicates an active or
/// failed transaction block (`'T'` or `'E'`).
pub fn Client::in_transaction(self : Client) -> Bool {
  self.tx_status == b'T' || self.tx_status == b'E'
}

///|
/// Read a PostgreSQL runtime parameter reported during startup (e.g.
/// `"server_version"`, `"TimeZone"`, `"standard_conforming_strings"`).
pub fn Client::server_param(self : Client, name : String) -> String? {
  self.server_params.get(name)
}

///|
/// Connect to PostgreSQL through a Cloudflare Hyperdrive binding.
///
/// Automatically reads `host`, `port`, `user`, `password`, and `database` from
/// `hd`. Defaults `ssl` to `SslMode::Off` because Hyperdrive terminates TLS on
/// Cloudflare's side and expects a plain local socket; pass `ssl=StartTls` or
/// `ssl=On` to override when pointing directly at a TLS database.
pub async fn Client::connect_hyperdrive(
  hd : @cf_sys.Hyperdrive,
  ssl~ : SslMode = Off,
  application_name~ : String = "moonflare",
  trace~ : Bool = true,
) -> Client raise Error {
  Client::connect(
    host=hd.host(),
    port=hd.port(),
    user=hd.user(),
    password=hd.password(),
    database=hd.database(),
    ssl~,
    application_name~,
    trace~,
  )
}

///|
/// Connect to PostgreSQL from a `postgres://` or `postgresql://` URL.
///
/// Supports `sslmode` (`disable`, `require`, `verify-ca`, `verify-full`,
/// `prefer`, `direct`), `sslnegotiation=direct`, and `application_name`.
pub async fn Client::connect_url(
  url : String,
  trace~ : Bool = true,
) -> Client raise Error {
  let cfg = parse_postgres_url(url)
  Client::connect(
    host=cfg.host,
    port=cfg.port,
    user=cfg.user,
    password=cfg.password,
    database=cfg.database,
    ssl=cfg.ssl,
    application_name=cfg.application_name,
    trace~,
  )
}

///|
/// Connect to PostgreSQL through a Cloudflare Hyperdrive binding, run
/// `f(client)`, and always close the client afterwards (even when `f` raises).
///
/// Avoids calling `async` `close()` inside `defer` (which triggers warning
/// `W0098`).
pub async fn[T] Client::with_hyperdrive(
  hd : @cf_sys.Hyperdrive,
  ssl~ : SslMode = Off,
  application_name~ : String = "moonflare",
  trace~ : Bool = true,
  f : async (Client) -> T raise Error,
) -> T raise Error {
  let client = Client::connect_hyperdrive(hd, ssl~, application_name~, trace~)
  let outcome : Result[T, Error] = Ok(f(client)) catch { err => Err(err) }
  client.close()
  match outcome {
    Ok(res) => res
    Err(err) => raise err
  }
}

///|
/// Connect to PostgreSQL from a `postgres://` or `postgresql://` URL, run
/// `f(client)`, and always close the client afterwards (even when `f` raises).
///
/// Avoids calling `async` `close()` inside `defer` (which triggers warning
/// `W0098`).
pub async fn[T] Client::with_url(
  url : String,
  trace~ : Bool = true,
  f : async (Client) -> T raise Error,
) -> T raise Error {
  let client = Client::connect_url(url, trace~)
  let outcome : Result[T, Error] = Ok(f(client)) catch { err => Err(err) }
  client.close()
  match outcome {
    Ok(res) => res
    Err(err) => raise err
  }
}

///|
async fn negotiate_start_tls(
  host : String,
  port : Int32,
) -> @workers.TcpSocket raise Error {
  let plain = @workers.connect_tcp(host, port, secure_transport=StartTls)
  let outcome : Result[@workers.TcpSocket, Error] = try {
    plain.write(encode_ssl_request())
    let mut resp_byte : Byte? = None
    while resp_byte is None {
      match plain.read() {
        None =>
          raise @cf_sys.CfError::from_message(
            "PostgreSQL server closed connection during SSLRequest negotiation",
          )
        Some(chunk) => if chunk.length() > 0 { resp_byte = Some(chunk[0]) }
      }
    }
    let upgraded = match resp_byte {
      Some(b'S') => plain.start_tls(expected_server_hostname=host)
      Some(b'N') =>
        raise @cf_sys.CfError::from_message(
          "PostgreSQL server declined SSL/TLS (responded 'N' to SSLRequest); pass ssl=Off for unencrypted connections",
        )
      Some(other) =>
        raise @cf_sys.CfError::from_message(
          "Unexpected SSLRequest response byte from PostgreSQL server: \{other.to_int()}",
        )
      None =>
        raise @cf_sys.CfError::from_message(
          "PostgreSQL server closed connection during SSLRequest negotiation",
        )
    }
    Ok(upgraded)
  } catch {
    err => Err(err)
  }
  match outcome {
    Ok(upgraded) => upgraded
    Err(err) => {
      plain.close() catch {
        _ => ()
      }
      raise err
    }
  }
}

///|
/// Connect directly to PostgreSQL over Cloudflare Workers TCP / TLS / StartTLS.
pub async fn Client::connect(
  host~ : String,
  port~ : Int32 = 5432,
  user~ : String,
  password~ : String = "",
  database~ : String,
  ssl~ : SslMode = StartTls,
  application_name~ : String = "moonflare",
  trace~ : Bool = true,
) -> Client raise Error {
  let sock = match ssl {
    Off => @workers.connect_tcp(host, port, secure_transport=Off)
    On => @workers.connect_tcp(host, port, secure_transport=On)
    StartTls => negotiate_start_tls(host, port)
  }
  Client::connect_with_transport(
    tcp_socket_transport(sock),
    host~,
    port~,
    user~,
    password~,
    database~,
    application_name~,
    trace~,
  )
}

///|
async fn Client::connect_with_transport(
  transport : PgTransport,
  host~ : String,
  port~ : Int32,
  user~ : String,
  password~ : String,
  database~ : String,
  application_name~ : String,
  trace~ : Bool,
) -> Client raise Error {
  let client : Client = {
    transport,
    reader: ByteReader::new(transport.read),
    host,
    port,
    database,
    trace,
    closed: false,
    tx_status: b'I',
    backend_pid: 0,
    savepoint_seq: 0,
    server_params: Map([]),
  }
  let outcome : Result[Unit, Error] = try {
    client.handshake(user~, password~, database~, application_name~)
    Ok(())
  } catch {
    err => Err(err)
  }
  match outcome {
    Ok(_) => client
    Err(err) => {
      client.closed = true
      (transport.close)() catch {
        _ => ()
      }
      raise err
    }
  }
}

///|
priv struct ScramSession {
  mut client_nonce : String?
  mut client_first_bare : String?
  mut expected_server_sig : Bytes?
  mut verified : Bool
}

///|
async fn Client::handle_auth_request(
  self : Client,
  payload : Bytes,
  user : String,
  password : String,
  scram : ScramSession,
) -> Bool raise Error {
  match decode_auth_message(payload) {
    Ok => {
      if scram.expected_server_sig is Some(_) && !scram.verified {
        raise @cf_sys.CfError::from_message(
          "PostgreSQL server skipped SCRAM-SHA-256 final signature verification",
        )
      }
      true
    }
    CleartextPassword => {
      (self.transport.write)(encode_password_message(password))
      false
    }
    Md5Password(salt) => {
      (self.transport.write)(
        encode_password_message(pg_md5_password(user~, password~, salt~)),
      )
      false
    }
    Sasl(mechs) => {
      let mut has_scram = false
      for m in mechs {
        if m == "SCRAM-SHA-256" {
          has_scram = true
          break
        }
      }
      if !has_scram {
        raise @cf_sys.CfError::from_message(
          "PostgreSQL server did not offer SCRAM-SHA-256 SASL authentication",
        )
      }
      let nonce = scram_generate_nonce()
      let (bare, client_first) = scram_client_first(user, nonce)
      scram.client_nonce = Some(nonce)
      scram.client_first_bare = Some(bare)
      (self.transport.write)(
        encode_sasl_initial_response(
          "SCRAM-SHA-256",
          @cf_sys.encode_utf8(client_first),
        ),
      )
      false
    }
    SaslContinue(server_first_raw) => {
      let (nonce, bare) = match (scram.client_nonce, scram.client_first_bare) {
        (Some(n), Some(b)) => (n, b)
        _ =>
          raise @cf_sys.CfError::from_message(
            "Unexpected AuthenticationSASLContinue outside SCRAM handshake",
          )
      }
      let parsed = parse_scram_server_first(server_first_raw, nonce)
      let (client_final, expected_sig) = scram_compute_client_final(
        password~,
        client_first_bare=bare,
        server_first_raw~,
        server_first=parsed,
      )
      scram.expected_server_sig = Some(expected_sig)
      (self.transport.write)(
        encode_sasl_response(@cf_sys.encode_utf8(client_final)),
      )
      false
    }
    SaslFinal(server_final_raw) =>
      match scram.expected_server_sig {
        Some(expected) => {
          verify_scram_server_final(server_final_raw, expected)
          scram.verified = true
          false
        }
        None =>
          raise @cf_sys.CfError::from_message(
            "Unexpected AuthenticationSASLFinal outside SCRAM handshake",
          )
      }
    Unsupported(code) =>
      raise @cf_sys.CfError::from_message(
        "Unsupported PostgreSQL authentication method code: \{code}",
      )
  }
}

///|
async fn Client::handshake(
  self : Client,
  user~ : String,
  password~ : String,
  database~ : String,
  application_name~ : String,
) -> Unit raise Error {
  (self.transport.write)(
    encode_startup_message(user~, database~, application_name~),
  )
  let scram : ScramSession = {
    client_nonce: None,
    client_first_bare: None,
    expected_server_sig: None,
    verified: false,
  }
  let mut authed = false

  while true {
    let (tag, payload) = self.reader.read_message()
    match tag {
      b'R' =>
        if self.handle_auth_request(payload, user, password, scram) {
          authed = true
        }
      b'S' => {
        let (k, v) = decode_parameter_status(payload)
        self.server_params[k] = v
      }
      b'K' => {
        let (pid, _secret) = decode_backend_key_data(payload)
        self.backend_pid = pid
      }
      b'N' | b'A' => ()
      b'Z' => {
        self.tx_status = decode_ready_for_query(payload)
        if !authed {
          raise @cf_sys.CfError::from_message(
            "PostgreSQL server sent ReadyForQuery before AuthenticationOk",
          )
        }
        return
      }
      b'E' => raise decode_error_response(payload)
      other =>
        raise @cf_sys.CfError::from_message(
          "Unexpected PostgreSQL startup message tag: \{other.to_int()}",
        )
    }
  }
}

///|
async fn Client::run_extended_query(
  self : Client,
  pg_sql : String,
  params : Array[@cf_sys.SqlValue],
) -> PgResult raise Error {
  if self.closed {
    raise @cf_sys.CfError::from_message("PostgreSQL client is closed")
  }
  let op_name = extract_sql_operation(pg_sql)
  with_pg_span(
    self.trace,
    self.host,
    self.port,
    self.database,
    op_name,
    Some(pg_sql),
    fn(span, result : PgResult) {
      let _ = span.set_attr("db.response.returned_rows", result.row_count) catch {
        _ => ()
      }
    },
    async fn() {
      let wire = encode_extended_query_pipeline(pg_sql, params)
      (self.transport.write)(wire)
      let mut columns : Array[PgColumn] = []
      let rows : Array[Array[@json.Json]] = []
      let mut command_tag = ""
      let mut pg_error : PgError? = None

      while true {
        let msg = Some(self.reader.read_message()) catch {
          err =>
            // If we already received a FATAL ErrorResponse and the server
            // immediately closed the socket without sending ReadyForQuery,
            // surface the structured PgError instead of an EOF error.
            match pg_error {
              Some(pe) => {
                self.closed = true
                raise pe
              }
              None => raise err
            }
        }
        let (tag, payload) = match msg {
          Some(pair) => pair
          None => break
        }
        match tag {
          b'1' | b'2' | b'3' | b't' | b'n' | b'I' => ()
          b'T' => columns = decode_row_description(payload)
          b'D' => rows.push(decode_data_row(payload, columns))
          b'C' => command_tag = decode_command_complete(payload)
          b'S' => {
            let (k, v) = decode_parameter_status(payload)
            self.server_params[k] = v
          }
          b'N' | b'A' => ()
          b'E' => {
            let err = decode_error_response(payload)
            if pg_error is None {
              pg_error = Some(err)
            }
          }
          b'Z' => {
            self.tx_status = decode_ready_for_query(payload)
            break
          }
          _ => ()
        }
      }

      match pg_error {
        Some(err) => raise err
        None => {
          let row_count = if rows.length() > 0 {
            rows.length()
          } else {
            parse_command_tag_rows(command_tag)
          }
          { columns, rows, row_count, command_tag, }
        }
      }
    },
  )
}

///|
fn normalize_raw_sql(sql : String, params : Array[@cf_sys.SqlValue]) -> String {
  if params.length() > 0 && !has_pg_positional_param(sql) {
    let (rewritten, count) = rewrite_sql_placeholders(sql)
    if count == params.length() {
      return rewritten
    }
  }
  sql
}

///|
/// Execute a parameterized `@workers.SqlQuery` (reusing `<+` template syntax),
/// validating interpolation safety and rewriting `?` placeholders into
/// PostgreSQL `$1, $2, ...` positional parameters.
pub async fn Client::query(
  self : Client,
  q : @cf_sys.SqlQuery,
) -> PgResult raise Error {
  q.validate()
  let (pg_sql, _) = rewrite_sql_placeholders(q.sql())
  self.run_extended_query(pg_sql, q.params())
}

///|
/// Execute a mutating or DDL `@workers.SqlQuery`.
pub async fn Client::exec(
  self : Client,
  q : @cf_sys.SqlQuery,
) -> PgResult raise Error {
  self.query(q)
}

///|
/// Execute a mutating or DDL `@workers.SqlQuery` and return the number of
/// affected rows (`PgResult::row_count`).
pub async fn Client::execute(
  self : Client,
  q : @cf_sys.SqlQuery,
) -> Int32 raise Error {
  self.query(q).row_count
}

///|
/// Execute a `@workers.SqlQuery` and decode every returned row into `T`.
pub async fn[T : @json.FromJson] Client::query_as(
  self : Client,
  q : @cf_sys.SqlQuery,
) -> Array[T] raise Error {
  self.query(q).rows_as()
}

///|
/// Execute a `@workers.SqlQuery` and decode the first returned row into `T?`.
pub async fn[T : @json.FromJson] Client::first_as(
  self : Client,
  q : @cf_sys.SqlQuery,
) -> T? raise Error {
  self.query(q).first_as()
}

///|
/// Execute a `@workers.SqlQuery` and decode the first returned row into `T`,
/// raising `PgError` with SQLSTATE `P0002` (`no_data_found`) if zero rows were
/// returned.
pub async fn[T : @json.FromJson] Client::one_as(
  self : Client,
  q : @cf_sys.SqlQuery,
) -> T raise Error {
  match self.first_as(q) {
    Some(row) => row
    None =>
      raise PgError(
        message="Expected at least one row, got 0 rows",
        code="P0002",
        severity="ERROR",
        detail=None,
        hint=None,
        constraint=None,
        schema=None,
        table=None,
        column=None,
        datatype=None,
      )
  }
}

///|
/// Execute a raw PostgreSQL SQL query string with optional typed parameters.
///
/// Accepts native PostgreSQL `$1, $2, ...` placeholders (preserving JSONB `?`
/// operators untouched) and also rewrites `?` placeholders when no `$n`
/// placeholder is present and the `?` count matches `params.length()`.
pub async fn Client::query_sql(
  self : Client,
  sql : String,
  params~ : Array[@cf_sys.SqlValue] = [],
) -> PgResult raise Error {
  let pg_sql = normalize_raw_sql(sql, params)
  self.run_extended_query(pg_sql, params)
}

///|
/// Execute a raw PostgreSQL SQL command with optional typed parameters.
pub async fn Client::exec_sql(
  self : Client,
  sql : String,
  params~ : Array[@cf_sys.SqlValue] = [],
) -> PgResult raise Error {
  self.query_sql(sql, params~)
}

///|
/// Run `f(self)` inside a PostgreSQL transaction (`BEGIN` -> `f(self)` ->
/// `COMMIT`), automatically issuing `ROLLBACK` if `f` raises an error.
///
/// If `self.in_transaction()` is already `true`, automatically uses a unique
/// `SAVEPOINT mf_sp_<n>` / `RELEASE SAVEPOINT mf_sp_<n>` /
/// `ROLLBACK TO SAVEPOINT mf_sp_<n>` instead of issuing a duplicate `BEGIN`.
///
/// Raises `PgError` with SQLSTATE `25P02` if `COMMIT` does not complete with
/// command tag `"COMMIT"` (for example, when PostgreSQL silently answers
/// `"ROLLBACK"` because a caught error left the transaction aborted).
///
/// On rollback, the `TRANSACTION` tracing span records
/// `db.transaction.rolled_back = true`. Only `PgError` and `@cf_sys.CfError`
/// mark the span as an OTel error; user-domain/HTTP errors thrown to abort a
/// transaction do not set error status or record an exception event.
pub async fn[T] Client::transaction(
  self : Client,
  f : async (Client) -> T raise Error,
) -> T raise Error {
  let rolled_back : Ref[Bool] = { val: false, }
  with_pg_span(
    self.trace,
    self.host,
    self.port,
    self.database,
    "TRANSACTION",
    None,
    fn(_span, _res : T) { () },
    on_error=fn(span, err) {
      record_tx_span_error(span, err, rolled_back.val)
    },
    async fn() {
      let is_nested = self.in_transaction()
      let (begin_sql, commit_sql, rollback_sql) = if is_nested {
        self.savepoint_seq = self.savepoint_seq + 1
        let sp = "mf_sp_\{self.savepoint_seq}"
        (
          "SAVEPOINT \{sp}",
          "RELEASE SAVEPOINT \{sp}",
          "ROLLBACK TO SAVEPOINT \{sp}",
        )
      } else {
        ("BEGIN", "COMMIT", "ROLLBACK")
      }
      let _ = self.run_extended_query(begin_sql, [])
      let outcome : Result[T, Error] = Ok(f(self)) catch { err => Err(err) }
      match outcome {
        Ok(res) => {
          let commit_res = self.run_extended_query(commit_sql, [])
          if (!is_nested && commit_res.command_tag != "COMMIT") ||
            (is_nested && commit_res.command_tag == "ROLLBACK") {
            rolled_back.val = true
            raise PgError(
              message="PostgreSQL transaction was rolled back instead of committed (command tag: \{commit_res.command_tag})",
              code="25P02",
              severity="ERROR",
              detail=None,
              hint=None,
              constraint=None,
              schema=None,
              table=None,
              column=None,
              datatype=None,
            )
          }
          res
        }
        Err(err) => {
          rolled_back.val = true
          let _ = self.run_extended_query(rollback_sql, []) catch {
            _ => { columns: [], rows: [], row_count: 0, command_tag: "", }
          }
          raise err
        }
      }
    },
  )
}

///|
/// Gracefully close the PostgreSQL connection by sending `Terminate` ('X') and
/// closing the underlying TCP socket. Idempotent and never raises.
pub async fn Client::close(self : Client) -> Unit noraise {
  if self.closed {
    return
  }
  self.closed = true
  (self.transport.write)(encode_terminate()) catch {
    _ => ()
  }
  (self.transport.close)() catch {
    _ => ()
  }
}
