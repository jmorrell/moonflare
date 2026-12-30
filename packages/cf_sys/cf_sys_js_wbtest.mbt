///|
extern "js" fn wb_make_d1_stmt_capture() -> JsValue =
  #| () => {
  #|   const state = { calls: [] };
  #|   const stmt = {
  #|     bind(...vals) {
  #|       state.calls.push(vals);
  #|       return stmt;
  #|     },
  #|   };
  #|   return { stmt, state };
  #| }

///|
extern "js" fn wb_inspect_d1_bound(capture : JsValue) -> String =
  #| (cap) => {
  #|   const calls = cap.state.calls;
  #|   return JSON.stringify(calls.map((args) => args.map((v) => {
  #|     if (v === null) return { type: "null", value: null };
  #|     if (v instanceof Uint8Array) return { type: "Uint8Array", bytes: Array.from(v) };
  #|     return { type: typeof v, value: v };
  #|   })));
  #| }

///|
extern "js" fn wb_make_queue_capture() -> JsValue =
  #| () => {
  #|   const calls = [];
  #|   const queue = {
  #|     async send(message, options) {
  #|       calls.push({
  #|         isUint8Array: message instanceof Uint8Array,
  #|         bytes: message instanceof Uint8Array ? Array.from(message) : null,
  #|         message: message instanceof Uint8Array ? null : message,
  #|         options: options === undefined ? null : options,
  #|       });
  #|       return { metadata: { metrics: { backlogCount: calls.length } } };
  #|     },
  #|   };
  #|   return { queue, calls };
  #| }

///|
extern "js" fn wb_make_r2_list_mock() -> JsValue =
  #| () => ({
  #|   async list(options) {
  #|     const md5 = new Uint8Array([0xde, 0xad, 0xbe, 0xef]).buffer;
  #|     return {
  #|       objects: [
  #|         {
  #|           key: options && options.prefix ? `${options.prefix}/item.bin` : "item.bin",
  #|           checksums: { md5 },
  #|         },
  #|       ],
  #|       truncated: false,
  #|     };
  #|   },
  #| })

///|
extern "js" fn wb_make_ai_mock() -> JsValue =
  #| () => ({
  #|   async run(model, inputs, options) {
  #|     if (model === "model-u8") {
  #|       return new Uint8Array([0x89, 0x50, 0x4e, 0x47]);
  #|     }
  #|     if (model === "model-ab") {
  #|       return new Uint8Array([1, 2, 3, 255]).buffer;
  #|     }
  #|     if (model === "model-stream") {
  #|       return new ReadableStream({
  #|         start(controller) {
  #|           controller.enqueue(new Uint8Array([10, 20]));
  #|           controller.enqueue(new Uint8Array([30, 255]));
  #|           controller.close();
  #|         },
  #|       });
  #|     }
  #|     if (model === "model-response") {
  #|       return new Response(new Uint8Array([7, 8, 9]), { status: 200 });
  #|     }
  #|     return { model, inputs: inputs ?? null, options: options ?? null };
  #|   },
  #| })

///|
test "HeadersInit preserves duplicate Set-Cookie and repeated headers on JS" {
  let pairs : Array[(String, String)] = [
    ("set-cookie", "a=1; Path=/"),
    ("set-cookie", "b=2; HttpOnly"),
    ("x-multi", "one"),
    ("x-multi", "two"),
  ]
  let h = Headers::new(init=pairs)
  assert_eq(h.get_set_cookie(), ["a=1; Path=/", "b=2; HttpOnly"])
  assert_eq(h.get("x-multi"), Some("one, two"))

  let req = Request::new(
    "https://example.com/upload",
    init=RequestInit::new(method_="POST", headers=pairs),
  )
  assert_eq(req.headers().get("x-multi"), Some("one, two"))

  let resp = Response::new(
    body=js_from_string("ok"),
    init=ResponseInit::new(status=201.0, headers=pairs),
  )
  assert_eq(resp.headers().get_set_cookie(), ["a=1; Path=/", "b=2; HttpOnly"])
  assert_eq(resp.headers().get("x-multi"), Some("one, two"))

  let json_resp = Response::from_json(
    { "ok": true },
    init=ResponseInit::new(headers=[("set-cookie", "j1=x"), ("set-cookie", "j2=y")]),
  )
  assert_eq(json_resp.headers().get_set_cookie(), ["j1=x", "j2=y"])

  let img_js = ImageTransformationResponseOptions::new(headers=pairs).to_js_value()
  assert_eq(
    js_to_json(js_object_get(img_js, "headers")).stringify(),
    "[[\"set-cookie\",\"a=1; Path=/\"],[\"set-cookie\",\"b=2; HttpOnly\"],[\"x-multi\",\"one\"],[\"x-multi\",\"two\"]]",
  )

  let k2_js = K2Record::new(content=b"\x01\x02", headers=pairs).to_js_value()
  assert_eq(js_as_bytes(js_object_get(k2_js, "content")), b"\x01\x02")
  assert_eq(
    js_to_json(js_object_get(k2_js, "headers")).stringify(),
    "[[\"set-cookie\",\"a=1; Path=/\"],[\"set-cookie\",\"b=2; HttpOnly\"],[\"x-multi\",\"one\"],[\"x-multi\",\"two\"]]",
  )

  let aws_js = AwsCredentialBindingRequest::new(
    method_="GET",
    protocol="https:",
    hostname="s3.us-east-1.amazonaws.com",
    path="/obj",
    headers=pairs,
  ).to_js_value()
  assert_eq(
    js_to_json(js_object_get(aws_js, "headers")).stringify(),
    "[[\"set-cookie\",\"a=1; Path=/\"],[\"set-cookie\",\"b=2; HttpOnly\"],[\"x-multi\",\"one\"],[\"x-multi\",\"two\"]]",
  )
}

///|
test "D1PreparedStatement::bind_typed and bind_js preserve native Uint8Array BLOBs" {
  let cap = wb_make_d1_stmt_capture()
  let stmt = D1PreparedStatement::from_js_value(js_object_get(cap, "stmt"))
  let _ = stmt.bind_typed([
    D1BindValue::Null,
    D1BindValue::Int(42),
    D1BindValue::Int64(1700000000000L),
    D1BindValue::Double(3.25),
    D1BindValue::Text("hello"),
    D1BindValue::Blob(b"\x00\x01\x7f\x80\xff"),
    D1BindValue::Bool(true),
  ])
  let _ = stmt.bind_js([
    js_from_bytes(b"\xde\xad\xbe\xef"),
    js_from_string("raw"),
  ])
  let summary = wb_inspect_d1_bound(cap)
  assert_eq(
    summary,
    "[[{\"type\":\"null\",\"value\":null},{\"type\":\"number\",\"value\":42},{\"type\":\"number\",\"value\":1700000000000},{\"type\":\"number\",\"value\":3.25},{\"type\":\"string\",\"value\":\"hello\"},{\"type\":\"Uint8Array\",\"bytes\":[0,1,127,128,255]},{\"type\":\"boolean\",\"value\":true}],[{\"type\":\"Uint8Array\",\"bytes\":[222,173,190,239]},{\"type\":\"string\",\"value\":\"raw\"}]]",
  )
}

///|
async test "Queue::send_bytes and send_js send binary Uint8Array with contentType bytes" {
  let cap = wb_make_queue_capture()
  let queue = Queue::from_js_value(js_object_get(cap, "queue"))
  let r1 = queue.send_bytes(b"\x00\x01\xff")
  assert_eq(r1.stringify(), "{\"metadata\":{\"metrics\":{\"backlogCount\":1}}}")
  let _ = queue.send_bytes(
    b"\xaa\xbb",
    options=QueueSendOptions::new(delay_seconds=12.0),
  )
  let _ = queue.send_js(
    js_from_bytes(b"\x10\x20"),
    options=QueueSendOptions::new(content_type=QueueContentType::V8),
  )
  let calls_json = js_to_json(js_object_get(cap, "calls")).stringify()
  assert_eq(
    calls_json,
    "[{\"isUint8Array\":true,\"bytes\":[0,1,255],\"message\":null,\"options\":{\"contentType\":\"bytes\"}},{\"isUint8Array\":true,\"bytes\":[170,187],\"message\":null,\"options\":{\"contentType\":\"bytes\",\"delaySeconds\":12}},{\"isUint8Array\":true,\"bytes\":[16,32],\"message\":null,\"options\":{\"contentType\":\"v8\"}}]",
  )
}

///|
async test "R2Bucket::list_raw preserves ArrayBuffer checksums without JSON loss" {
  let bucket = R2Bucket::from_js_value(wb_make_r2_list_mock())
  let raw = bucket.list_raw(options=R2ListOptions::new(prefix="bin"))
  let objects = js_object_get(raw, "objects")
  let first = js_array_get(objects, 0)
  assert_eq(js_as_string(js_object_get(first, "key")), "bin/item.bin")
  let checksums = js_object_get(first, "checksums")
  let md5_bytes = js_as_bytes(js_object_get(checksums, "md5"))
  assert_eq(md5_bytes, b"\xde\xad\xbe\xef")
}

///|
async test "Ai::run_raw and Ai::run_bytes handle Uint8Array, ArrayBuffer, ReadableStream, Response, and reject JSON" {
  let ai = Ai::from_js_value(wb_make_ai_mock())
  assert_eq(
    ai.run_bytes("model-u8", inputs={ "prompt": "cat" }),
    b"\x89PNG",
  )
  assert_eq(ai.run_bytes("model-ab"), b"\x01\x02\x03\xff")
  assert_eq(ai.run_bytes("model-stream"), b"\x0a\x14\x1e\xff")
  assert_eq(
    ai.run_bytes("model-response", options={ "returnRawResponse": true }),
    b"\x07\x08\x09",
  )
  let raw_json_val = ai.run_raw(
    "model-json",
    inputs={ "prompt": "hi" },
    options={ "gateway": { "id": "gw" } },
  )
  assert_eq(
    js_to_json(raw_json_val).stringify(),
    "{\"model\":\"model-json\",\"inputs\":{\"prompt\":\"hi\"},\"options\":{\"gateway\":{\"id\":\"gw\"}}}",
  )
  let rejected : Ref[Bool] = { val: false }
  let _ = try {
    let _ = ai.run_bytes("model-json", inputs={ "prompt": "hi" })
    b""
  } catch {
    CfError(_) => {
      rejected.val = true
      b""
    }
  }
  assert_eq(rejected.val, true)
}
