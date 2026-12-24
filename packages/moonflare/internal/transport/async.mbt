///|
fn run_async_raw(f : async () -> Unit noraise) -> Unit = "%async.run"

///|
/// Execute a `noraise` async closure via MoonBit's CPS runtime intrinsic.
/// Wrapped in a regular function so `%async.run` is never inlined directly
/// into an outer `async` state machine.
pub fn run_async(f : async () -> Unit noraise) -> Unit {
  run_async_raw(f)
}
