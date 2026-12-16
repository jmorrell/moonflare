///|
test "sieve_primes matches SharpFlare oracle" {
  assert_eq(sieve_primes(100000), (9592, 454396537L))
  assert_eq(sieve_primes(0), (0, 0L))
  assert_eq(sieve_primes(1), (0, 0L))
  assert_eq(sieve_primes(2), (1, 2L))
  assert_eq(sieve_primes(10), (4, 17L))
}

///|
test "transform_json parses, reverses unicode, and sums values" {
  let raw = "{\"id\":42,\"message\":\"hello!\",\"values\":[1,2,3,4]}"
  let out = transform_json(raw, "moonbit") catch { _ => "ERR" }
  assert_eq(
    out, "{\"id\":42,\"reversed\":\"!olleh\",\"sum\":10,\"count\":4,\"runtime\":\"moonbit\"}",
  )
  let unicode_raw = "{\"id\":7,\"message\":\"😀ab\",\"values\":[-5,15]}"
  let unicode_out = transform_json(unicode_raw, "moonbit") catch { _ => "ERR" }
  assert_eq(
    unicode_out, "{\"id\":7,\"reversed\":\"ba😀\",\"sum\":10,\"count\":2,\"runtime\":\"moonbit\"}",
  )
}

///|
test "transform_json rejects malformed input" {
  let bad = transform_json("not json", "moonbit") catch { _ => "caught" }
  assert_eq(bad, "caught")
  let wrong_shape = transform_json("{\"id\":1}", "moonbit") catch {
    _ => "caught"
  }
  assert_eq(wrong_shape, "caught")
}

///|
test "compute_json clamps limit and reports sieve results" {
  assert_eq(
    compute_json(100000, "moonbit"),
    "{\"limit\":100000,\"count\":9592,\"sum\":454396537,\"runtime\":\"moonbit\"}",
  )
  assert_eq(
    compute_json(1, "moonbit"),
    "{\"limit\":2,\"count\":1,\"sum\":2,\"runtime\":\"moonbit\"}",
  )
  let clamped = compute_json(1000000, "moonbit")
  assert_true(clamped.has_prefix("{\"limit\":500000,"))
}

///|
test "render_markdown handles headings, lists, quotes, and code" {
  let md = "# Hello\n\nA **bold** and *italic* paragraph with `code` and [link](https://example.com?a=1&b=2).\n\n- one\n- two\n\n> quoted text\n\n```\n<script>alert(\"x\")</script>\n```"
  let html = render_markdown(md)
  assert_eq(
    html, "<h1>Hello</h1><p>A <strong>bold</strong> and <em>italic</em> paragraph with <code>code</code> and <a href=\"https://example.com?a=1&amp;b=2\">link</a>.</p><ul><li>one</li><li>two</li></ul><blockquote>quoted text</blockquote><pre><code>&lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt;</code></pre>",
  )
}

///|
test "render_markdown escapes html and supports all heading levels" {
  assert_eq(
    render_markdown("###### Six & \"quotes\" <tag>"),
    "<h6>Six &amp; &quot;quotes&quot; &lt;tag&gt;</h6>",
  )
  assert_eq(render_markdown("plain <text>"), "<p>plain &lt;text&gt;</p>")
}

///|
test "parse_limit defaults on invalid input" {
  assert_eq(parse_limit("12345"), 12345)
  assert_eq(parse_limit(" 42 "), 42)
  assert_eq(parse_limit("nope"), 50000)
  assert_eq(parse_limit(""), 50000)
}
