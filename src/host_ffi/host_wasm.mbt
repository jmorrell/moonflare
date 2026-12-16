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
fn wasm_host_call(call_id : Int32) -> Unit = "mf" "host_call"

///|
fn wasm_task_done(task_id : Int32, ok : Int32) -> Unit = "mf" "task_done"

///|
fn read_bytes_from_host(len : Int32, read_u32 : (Int32) -> Int32) -> Bytes {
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
fn write_bytes_to_host(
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
  let len = wasm_in_meta_len()
  if len <= 0 {
    return ""
  }
  let bytes = read_bytes_from_host(len, wasm_in_meta_u32)
  @runtime.decode_utf8_lossy(bytes)
}

///|
fn platform_read_in_body() -> Bytes {
  let len = wasm_in_body_len()
  read_bytes_from_host(len, wasm_in_body_u32)
}

///|
fn platform_host_call(
  call_id : Int32,
  op : String,
  meta : String,
  body : Bytes,
) -> Unit {
  let combined = "\{op}\n\{meta}"
  write_bytes_to_host(
    @runtime.encode_utf8(combined),
    wasm_out_meta_reset,
    wasm_out_meta_u32,
  )
  write_bytes_to_host(body, wasm_out_body_reset, wasm_out_body_u32)
  wasm_host_call(call_id)
}

///|
fn platform_task_done(
  task_id : Int32,
  ok : Int32,
  meta : String,
  body : Bytes,
) -> Unit {
  write_bytes_to_host(
    @runtime.encode_utf8(meta),
    wasm_out_meta_reset,
    wasm_out_meta_u32,
  )
  write_bytes_to_host(body, wasm_out_body_reset, wasm_out_body_u32)
  wasm_task_done(task_id, ok)
}

///|
/// Install the Wasm / WasmGC `"mf"` host transport into `@runtime`.
pub fn install() -> Unit {
  @runtime.set_platform_transport({
    read_in_meta: platform_read_in_meta,
    read_in_body: platform_read_in_body,
    host_call: platform_host_call,
    task_done: platform_task_done,
  })
}
