///|
/// Note annotation attached to a saved bookmark.
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct BookmarkNote {
  id : String
  quote : String
  comment : String?
}

///|
/// View model rendered by the server-side bookmark page.
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct BookmarkView {
  slug : String
  title : String
  site_name : String
  source_url : String
  author : String?
  excerpt : String
  word_count : Int32
  starred : Bool
  tags : Array[String]
  notes : Array[BookmarkNote]
  /// Pre-sanitized HTML produced by a trusted content sanitizer.
  sanitized_body_html : String
}

///|
/// Render a single note card as a composable `@http.Html` fragment.
/// `Html` implements `ToHtml`, so fragments nest cleanly inside `<+`.
pub fn render_note_card(note : BookmarkNote) -> @http.Html {
  let comment_block : @http.Html? = match note.comment {
    Some(text) => {
      let p = @http.Html::new()
      p <+ "<p class=\"comment\">\{text}</p>"
      Some(p)
    }
    None => None
  }
  let card = @http.Html::new()
  card <+
    $|<aside class="note" data-id="\{note.id}">
    $|  <blockquote>\{note.quote}</blockquote>
    $|  \{comment_block}
    $|</aside>
  card
}

///|
/// Render a server-side HTML page using `@http.Html` + MoonBit `<+`:
/// - Untrusted strings (`title`, `site_name`, `excerpt`, `tags`, `quote`) are
///   HTML-escaped automatically.
/// - `Option[T]` values (`author_el`, `comment_block`) emit nothing when `None`.
/// - `Html::safe_url(...)` blocks `javascript:`, `data:`, and control-character
///   obfuscation in `href` / `src` attributes.
/// - `Html::raw(...)` opts in explicitly for already-sanitized HTML.
/// - `@http.Response::html(doc, ...)` is safe by default (accepting `@http.Html`,
///   not raw `String`).
pub fn render_bookmark_page(bookmark : BookmarkView) -> @http.Response {
  let safe_source = @http.Html::safe_url(bookmark.source_url)
  let reading_minutes = if bookmark.word_count <= 0 {
    1
  } else {
    (bookmark.word_count + 199) / 200
  }
  let author_el : @http.Html? = match bookmark.author {
    Some(name) => {
      let span = @http.Html::new()
      span <+ "<span class=\"author\">By \{name}</span>"
      Some(span)
    }
    None => None
  }
  let note_cards : Array[@http.Html] = bookmark.notes.map(render_note_card)

  let doc = @http.Html::new()
  doc <+
    $|<!doctype html>
    $|<html lang="en">
    $|<head>
    $|  <meta charset="utf-8" />
    $|  <title>\{bookmark.title} — Acme Bookmarks</title>
    $|</head>
    $|<body data-starred="\{bookmark.starred}">
    $|  <article class="bookmark" data-slug="\{bookmark.slug}">
    $|    <header>
    $|      <h1>\{bookmark.title}</h1>
    $|      <p class="meta">
    $|        <a href="\{safe_source}" rel="noopener noreferrer">\{bookmark.site_name}</a>
    $|        \{author_el}
    $|        <span>\{bookmark.word_count} words · \{reading_minutes} min read</span>
    $|      </p>
    $|      <p class="excerpt">\{bookmark.excerpt}</p>
    $|      <ul class="tags">\{h => for tag in bookmark.tags { h <+ "<li>#\{tag}</li>" }}</ul>
    $|    </header>
    $|    <section class="prose">
    $|      \{@http.Html::raw(bookmark.sanitized_body_html)}
    $|    </section>
    $|    <section class="notes">
    $|      \{note_cards}
    $|    </section>
    $|  </article>
    $|</body>
    $|</html>

  @http.Response::html(doc, headers={
    "cache-control": "private, max-age=60",
    "x-content-type-options": "nosniff",
  })
}

///|
/// Return a pre-rendered static HTML document using the explicit
/// `@http.Response::html_raw(...)` escape hatch (never pass untrusted input).
pub fn render_static_maintenance_page() -> @http.Response {
  @http.Response::html_raw(
    "<!doctype html><h1>Scheduled Maintenance</h1><p>Back shortly.</p>",
    status=503,
    headers={ "retry-after": "120" },
  )
}
