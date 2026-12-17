///|
extern "js" fn js_make_mock_env() -> @runtime.JsAny =
  #| () => {
  #|   const kvStore = new Map();
  #|   const r2Store = new Map();
  #|   const sent = [];
  #|   return {
  #|     MY_KV: {
  #|       async get(k, type) {
  #|         if (!kvStore.has(k)) return null;
  #|         const v = kvStore.get(k);
  #|         if (type === "json") return JSON.parse(v);
  #|         if (type === "arrayBuffer") return new TextEncoder().encode(v).buffer;
  #|         return v;
  #|       },
  #|       async put(k, v) {
  #|         kvStore.set(k, typeof v === "string" ? v : new TextDecoder().decode(v));
  #|       },
  #|       async delete(k) { kvStore.delete(k); },
  #|       async list() {
  #|         return {
  #|           keys: Array.from(kvStore.keys()).map((name) => ({ name })),
  #|           list_complete: true,
  #|         };
  #|       },
  #|     },
  #|     MY_R2: {
  #|       async put(k, body, opts) {
  #|         r2Store.set(k, { body, opts });
  #|         return { key: k, size: body.byteLength, etag: "etag-1", httpMetadata: opts?.httpMetadata || {}, customMetadata: opts?.customMetadata || {} };
  #|       },
  #|       async get(k) {
  #|         const e = r2Store.get(k);
  #|         if (!e) return null;
  #|         return {
  #|           key: k,
  #|           size: e.body.byteLength,
  #|           etag: "etag-1",
  #|           httpMetadata: e.opts?.httpMetadata || {},
  #|           customMetadata: e.opts?.customMetadata || {},
  #|           async arrayBuffer() { return e.body.buffer.slice(e.body.byteOffset, e.body.byteOffset + e.body.byteLength); },
  #|         };
  #|       },
  #|       async delete(keys) { for (const k of keys) r2Store.delete(k); },
  #|     },
  #|     MY_Q: {
  #|       async send(body, opts) { sent.push({ body, opts }); },
  #|       async sendBatch(msgs) { for (const m of msgs) sent.push(m); },
  #|     },
  #|   };
  #| }

///|
test "native JS binding handles construct cleanly" {
  let env = @runtime.Env::from_js(js_make_mock_env())
  let ns = kv(env, "MY_KV")
  assert_eq(ns.binding, "MY_KV")
  let db = d1(env, "MY_DB")
  let stmt = db.prepare("SELECT ?").bind_one(Json::number(1.0))
  assert_eq(stmt.sql, "SELECT ?")
  assert_eq(stmt.params.length(), 1)
  let bucket = r2(env, "MY_R2")
  assert_eq(bucket.binding, "MY_R2")
  let stub = durable_object(env, "MY_DO").get_by_name("room-1")
  assert_eq(stub.name, Some("room-1"))
  let q = queue(env, "MY_Q")
  assert_eq(q.binding, "MY_Q")
}

///|
test "native JS kv/r2/queue async calls return native Promises" {
  let env = @runtime.Env::from_js(js_make_mock_env())
  let p = @runtime.run_js_promise(async fn() {
    let ns = kv(env, "MY_KV")
    ns.put("k1", "v1")
    let got = ns.get("k1")
    if got != Some("v1") {
      fail("kv mismatch")
    }
    let bucket = r2(env, "MY_R2")
    let _ = bucket.put_text("f1", "hello", content_type="text/plain")
    let obj = bucket.get_text("f1")
    if obj != Some("hello") {
      fail("r2 mismatch")
    }
    let q = queue(env, "MY_Q")
    q.send(Json::string("hi"))
    @runtime.js_undefined()
  })
  assert_eq(@runtime.js_is_nullish(p), false)
}

///|
extern "js" fn js_make_mock_tcp_socket() -> @runtime.JsAny =
  #| () => ({
  #|   socket: {
  #|     readable: {},
  #|     writable: {},
  #|     closed: Promise.resolve(),
  #|     close: () => Promise.resolve(),
  #|   },
  #|   reader: null,
  #|   writer: null,
  #|   closed: false,
  #| })

///|
extern "js" fn js_has_mf_tcp_sockets() -> Bool =
  #| () => globalThis.__mf_tcp_sockets !== undefined

///|
test "native JS TcpSocket stores socket state locally (no global map)" {
  // The JS target must never use the legacy globalThis.__mf_tcp_sockets map.
  assert_eq(js_has_mf_tcp_sockets(), false)
  let state = js_make_mock_tcp_socket()
  let sock : TcpSocket = { state, }
  assert_eq(@runtime.js_is_nullish(sock.state), false)
}
