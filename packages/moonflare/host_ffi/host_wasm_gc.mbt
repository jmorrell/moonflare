///|
/// Zero-copy JS String Builtins (`wasm:js-string`) + 1-call bulk linear-memory
/// binary body transport for MoonBit `--target wasm-gc` on Cloudflare `workerd`
/// (`compatibility_flags = ["wasm_esm_integration_builtins"]`).
fn wasm_in_meta_str() -> String = "mf" "in_meta_str"

///|
fn wasm_in_body_len() -> Int32 = "mf" "in_body_len"

///|
fn wasm_in_body_u32(offset : Int32) -> Int32 = "mf" "in_body_u32"

///|
fn wasm_out_body_reset(len : Int32) -> Unit = "mf" "out_body_reset"

///|
fn wasm_out_body_u32(offset : Int32, val : Int32) -> Unit = "mf" "out_body_u32"

///|
fn wasm_has_bulk() -> Int32 = "mf" "has_bulk"

///|
fn wasm_in_body_bulk(body_ptr : Int32) -> Unit = "mf" "in_body_bulk"

///|
fn wasm_out_body_bulk(body_ptr : Int32, body_len : Int32) -> Unit = "mf" "out_body_bulk"

///|
fn wasm_host_call_str(call_id : Int32, op : String, meta : String) -> Unit = "mf" "host_call_str"

///|
fn wasm_host_call_sync_str(op : String, meta : String) -> Int32 = "mf" "host_call_sync_str"

///|
fn wasm_task_done_str(task_id : Int32, ok : Int32, meta : String) -> Unit = "mf" "task_done_str"

///|
fn wasm_register_dispatch(cb : FuncRef[(Int32, Int32) -> Unit]) -> Unit = "mf" "register_dispatch"

///|
fn wasm_register_resolve(cb : FuncRef[(Int32, Int32) -> Unit]) -> Unit = "mf" "register_resolve"

///|
fn wasm_register_sync_callback(cb : FuncRef[(Int32) -> Int32]) -> Unit = "mf" "register_sync_callback"

///|
extern "wasm" fn mem_grow(pages : Int32) -> Int32 =
  #|(func (param $p i32) (result i32) (memory.grow (local.get $p)))

///|
extern "wasm" fn mem_load8(addr : Int32) -> Int32 =
  #|(func (param $a i32) (result i32) (i32.load8_u (local.get $a)))

///|
extern "wasm" fn mem_load32(addr : Int32) -> Int32 =
  #|(func (param $a i32) (result i32) (i32.load (local.get $a)))

///|
extern "wasm" fn mem_store8(addr : Int32, val : Int32) -> Unit =
  #|(func (param $a i32) (param $v i32) (i32.store8 (local.get $a) (local.get $v)))

///|
extern "wasm" fn mem_store32(addr : Int32, val : Int32) -> Unit =
  #|(func (param $a i32) (param $v i32) (i32.store (local.get $a) (local.get $v)))

///|
let scratch_base : Ref[Int32] = { val: 0, }

///|
let scratch_cap : Ref[Int32] = { val: 0, }

///|
fn ensure_scratch(needed : Int32) -> Int32 {
  let req = if needed < 64 { 64 } else { needed }
  if scratch_base.val != 0 && req <= scratch_cap.val {
    return scratch_base.val
  }
  let pages = (req + 65535) / 65536
  let prev = mem_grow(if pages < 1 { 1 } else { pages })
  if prev < 0 {
    return 0
  }
  scratch_base.val = prev * 65536
  scratch_cap.val = (if pages < 1 { 1 } else { pages }) * 65536
  scratch_base.val
}

///|
fn read_bytes_from_mem(ptr : Int32, len : Int32) -> Bytes {
  if len <= 0 {
    return b""
  }
  let buf = FixedArray::make(len, b'\x00')
  let mut i = 0
  while i + 4 <= len {
    let w = mem_load32(ptr + i)
    buf[i] = (w & 0xFF).to_byte()
    buf[i + 1] = ((w >> 8) & 0xFF).to_byte()
    buf[i + 2] = ((w >> 16) & 0xFF).to_byte()
    buf[i + 3] = ((w >> 24) & 0xFF).to_byte()
    i = i + 4
  }
  while i < len {
    buf[i] = mem_load8(ptr + i).to_byte()
    i = i + 1
  }
  Bytes::from_array(buf[:])
}

///|
fn write_bytes_to_mem(ptr : Int32, bytes : Bytes) -> Unit {
  let len = bytes.length()
  let mut i = 0
  while i + 4 <= len {
    let w = bytes[i].to_int() |
      (bytes[i + 1].to_int() << 8) |
      (bytes[i + 2].to_int() << 16) |
      (bytes[i + 3].to_int() << 24)
    mem_store32(ptr + i, w)
    i = i + 4
  }
  while i < len {
    mem_store8(ptr + i, bytes[i].to_int())
    i = i + 1
  }
}

///|
fn read_bytes_from_host_u32(len : Int32, read_u32 : (Int32) -> Int32) -> Bytes {
  if len <= 0 {
    return b""
  }
  let buf = FixedArray::make(len, b'\x00')
  let mut i = 0
  while i < len {
    let w = read_u32(i)
    buf[i] = (w & 0xFF).to_byte()
    if i + 1 < len {
      buf[i + 1] = ((w >> 8) & 0xFF).to_byte()
    }
    if i + 2 < len {
      buf[i + 2] = ((w >> 16) & 0xFF).to_byte()
    }
    if i + 3 < len {
      buf[i + 3] = ((w >> 24) & 0xFF).to_byte()
    }
    i = i + 4
  }
  Bytes::from_array(buf[:])
}

///|
fn write_bytes_to_host_u32(
  bytes : Bytes,
  reset_fn : (Int32) -> Unit,
  write_u32 : (Int32, Int32) -> Unit,
) -> Unit {
  let len = bytes.length()
  reset_fn(len)
  let mut i = 0
  while i < len {
    let mut w = bytes[i].to_int()
    if i + 1 < len {
      w = w | (bytes[i + 1].to_int() << 8)
    }
    if i + 2 < len {
      w = w | (bytes[i + 2].to_int() << 16)
    }
    if i + 3 < len {
      w = w | (bytes[i + 3].to_int() << 24)
    }
    write_u32(i, w)
    i = i + 4
  }
}

///|
fn platform_read_in_meta() -> String {
  wasm_in_meta_str()
}

///|
fn platform_read_in_body() -> Bytes {
  let len = wasm_in_body_len()
  if len <= 0 {
    return b""
  }
  if wasm_has_bulk() != 0 {
    let base = ensure_scratch(len)
    if base != 0 {
      wasm_in_body_bulk(base)
      return read_bytes_from_mem(base, len)
    }
  }
  read_bytes_from_host_u32(len, wasm_in_body_u32)
}

///|
fn send_out_body(body : Bytes) -> Unit {
  let body_len = body.length()
  if body_len <= 0 {
    wasm_out_body_reset(0)
    return
  }
  if wasm_has_bulk() != 0 {
    let base = ensure_scratch(body_len)
    if base != 0 {
      write_bytes_to_mem(base, body)
      wasm_out_body_bulk(base, body_len)
      return
    }
  }
  write_bytes_to_host_u32(body, wasm_out_body_reset, wasm_out_body_u32)
}

///|
fn platform_host_call(
  call_id : Int32,
  op : String,
  meta : String,
  body : Bytes,
) -> Unit {
  send_out_body(body)
  wasm_host_call_str(call_id, op, meta)
}

///|
fn platform_host_call_sync(
  op : String,
  meta : String,
  body : Bytes,
) -> Result[@transport.TransportResponse, String] {
  send_out_body(body)
  let ok = wasm_host_call_sync_str(op, meta)
  let res_meta = platform_read_in_meta()
  let res_body = platform_read_in_body()
  if ok != 0 {
    Ok({ meta: res_meta, body: res_body })
  } else {
    Err(res_meta)
  }
}

///|
fn platform_task_done(
  task_id : Int32,
  ok : Int32,
  meta : String,
  body : Bytes,
) -> Unit {
  send_out_body(body)
  wasm_task_done_str(task_id, ok, meta)
}

///|
/// Install the WasmGC `wasm:js-string` + bulk binary `"mf"` host transport
/// and register the internal dispatch/resolve/sync-callback trampolines.
pub fn install() -> Unit {
  @transport.set_platform_transport({
    read_in_meta: platform_read_in_meta,
    read_in_body: platform_read_in_body,
    host_call: platform_host_call,
    host_call_sync: platform_host_call_sync,
    task_done: platform_task_done,
  })
  wasm_register_dispatch(fn(task_id, kind) { @transport.dispatch(task_id, kind) })
  wasm_register_resolve(fn(call_id, ok) { @transport.resolve(call_id, ok) })
  wasm_register_sync_callback(fn(cb_id) { @transport.run_sync_callback(cb_id) })
}
