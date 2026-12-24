///|
#derive(Debug)
pub(all) suberror HostError {
  HostError(String)
}

///|
/// Return the underlying error message.
pub fn HostError::message(self : HostError) -> String {
  match self {
    HostError(msg) => msg
  }
}

///|
/// Return the error message as a `String`.
pub fn HostError::to_string(self : HostError) -> String {
  self.message()
}

///|
pub impl Show for HostError with output(self, logger) {
  logger.write_string(self.message())
}

///|
pub(all) struct HostResponse {
  meta : String
  body : Bytes
}

///|
pub(all) struct PlatformTransport {
  read_in_meta : () -> String
  read_in_body : () -> Bytes
  host_call : (Int32, String, String, Bytes) -> Unit
  host_call_sync : (String, String, Bytes) -> Result[HostResponse, String]
  task_done : (Int32, Int32, String, Bytes) -> Unit
}

///|
async fn[T, E : Error] suspend(
  f : ((T) -> Unit, (E) -> Unit) -> Unit,
) -> T raise E = "%async.suspend"

///|
fn run_async_raw(f : async () -> Unit noraise) -> Unit = "%async.run"

///|
/// Run an async block (primarily for unit tests).
pub fn run_async_for_test(f : async () -> Unit noraise) -> Unit {
  run_async_raw(f)
}

///|
/// Lightweight ASCII base-10 signed integer parser (avoids pulling in strconv tables).
pub fn parse_int(raw : String) -> Int? {
  let s = raw.trim()
  let len = s.length()
  if len == 0 {
    return None
  }
  let mut idx = 0
  let mut neg = false
  let first = s[0]
  if first == '-' {
    neg = true
    idx = 1
  } else if first == '+' {
    idx = 1
  }
  if idx >= len {
    return None
  }
  let mut acc : Int64 = 0L
  while idx < len {
    let ch = s[idx]
    if ch < '0' || ch > '9' {
      return None
    }
    acc = acc * 10L + (ch.to_int() - 48).to_int64()
    if !neg && acc > 2147483647L {
      return None
    }
    if neg && acc > 2147483648L {
      return None
    }
    idx = idx + 1
  }
  if neg {
    Some((-acc).to_int())
  } else {
    Some(acc.to_int())
  }
}
