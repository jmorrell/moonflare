///|
/// Implement this trait on a `pub struct` to export it as a Cloudflare
/// `WorkerEntrypoint` via `moonflare/vite`. Define the RPC methods as normal
/// `pub [async] fn MyService::<method>(...)` methods.
pub(open) trait WorkerEntrypoint {
  init(@runtime.ExecutionContext, @runtime.Env) -> Self
}

///|
pub struct ServiceFetcher {
  binding : String
  priv env : @runtime.Env
  priv export_ctx : @runtime.ExecutionContext?
  priv export_name : String?
  priv props : Json?
}

///|
pub fn service(env : @runtime.Env, binding : String) -> ServiceFetcher {
  {
    binding,
    env,
    export_ctx: None,
    export_name: None,
    props: None,
  }
}

///|
pub fn assets(
  env : @runtime.Env,
  binding~ : String = "ASSETS",
) -> ServiceFetcher {
  {
    binding,
    env,
    export_ctx: None,
    export_name: None,
    props: None,
  }
}

///|
pub struct Cache {
  priv name : String?
}

///|
pub fn cache_default() -> Cache {
  { name: None }
}

///|
pub struct Ai {
  binding : String
  priv env : @runtime.Env
}

///|
pub fn ai(env : @runtime.Env, binding~ : String = "AI") -> Ai {
  { binding, env, }
}

///|
pub(all) struct VectorizeVector {
  id : String
  values : Array[Double]
  namespace_ : String?
  metadata : Json?
}

///|
pub(all) struct VectorizeMatch {
  id : String
  score : Double
  values : Array[Double]?
  metadata : Json?
}

///|
pub struct VectorizeIndex {
  binding : String
  priv env : @runtime.Env
}

///|
pub fn vectorize(env : @runtime.Env, binding : String) -> VectorizeIndex {
  { binding, env, }
}

///|
fn double_array_to_json(values : Array[Double]) -> Json {
  let out : Array[Json] = []
  for value in values {
    out.push(Json::number(value))
  }
  Json::array(out)
}

///|
fn vectorize_vector_to_json(v : VectorizeVector) -> Json {
  let m : Map[String, Json] = Map([])
  m.set("id", Json::string(v.id))
  m.set("values", double_array_to_json(v.values))
  match v.namespace_ {
    Some(ns) => m.set("namespace", Json::string(ns))
    None => ()
  }
  match v.metadata {
    Some(metadata) => m.set("metadata", metadata)
    None => ()
  }
  Json::object(m)
}

///|
fn json_double_array_opt(j : Json) -> Array[Double]? {
  match j {
    Array(items) => {
      let out : Array[Double] = []
      for item in items {
        match item {
          Number(n, ..) => out.push(n)
          _ => ()
        }
      }
      Some(out)
    }
    _ => None
  }
}

///|
fn vectorize_vector_from_json(j : Json) -> VectorizeVector {
  match j {
    Object(obj) => {
      let id = match obj.get("id") {
        Some(String(s)) => s
        _ => ""
      }
      let values = match obj.get("values") {
        Some(v) =>
          match json_double_array_opt(v) {
            Some(items) => items
            None => []
          }
        None => []
      }
      let namespace_ = match obj.get("namespace") {
        Some(String(ns)) => Some(ns)
        _ => None
      }
      let metadata = match obj.get("metadata") {
        Some(Null) => None
        Some(v) => Some(v)
        None => None
      }
      { id, values, namespace_, metadata }
    }
    _ => { id: "", values: [], namespace_: None, metadata: None }
  }
}

///|
fn vectorize_match_from_json(j : Json) -> VectorizeMatch {
  match j {
    Object(obj) => {
      let id = match obj.get("id") {
        Some(String(s)) => s
        _ => ""
      }
      let score = match obj.get("score") {
        Some(Number(n, ..)) => n
        _ => 0.0
      }
      let values = match obj.get("values") {
        Some(v) => json_double_array_opt(v)
        None => None
      }
      let metadata = match obj.get("metadata") {
        Some(Null) => None
        Some(v) => Some(v)
        None => None
      }
      { id, score, values, metadata }
    }
    _ => { id: "", score: 0.0, values: None, metadata: None }
  }
}

///|
fn vectorize_matches_from_json(j : Json) -> Array[VectorizeMatch] {
  let out : Array[VectorizeMatch] = []
  match j {
    Array(items) =>
      for item in items {
        out.push(vectorize_match_from_json(item))
      }
    Object(obj) =>
      match obj.get("matches") {
        Some(Array(items)) =>
          for item in items {
            out.push(vectorize_match_from_json(item))
          }
        _ =>
          match obj.get("result") {
            Some(Array(items)) =>
              for item in items {
                out.push(vectorize_match_from_json(item))
              }
            _ => ()
          }
      }
    _ => ()
  }
  out
}

///|
fn vectorize_vectors_from_json(j : Json) -> Array[VectorizeVector] {
  let out : Array[VectorizeVector] = []
  match j {
    Array(items) =>
      for item in items {
        out.push(vectorize_vector_from_json(item))
      }
    Object(obj) =>
      match obj.get("vectors") {
        Some(Array(items)) =>
          for item in items {
            out.push(vectorize_vector_from_json(item))
          }
        _ =>
          match obj.get("result") {
            Some(Array(items)) =>
              for item in items {
                out.push(vectorize_vector_from_json(item))
              }
            _ => ()
          }
      }
    _ => ()
  }
  out
}

///|
pub(all) struct HyperdriveConfig {
  connection_string : String
  host : String
  port : Int32
  user : String
  password : String
  database : String
}

///|
pub struct Hyperdrive {
  binding : String
  priv env : @runtime.Env
}

///|
pub fn hyperdrive(env : @runtime.Env, binding : String) -> Hyperdrive {
  { binding, env, }
}

///|
pub struct AnalyticsEngine {
  binding : String
  priv env : @runtime.Env
}

///|
pub fn analytics_engine(
  env : @runtime.Env,
  binding : String,
) -> AnalyticsEngine {
  { binding, env, }
}

///|
pub struct RateLimiter {
  binding : String
  priv env : @runtime.Env
}

///|
pub fn rate_limiter(env : @runtime.Env, binding : String) -> RateLimiter {
  { binding, env, }
}

///|
pub(all) struct TailEvent {
  script_name : String?
  outcome : String
  event_timestamp : Int64
  logs : Array[Json]
  exceptions : Array[Json]
  raw : Json
}

///|
pub(all) struct EmailMessage {
  from : String
  to : String
  headers : Array[(String, String)]
  raw : Bytes
  raw_size : Int32
  priv mut reject_reason : String?
  priv mut forward_to : String?
}

///|
pub fn EmailMessage::set_reject(
  self : EmailMessage,
  reason : String,
) -> Unit {
  self.reject_reason = Some(reason)
}

///|
pub fn EmailMessage::forward(self : EmailMessage, rcpt_to : String) -> Unit {
  self.forward_to = Some(rcpt_to)
}
