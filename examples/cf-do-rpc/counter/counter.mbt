///|
/// Durable Object defined in its own MoonBit package (`counter/`).
/// Re-exported from `worker.mbt` via `pub using @counter { type Counter }`.
pub struct Counter {
  ctx : @bindings.DurableObjectContext
  env : @runtime.Env
  mut in_memory_calls : Int32
}

///|
/// Explicit opt-in: marks `Counter` as a Cloudflare Durable Object and
/// initializes per-instance state.
pub impl @bindings.DurableObject for Counter with init(ctx, env) {
  { ctx, env, in_memory_calls: 0 }
}

///|
/// Workers RPC method: increment the persisted counter by `amount`.
pub async fn Counter::increment(
  self : Counter,
  amount : Int32,
) -> Int32 raise Error {
  self.in_memory_calls = self.in_memory_calls + 1
  let current = match self.ctx.storage.get("count") {
    Some(Number(n, ..)) => n.to_int()
    _ => 0
  }
  let next = current + amount
  self.ctx.storage.put("count", Json::number(next.to_double()))
  next
}

///|
/// Workers RPC method: return the persisted counter value.
pub async fn Counter::get_count(self : Counter) -> Int32 raise Error {
  match self.ctx.storage.get("count") {
    Some(Number(n, ..)) => n.to_int()
    _ => 0
  }
}

///|
/// Workers RPC method: return both persisted and in-memory state + env var.
pub async fn Counter::get_stats(
  self : Counter,
  label : String,
) -> Json raise Error {
  let count = self.get_count()
  let tag = match (self.env.var_opt("ENV_TAG") catch { _ => None }) {
    Some(v) => v
    None => "default"
  }
  let out : Map[String, Json] = Map([])
  out.set("label", Json::string(label))
  out.set("count", Json::number(count.to_double()))
  out.set("in_memory_calls", Json::number(self.in_memory_calls.to_double()))
  out.set("env_tag", Json::string(tag))
  Json::object(out)
}

///|
/// Durable Object alarm lifecycle hook: reset the counter to zero.
pub impl @bindings.DurableObject for Counter with alarm(self) {
  self.ctx.storage.put("count", Json::number(0.0))
}

///|
/// Mark read-only RPC methods safe for automatic retry via `cloudflare:durable-objects`.
pub impl @bindings.DurableObject for Counter with retryable_methods(_self) {
  ["get_count", "get_stats"]
}
