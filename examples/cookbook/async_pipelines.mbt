///|
/// Parameters for `EnrichBookmarkWorkflow`.
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct EnrichBookmarkParams {
  user_id : String
  bookmark_id : String
  url : String
  require_review : Bool
}

///|
/// Step 1 result: fetched metadata and R2 snapshot location.
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct ExtractedPageStep {
  title : String
  excerpt : String
  r2_key : String
  attempt : Int32
}

///|
/// Workers AI embedding response decoded via `Ai::run_as()`.
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct EmbeddingResponse {
  data : Array[Array[Double]]
}

///|
/// Event payload sent when a reviewer approves a flagged bookmark.
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct ReviewApproval {
  approved_by : String
}

///|
/// Queue job payload enqueued by `UserVault::alarm()` for background
/// Vectorize re-indexing.
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct IndexJob {
  user_id : String
  bookmark_id : String
}

///|
/// Props passed to the `ImageResizer` `WorkerEntrypoint` via `ctx.props()`.
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct ImageResizerProps {
  path : String
  width : Int32
}

///|
/// Trace an async bookmark lookup using OpenTelemetry `@cf.tracing()` and
/// MoonBit `..` cascades on `Span` (mutating `Span` methods return `Unit`, so
/// intermediate calls use `..` and the final call uses `.` with zero `let _ =`).
pub async fn load_bookmark_traced(
  bookmark_id : String,
  user_id : String,
  env : AppEnv,
) -> @http.Response raise Error {
  let kv = env.sessions()
  let cached = @cf.tracing().start_active_span_async("kv.bookmark_lookup", async fn(
    span,
  ) {
    span
    ..set_attr("app.user_id", user_id)
    ..set_attr("app.bookmark_id", bookmark_id)
    .set_attr("cache.key", "bookmark:" + bookmark_id)
    kv.get_text("bookmark:" + bookmark_id)
  })
  match cached {
    Some(value) => @http.Response::json_str(value)
    None => @http.Response::not_found()
  }
}

///|
/// Manual span lifecycle using `start_span`, `defer`, `errdefer`, and `..`
/// cascades when you need explicit control over span completion.
pub async fn tracked_upstream_fetch(url : String) -> @http.Response raise Error {
  let span = @cf.tracing().start_span("upstream.fetch")
  defer (span.end() catch { _ => () })
  errdefer (span.set_status({
    code: Error,
    message: Some("upstream request failed"),
  }) catch {
    _ => ()
  })
  span.set_attr("upstream.host", @http.Url::parse(url).host) catch {
    _ => ()
  }
  let resp = @http.fetch(url)
  if !resp.ok() {
    span.set_status({
      code: Error,
      message: Some("upstream returned non-OK status"),
    }) catch {
      _ => ()
    }
    return @http.Response::error("upstream request failed", status=502)
  }
  @http.Response::json(resp.read_json())
}

///|
/// Durable Cloudflare Workflow: fetches source HTML, archives to R2, generates
/// Workers AI embeddings, upserts into Vectorize, optionally waits for an
/// approval event, and records spans with `@cf.tracing()` `..` cascades.
pub struct EnrichBookmarkWorkflow {
  ctx : @workers.ExecutionContext
  env : AppEnv
}

///|
pub impl @workers.WorkflowEntrypoint for EnrichBookmarkWorkflow

///|
pub fn EnrichBookmarkWorkflow::init(
  ctx : @workers.ExecutionContext,
  env : AppEnv,
) -> EnrichBookmarkWorkflow {
  { ctx, env }
}

///|
pub async fn EnrichBookmarkWorkflow::run(
  self : EnrichBookmarkWorkflow,
  event : @workers.WorkflowEvent,
  step : @workers.WorkflowStep,
) -> Json raise Error {
  let params : EnrichBookmarkParams = event.payload_as()

  @cf.tracing().start_active_span_async("workflow.enrich_bookmark", async fn(
    span,
  ) {
    span
    ..set_attr("app.user_id", params.user_id)
    .set_attr("app.bookmark_id", params.bookmark_id)

    let extracted : ExtractedPageStep = step.do_step_as(
      "fetch-and-archive",
      config=@workers.WorkflowStepConfig::new(
        retries_limit=3,
        retries_delay="5 seconds",
        retries_backoff=Exponential,
        timeout="30 seconds",
      ),
      async fn(step_ctx) {
        if !params.url.has_prefix("https://") &&
          !params.url.has_prefix("http://") {
          // Permanent validation failure — skip retries immediately.
          raise @workers.NonRetryableError(
            "Unsupported URL scheme: \{params.url}",
          )
        }
        let resp = @http.fetch(params.url, timeout_ms=10_000)
        if resp.status == 404 || resp.status == 410 {
          raise @workers.NonRetryableError(
            "Origin returned permanent HTTP \{resp.status}",
          )
        }
        if !resp.ok() {
          fail("Transient origin HTTP \{resp.status}")
        }
        let html = resp.read_text()
        let r2_key = "users/\{params.user_id}/bookmarks/\{params.bookmark_id}/original.html"
        let _ = self.env
          .storage()
          .put_text(
            r2_key,
            html,
            options=@cf.R2PutOptions::new(
              http_metadata=@cf.R2HTTPMetadata::new(
                content_type="text/html; charset=utf-8",
              ),
            ),
          )
        {
          title: "Captured: " + params.url,
          excerpt: if html.length() > 160 {
            html[:160].to_owned()
          } else {
            html
          },
          r2_key,
          attempt: step_ctx.attempt,
        }
      },
    )

    step.sleep("index-cooldown", "2 seconds")

    let mutation_id : String = step.do_step_as("embed-and-index", async fn(
      _step_ctx,
    ) {
      let emb : EmbeddingResponse = self.env
        .ai()
        .run_as("@cf/baai/bge-base-en-v1.5", inputs={
          "text": [extracted.title + "\n" + extracted.excerpt],
        })
      let vector = match emb.data.get(0) {
        Some(v) => v
        None => raise @workers.NonRetryableError("AI returned empty embedding")
      }
      let mutation = self.env
        .vectors()
        .upsert_vectors([
          @cf.VectorizeVector::new(
            id=params.bookmark_id,
            values=vector,
            namespace_=params.user_id,
            metadata={ "title": extracted.title, "r2_key": extracted.r2_key },
          ),
        ])
      mutation.mutation_id
    })

    let reviewed_by : String? = if params.require_review {
      let approval_ev = step.wait_for_event(
        "await-review",
        "bookmark-approved",
        timeout="24 hours",
      )
      let approval : ReviewApproval = approval_ev.payload_as()
      Some(approval.approved_by)
    } else {
      None
    }

    span.set_status({ code: Ok, message: None, })
    {
      "bookmark_id": params.bookmark_id,
      "r2_key": extracted.r2_key,
      "mutation_id": mutation_id,
      "reviewed_by": reviewed_by.map(Json::string).unwrap_or(Json::null()),
    }
  })
}

///|
/// Trigger an `EnrichBookmarkWorkflow` instance and inspect its typed status
/// enum (`InstanceStatusStatus`, including the `Other(String)` forward-compat
/// variant).
pub async fn start_and_check_enrichment(
  env : AppEnv,
  params : EnrichBookmarkParams,
) -> (String, String) raise Error {
  let instance = env
    .enrich_workflow()
    .create_value(params, id="enrich-" + params.bookmark_id)
  let status = instance.status()
  let label = match status.status {
    Queued => "queued"
    Running => "running"
    Complete => "complete"
    Errored => "errored"
    Other(unknown) => unknown
    other => other.to_string()
  }
  (instance.id(), label)
}

///|
/// Queue producer for search re-indexing jobs (`send_value` / `send_batch_values`).
pub async fn enqueue_index_jobs(
  env : AppEnv,
  jobs : Array[IndexJob],
) -> Unit raise Error {
  let queue = env.index_queue()
  if jobs.length() == 1 {
    let _ = queue.send_value(
      jobs[0],
      options=@cf.QueueSendOptions::new(content_type=Json, delay_seconds=5),
    )
  } else if jobs.length() > 1 {
    let _ = queue.send_batch_values(
      jobs,
      options=@cf.QueueSendBatchOptions::new(delay_seconds=2),
    )
  }
}

///|
/// Queue consumer: `MessageBatch::{ack, retry, ack_all, retry_all}` invoke
/// Cloudflare's native methods immediately in call order.
pub async fn handle_index_batch(
  batch : @workers.MessageBatch,
  _env : AppEnv,
  ctx : @workers.ExecutionContext,
) -> Unit {
  let mut all_ok = true
  for msg in batch.messages {
    let job : IndexJob? = Some(msg.body_as()) catch { _ => None }
    match job {
      None =>
        // Malformed payload: ack immediately so it does not poison retries.
        batch.ack(msg.id)
      Some(job) =>
        try {
          let vault = AppExports::from(ctx)
            .user_vault()
            .get_by_name(job.user_id)
          let _ = vault.get_bookmark(job.bookmark_id)
        } catch {
          _ => {
            all_ok = false
            batch.retry(msg.id, delay_seconds=30)
          }
        }
    }
  }
  if all_ok {
    batch.ack_all()
  }
}

///|
/// Semantic search over a user's bookmarks: embed the query with Workers AI
/// (`Ai::run_as`) and query Vectorize (`Vectorize::query_vector`).
pub async fn semantic_search_bookmarks(
  env : AppEnv,
  user_id : String,
  query_text : String,
) -> Array[@cf.VectorizeMatch] raise Error {
  let emb : EmbeddingResponse = env
    .ai()
    .run_as("@cf/baai/bge-base-en-v1.5", inputs={ "text": [query_text] })
  let query_vec = match emb.data.get(0) {
    Some(v) => v
    None => return []
  }
  let matches = env
    .vectors()
    .query_vector(
      query_vec,
      options=@cf.VectorizeQueryOptions::new(
        top_k=10,
        namespace_=user_id,
        return_metadata=All,
      ),
    )
  matches.matches
}

///|
/// Generate a binary social preview image via Workers AI (`Ai::run_bytes`).
pub async fn generate_cover_image(
  env : AppEnv,
  prompt : String,
) -> Bytes raise Error {
  env
  .ai()
  .run_bytes("@cf/black-forest-labs/flux-1-schnell", inputs={ "prompt": prompt })
}

///|
/// `WorkerEntrypoint` invoked via `AppExports::from(ctx).image_resizer(props=...)`
/// with `{ path, width }` in `ctx.props()`, resizing an R2 image stream via
/// Cloudflare Images (bare enum shorthand `fit=ScaleDown`, `format=Webp`).
pub struct ImageResizer {
  ctx : @workers.ExecutionContext
  env : AppEnv
}

///|
pub impl @workers.WorkerEntrypoint for ImageResizer

///|
pub fn ImageResizer::init(
  ctx : @workers.ExecutionContext,
  env : AppEnv,
) -> ImageResizer {
  { ctx, env }
}

///|
pub async fn ImageResizer::fetch(
  self : ImageResizer,
  _req : @http.Request,
) -> @http.Response raise Error {
  let props : ImageResizerProps = self.ctx.props_as() catch {
    _ => return @http.Response::error("Invalid resize props", status=400)
  }
  match self.env.storage().get_object(props.path) {
    None => @http.Response::not_found(msg="Image not found")
    Some(obj) => {
      let out = self.env
        .images()
        .input(obj.body())
        .transform(@cf.ImageTransform::new(width=props.width, fit=ScaleDown))
        .output(@cf.ImageOutputOptions::new(format=Webp, quality=80))
      let ct = out.content_type()
      @http.Response::stream(out.image(), content_type=ct, headers={
        "cache-control": "public, max-age=86400",
      })
    }
  }
}

///|
/// `WorkerEntrypoint` supporting RPC invalidation via `@cf.cache().purge(...)`.
pub struct SessionCache {
  ctx : @workers.ExecutionContext
  env : AppEnv
}

///|
pub impl @workers.WorkerEntrypoint for SessionCache

///|
pub fn SessionCache::init(
  ctx : @workers.ExecutionContext,
  env : AppEnv,
) -> SessionCache {
  { ctx, env }
}

///|
pub async fn SessionCache::invalidate(
  self : SessionCache,
  session_id : String,
) -> Unit raise Error {
  ignore(self)
  invalidate_session_cache(session_id)
}

///|
/// Register manual Service RPC dispatch when not using Vite auto-discovery.
pub fn register_manual_session_rpc() -> Unit {
  @workers.on_service_rpc("SessionCache", async fn(
    _ctx,
    _env,
    method_name,
    args,
  ) {
    match method_name {
      "invalidate" =>
        match args.get(0) {
          Some(String(session_id)) => {
            invalidate_session_cache(session_id)
            { "ok": true }
          }
          _ => fail("invalidate requires session_id string")
        }
      other => fail("Unknown RPC method: \{other}")
    }
  })
}

///|
/// Typed Tail Worker consumer inspecting `TraceLog` and `TraceException`
/// structs directly (no untyped JSON indexing required).
pub fn handle_tail_events(
  events : Array[@workers.TailEvent],
  _env : @workers.Env,
  _ctx : @workers.ExecutionContext,
) -> Unit {
  for ev in events {
    let script = ev.script_name.unwrap_or("unknown")
    for exc in ev.exceptions {
      @workers.log_error("app.tail.exception", data={
        "script": script,
        "outcome": ev.outcome,
        "name": exc.name,
        "message": exc.message,
      })
    }
    for entry in ev.logs {
      if entry.level == "error" {
        @workers.log_warn("app.tail.error_log", data={
          "script": script,
          "timestamp": entry.timestamp,
        })
      }
    }
  }
}

///|
/// Guard digest sending with Cloudflare Rate Limiting (`RateLimit::is_allowed`)
/// and send a weekly reading digest with `@cf.EmailMessage::new` + `SendEmail`.
pub async fn send_weekly_digest_rate_limited(
  env : AppEnv,
  user_id : String,
  recipient : String,
  bookmark_count : Int32,
) -> String? raise Error {
  if !env.digest_limiter().is_allowed("digest:" + user_id) {
    return None
  }
  let raw_mime =
    #|From: digest@example.com
    #|Subject: Your weekly Acme Bookmarks digest
    #|Content-Type: text/plain; charset=utf-8
    #|
    #|You saved new bookmarks this week. Open Acme Bookmarks to keep reading!
  let msg = @cf.EmailMessage::new(
    "digest@example.com",
    recipient,
    raw_mime + "\r\nCount: \{bookmark_count}\r\n",
  )
  let sent = env.mailer().send_email(msg)
  Some(sent.message_id)
}

///|
/// Raw `@cf` escape hatch: use native V8 callbacks (`Headers::for_each`) and
/// forward-compatible `Unknown(String)` enum matching directly on `@cf` types.
pub fn inspect_raw_cf_headers(
  headers : @cf.Headers,
  content_type : @cf.QueueContentType,
) -> (Array[String], String) raise @cf.CfError {
  let names : Array[String] = []
  headers.for_each(fn(_value, name, _parent) { names.push(name) })
  let ct_label = match content_type {
    Json => "json"
    Text => "text"
    Bytes => "bytes"
    V8 => "v8"
    Unknown(raw) => "unknown:" + raw
  }
  (names, ct_label)
}

///|
/// Inbound email handler showing lazy MIME body reading (`msg.raw_bytes()` /
/// `msg.raw_stream()`), zero-cost header rejection, and forwarding to multiple
/// recipients.
pub async fn handle_inbound_email(
  msg : @workers.EmailMessage,
  env : AppEnv,
  _ctx : @workers.ExecutionContext,
) -> Unit raise Error {
  // Reject spam on envelope/headers without ever touching or reading message.raw
  if msg.header("x-spam-flag") == Some("YES") {
    msg.set_reject("Spam rejected")
    return
  }
  // Forward directly to multiple verified recipients
  msg.forward("inbox@example.com")
  msg.forward("archive@example.com", headers={ "x-ingest-source": "email" })

  // Only consume message.raw when archiving the MIME payload to R2
  let raw_mime = msg.raw_bytes()
  let key = "inbound-mail/\{@cf.crypto().random_uuid()}.eml"
  let _ = env.storage().put_bytes(key, raw_mime)
}

///|
/// Register the inbound email handler manually when not using Vite discovery.
pub fn register_inbound_email_handler() -> Unit {
  @workers.on_email(async fn(msg, raw_env, ctx) {
    handle_inbound_email(msg, AppEnv::from(raw_env), ctx)
  })
}

///|
/// Retry an idempotent Durable Object RPC call once when Cloudflare marks the
/// unified `@cf.CfError` as retryable and not overloaded.
/// Uses `stub.rpc_structured` directly so the error type stays `@cf.CfError`
/// (generated typed stubs erase errors to `Error` for `@json.from_json`).
pub async fn fetch_bookmark_with_retry(
  ctx : @workers.ExecutionContext,
  user_id : String,
  bookmark_id : String,
) -> @workers.StructuredValue raise @cf.CfError {
  let stub = @workers.DurableObjectNamespace::from_exports(ctx, "UserVault").get_by_name(
    user_id,
  )
  stub.rpc_structured("get_bookmark", args=[String(bookmark_id)]) catch {
    err if err.is_retryable() && !err.is_overloaded() =>
      stub.rpc_structured("get_bookmark", args=[String(bookmark_id)])
    err => raise err
  }
}

///|
/// Untyped Escape Hatch: for dynamic method names or cross-Worker TypeScript
/// Durable Objects without a generated MoonBit stub, drop down to raw
/// `@workers.Env` and `stub.rpc_structured` / `stub.rpc_js`.
pub async fn call_external_ts_do(
  raw_env : @workers.Env,
  tenant_id : String,
  payload : Bytes,
) -> (@workers.StructuredValue, @cf.JsValue) raise @cf.CfError {
  // moonflare-lint-ignore unknown-binding -- external TS DO outside this Worker's config
  let stub = @workers.durable_object(raw_env, "LEGACY_TS_DO").get_by_name(
    tenant_id,
  )
  let structured = stub.rpc_structured("ingestBinary", args=[
    Bytes(payload),
    Date(@workers.now_ms()),
  ])
  let js_result = stub.rpc_js("getRawHandle", args=[
    @cf.js_from_string(tenant_id),
  ])
  (structured, js_result)
}
