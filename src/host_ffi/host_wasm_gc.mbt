///|
fn wasm_in_meta_len() -> Int32 = "mf" "in_meta_len"

///|
fn wasm_in_meta_u32(offset : Int32) -> Int32 = "mf" "in_meta_u32"

///|
fn wasm_in_body_len() -> Int32 = "mf" "in_body_len"

///|
fn wasm_in_body_u32(offset : Int32) -> Int32 = "mf" "in_body_u32"

///|
fn wasm_out_meta_reset(len : Int32) -> Unit = "mf" "out_meta_reset"

///|
fn wasm_out_meta_u32(offset : Int32, val : Int32) -> Unit = "mf" "out_meta_u32"

///|
fn wasm_out_body_reset(len : Int32) -> Unit = "mf" "out_body_reset"

///|
fn wasm_out_body_u32(offset : Int32, val : Int32) -> Unit = "mf" "out_body_u32"

///|
fn wasm_has_bulk() -> Int32 = "mf" "has_bulk"

///|
fn wasm_in_bulk(meta_ptr : Int32, body_ptr : Int32) -> Unit = "mf" "in_bulk"

///|
fn wasm_out_bulk(
  meta_ptr : Int32,
  meta_len : Int32,
  body_ptr : Int32,
  body_len : Int32,
) -> Unit = "mf" "out_bulk"

///|
fn wasm_host_call(call_id : Int32) -> Unit = "mf" "host_call"

///|
fn wasm_task_done(task_id : Int32, ok : Int32) -> Unit = "mf" "task_done"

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
let cached_body : Ref[Bytes?] = { val: None, }

///|
fn platform_read_in_meta() -> String {
  let meta_len = wasm_in_meta_len()
  let body_len = wasm_in_body_len()
  if wasm_has_bulk() != 0 && (meta_len > 0 || body_len > 0) {
    let total = meta_len + body_len
    let base = ensure_scratch(total)
    if base != 0 {
      let body_ptr = base + meta_len
      wasm_in_bulk(base, body_ptr)
      cached_body.val = Some(read_bytes_from_mem(body_ptr, body_len))
      return if meta_len > 0 {
        @runtime.decode_utf8_lossy(read_bytes_from_mem(base, meta_len))
      } else {
        ""
      }
    }
  }
  cached_body.val = None
  if meta_len <= 0 {
    return ""
  }
  @runtime.decode_utf8_lossy(
    read_bytes_from_host_u32(meta_len, wasm_in_meta_u32),
  )
}

///|
fn platform_read_in_body() -> Bytes {
  match cached_body.val {
    Some(b) => {
      cached_body.val = None
      b
    }
    None => {
      let len = wasm_in_body_len()
      read_bytes_from_host_u32(len, wasm_in_body_u32)
    }
  }
}

///|
fn send_out(meta_bytes : Bytes, body : Bytes) -> Unit {
  let meta_len = meta_bytes.length()
  let body_len = body.length()
  if wasm_has_bulk() != 0 {
    let total = meta_len + body_len
    let base = ensure_scratch(total)
    if base != 0 {
      let body_ptr = base + meta_len
      if meta_len > 0 {
        write_bytes_to_mem(base, meta_bytes)
      }
      if body_len > 0 {
        write_bytes_to_mem(body_ptr, body)
      }
      wasm_out_bulk(base, meta_len, body_ptr, body_len)
      return
    }
  }
  write_bytes_to_host_u32(meta_bytes, wasm_out_meta_reset, wasm_out_meta_u32)
  write_bytes_to_host_u32(body, wasm_out_body_reset, wasm_out_body_u32)
}

///|
fn platform_host_call(
  call_id : Int32,
  op : String,
  meta : String,
  body : Bytes,
) -> Unit {
  let combined = "\{op}\n\{meta}"
  send_out(@runtime.encode_utf8(combined), body)
  wasm_host_call(call_id)
}

///|
fn platform_task_done(
  task_id : Int32,
  ok : Int32,
  meta : String,
  body : Bytes,
) -> Unit {
  send_out(@runtime.encode_utf8(meta), body)
  wasm_task_done(task_id, ok)
}

///|
/// Install the WasmGC bulk linear-memory `"mf"` host transport into `@runtime`.
pub fn install() -> Unit {
  @runtime.set_platform_transport({
    read_in_meta: platform_read_in_meta,
    read_in_body: platform_read_in_body,
    host_call: platform_host_call,
    task_done: platform_task_done,
  })
}
