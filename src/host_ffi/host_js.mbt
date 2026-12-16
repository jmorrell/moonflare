///|
/// On the native JS target, bindings and HTTP interact with V8/Cloudflare APIs
/// directly without a host transport shim, so `install()` is a no-op.
pub fn install() -> Unit {
  ()
}
