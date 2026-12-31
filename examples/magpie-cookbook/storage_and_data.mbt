///|
/// Public catalog article stored in Cloudflare D1 (e.g. shared reading lists
/// and public snapshot links). Large 64-bit snowflake IDs (> 2^53 - 1) are
/// stored as `TEXT` because Cloudflare's JS SQLite bridge enforces IEEE-754
/// safe integer range (`±9007199254740991`) on `SqlValue::Int`.
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct PublicCatalogRow {
  slug : String
  snowflake_id : String
  title : String
  site_name : String
  source_url : String
  byline : String?
  excerpt : String
  word_count : Int32
}

///|
/// Readable document snapshot persisted to R2 as JSON.
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct ReadableSnapshot {
  article_id : String
  title : String
  byline : String?
  sanitized_html : String
  word_count : Int32
}

///|
/// KV metadata stored alongside a cached user session.
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct SessionMeta {
  created_at_ms : Int64
  ip_country : String
}

///|
/// Look up a publicly shared Magpie article from D1 using `SqlQuery <+` and
/// `db.first_as()` (decoding SQL `NULL` into `byline : String?` automatically).
pub async fn find_public_article(
  db : @cf.D1Database,
  slug : String,
) -> ReaderArticle? raise Error {
  let q = @cf.SqlQuery::new()
  q <+
    $|SELECT slug, snowflake_id, title, site_name, source_url, byline, excerpt, word_count
    $|FROM public_articles
    $|WHERE slug = \{slug} AND published = \{true}
  let row : PublicCatalogRow? = db.first_as(q)
  match row {
    Some(r) =>
      Some({
        slug: r.slug,
        title: r.title,
        site_name: r.site_name,
        source_url: r.source_url,
        byline: r.byline,
        excerpt: r.excerpt,
        word_count: r.word_count,
        starred: false,
        tags: [],
        highlights: [],
        sanitized_body_html: "<p>Loaded from R2 snapshot</p>",
      })
    None => None
  }
}

///|
/// Query D1 with `SqlQuery::write_in`, `SqlQuery::append`, `db.query_as`,
/// `db.run_query`, `stmt.bind_params`, and `db.batch`.
pub async fn catalog_d1_operations(
  db : @cf.D1Database,
  slugs : Array[String],
  min_words : Int32?,
) -> Array[PublicCatalogRow] raise Error {
  // 1. Dynamic query with write_in + optional SqlQuery::append clause
  let q = @cf.SqlQuery::new()
  q <+
    $|SELECT slug, snowflake_id, title, site_name, source_url, byline, excerpt, word_count
    $|FROM public_articles
    $|WHERE slug IN (\{q => q.write_in(slugs)})
  match min_words {
    Some(min_w) => {
      let extra = @cf.SqlQuery::new()
      extra <+ " AND word_count >= \{min_w}"
      q.append(extra)
    }
    None => ()
  }
  q <+ " ORDER BY word_count DESC"
  let rows : Array[PublicCatalogRow] = db.query_as(q)

  // 2. Single mutation with run_query (large IDs bound as TEXT)
  let log_q = @cf.SqlQuery::new()
  log_q <+
    $|INSERT INTO catalog_audit (snowflake_id, matched_count, recorded_at)
    $|VALUES (\{"9223372036854775801"}, \{rows.length()}, \{@runtime.now_ms()})
  let _ = db.run_query(log_q)

  // 3. Batching prepared statements including heterogeneous `bind_params`
  let update_stmt = db
    .prepare(
      "UPDATE public_articles SET last_viewed_at = ?, featured = ? WHERE slug = ?",
    )
    .bind_params([@runtime.now_ms(), true, slugs.get(0)])
  let insert_q = @cf.SqlQuery::new()
  insert_q <+
    "INSERT INTO view_events (slug, seen_at) VALUES (\{slugs.get(0)}, \{@runtime.now_ms()})"
  let _ = db.batch([update_stmt, db.prepare_query(insert_q)])

  rows
}

///|
/// Stream a request upload directly into R2 (`put_stream`) without buffering
/// in Worker memory, and store a typed JSON snapshot with `put_value`.
pub async fn archive_article_assets_to_r2(
  bucket : @cf.R2Bucket,
  user_id : String,
  article_id : String,
  raw_html_stream : @http.ReadableStream,
  snapshot : ReadableSnapshot,
) -> (String?, String?) raise Error {
  let raw_key = "users/\{user_id}/articles/\{article_id}/original.html"
  let raw_obj = bucket.put_stream(
    raw_key,
    raw_html_stream.to_cf_sys(),
    options=@cf.R2PutOptions::new(
      http_metadata=@cf.R2HTTPMetadata::new(
        content_type="text/html; charset=utf-8",
        cache_control="private, max-age=86400",
      ).to_js_value(),
      custom_metadata={ "article_id": article_id },
    ),
  )

  let snap_key = "users/\{user_id}/articles/\{article_id}/readable.json"
  let snap_obj = bucket.put_value(
    snap_key,
    snapshot,
    options=@cf.R2PutOptions::new(
      http_metadata=@cf.R2HTTPMetadata::new(
        content_type="application/json; charset=utf-8",
      ).to_js_value(),
    ),
  )
  (
    raw_obj.map(fn(o) { o.http_etag() catch { _ => "" } }),
    snap_obj.map(fn(o) { o.http_etag() catch { _ => "" } }),
  )
}

///|
/// Serve an archived image or snapshot from R2 with conditional `If-None-Match`
/// ETag handling (`R2Bucket::get_conditional` -> `R2GetResult`) so unchanged
/// assets return HTTP `304 Not Modified` without transferring the body.
pub async fn serve_r2_asset_conditional(
  req : @http.Request,
  bucket : @cf.R2Bucket,
  r2_key : String,
) -> @http.Response raise Error {
  match req.header("if-none-match") {
    Some(if_none_match) => {
      let opts = @cf.R2GetOptions::new(
        only_if=@cf.R2Conditional::new(etag_does_not_match=if_none_match).to_js_value(),
      )
      match bucket.get_conditional(r2_key, opts) {
        @cf.R2GetResult::Found(body) => {
          let stream = @http.ReadableStream::from_cf_sys(body.body())
          @http.Response::stream(
            stream,
            content_type="application/octet-stream",
            headers=[
              ("etag", body.http_etag()),
              ("cache-control", "private, max-age=86400"),
            ],
          )
        }
        @cf.R2GetResult::PreconditionFailed(meta) =>
          @http.Response::new(b"", status=304, headers=[
            ("etag", meta.http_etag()),
            ("cache-control", "private, max-age=86400"),
          ])
        @cf.R2GetResult::Missing => @http.Response::not_found()
      }
    }
    None =>
      match bucket.get_object(r2_key) {
        Some(body) => {
          let stream = @http.ReadableStream::from_cf_sys(body.body())
          @http.Response::stream(
            stream,
            content_type="application/octet-stream",
            headers=[("etag", body.http_etag())],
          )
        }
        None => @http.Response::not_found()
      }
  }
}

///|
/// Load a typed snapshot JSON from R2, list a user's article prefix with
/// cursor pagination, and batch-delete orphaned keys.
pub async fn read_and_prune_r2_prefix(
  bucket : @cf.R2Bucket,
  prefix : String,
  snapshot_key : String,
) -> (ReadableSnapshot?, Int32) raise Error {
  let snapshot : ReadableSnapshot? = bucket.get_as(snapshot_key)
  let stale_keys : Array[String] = []
  let mut cursor : String? = None
  while true {
    let page = bucket.list(
      options=@cf.R2ListOptions::new(prefix~, limit=100.0, cursor?),
    )
    for obj in page.objects {
      let key = obj.key()
      if key.has_suffix(".tmp") {
        stale_keys.push(key)
      }
    }
    if !page.truncated {
      break
    }
    match page.cursor {
      Some(next) => cursor = Some(next)
      None => break
    }
  }
  if stale_keys.length() > 0 {
    bucket.delete_keys(stale_keys)
  }
  (snapshot, stale_keys.length())
}

///|
/// Cache and read a typed session together with typed metadata in Workers KV.
pub async fn kv_session_roundtrip(
  kv : @cf.KVNamespace,
  token : String,
  user : SessionUser,
  meta : SessionMeta,
) -> (SessionUser?, SessionMeta?) raise Error {
  let key = "session:" + token
  kv.put_value(
    key,
    user,
    options=@cf.KVNamespacePutOptions::new(
      expiration_ttl=3600.0,
      metadata=@cf.json_to_js(ToJson::to_json(meta)),
    ),
  )
  kv.get_with_metadata_as(key)
}

///|
/// Edge-cache a rendered public article response using `@cf.caches()` and
/// invalidate tag-scoped entries via `@cf.cache().purge(...)`.
pub async fn serve_cached_public_page(
  url : String,
  render : async () -> String,
) -> @http.Response raise Error {
  let cache = @cf.caches().default_()
  match cache.match_url(url) {
    Some(hit) => {
      let body = hit.array_buffer()
      @http.Response::bytes(
        body,
        status=hit.status().to_int(),
        content_type="text/html; charset=utf-8",
        headers=[("x-cache", "HIT")],
      )
    }
    None => {
      let html = render()
      let cf_resp = @cf.Response::new(
        body=@cf.js_from_string(html),
        init=@cf.ResponseInit::new(
          status=200.0,
          headers=@cf.headers_init_to_js([
            ("content-type", "text/html; charset=utf-8"),
            ("cache-control", "public, max-age=300"),
          ]),
        ),
      )
      cache.put_url(url, cf_resp)
      @http.Response::html_raw(html, headers=[("x-cache", "MISS")])
    }
  }
}

///|
/// Purge tag-based edge cache entries (matching Magpie's `CachedSession`).
pub async fn invalidate_session_cache(session_id : String) -> Unit raise Error {
  let res = @cf.cache().purge(
    @cf.CachePurgeOptions::new(tags=["session:" + session_id]),
  )
  if !res.success {
    fail("Cache purge failed for session \{session_id}")
  }
}

///|
/// Read Hyperdrive connection parameters safely (never log or return secrets).
pub fn inspect_hyperdrive_target(
  env : @runtime.Env,
) -> (String, Int32, String) raise @cf.CfError {
  let hd = @cf.Hyperdrive::from_env(env, "ANALYTICS_PG")
  (hd.host(), hd.port().to_int(), hd.database())
}
