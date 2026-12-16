///|
/// Exact Sieve of Eratosthenes matching SharpFlare's compute workload.
/// Returns `(prime_count, prime_sum)`.
pub fn sieve_primes(limit : Int32) -> (Int32, Int64) {
  if limit < 2 {
    return (0, 0L)
  }
  let composite : FixedArray[Byte] = FixedArray::make(limit + 1, b'\x00')
  let mut count = 0
  let mut sum : Int64 = 0L
  let mut i = 2
  while i <= limit {
    if composite[i] == b'\x00' {
      count = count + 1
      sum = sum + i.to_int64()
      if i.to_int64() * i.to_int64() <= limit.to_int64() {
        let mut j = i * i
        while j <= limit {
          composite[j] = b'\x01'
          j = j + i
        }
      }
    }
    i = i + 1
  }
  (count, sum)
}

///|
/// SharpFlare `POST /json` workload: parse `{id, message, values}`, reverse
/// `message` by Unicode characters, sum `values`, and return a JSON string.
pub fn transform_json(raw : String, runtime_name : String) -> String raise {
  let root = @runtime.parse_json(raw)
  let obj = match root {
    Object(map) => map
    _ => fail("JSON body must be an object")
  }
  let id = match obj.get("id") {
    Some(Number(_, ..) as id) => id
    _ => fail("JSON field \"id\" must be a number")
  }
  let message = match obj.get("message") {
    Some(String(s)) => s
    _ => fail("JSON field \"message\" must be a string")
  }
  let values = match obj.get("values") {
    Some(Array(arr)) => arr
    _ => fail("JSON field \"values\" must be an array")
  }
  let mut sum : Int64 = 0L
  for value in values {
    match value {
      Number(n, ..) => sum = sum + n.to_int64()
      _ => fail("JSON field \"values\" must contain only numbers")
    }
  }
  let reversed = message.rev()
  let count = values.length()
  let id_text = @runtime.stringify_json(id)
  let reversed_text = @runtime.stringify_json(Json::string(reversed))
  let runtime_text = @runtime.stringify_json(Json::string(runtime_name))
  let out = StringBuilder()
  out.write_string("{\"id\":")
  out.write_string(id_text)
  out.write_string(",\"reversed\":")
  out.write_string(reversed_text)
  out.write_string(",\"sum\":")
  out.write_string(sum.to_string())
  out.write_string(",\"count\":")
  out.write_string(count.to_string())
  out.write_string(",\"runtime\":")
  out.write_string(runtime_text)
  out.write_string("}")
  out.to_string()
}

///|
/// Parse a query-string `n` parameter, defaulting to `50000` when absent or
/// malformed.
pub fn parse_limit(raw : String) -> Int32 {
  match @runtime.parse_int(raw) {
    Some(v) => v
    None => 50000
  }
}

///|
/// SharpFlare `GET /compute` workload: clamp `limit` to `[2, 500000]`, run the
/// prime sieve, and return a JSON string.
pub fn compute_json(limit : Int32, runtime_name : String) -> String {
  let n = if limit < 2 { 2 } else if limit > 500000 { 500000 } else { limit }
  let (count, sum) = sieve_primes(n)
  let runtime_text = @runtime.stringify_json(Json::string(runtime_name))
  let out = StringBuilder()
  out.write_string("{\"limit\":")
  out.write_string(n.to_string())
  out.write_string(",\"count\":")
  out.write_string(count.to_string())
  out.write_string(",\"sum\":")
  out.write_string(sum.to_string())
  out.write_string(",\"runtime\":")
  out.write_string(runtime_text)
  out.write_string("}")
  out.to_string()
}

///|
fn escape_html_into(out : StringBuilder, text : String) -> Unit {
  for c in text {
    match c {
      '&' => out.write_string("&amp;")
      '<' => out.write_string("&lt;")
      '>' => out.write_string("&gt;")
      '"' => out.write_string("&quot;")
      _ => out.write_char(c)
    }
  }
}

///|
fn escape_html(text : String) -> String {
  let out = StringBuilder()
  escape_html_into(out, text)
  out.to_string()
}

///|
fn write_escaped_chars(
  out : StringBuilder,
  chars : Array[Char],
  start : Int32,
  end : Int32,
) -> Unit {
  let mut i = start
  while i < end {
    match chars[i] {
      '&' => out.write_string("&amp;")
      '<' => out.write_string("&lt;")
      '>' => out.write_string("&gt;")
      '"' => out.write_string("&quot;")
      c => out.write_char(c)
    }
    i = i + 1
  }
}

///|
fn render_inline_range(
  chars : Array[Char],
  start : Int32,
  end : Int32,
  out : StringBuilder,
) -> Unit {
  let n = end
  let mut i = start
  while i < n {
    let c = chars[i]
    match c {
      '`' => {
        let mut close = -1
        let mut j = i + 1
        while j < n {
          if chars[j] == '`' {
            close = j
            break
          }
          j = j + 1
        }
        if close >= 0 {
          out.write_string("<code>")
          write_escaped_chars(out, chars, i + 1, close)
          out.write_string("</code>")
          i = close + 1
        } else {
          out.write_char('`')
          i = i + 1
        }
      }
      '*' =>
        if i + 1 < n && chars[i + 1] == '*' {
          let mut close = -1
          let mut j = i + 2
          while j + 1 < n {
            if chars[j] == '*' && chars[j + 1] == '*' {
              close = j
              break
            }
            j = j + 1
          }
          if close >= 0 {
            out.write_string("<strong>")
            render_inline_range(chars, i + 2, close, out)
            out.write_string("</strong>")
            i = close + 2
          } else {
            out.write_char('*')
            i = i + 1
          }
        } else {
          let mut close = -1
          let mut j = i + 1
          while j < n {
            if chars[j] == '*' {
              close = j
              break
            }
            j = j + 1
          }
          if close > i + 1 {
            out.write_string("<em>")
            render_inline_range(chars, i + 1, close, out)
            out.write_string("</em>")
            i = close + 1
          } else {
            out.write_char('*')
            i = i + 1
          }
        }
      '[' => {
        let mut rb = -1
        let mut j = i + 1
        while j < n {
          if chars[j] == ']' {
            rb = j
            break
          }
          j = j + 1
        }
        if rb >= 0 && rb + 1 < n && chars[rb + 1] == '(' {
          let mut rp = -1
          let mut k = rb + 2
          while k < n {
            if chars[k] == ')' {
              rp = k
              break
            }
            k = k + 1
          }
          if rp >= 0 {
            out.write_string("<a href=\"")
            write_escaped_chars(out, chars, rb + 2, rp)
            out.write_string("\">")
            render_inline_range(chars, i + 1, rb, out)
            out.write_string("</a>")
            i = rp + 1
          } else {
            out.write_char('[')
            i = i + 1
          }
        } else {
          out.write_char('[')
          i = i + 1
        }
      }
      '&' => {
        out.write_string("&amp;")
        i = i + 1
      }
      '<' => {
        out.write_string("&lt;")
        i = i + 1
      }
      '>' => {
        out.write_string("&gt;")
        i = i + 1
      }
      '"' => {
        out.write_string("&quot;")
        i = i + 1
      }
      _ => {
        out.write_char(c)
        i = i + 1
      }
    }
  }
}

///|
fn render_inline(text : String) -> String {
  let chars = text.to_array()
  let out = StringBuilder()
  render_inline_range(chars, 0, chars.length(), out)
  out.to_string()
}

///|
fn split_lines(md : String) -> Array[String] {
  let lines : Array[String] = []
  for view in md.split("\n") {
    let line = view.to_owned()
    if line.has_suffix("\r") {
      lines.push(line[:line.length() - 1].to_owned())
    } else {
      lines.push(line)
    }
  }
  lines
}

///|
fn heading_level(line : String) -> Int32 {
  let chars = line.to_array()
  let n = chars.length()
  let mut level = 0
  while level < n && level < 6 && chars[level] == '#' {
    level = level + 1
  }
  if level > 0 && level < n && chars[level] == ' ' {
    level
  } else {
    0
  }
}

///|
fn is_list_line(line : String) -> Bool {
  line.has_prefix("- ") || line.has_prefix("* ")
}

///|
fn is_quote_line(line : String) -> Bool {
  line == ">" || line.has_prefix("> ")
}

///|
fn is_block_start(line : String) -> Bool {
  if line.has_prefix("```") {
    true
  } else if heading_level(line) > 0 {
    true
  } else if is_list_line(line) {
    true
  } else {
    is_quote_line(line)
  }
}

///|
fn is_blank(line : String) -> Bool {
  line.trim().is_empty()
}

///|
fn write_heading_tag(
  out : StringBuilder,
  prefix : String,
  level : Int32,
  suffix : String,
) -> Unit {
  out.write_string(prefix)
  out.write_string(level.to_string())
  out.write_string(suffix)
}

///|
/// Pure-algorithm Markdown-to-HTML renderer supporting headings, fenced code
/// blocks, unordered lists, blockquotes, paragraphs, inline bold/italic/code,
/// links, and HTML escaping.
pub fn render_markdown(md : String) -> String {
  let lines = split_lines(md)
  let total = lines.length()
  let out = StringBuilder()
  let mut i = 0
  while i < total {
    let line = lines[i]
    if is_blank(line) {
      i = i + 1
      continue
    }
    if line.has_prefix("```") {
      i = i + 1
      let code = StringBuilder()
      let mut first = true
      while i < total && !lines[i].has_prefix("```") {
        if !first {
          code.write_string("\n")
        }
        code.write_string(lines[i])
        first = false
        i = i + 1
      }
      if i < total && lines[i].has_prefix("```") {
        i = i + 1
      }
      out.write_string("<pre><code>")
      out.write_string(escape_html(code.to_string()))
      out.write_string("</code></pre>")
    } else {
      let level = heading_level(line)
      if level > 0 {
        let content = line[level + 1:].trim().to_owned()
        write_heading_tag(out, "<h", level, ">")
        out.write_string(render_inline(content))
        write_heading_tag(out, "</h", level, ">")
        i = i + 1
      } else if is_list_line(line) {
        out.write_string("<ul>")
        while i < total && is_list_line(lines[i]) {
          let item = lines[i][2:].trim().to_owned()
          out.write_string("<li>")
          out.write_string(render_inline(item))
          out.write_string("</li>")
          i = i + 1
        }
        out.write_string("</ul>")
      } else if is_quote_line(line) {
        let quote_parts : Array[String] = []
        while i < total && is_quote_line(lines[i]) {
          let raw = lines[i]
          let content = if raw == ">" { "" } else { raw[2:].trim().to_owned() }
          if !content.is_empty() {
            quote_parts.push(content)
          }
          i = i + 1
        }
        let joined = quote_parts.join(" ")
        out.write_string("<blockquote>")
        out.write_string(render_inline(joined))
        out.write_string("</blockquote>")
      } else {
        let paragraph_parts : Array[String] = []
        while i < total && !is_blank(lines[i]) && !is_block_start(lines[i]) {
          paragraph_parts.push(lines[i].trim().to_owned())
          i = i + 1
        }
        let joined = paragraph_parts.join(" ")
        out.write_string("<p>")
        out.write_string(render_inline(joined))
        out.write_string("</p>")
      }
    }
  }
  out.to_string()
}
