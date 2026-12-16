///|
extern "js" fn js_read_in_meta() -> String =
  #| () => globalThis.__mf_in_meta ?? ""

///|
extern "js" fn js_read_in_body() -> Bytes =
  #| () => globalThis.__mf_in_body ?? new Uint8Array(0)

///|
extern "js" fn js_host_call(
  call_id : Int32,
  op : String,
  meta : String,
  body : Bytes,
) -> Unit =
  #| (callId, op, meta, body) => {
  #|   globalThis.__mf_host.hostCall(callId, op, meta, body);
  #| }

///|
extern "js" fn js_task_done(
  task_id : Int32,
  ok : Int32,
  meta : String,
  body : Bytes,
) -> Unit =
  #| (taskId, ok, meta, body) => {
  #|   globalThis.__mf_host.taskDone(taskId, ok, meta, body);
  #| }

///|
/// Install the zero-copy JS host transport into `@runtime`.
pub fn install() -> Unit {
  @runtime.set_platform_transport({
    read_in_meta: js_read_in_meta,
    read_in_body: js_read_in_body,
    host_call: js_host_call,
    task_done: js_task_done,
  })
}
