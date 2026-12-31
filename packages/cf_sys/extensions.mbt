///|
/// NOTE (Stage-1 zero-config prototype):
/// Handwritten extension wrappers that depended on old `manifest.json` method
/// names, constructors, `optionStructOverrides`, or `extraOptionStructs`
/// (`KVNamespace::{get_as,put_value,get_bytes,put_bytes}`,
/// `D1PreparedStatement::{bind_js,bind_typed,bind_values,bind_one,first_as}`,
/// `WorkflowInstance::send_event_value`, `D1Result::rows_as`,
/// `R2Bucket::{put_text,put_bytes,get_text,get_bytes,list_raw}`,
/// `R2ObjectBody::read_bytes`, `Queue::{send_js,send_bytes,send_value}`,
/// `Ai::{run_raw,run_bytes}`, `RateLimit::is_allowed`,
/// `Cache::{match_url,put_url,delete_url}`, `{Request,Response}::read_bytes`,
/// `Fetcher::fetch_url`, `AiSearchInstance::search_query`,
/// `AnalyticsSQLBinding::query_sql`, `AwsCredentialBinding::handle_response`)
/// are temporarily omitted on `proto/cf-sys-v2-zero-config` so the raw
/// generated Stage-1 `cf_sys` surface can be inspected directly.

///|
/// A dynamically typed SQLite cell or bind parameter value mapping 1-to-1 to
/// SQLite's five storage classes (`NULL`, `INTEGER`, `REAL`, `TEXT`, `BLOB`).
#derive(Eq, Debug)
pub(all) enum SqlValue {
  Null
  Int(Int64)
  Real(Double)
  Text(String)
  Blob(Bytes)
}

///|
/// Construct a `SqlValue::Int` from a 32-bit `Int`.
pub fn SqlValue::from_int(value : Int) -> SqlValue {
  SqlValue::Int(value.to_int64())
}

///|
/// Construct a SQLite integer (`1L` / `0L`) `SqlValue` from a `Bool`.
pub fn SqlValue::from_bool(value : Bool) -> SqlValue {
  SqlValue::Int(if value { 1L } else { 0L })
}

///|
/// Return `true` if this SQL value is `SqlValue::Null`.
pub fn SqlValue::is_null(self : SqlValue) -> Bool {
  self is Null
}

///|
/// Extract an `Int64` if this value is `SqlValue::Int`.
pub fn SqlValue::as_int(self : SqlValue) -> Int64? {
  match self {
    Int(i) => Some(i)
    _ => None
  }
}

///|
/// Extract a `Double` if this value is `SqlValue::Real`.
///
/// Preserves strict SQLite storage-class separation: returns `None` for
/// `SqlValue::Int` (use `as_int()` for integer columns). Note that on
/// Cloudflare's JS SQLite bridge (`workerd`), integral `REAL` values such as
/// `3.0` arrive as JS safe-integer numbers and decode as `SqlValue::Int(3L)`.
pub fn SqlValue::as_real(self : SqlValue) -> Double? {
  match self {
    Real(r) => Some(r)
    _ => None
  }
}

///|
/// Extract a `String` if this value is `SqlValue::Text`.
pub fn SqlValue::as_text(self : SqlValue) -> String? {
  match self {
    Text(s) => Some(s)
    _ => None
  }
}

///|
/// Extract raw `Bytes` if this value is `SqlValue::Blob`.
pub fn SqlValue::as_blob(self : SqlValue) -> Bytes? {
  match self {
    Blob(b) => Some(b)
    _ => None
  }
}

///|
/// Project a `SqlValue` into a `Json` value:
/// - `Null` -> `Json::null()`
/// - `Int(i)` -> `Json::number(i.to_double())`
/// - `Real(r)` -> `Json::number(r)`
/// - `Text(s)` -> `Json::string(s)`
/// - `Blob(b)` -> `Json::array` of unsigned byte integers (`0..255`), keeping
///   binary blobs distinct from `Text` strings in JSON output.
pub fn SqlValue::to_json(self : SqlValue) -> Json {
  match self {
    Null => Json::null()
    Int(i) => Json::number(i.to_double())
    Real(r) => Json::number(r)
    Text(s) => Json::string(s)
    Blob(b) => {
      let arr : Array[Json] = Array(capacity=b.length())
      for i = 0; i < b.length(); i = i + 1 {
        arr.push(Json::number(b[i].to_int().to_double()))
      }
      Json::array(arr)
    }
  }
}

///|
/// Convert a `Json` value into a `SqlValue` for migrating JSON parameters or
/// values into typed SQL calls:
/// - `Null` -> `SqlValue::Null`
/// - `True` / `False` -> `SqlValue::Int(1L)` / `SqlValue::Int(0L)`
/// - `Number` -> `SqlValue::Int` when exact `Int64` (via `repr`) or within the
///   IEEE-754 safe-integer range (`±(2^53 - 1)`), otherwise `SqlValue::Real`
/// - `String(s)` -> `SqlValue::Text(s)`
/// - `Array` / `Object` -> `SqlValue::Text` containing serialized JSON
pub fn SqlValue::from_json(value : Json) -> SqlValue {
  match value {
    Null => SqlValue::Null
    True => SqlValue::Int(1L)
    False => SqlValue::Int(0L)
    Number(n, repr~) => {
      match repr {
        Some(raw) => {
          let parsed : Int64? = Some(@string.parse_int64(raw, radix=10)) catch {
            _ => None
          }
          match parsed {
            Some(i) => return SqlValue::Int(i)
            None => ()
          }
        }
        None => ()
      }
      if !n.is_nan() &&
        !n.is_inf() &&
        n.trunc() == n &&
        n >= -9007199254740991.0 &&
        n <= 9007199254740991.0 {
        SqlValue::Int(n.to_int64())
      } else {
        SqlValue::Real(n)
      }
    }
    String(s) => SqlValue::Text(s)
    Array(_) | Object(_) => SqlValue::Text(value.stringify())
  }
}
