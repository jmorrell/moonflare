///|
/// Highlight annotation attached to a saved Magpie article.
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct ReaderHighlight {
  id : String
  quote : String
  note : String?
}

///|
/// View model rendered by Magpie's server-side reader view.
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct ReaderArticle {
  slug : String
  title : String
  site_name : String
  source_url : String
  byline : String?
  excerpt : String
  word_count : Int32
  starred : Bool
  tags : Array[String]
  highlights : Array[ReaderHighlight]
  /// Pre-sanitized reader HTML produced by Magpie's content extractor.
  sanitized_body_html : String
}

///|
/// Render a single highlight card as a composable `@http.Html` fragment.
/// `Html` implements `ToHtml`, so fragments nest cleanly inside `<+`.
pub fn render_highlight_card(hl : ReaderHighlight) -> @http.Html {
  let note_block : @http.Html? = match hl.note {
    Some(text) => {
      let p = @http.Html::new()
      p <+ "<p class=\"note\">\{text}</p>"
      Some(p)
    }
    None => None
  }
  let card = @http.Html::new()
  card <+
    $|<aside class="highlight" data-id="\{hl.id}">
    $|  <blockquote>\{hl.quote}</blockquote>
    $|  \{note_block}
    $|</aside>
  card
}

///|
/// Render Magpie's article reader page using `@http.Html` + MoonBit `<+`:
/// - Untrusted strings (`title`, `site_name`, `excerpt`, `tags`, `quote`) are
///   HTML-escaped automatically.
/// - `Option[T]` values (`byline`, `note_block`) emit nothing when `None`.
/// - `Html::safe_url(...)` blocks `javascript:`, `data:`, and control-character
///   obfuscation in `href` attributes.
/// - `Html::raw(...)` opts in explicitly for already-sanitized reader HTML.
/// - `doc.to_response(headers=...)` accepts any `&ToHeaders` value.
pub fn render_article_reader(article : ReaderArticle) -> @http.Response {
  let safe_source = @http.Html::safe_url(article.source_url)
  let reading_minutes = if article.word_count <= 0 {
    1
  } else {
    (article.word_count + 199) / 200
  }
  let byline_el : @http.Html? = match article.byline {
    Some(author) => {
      let span = @http.Html::new()
      span <+ "<span class=\"byline\">By \{author}</span>"
      Some(span)
    }
    None => None
  }
  let highlight_cards : Array[@http.Html] = article.highlights.map(
    render_highlight_card,
  )

  let doc = @http.Html::new()
  doc <+
    $|<!doctype html>
    $|<html lang="en">
    $|<head>
    $|  <meta charset="utf-8" />
    $|  <title>\{article.title} — Magpie</title>
    $|</head>
    $|<body data-starred="\{article.starred}">
    $|  <article class="reader" data-slug="\{article.slug}">
    $|    <header>
    $|      <h1>\{article.title}</h1>
    $|      <p class="meta">
    $|        <a href="\{safe_source}" rel="noopener noreferrer">\{article.site_name}</a>
    $|        \{byline_el}
    $|        <span>\{article.word_count} words · \{reading_minutes} min read</span>
    $|      </p>
    $|      <p class="excerpt">\{article.excerpt}</p>
    $|      <ul class="tags">\{h => for tag in article.tags { h <+ "<li>#\{tag}</li>" }}</ul>
    $|    </header>
    $|    <section class="prose">
    $|      \{@http.Html::raw(article.sanitized_body_html)}
    $|    </section>
    $|    <section class="highlights">
    $|      \{highlight_cards}
    $|    </section>
    $|  </article>
    $|</body>
    $|</html>

  @http.Response::html(doc, status=200, headers=[
    ("cache-control", "private, max-age=60"),
    ("x-content-type-options", "nosniff"),
  ])
}
