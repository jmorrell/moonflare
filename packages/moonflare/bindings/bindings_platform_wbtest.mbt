///|
pub struct PlatformTraitProbeEntrypoint {}

///|
pub impl WorkerEntrypoint for PlatformTraitProbeEntrypoint with fn init(
  _ctx,
  _env,
) {
  PlatformTraitProbeEntrypoint::{ }
}

///|
test "platform binding constructors" {
  let env = @runtime.Env::new()
  assert_eq(service(env, "SVC").binding, "SVC")
  assert_eq(assets(env).binding, "ASSETS")
  assert_eq(assets(env, binding="STATIC").binding, "STATIC")
}

///|
///|
extern "js" fn js_install_email_sink() -> @cf_sys.JsValue =
  #| () => {
  #|   const prev = globalThis.__mf_js_sink;
  #|   const sink = Object.create(null);
  #|   globalThis.__mf_js_sink = sink;
  #|   return { prev, sink };
  #| }

///|
extern "js" fn js_restore_email_sink(state : @cf_sys.JsValue) -> Unit =
  #| (state) => {
  #|   if (state.prev === undefined) delete globalThis.__mf_js_sink;
  #|   else globalThis.__mf_js_sink = state.prev;
  #| }

///|
extern "js" fn js_invoke_registered_email(
  state : @cf_sys.JsValue,
  raw_msg : @cf_sys.JsValue,
) -> @cf_sys.JsPromise =
  #| (state, rawMsg) => state.sink.email(rawMsg, {}, {})

///|
extern "js" fn js_make_mock_email(
  from : String,
  to : String,
  subject : String,
  body_text : String,
) -> @cf_sys.JsValue =
  #| (from, to, subject, bodyText) => {
  #|   const tracker = {
  #|     rawAccessed: false,
  #|     rawConsumed: false,
  #|     rejected: [],
  #|     forwarded: [],
  #|     replied: [],
  #|   };
  #|   const encoded = new TextEncoder().encode(bodyText);
  #|   const msg = {
  #|     from,
  #|     to,
  #|     headers: new Headers({ subject, "x-spam-score": "9.5" }),
  #|     rawSize: encoded.byteLength,
  #|     get raw() {
  #|       tracker.rawAccessed = true;
  #|       return new ReadableStream({
  #|         start(controller) {
  #|           tracker.rawConsumed = true;
  #|           controller.enqueue(encoded);
  #|           controller.close();
  #|         },
  #|       });
  #|     },
  #|     setReject(reason) {
  #|       tracker.rejected.push(String(reason));
  #|     },
  #|     async forward(rcptTo, headers) {
  #|       const headerPairs = [];
  #|       if (headers && typeof headers.entries === "function") {
  #|         for (const [k, v] of headers.entries()) headerPairs.push([k, v]);
  #|       }
  #|       tracker.forwarded.push({ rcptTo: String(rcptTo), headers: headerPairs });
  #|     },
  #|     async reply(replyMsg) {
  #|       tracker.replied.push({ from: replyMsg.from, to: replyMsg.to });
  #|     },
  #|   };
  #|   return { msg, tracker };
  #| }

///|
extern "js" fn js_email_tracker_json(holder : @cf_sys.JsValue) -> String =
  #| (h) => JSON.stringify(h.tracker)

///|
extern "js" fn js_make_mock_reply_email(
  from : String,
  to : String,
) -> @cf_sys.EmailMessage =
  #| (from, to) => ({ from, to, raw: "auto-reply" })

///|
async test "on_email rejects on headers without touching message.raw" {
  let sink = js_install_email_sink()
  on_email((msg, _env, _ctx) => {
    if msg.header("X-Spam-Score") == Some("9.5") {
      msg.set_reject("spam detected")
    }
  })
  let holder = js_make_mock_email(
    "spammer@bad.example",
    "inbox@example.com",
    "Buy now",
    "huge email body that should never be read",
  )
  let _ = @cf_sys.await_promise(
    js_invoke_registered_email(sink, @cf_sys.js_object_get(holder, "msg")),
  )
  js_restore_email_sink(sink)
  let tracked = js_email_tracker_json(holder)
  assert_true(tracked.contains("\"rawAccessed\":false"))
  assert_true(tracked.contains("\"rawConsumed\":false"))
  assert_true(tracked.contains("\"rejected\":[\"spam detected\"]"))
}

///|
async test "on_email supports multiple forward calls, lazy raw_bytes, raw_stream, and reply" {
  let sink = js_install_email_sink()
  let read_body1 : Ref[String] = { val: "" }
  let read_body2 : Ref[String] = { val: "" }
  let stream_body : Ref[String] = { val: "" }
  let raw_size_seen : Ref[Int32] = { val: 0 }
  on_email(async fn(msg, _env, _ctx) {
    raw_size_seen.val = msg.raw_size
    // Forward to TWO different recipients (one with extra headers)
    msg.forward("alice@example.com")
    msg.forward("archive@example.com", headers=[("x-copy", "yes")])
    // Lazily read body bytes (cached on second read)
    read_body1.val = @runtime.decode_utf8_lossy(msg.raw_bytes())
    read_body2.val = @runtime.decode_utf8_lossy(msg.raw_bytes())
    // raw_stream replays cached bytes
    stream_body.val = @runtime.decode_utf8_lossy(msg.raw_stream().read_all())
    // Reply to sender
    msg.reply(js_make_mock_reply_email("inbox@example.com", msg.from))
  })
  let holder = js_make_mock_email(
    "sender@example.com",
    "inbox@example.com",
    "Hello",
    "Subject: Hello\r\n\r\nBody text",
  )
  let _ = @cf_sys.await_promise(
    js_invoke_registered_email(sink, @cf_sys.js_object_get(holder, "msg")),
  )
  js_restore_email_sink(sink)
  assert_eq(raw_size_seen.val, 27)
  assert_eq(read_body1.val, "Subject: Hello\r\n\r\nBody text")
  assert_eq(read_body2.val, "Subject: Hello\r\n\r\nBody text")
  assert_eq(stream_body.val, "Subject: Hello\r\n\r\nBody text")
  let tracked = js_email_tracker_json(holder)
  assert_true(tracked.contains("\"rawAccessed\":true"))
  assert_true(tracked.contains("\"rawConsumed\":true"))
  assert_true(tracked.contains("\"rcptTo\":\"alice@example.com\""))
  assert_true(tracked.contains("\"rcptTo\":\"archive@example.com\""))
  assert_true(tracked.contains("[\"x-copy\",\"yes\"]"))
  assert_true(tracked.contains("\"replied\":[{\"from\":\"inbox@example.com\",\"to\":\"sender@example.com\"}]"))
}

///|
test "typed helpers body_as" {
  let msg : QueueMessage = {
    id: "m1",
    timestamp_ms: 0L,
    attempts: 1,
    body: { "event": "created" },
    body_bytes: None,
    raw_body: @cf_sys.js_null(),
  }
  let body : Json = msg.body_as() catch { _ => Json::null() }
  assert_eq(body.stringify(), "{\"event\":\"created\"}")
}
