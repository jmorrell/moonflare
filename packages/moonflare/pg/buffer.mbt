///|
priv struct ByteWriter {
  buf : Array[Byte]
}

///|
fn ByteWriter::new(capacity~ : Int32 = 64) -> ByteWriter {
  { buf: Array(capacity~), }
}

///|
fn ByteWriter::len(self : ByteWriter) -> Int32 {
  self.buf.length()
}

///|
fn ByteWriter::write_byte(self : ByteWriter, b : Byte) -> Unit {
  self.buf.push(b)
}

///|
fn ByteWriter::write_bytes(self : ByteWriter, data : Bytes) -> Unit {
  for i = 0; i < data.length(); i = i + 1 {
    self.buf.push(data[i])
  }
}

///|
fn ByteWriter::write_i16_be(self : ByteWriter, v : Int32) -> Unit {
  self.buf.push(((v >> 8) & 0xff).to_byte())
  self.buf.push((v & 0xff).to_byte())
}

///|
fn ByteWriter::write_i32_be(self : ByteWriter, v : Int32) -> Unit {
  self.buf.push(((v >> 24) & 0xff).to_byte())
  self.buf.push(((v >> 16) & 0xff).to_byte())
  self.buf.push(((v >> 8) & 0xff).to_byte())
  self.buf.push((v & 0xff).to_byte())
}

///|
fn ByteWriter::write_cstr(self : ByteWriter, s : String) -> Unit {
  self.write_bytes(@cf_sys.encode_utf8(s))
  self.buf.push(b'\x00')
}

///|
fn ByteWriter::write_framed(
  self : ByteWriter,
  tag : Byte,
  body : ByteWriter,
) -> Unit {
  self.write_byte(tag)
  self.write_i32_be(body.len() + 4)
  for b in body.buf {
    self.buf.push(b)
  }
}

///|
fn ByteWriter::to_bytes(self : ByteWriter) -> Bytes {
  Bytes::from_array(self.buf)
}

///|
/// Buffered TCP stream reader handling arbitrary chunk boundaries (partial
/// 5-byte headers, split messages, multiple messages per chunk) with amortized
/// O(1) compaction and zero quadratic copying.
priv struct ByteReader {
  read_chunk : async () -> Bytes? raise Error
  buf : Array[Byte]
  mut head : Int32
}

///|
fn ByteReader::new(read_chunk : async () -> Bytes? raise Error) -> ByteReader {
  { read_chunk, buf: Array(capacity=4096), head: 0, }
}

///|
fn ByteReader::available(self : ByteReader) -> Int32 {
  self.buf.length() - self.head
}

///|
fn ByteReader::maybe_compact(self : ByteReader) -> Unit {
  let len = self.buf.length()
  if self.head == 0 {
    return
  }
  if self.head >= len {
    self.buf.clear()
    self.head = 0
  } else if self.head >= 4096 && self.head * 2 >= len {
    let remaining = len - self.head
    for i = 0; i < remaining; i = i + 1 {
      self.buf[i] = self.buf[self.head + i]
    }
    self.buf.truncate(remaining)
    self.head = 0
  }
}

///|
async fn ByteReader::ensure(self : ByteReader, n : Int32) -> Unit raise Error {
  while self.available() < n {
    self.maybe_compact()
    match (self.read_chunk)() {
      None =>
        raise @cf_sys.CfError::from_message(
          "Unexpected EOF while reading from PostgreSQL socket",
        )
      Some(chunk) =>
        for i = 0; i < chunk.length(); i = i + 1 {
          self.buf.push(chunk[i])
        }
    }
  }
}

///|
async fn ByteReader::read_exact(
  self : ByteReader,
  n : Int32,
) -> Bytes raise Error {
  if n == 0 {
    return b""
  }
  self.ensure(n)
  let start = self.head
  let out = Bytes::makei(n, fn(i) { self.buf[start + i] })
  self.head = start + n
  if self.head == self.buf.length() {
    self.buf.clear()
    self.head = 0
  }
  out
}

///|
fn read_i32_be_from_array(buf : Array[Byte], offset : Int32) -> Int32 {
  let b0 = buf[offset].to_int() & 0xff
  let b1 = buf[offset + 1].to_int() & 0xff
  let b2 = buf[offset + 2].to_int() & 0xff
  let b3 = buf[offset + 3].to_int() & 0xff
  (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
}

///|
/// Read a single framed PostgreSQL backend message: `tag (1 byte)` +
/// `length (Int32 BE, including itself)` + `payload (length - 4 bytes)`.
async fn ByteReader::read_message(
  self : ByteReader,
) -> (Byte, Bytes) raise Error {
  self.ensure(5)
  let tag = self.buf[self.head]
  let total_len = read_i32_be_from_array(self.buf, self.head + 1)
  if total_len < 4 {
    raise @cf_sys.CfError::from_message(
      "Invalid PostgreSQL message length: \{total_len}",
    )
  }
  self.head = self.head + 5
  let payload_len = total_len - 4
  let payload = self.read_exact(payload_len)
  (tag, payload)
}

///|
/// Cursor over a decoded message's payload bytes.
priv struct PayloadReader {
  data : Bytes
  mut pos : Int32
}

///|
fn PayloadReader::new(data : Bytes) -> PayloadReader {
  { data, pos: 0, }
}

///|
fn PayloadReader::remaining(self : PayloadReader) -> Int32 {
  self.data.length() - self.pos
}

///|
fn PayloadReader::read_byte(self : PayloadReader) -> Byte raise @cf_sys.CfError {
  if self.pos >= self.data.length() {
    raise @cf_sys.CfError::from_message("Truncated PostgreSQL message payload")
  }
  let b = self.data[self.pos]
  self.pos = self.pos + 1
  b
}

///|
fn PayloadReader::read_i16_be(
  self : PayloadReader,
) -> Int32 raise @cf_sys.CfError {
  if self.pos + 2 > self.data.length() {
    raise @cf_sys.CfError::from_message("Truncated PostgreSQL Int16 in payload")
  }
  let hi = self.data[self.pos].to_int() & 0xff
  let lo = self.data[self.pos + 1].to_int() & 0xff
  self.pos = self.pos + 2
  let u = (hi << 8) | lo
  if u >= 0x8000 {
    u - 0x10000
  } else {
    u
  }
}

///|
fn PayloadReader::read_i32_be(
  self : PayloadReader,
) -> Int32 raise @cf_sys.CfError {
  if self.pos + 4 > self.data.length() {
    raise @cf_sys.CfError::from_message("Truncated PostgreSQL Int32 in payload")
  }
  let b0 = self.data[self.pos].to_int() & 0xff
  let b1 = self.data[self.pos + 1].to_int() & 0xff
  let b2 = self.data[self.pos + 2].to_int() & 0xff
  let b3 = self.data[self.pos + 3].to_int() & 0xff
  self.pos = self.pos + 4
  (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
}

///|
fn PayloadReader::read_bytes(
  self : PayloadReader,
  n : Int32,
) -> Bytes raise @cf_sys.CfError {
  if n < 0 || self.pos + n > self.data.length() {
    raise @cf_sys.CfError::from_message(
      "Truncated PostgreSQL byte slice in payload",
    )
  }
  if n == 0 {
    return b""
  }
  let start = self.pos
  self.pos = start + n
  Bytes::makei(n, fn(i) { self.data[start + i] })
}

///|
fn PayloadReader::read_rest(self : PayloadReader) -> Bytes {
  let rem = self.remaining()
  if rem <= 0 {
    return b""
  }
  let start = self.pos
  self.pos = self.data.length()
  Bytes::makei(rem, fn(i) { self.data[start + i] })
}

///|
fn PayloadReader::read_cstr(
  self : PayloadReader,
) -> String raise @cf_sys.CfError {
  let start = self.pos
  let len = self.data.length()
  let mut idx = start
  while idx < len && self.data[idx] != b'\x00' {
    idx = idx + 1
  }
  if idx >= len {
    raise @cf_sys.CfError::from_message(
      "Unterminated C-string in PostgreSQL payload",
    )
  }
  let slice_len = idx - start
  self.pos = idx + 1
  if slice_len == 0 {
    return ""
  }
  let raw = Bytes::makei(slice_len, fn(i) { self.data[start + i] })
  @cf_sys.decode_utf8_lossy(raw)
}
