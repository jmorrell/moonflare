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
/// Auto-escaping HTML template builder supporting MoonBit 1.0 `<+` syntax:
///
/// ```moonbit nocheck
/// let doc = @http.Html::new()
/// doc <+ $|<!doctype html>
///        $|<h1>\{title}</h1>
///        $|<div>\{@http.Html::raw(trusted_html)}</div>
///        $|<ul>\{h => for item in items { h <+ "<li>\{item}</li>" }}</ul>
/// ```
pub struct Html {
  priv buf : StringBuilder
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
pub impl ToHtml for String with fn write_html(self, doc) {
  doc.write_escaped(self)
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
  Response::html(self.to_string(), status~, headers?)
}

///|
pub fn Response::html_doc(
  doc : Html,
  status~ : Int32 = 200,
  headers? : &ToHeaders,
) -> Response {
  doc.to_response(status~, headers?)
}
