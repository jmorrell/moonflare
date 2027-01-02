///|
const MAX_TRACE_SQL_LEN : Int32 = 2048

///|
fn try_get_tracing() -> @cf_sys.Tracing? {
  let t = @cf_sys.tracing() catch { _ => return None }
  Some(t)
}

///|
fn apply_pg_span_attributes(
  span : @cf_sys.Span,
  host : String,
  port : Int32,
  database : String,
  op_name : String,
  query_text : String?,
) -> Unit {
  let _ = try {
    let _ = span
      ..set_attr("db.system", "postgresql")
      ..set_attr("db.namespace", database)
      ..set_attr("db.operation.name", op_name)
      ..set_attr("server.address", host)
      ..set_attr("server.port", port)
    match query_text {
      Some(sql) =>
        span.set_attr("db.query.text", truncate_sql(sql, MAX_TRACE_SQL_LEN))
      None => ()
    }
  } catch {
    _ => ()
  }
}

///|
fn record_pg_span_error(span : @cf_sys.Span, err : Error) -> Unit {
  let _ = try {
    match err {
      PgError(message~, code~, ..) => {
        if code.length() > 0 {
          span.set_attr("db.response.status_code", code)
        }
        let _ = span
          ..record_exception(message)
          ..set_status({
            code: @cf_sys.TracingSpanStatusCode::Error,
            message: Some(message),
          })
      }
      other => {
        let msg = "\{other}"
        let _ = span
          ..record_exception(msg)
          ..set_status({
            code: @cf_sys.TracingSpanStatusCode::Error,
            message: Some(msg),
          })
      }
    }
  } catch {
    _ => ()
  }
}

///|
/// Execute `work` inside an active Cloudflare OpenTelemetry span named
/// `"postgresql <op_name>"` when `enabled == true` and `@workers.tracing()` is
/// available. Degrades gracefully to direct execution outside `workerd`.
async fn[T] with_pg_span(
  enabled : Bool,
  host : String,
  port : Int32,
  database : String,
  op_name : String,
  query_text : String?,
  on_result : (@cf_sys.Span, T) -> Unit,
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
  let span_name = "postgresql " + op_name
  tracing.start_active_span_async(span_name, async fn(span) {
    entered.val = true
    apply_pg_span_attributes(span, host, port, database, op_name, query_text)
    let outcome : Result[T, Error] = Ok(work()) catch { err => Err(err) }
    match outcome {
      Ok(res) => {
        on_result(span, res)
        res
      }
      Err(err) => {
        record_pg_span_error(span, err)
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
