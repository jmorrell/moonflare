///|
/// Durable Object defined in its own MoonBit package (`counter/`).
/// Re-exported from `src/worker.mbt` via `pub using @counter { type Counter }`.
pub struct Counter {
  ctx : @workers.DurableObjectContext
  env : @workers.Env
  mut in_memory_calls : Int
}

///|
/// Initializes per-instance Durable Object state (`Counter` opts into
/// `@workers.DurableObject` via its `alarm` and `configure` trait impls below).
pub fn Counter::init(
  ctx : @workers.DurableObjectContext,
  env : @workers.Env,
) -> Counter {
  { ctx, env, in_memory_calls: 0 }
}

///|
/// Workers RPC method: increment the persisted counter by `amount`.
pub async fn Counter::increment(
  self : Counter,
  amount : Int,
) -> Int raise Error {
  self.in_memory_calls = self.in_memory_calls + 1
  let next = self.get_count() + amount
  self.ctx.storage.put_value("count", next)
  next
}

///|
/// Workers RPC method: return the persisted counter value.
pub async fn Counter::get_count(self : Counter) -> Int raise Error {
  self.ctx.storage.get_as("count").unwrap_or(0)
}

///|
/// Workers RPC method: return both persisted and in-memory state + env var.
pub async fn Counter::get_stats(
  self : Counter,
  label : String,
) -> Json raise Error {
  let count = self.get_count()
  let tag = self.env.var_opt("ENV_TAG").unwrap_or("default")
  {
    "label": label,
    "count": count,
    "in_memory_calls": self.in_memory_calls,
    "env_tag": tag,
  }
}

///|
/// Durable Object alarm lifecycle hook: reset the counter to zero.
pub impl @workers.DurableObject for Counter with alarm(self) {
  self.ctx.storage.put_value("count", 0)
}

///|
/// Mark read-only RPC methods safe for automatic retry via `cloudflare:durable-objects`.
pub impl @workers.DurableObject for Counter with configure(cfg) {
  cfg.retryable((Counter::get_count, Counter::get_stats))
}
