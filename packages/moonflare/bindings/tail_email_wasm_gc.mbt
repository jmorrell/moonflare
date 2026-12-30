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
  if idx >= len {
    return 0L
  }
  // Fast path for pure integer digits (preserves full 64-bit precision).
  let mut all_digits = true
  let mut acc : Int64 = 0L
  let mut i = idx
  while i < len {
    let ch = s[i]
    if ch < '0' || ch > '9' {
      all_digits = false
      break
    }
    acc = acc * 10L + (ch.to_int() - 48).to_int64()
    i = i + 1
  }
  if all_digits {
    return if neg { -acc } else { acc }
  }
  // Decimal and/or scientific numeric string (e.g. "1700000000000.5", "1.7e12").
  let int_start = idx
  let mut pos = idx
  while pos < len && s[pos] >= '0' && s[pos] <= '9' {
    pos = pos + 1
  }
  let int_end = pos
  let mut frac_start = pos
  let mut frac_end = pos
  if pos < len && s[pos] == '.' {
    pos = pos + 1
    frac_start = pos
    while pos < len && s[pos] >= '0' && s[pos] <= '9' {
      pos = pos + 1
    }
    frac_end = pos
  }
  if int_end == int_start && frac_end == frac_start {
    return 0L
  }
  let exp_start = pos
  if pos < len && (s[pos] == 'e' || s[pos] == 'E') {
    pos = pos + 1
    if pos < len && (s[pos] == '+' || s[pos] == '-') {
      pos = pos + 1
    }
    let exp_digits_start = pos
    while pos < len && s[pos] >= '0' && s[pos] <= '9' {
      pos = pos + 1
    }
    if pos == exp_digits_start {
      return 0L
    }
  }
  if pos != len {
    return 0L
  }
  // Normalize into strict JSON number syntax (strip leading '+' and redundant leading zeros).
  let buf = StringBuilder()
  if neg {
    buf.write_char('-')
  }
  if int_end == int_start {
    buf.write_char('0')
  } else {
    let mut nz = int_start
    while nz + 1 < int_end && s[nz] == '0' {
      nz = nz + 1
    }
    for p = nz; p < int_end; p = p + 1 {
      buf.write_char(Int::unsafe_to_char(s[p].to_int()))
    }
  }
  if frac_end > frac_start {
    buf.write_char('.')
    for p = frac_start; p < frac_end; p = p + 1 {
      buf.write_char(Int::unsafe_to_char(s[p].to_int()))
    }
  }
  if pos > exp_start {
    for p = exp_start; p < pos; p = p + 1 {
      buf.write_char(Int::unsafe_to_char(s[p].to_int()))
    }
  }
  let parsed : Json? = Some(@json.parse(buf.to_string())) catch { _ => None }
  match parsed {
    Some(Number(n, ..)) =>
      if n.is_nan() || n.is_inf() {
        0L
      } else {
        n.to_int64()
      }
    _ => 0L
  }
}

///|
fn json_i64_or_zero(j : Json?) -> Int64 {
  match j {
    Some(Number(n, ..)) =>
      if n.is_nan() || n.is_inf() {
        0L
      } else {
        n.to_int64()
      }
    Some(String(s)) => parse_i64_string(s)
    _ => 0L
  }
}

///|
fn obj_json_first_non_null(
  obj : Map[String, Json],
  k1 : String,
  k2 : String,
  k3 : String,
) -> Json? {
  match obj.get(k1) {
    Some(Null) | None =>
      match obj.get(k2) {
        Some(Null) | None =>
          match obj.get(k3) {
            Some(Null) | None => None
            other => other
          }
        other => other
      }
    other => other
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
      let event_timestamp = json_i64_or_zero(
        obj_json_first_non_null(
          obj, "eventTimestamp", "event_timestamp", "timestamp",
        ),
      )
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
    { meta: @runtime.stringify_json({ "ok": true }), body: b"" }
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
    {
      meta: @runtime.stringify_json({
        "reject": opt_string_json(msg.reject_reason),
        "forward": opt_string_json(msg.forward_to),
      }),
      body: b"",
    }
  })
}
