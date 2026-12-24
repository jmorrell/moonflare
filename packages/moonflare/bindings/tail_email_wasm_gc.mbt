///|
fn parse_i64_string(raw : String) -> Int64 {
  let s = raw.trim()
  let len = s.length()
  if len == 0 {
    return 0L
  }
  let mut idx = 0
  let mut neg = false
  if s[0] == '-' {
    neg = true
    idx = 1
  } else if s[0] == '+' {
    idx = 1
  }
  let mut acc : Int64 = 0L
  while idx < len {
    let ch = s[idx]
    if ch < '0' || ch > '9' {
      return 0L
    }
    acc = acc * 10L + (ch.to_int() - 48).to_int64()
    idx = idx + 1
  }
  if neg {
    -acc
  } else {
    acc
  }
}

///|
fn json_i64_or_zero(j : Json?) -> Int64 {
  match j {
    Some(Number(n, ..)) => n.to_int64()
    Some(String(s)) => parse_i64_string(s)
    _ => 0L
  }
}

///|
fn obj_json_array_or_empty(
  obj : Map[String, Json],
  key : String,
) -> Array[Json] {
  match obj.get(key) {
    Some(Array(items)) => items
    _ => []
  }
}

///|
fn obj_string_alias(
  obj : Map[String, Json],
  primary : String,
  fallback : String,
) -> String? {
  match obj.get(primary) {
    Some(String(s)) => Some(s)
    _ =>
      match obj.get(fallback) {
        Some(String(s)) => Some(s)
        _ => None
      }
  }
}

///|
fn tail_event_from_json(j : Json) -> TailEvent {
  match j {
    Object(obj) => {
      let script_name = obj_string_alias(obj, "scriptName", "script_name")
      let outcome = obj_get_string_or(obj, "outcome", "")
      let event_timestamp = json_i64_or_zero(obj.get("eventTimestamp"))
      let logs = obj_json_array_or_empty(obj, "logs")
      let exceptions = obj_json_array_or_empty(obj, "exceptions")
      {
        script_name,
        outcome,
        event_timestamp,
        logs,
        exceptions,
        raw: Json::object(obj),
      }
    }
    _ => {
      script_name: None,
      outcome: "",
      event_timestamp: 0L,
      logs: [],
      exceptions: [],
      raw: j,
    }
  }
}

///|
pub fn on_tail(
  handler : async (
    Array[TailEvent],
    @runtime.Env,
    @runtime.ExecutionContext,
  ) -> Unit raise Error,
) -> Unit {
  @transport.register_raw_tail(async fn(payload, task_id, props) {
    let env = @runtime.Env::new()
    let ctx = @runtime.ExecutionContext::new(task_id, props~)
    let root = decode_event_meta(payload.meta)
    let events : Array[TailEvent] = []
    match root.get("events") {
      Some(Array(items)) =>
        for item in items {
          events.push(tail_event_from_json(item))
        }
      _ => ()
    }
    handler(events, env, ctx)
    let out = meta_map()
    out.set("ok", Json::boolean(true))
    { meta: @runtime.stringify_json(Json::object(out)), body: b"" }
  })
}

///|
pub fn on_email(
  handler : async (
    EmailMessage,
    @runtime.Env,
    @runtime.ExecutionContext,
  ) -> Unit raise Error,
) -> Unit {
  @transport.register_raw_email(async fn(payload, task_id, props) {
    let env = @runtime.Env::new()
    let ctx = @runtime.ExecutionContext::new(task_id, props~)
    let obj = decode_event_meta(payload.meta)
    let headers = match obj.get("headers") {
      Some(j) => pairs_from_json(j)
      None => []
    }
    let raw_size = obj_get_int_or(obj, "rawSize", payload.body.length())
    let msg : EmailMessage = {
      from: obj_get_string_or(obj, "from", ""),
      to: obj_get_string_or(obj, "to", ""),
      headers,
      raw: payload.body,
      raw_size,
      reject_reason: None,
      forward_to: None,
    }
    handler(msg, env, ctx)
    let out = meta_map()
    match msg.reject_reason {
      Some(reason) => out.set("reject", Json::string(reason))
      None => out.set("reject", Json::null())
    }
    match msg.forward_to {
      Some(rcpt) => out.set("forward", Json::string(rcpt))
      None => out.set("forward", Json::null())
    }
    { meta: @runtime.stringify_json(Json::object(out)), body: b"" }
  })
}
