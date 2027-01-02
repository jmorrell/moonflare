///|
/// Wrapper marking a trusted HTML fragment that bypasses HTML escaping when
/// interpolated into an `Html` template.
pub struct HtmlRaw {
  raw : String
}

///|
/// Trait implemented by values interpolated into an `Html` builder via `<+`.
pub(open) trait ToHtml {
  fn write_html(Self, Html) -> Unit
}

///|
/// Auto-escaping HTML template builder supporting MoonBit 1.0 `<+` syntax.
///
/// Escaping protects HTML text content and quoted attribute values
/// (`attr="\{val}"`). It does NOT protect unquoted attributes, inline
/// `<script>`/`<style>` bodies, or unsafe URL schemes (`javascript:`, `data:`)
/// — wrap untrusted link/image URLs with `Html::safe_url(url)` inside
/// `href="\{@http.Html::safe_url(url)}"`.
///
/// ```moonbit nocheck
/// let doc = @http.Html::new()
/// doc <+ $|<!doctype html>
///        $|<h1>\{title}</h1>
///        $|<a href="\{@http.Html::safe_url(link)}">Visit</a>
///        $|<div>\{@http.Html::raw(trusted_html)}</div>
///        $|<ul>\{h => for item in items { h <+ "<li>\{item}</li>" }}</ul>
/// ```
struct Html {
  buf : StringBuilder
}

///|
pub fn Html::new() -> Html {
  { buf: StringBuilder(), }
}

///|
/// Mark a trusted HTML string so it is written verbatim without escaping.
pub fn Html::raw(markup : String) -> HtmlRaw {
  { raw: markup, }
}

///|
/// Emit a leading space and boolean attribute name (`" " + name`) when `cond`
/// is `true`, otherwise emit an empty fragment.
pub fn Html::attr_if(name : String, cond : Bool) -> HtmlRaw {
  { raw: if cond { " \{name}" } else { "" }, }
}

///|
/// Append the contents of another `Html` builder into `self`.
pub fn Html::append(self : Html, other : Html) -> Unit {
  self.buf.write_string(other.buf.to_string())
}

///|
/// Write template literal markup verbatim (used by MoonBit `<+`).
pub fn Html::write_string(self : Html, s : String) -> Unit {
  self.buf.write_string(s)
}

///|
/// Write an interpolated value through `ToHtml` (used by MoonBit `<+`).
pub fn[T : ToHtml] Html::write_string_interpolation(
  self : Html,
  value : T,
) -> Unit {
  value.write_html(self)
}

///|
/// Escape `&`, `<`, `>`, `"`, and `'` into HTML entities and append to `self`.
pub fn Html::write_escaped(self : Html, text : String) -> Unit {
  for c in text {
    match c {
      '&' => self.buf.write_string("&amp;")
      '<' => self.buf.write_string("&lt;")
      '>' => self.buf.write_string("&gt;")
      '"' => self.buf.write_string("&quot;")
      '\'' => self.buf.write_string("&#39;")
      _ => self.buf.write_char(c)
    }
  }
}

///|
/// Sanitize a URL for use in HTML `href`, `src`, or `action` attributes.
///
/// Allows `http:`, `https:`, `mailto:`, root-relative `/path`, `#fragment`,
/// `?query`, and relative paths. Rejects protocol-relative `//...`,
/// backslash-prefixed `\\...`, and dangerous schemes such as `javascript:`,
/// `vbscript:`, and `data:` (including control-character obfuscation like
/// `"java\tscript:"`) by returning `"#"`.
pub fn Html::safe_url(url : String) -> String {
  let trimmed = url.trim().to_owned()
  if trimmed.length() == 0 {
    return "#"
  }
  // Reject ASCII control characters anywhere in the URL (including tabs/CR/LF
  // used to smuggle `java\tscript:` past naive scheme checks).
  for c in trimmed {
    let code = c.to_int()
    if code <= 0x1f || code == 0x7f {
      return "#"
    }
  }
  if trimmed.has_prefix("//") || trimmed.has_prefix("\\") {
    return "#"
  }
  // Scan up to the first `:`, `/`, `?`, or `#` to determine if a scheme exists.
  let scheme_buf = StringBuilder()
  let mut has_colon = false
  for c in trimmed {
    if c == ':' {
      has_colon = true
      break
    }
    if c == '/' || c == '?' || c == '#' {
      break
    }
    scheme_buf.write_char(c)
  }
  if !has_colon {
    return trimmed
  }
  let scheme = scheme_buf.to_string().to_lower()
  if scheme == "http" || scheme == "https" || scheme == "mailto" {
    trimmed
  } else {
    "#"
  }
}

///|
pub impl ToHtml for String with fn write_html(self, doc) {
  doc.write_escaped(self)
}

///|
pub impl ToHtml for StringView with fn write_html(self, doc) {
  doc.write_escaped(self.to_owned())
}

///|
pub impl[T : ToHtml] ToHtml for T? with fn write_html(self, doc) {
  match self {
    Some(v) => v.write_html(doc)
    None => ()
  }
}

///|
pub impl[T : ToHtml] ToHtml for Array[T] with fn write_html(self, doc) {
  for item in self {
    item.write_html(doc)
  }
}

///|
pub impl ToHtml for Int32 with fn write_html(self, doc) {
  doc.buf.write_string(self.to_string())
}

///|
pub impl ToHtml for Int64 with fn write_html(self, doc) {
  doc.buf.write_string(self.to_string())
}

///|
pub impl ToHtml for Double with fn write_html(self, doc) {
  doc.buf.write_string(self.to_string())
}

///|
pub impl ToHtml for Bool with fn write_html(self, doc) {
  doc.buf.write_string(if self { "true" } else { "false" })
}

///|
pub impl ToHtml for HtmlRaw with fn write_html(self, doc) {
  doc.buf.write_string(self.raw)
}

///|
pub impl ToHtml for Html with fn write_html(self, doc) {
  doc.buf.write_string(self.buf.to_string())
}

///|
pub fn Html::to_string(self : Html) -> String {
  self.buf.to_string()
}

///|
pub fn Html::to_response(
  self : Html,
  status~ : Int32 = 200,
  headers? : &ToHeaders,
) -> Response {
  Response::html_raw(self.to_string(), status~, headers?)
}

///|
/// Build an auto-escaped HTML response (`text/html; charset=utf-8`) from an
/// `Html` template builder. Use `Response::html_raw(String)` only for trusted,
/// pre-rendered HTML strings.
pub fn Response::html(
  doc : Html,
  status~ : Int32 = 200,
  headers? : &ToHeaders,
) -> Response {
  doc.to_response(status~, headers?)
}
