///|
const MAX_TRACE_SQL_LEN : Int32 = 2048

///|
fn try_get_tracing() -> @cf_sys.Tracing? {
  let t = @cf_sys.tracing() catch { _ => return None }
  Some(t)
}

///|
fn build_query_summary(op_name : String, collection : String?) -> String? {
  if op_name.length() == 0 || op_name == "QUERY" {
    return None
  }
  match collection {
    Some(tbl) => Some(op_name + " " + tbl)
    None => Some(op_name)
  }
}

///|
fn build_span_name(
  summary : String?,
  op_name : String,
  database : String,
) -> String {
  match summary {
    Some(s) => s
    None =>
      if op_name.length() > 0 && database.length() > 0 {
        op_name + " " + database
      } else if op_name.length() > 0 {
        op_name
      } else {
        "postgresql"
      }
  }
}

///|
fn apply_pg_span_attributes(
  span : @cf_sys.Span,
  host : String,
  port : Int32,
  database : String,
  op_name : String,
  collection : String?,
  summary : String?,
  query_text : String?,
) -> Unit {
  let _ = try {
    span.set_attr("db.system.name", "postgresql")
    if database.length() > 0 {
      span.set_attr("db.namespace", database)
    }
    if op_name.length() > 0 {
      span.set_attr("db.operation.name", op_name)
    }
    match collection {
      Some(tbl) => span.set_attr("db.collection.name", tbl)
      None => ()
    }
    match summary {
      Some(s) => span.set_attr("db.query.summary", s)
      None => ()
    }
    match query_text {
      Some(sql) =>
        span.set_attr("db.query.text", truncate_sql(sql, MAX_TRACE_SQL_LEN))
      None => ()
    }
    if host.length() > 0 {
      span.set_attr("server.address", host)
    }
    span.set_attr("server.port", port)
  } catch {
    _ => ()
  }
}

///|
fn record_pg_span_error(span : @cf_sys.Span, err : Error) -> Unit {
  let _ = try {
    let (err_type, msg) = match err {
      PgError(message~, code~, ..) =>
        if code.length() > 0 {
          span.set_attr("db.response.status_code", code)
          (code, message)
        } else {
          ("PgError", message)
        }
      @cf_sys.CfError::_ as cf_err => ("CfError", "\{cf_err}")
      other => ("Error", "\{other}")
    }
    let _ = span
      ..set_attr("error.type", err_type)
      ..record_exception(msg)
      ..set_status({
        code: @cf_sys.TracingSpanStatusCode::Error,
        message: Some(msg),
      })
  } catch {
    _ => ()
  }
}

///|
/// Record the outcome of an aborted `TRANSACTION` span.
///
/// Only actual database/transport failures (`PgError` and `@cf_sys.CfError`)
/// mark the span as an OTel error with an exception event. User-domain or HTTP
/// control-flow errors that intentionally trigger a rollback only set
/// `db.transaction.rolled_back = true`.
fn record_tx_span_error(
  span : @cf_sys.Span,
  err : Error,
  rolled_back : Bool,
) -> Unit {
  if rolled_back {
    let _ = span.set_attr("db.transaction.rolled_back", true) catch { _ => () }
  }
  match err {
    PgError(_) | @cf_sys.CfError::_ => record_pg_span_error(span, err)
    _ => ()
  }
}

///|
/// Execute `work` inside an active Cloudflare OpenTelemetry span following
/// stable OpenTelemetry Database / PostgreSQL client semantic conventions
/// (v1.33+) when `enabled == true` and `@workers.tracing()` is available.
/// Degrades gracefully to direct execution outside `workerd`.
async fn[T] with_pg_span(
  enabled : Bool,
  host : String,
  port : Int32,
  database : String,
  op_name : String,
  query_text : String?,
  on_result : (@cf_sys.Span, T) -> Unit,
  on_error~ : (@cf_sys.Span, Error) -> Unit = record_pg_span_error,
  work : async () -> T raise Error,
) -> T raise Error {
  if !enabled {
    return work()
  }
  let tracing = match try_get_tracing() {
    Some(t) => t
    None => return work()
  }
  let entered : Ref[Bool] = { val: false, }
  let (collection, summary) = match query_text {
    Some(sql) => {
      let coll = extract_sql_collection(sql)
      (coll, build_query_summary(op_name, coll))
    }
    None => (None, None)
  }
  let span_name = build_span_name(summary, op_name, database)
  tracing.start_active_span_async(span_name, async fn(span) {
    entered.val = true
    apply_pg_span_attributes(
      span, host, port, database, op_name, collection, summary, query_text,
    )
    let outcome : Result[T, Error] = Ok(work()) catch { err => Err(err) }
    match outcome {
      Ok(res) => {
        on_result(span, res)
        res
      }
      Err(err) => {
        on_error(span, err)
        raise err
      }
    }
  }) catch {
    err =>
      if entered.val {
        raise err
      } else {
        // `tracing.startActiveSpan` is unavailable in this environment; degrade
        // gracefully without masking the caller's operation.
        work()
      }
  }
}
