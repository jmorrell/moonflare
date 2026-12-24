///|
pub extern "js" fn js_undefined() -> @cf_sys.JsValue =
  #| () => undefined

///|
pub extern "js" fn js_null() -> @cf_sys.JsValue =
  #| () => null

///|
pub extern "js" fn js_bool(b : Bool) -> @cf_sys.JsValue =
  #| (b) => b

///|
pub extern "js" fn js_num(n : Double) -> @cf_sys.JsValue =
  #| (n) => n

///|
pub extern "js" fn js_str(s : String) -> @cf_sys.JsValue =
  #| (s) => s

///|
pub extern "js" fn js_int(n : Int) -> @cf_sys.JsValue =
  #| (n) => n

///|
pub extern "js" fn js_is_nullish(v : @cf_sys.JsValue) -> Bool =
  #| (v) => v === null || v === undefined

///|
pub extern "js" fn js_as_string(v : @cf_sys.JsValue) -> String =
  #| (v) => String(v)

///|
pub extern "js" fn js_as_bytes(v : @cf_sys.JsValue) -> Bytes =
  #| (v) => {
  #|   if (v instanceof Uint8Array) return v;
  #|   if (ArrayBuffer.isView(v)) {
  #|     return new Uint8Array(v.buffer, v.byteOffset, v.byteLength);
  #|   }
  #|   return new Uint8Array(v);
  #| }

///|
pub extern "js" fn js_as_int(v : @cf_sys.JsValue) -> Int =
  #| (v) => v | 0

///|
pub extern "js" fn js_as_double(v : @cf_sys.JsValue) -> Double =
  #| (v) => Number(v)

///|
pub extern "js" fn js_as_bool(v : @cf_sys.JsValue) -> Bool =
  #| (v) => Boolean(v)

///|
pub extern "js" fn js_obj_new() -> @cf_sys.JsValue =
  #| () => ({})

///|
pub extern "js" fn js_obj_prop(
  obj : @cf_sys.JsValue,
  key : String,
) -> @cf_sys.JsValue =
  #| (o, k) => (o != null ? o[k] : undefined)

///|
pub extern "js" fn js_obj_set(
  obj : @cf_sys.JsValue,
  key : String,
  val : @cf_sys.JsValue,
) -> Unit =
  #| (o, k, v) => { o[k] = v; }

///|
pub extern "js" fn js_array_new() -> @cf_sys.JsValue =
  #| () => []

///|
pub extern "js" fn js_array_with_len(len : Int) -> @cf_sys.JsValue =
  #| (len) => new Array(len)

///|
pub extern "js" fn js_array_push(
  arr : @cf_sys.JsValue,
  val : @cf_sys.JsValue,
) -> Unit =
  #| (a, v) => { a.push(v); }

///|
pub extern "js" fn js_array_len(arr : @cf_sys.JsValue) -> Int =
  #| (a) => (Array.isArray(a) ? a.length : 0)

///|
pub extern "js" fn js_array_get(
  arr : @cf_sys.JsValue,
  idx : Int,
) -> @cf_sys.JsValue =
  #| (a, i) => a[i]

///|
pub extern "js" fn js_array_set(
  arr : @cf_sys.JsValue,
  idx : Int,
  val : @cf_sys.JsValue,
) -> Unit =
  #| (a, i, v) => { a[i] = v; }

///|
/// Cancel a native JS ReadableStream immediately, first cancelling and
/// unlocking any reader tracked for it so locked/partially-read streams
/// still unblock their upstream producer.
pub extern "js" fn cancel_js_stream(stream : @cf_sys.JsValue) -> Unit =
  #| (stream) => {
  #|   try {
  #|     const map = globalThis.__mf_js_stream_readers;
  #|     const reader = map && stream && typeof stream === "object" ? map.get(stream) : undefined;
  #|     if (reader) {
  #|       map.delete(stream);
  #|       try { reader.cancel().catch(() => {}); } catch (_) {}
  #|       try { reader.releaseLock(); } catch (_) {}
  #|     } else if (stream && typeof stream.cancel === "function") {
  #|       stream.cancel().catch(() => {});
  #|     }
  #|   } catch (_) {}
  #| }

///|
pub extern "js" fn js_set_sink_fetch(
  handler : (@cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) sink.fetch = h;
  #| }

///|
pub extern "js" fn js_set_sink_scheduled(
  handler : (@cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) sink.scheduled = h;
  #| }

///|
pub extern "js" fn js_set_sink_queue(
  handler : (@cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) sink.queue = h;
  #| }

///|
pub extern "js" fn js_set_sink_do_fetch(
  class_name : String,
  handler : (@cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (cls, h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) {
  #|     (sink.doFetch ||= Object.create(null))[cls] = h;
  #|   }
  #| }

///|
pub extern "js" fn js_set_sink_do_alarm(
  class_name : String,
  handler : (@cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (cls, h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) {
  #|     (sink.doAlarm ||= Object.create(null))[cls] = h;
  #|   }
  #| }

///|
pub extern "js" fn js_set_sink_do_rpc(
  class_name : String,
  handler : (@cf_sys.JsValue, String, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (cls, h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) {
  #|     (sink.doRpc ||= Object.create(null))[cls] = h;
  #|   }
  #| }

///|
pub extern "js" fn js_set_sink_do_ws_message(
  class_name : String,
  handler : (@cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (cls, h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) {
  #|     (sink.doWsMessage ||= Object.create(null))[cls] = h;
  #|   }
  #| }

///|
pub extern "js" fn js_set_sink_do_ws_close(
  class_name : String,
  handler : (@cf_sys.JsValue, @cf_sys.JsValue, Int, String, Bool, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (cls, h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) {
  #|     (sink.doWsClose ||= Object.create(null))[cls] = h;
  #|   }
  #| }

///|
pub extern "js" fn js_set_sink_do_ws_error(
  class_name : String,
  handler : (@cf_sys.JsValue, @cf_sys.JsValue, String, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (cls, h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) {
  #|     (sink.doWsError ||= Object.create(null))[cls] = h;
  #|   }
  #| }

///|
pub extern "js" fn js_set_sink_tail(
  handler : (@cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) sink.tail = h;
  #| }

///|
pub extern "js" fn js_set_sink_email(
  handler : (@cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) sink.email = h;
  #| }

///|
pub extern "js" fn js_set_sink_service_rpc(
  class_name : String,
  handler : (String, @cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (cls, h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) {
  #|     (sink.serviceRpc ||= Object.create(null))[cls] = h;
  #|   }
  #| }

///|
pub extern "js" fn js_set_sink_service_fetch(
  class_name : String,
  handler : (@cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (cls, h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) {
  #|     (sink.serviceFetch ||= Object.create(null))[cls] = h;
  #|   }
  #| }

///|
pub extern "js" fn js_set_sink_workflow_run(
  class_name : String,
  handler : (@cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (cls, h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) {
  #|     (sink.workflowRun ||= Object.create(null))[cls] = h;
  #|   }
  #| }

///|
pub extern "js" fn js_set_sink_pipeline_transform(
  class_name : String,
  handler : (@cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue, @cf_sys.JsValue) -> @cf_sys.JsValue,
) -> Unit =
  #| (cls, h) => {
  #|   const sink = globalThis.__mf_js_sink;
  #|   if (sink) {
  #|     (sink.pipelineTransform ||= Object.create(null))[cls] = h;
  #|   }
  #| }
