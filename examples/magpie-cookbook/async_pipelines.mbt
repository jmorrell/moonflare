///|
/// Workflow parameters matching Magpie's `SaveLibraryItemWorkflow`.
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct EnrichArticleParams {
  user_id : String
  article_id : String
  url : String
  require_review : Bool
}

///|
/// Step 1 result: fetched metadata and R2 snapshot location.
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct ExtractedArticleStep {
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
/// Event payload sent when a human approves a flagged article import.
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct ReviewApproval {
  approved_by : String
}

///|
/// Queue job payload enqueued by `UserArchive::alarm()` for background
/// Vectorize re-indexing.
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct ReindexJob {
  user_id : String
  article_id : String
}

///|
/// Props passed to Magpie's `ResizeImage` `WorkerEntrypoint` via `ctx.props()`.
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct ResizeImageProps {
  path : String
  width : Int32
}

///|
/// Durable Cloudflare Workflow modeled on Magpie's `SaveLibraryItemWorkflow`:
/// fetches source HTML, archives to R2, generates Workers AI embeddings,
/// upserts into Vectorize, optionally waits for an approval event, and records
/// spans with `@cf.tracing()`.
pub struct EnrichArticleWorkflow {
  ctx : @runtime.ExecutionContext
  env : AppEnv
}

///|
pub impl @bindings.WorkflowEntrypoint for EnrichArticleWorkflow with fn init(
  ctx,
  env,
) {
  { ctx, env: AppEnv::from(env), }
}

///|
pub async fn EnrichArticleWorkflow::run(
  self : EnrichArticleWorkflow,
  event : @bindings.WorkflowEvent,
  step : @bindings.WorkflowStep,
) -> Json raise Error {
  let params : EnrichArticleParams = event.payload_as()

  @cf.tracing().start_active_span_async("workflow.enrich_article", async fn(
    span,
  ) {
    let _ = span
      .set_attr("magpie.user_id", params.user_id)
      .set_attr("magpie.article_id", params.article_id)

    let extracted : ExtractedArticleStep = step.do_step_as(
      "fetch-and-archive",
      config=@bindings.WorkflowStepConfig::new(
        retries_limit=3,
        retries_delay="5 seconds",
        retries_backoff="exponential",
        timeout="30 seconds",
      ),
      async fn(step_ctx) {
        if !params.url.has_prefix("https://") &&
          !params.url.has_prefix("http://") {
          // Permanent validation failure — skip retries immediately.
          raise @bindings.NonRetryableError(
            "Unsupported URL scheme: \{params.url}",
          )
        }
        let resp = @bindings.fetch(params.url, timeout_ms=10_000)
        if resp.status == 404 || resp.status == 410 {
          raise @bindings.NonRetryableError(
            "Origin returned permanent HTTP \{resp.status}",
          )
        }
        if !resp.ok() {
          fail("Transient origin HTTP \{resp.status}")
        }
        let html = resp.read_text()
        let r2_key = "users/\{params.user_id}/articles/\{params.article_id}/original.html"
        let _ = self
          .env
          .r2_bucket()
          .put_text(
            r2_key,
            html,
            options=@cf.R2PutOptions::new(
              http_metadata=@cf.R2HTTPMetadata::new(
                content_type="text/html; charset=utf-8",
              ).to_js_value(),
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
      let emb : EmbeddingResponse = self
        .env
        .ai()
        .run_as("@cf/baai/bge-base-en-v1.5", inputs={
          "text": [extracted.title + "\n" + extracted.excerpt],
        })
      let vector = match emb.data.get(0) {
        Some(v) => v
        None => raise @bindings.NonRetryableError("AI returned empty embedding")
      }
      let mutation = self
        .env
        .vectors()
        .upsert_vectors([
          @cf.VectorizeVector::new(
            id=params.article_id,
            values=vector,
            namespace_=params.user_id,
            metadata=@cf.json_to_js({
              "title": extracted.title,
              "r2_key": extracted.r2_key,
            }),
          ),
        ])
      mutation.mutation_id
    })

    let reviewed_by : String? = if params.require_review {
      let approval_ev = step.wait_for_event(
        "await-review",
        "article-approved",
        timeout="24 hours",
      )
      let approval : ReviewApproval = approval_ev.payload_as()
      Some(approval.approved_by)
    } else {
      None
    }

    let _ = span.set_status({
      code: @cf.TracingSpanStatusCode::Ok,
      message: None,
    })
    {
      "article_id": params.article_id,
      "r2_key": extracted.r2_key,
      "mutation_id": mutation_id,
      "reviewed_by": match reviewed_by {
        Some(name) => Json::string(name)
        None => Json::null()
      },
    }
  })
}

///|
/// Trigger an `EnrichArticleWorkflow` instance and inspect its typed status
/// enum (`InstanceStatusStatus`, including the `Other(String)` forward-compat
/// variant).
pub async fn start_and_check_enrichment(
  env : AppEnv,
  params : EnrichArticleParams,
) -> (String, String) raise Error {
  let wf = env.enrich_workflow()
  let instance = wf.create(
    options=@cf.WorkflowInstanceCreateOptions::new(
      id="enrich-" + params.article_id,
      params=@cf.json_to_js(ToJson::to_json(params)),
    ),
  )
  let status = instance.status()
  let label = match status.status {
    @cf.InstanceStatusStatus::Queued => "queued"
    @cf.InstanceStatusStatus::Running => "running"
    @cf.InstanceStatusStatus::Complete => "complete"
    @cf.InstanceStatusStatus::Errored => "errored"
    @cf.InstanceStatusStatus::Other(unknown) => unknown
    other => @cf.js_as_string(other.to_js_value())
  }
  (instance.id(), label)
}

///|
/// Queue producer + consumer for Magpie search re-indexing.
/// `MessageBatch::{ack, retry, ack_all, retry_all}` invoke Cloudflare's native
/// methods immediately in call order.
pub async fn enqueue_reindex_jobs(
  env : AppEnv,
  jobs : Array[ReindexJob],
) -> Unit raise Error {
  let queue = env.enrich_queue()
  if jobs.length() == 1 {
    let _ = queue.send_value(
      jobs[0],
      options=@cf.QueueSendOptions::new(
        content_type=@cf.QueueContentType::Json,
        delay_seconds=5.0,
      ),
    )
  } else if jobs.length() > 1 {
    let _ = queue.send_batch_values(
      jobs,
      options=@cf.QueueSendBatchOptions::new(delay_seconds=2.0),
    )
  }
}

///|
pub async fn handle_reindex_batch(
  batch : @bindings.MessageBatch,
  env : AppEnv,
  _ctx : @runtime.ExecutionContext,
) -> Unit {
  let mut all_ok = true
  for msg in batch.messages {
    let job : ReindexJob? = Some(msg.body_as()) catch { _ => None }
    match job {
      None =>
        // Malformed payload: ack immediately so it does not poison retries.
        batch.ack(msg.id)
      Some(job) =>
        try {
          let archive = env.user_archive().get_by_name(job.user_id)
          let _ = archive.get_article(job.article_id)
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
/// Semantic search over a user's Magpie library: embed the query with Workers
/// AI (`Ai::run_as`) and query Vectorize (`Vectorize::query_vector`).
pub async fn semantic_search_library(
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
        top_k=10.0,
        namespace_=user_id,
        return_metadata=@cf.js_from_string("all"),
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
  env.ai().run_bytes("@cf/black-forest-labs/flux-1-schnell", inputs={
    "prompt": prompt,
  })
}

///|
/// `WorkerEntrypoint` modeled directly on Magpie's `ResizeImage`:
/// invoked via `AppExports::from(ctx).resize_image(props=...)` with `{ path, width }`
/// in `ctx.props()`, resizes an R2 image stream via Cloudflare Images, and returns
/// a cacheable response.
pub struct ResizeImage {
  ctx : @runtime.ExecutionContext
  env : AppEnv
}

///|
pub impl @bindings.WorkerEntrypoint for ResizeImage with fn init(ctx, env) {
  { ctx, env: AppEnv::from(env), }
}

///|
pub async fn ResizeImage::fetch(
  self : ResizeImage,
  _req : @http.Request,
) -> @http.Response raise Error {
  let props : ResizeImageProps = @json.from_json(self.ctx.props()) catch {
    _ => return @http.Response::error("Invalid resize props", status=400)
  }
  match self.env.r2_bucket().get_object(props.path) {
    None => @http.Response::not_found(msg="Image not found")
    Some(obj) => {
      let out = self
        .env
        .images()
        .input(obj.body())
        .transform(
          @cf.ImageTransform::new(
            width=props.width.to_double(),
            fit=@cf.ImageFit::ScaleDown,
          ),
        )
        .output(
          @cf.ImageOutputOptions::new(
            format=@cf.ImageOutputFormat::Webp,
            quality=80.0,
          ),
        )
      let ct = out.content_type()
      let stream = @http.ReadableStream::from_cf_sys(out.image())
      @http.Response::stream(stream, content_type=ct, headers=[
        ("cache-control", "public, max-age=86400"),
      ])
    }
  }
}

///|
/// `WorkerEntrypoint` modeled on Magpie's `CachedSession` supporting RPC
/// invalidation via `@cf.cache().purge(...)`.
pub struct CachedSession {
  ctx : @runtime.ExecutionContext
  env : AppEnv
}

///|
pub impl @bindings.WorkerEntrypoint for CachedSession with fn init(ctx, env) {
  { ctx, env: AppEnv::from(env), }
}

///|
pub async fn CachedSession::invalidate(
  self : CachedSession,
  session_id : String,
) -> Unit raise Error {
  ignore(self)
  invalidate_session_cache(session_id)
}

///|
/// Register manual Service RPC dispatch when not using Vite auto-discovery.
pub fn register_manual_session_rpc() -> Unit {
  @bindings.on_service_rpc("CachedSession", async fn(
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
  events : Array[@bindings.TailEvent],
  _env : @runtime.Env,
  _ctx : @runtime.ExecutionContext,
) -> Unit {
  for ev in events {
    let script = ev.script_name.unwrap_or("unknown")
    for exc in ev.exceptions {
      @runtime.log_error("magpie.tail.exception", data={
        "script": script,
        "outcome": ev.outcome,
        "name": exc.name,
        "message": exc.message,
      })
    }
    for entry in ev.logs {
      if entry.level == "error" {
        @runtime.log_warn("magpie.tail.error_log", data={
          "script": script,
          "timestamp": entry.timestamp,
        })
      }
    }
  }
}

///|
/// Guard save endpoints with Cloudflare Rate Limiting (`RateLimit::is_allowed`)
/// and send a weekly reading digest with `@cf.EmailMessage::new` + `SendEmail`.
pub async fn send_weekly_digest_rate_limited(
  env : AppEnv,
  user_id : String,
  recipient : String,
  article_count : Int32,
) -> String? raise Error {
  if !env.digest_limiter().is_allowed("digest:" + user_id) {
    return None
  }
  let raw_mime =
    #|From: digest@magpie.app
    #|Subject: Your weekly Magpie reading digest
    #|Content-Type: text/plain; charset=utf-8
    #|
    #|You saved new articles this week. Open Magpie to keep reading!
  let msg = @cf.EmailMessage::new(
    "digest@magpie.app",
    recipient,
    raw_mime + "\r\nCount: \{article_count}\r\n",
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
    @cf.QueueContentType::Json => "json"
    @cf.QueueContentType::Text => "text"
    @cf.QueueContentType::Bytes => "bytes"
    @cf.QueueContentType::V8 => "v8"
    @cf.QueueContentType::Unknown(raw) => "unknown:" + raw
  }
  (names, ct_label)
}

///|
/// Inbound newsletter email handler showing lazy MIME body reading
/// (`msg.raw_bytes()` / `msg.raw_stream()`), zero-cost header rejection, and
/// forwarding to multiple recipients.
pub async fn handle_inbound_newsletter_email(
  msg : @bindings.EmailMessage,
  env : AppEnv,
  _ctx : @runtime.ExecutionContext,
) -> Unit raise Error {
  // Reject spam on envelope/headers without ever touching or reading message.raw
  if msg.header("x-spam-flag") == Some("YES") {
    msg.set_reject("Spam rejected")
    return
  }
  // Forward directly to multiple verified recipients
  msg.forward("reading-list@magpie.app")
  msg.forward("archive@magpie.app", headers=[("x-magpie-source", "email")])

  // Only consume message.raw when archiving the MIME payload to R2
  let raw_mime = msg.raw_bytes()
  let key = "newsletters/\{@cf.crypto().random_uuid()}.eml"
  let _ = env.r2_bucket().put_bytes(key, raw_mime)
}

///|
/// Retry an idempotent Durable Object RPC call once when Cloudflare marks the
/// unified `@cf.CfError` as retryable and not overloaded.
/// Uses `stub.rpc_structured` directly so the error type stays `@cf.CfError`
/// (generated typed stubs erase errors to `Error` for `@json.from_json`).
pub async fn fetch_article_with_retry(
  env : AppEnv,
  user_id : String,
  article_id : String,
) -> @bindings.StructuredValue raise @cf.CfError {
  let stub = @bindings.durable_object(env.env(), "USER_ARCHIVE").get_by_name(
    user_id,
  )
  stub.rpc_structured("get_article", args=[
    @bindings.StructuredValue::String(article_id),
  ]) catch {
    err if err.is_retryable() && !err.is_overloaded() =>
      stub.rpc_structured("get_article", args=[
        @bindings.StructuredValue::String(article_id),
      ])
    err => raise err
  }
}

///|
/// Untyped Escape Hatch: for dynamic method names or cross-Worker TypeScript
/// Durable Objects without a generated MoonBit stub, drop down to raw
/// `@runtime.Env` and `stub.rpc_structured` / `stub.rpc_js`.
pub async fn call_external_ts_do(
  raw_env : @runtime.Env,
  tenant_id : String,
  payload : Bytes,
) -> (@bindings.StructuredValue, @cf.JsValue) raise @cf.CfError {
  let stub = @bindings.durable_object(raw_env, "LEGACY_TS_DO").get_by_name(
    tenant_id,
  )
  let structured = stub.rpc_structured("ingestBinary", args=[
    @bindings.StructuredValue::Bytes(payload),
    @bindings.StructuredValue::Date(@runtime.now_ms()),
  ])
  let js_result = stub.rpc_js("getRawHandle", args=[
    @cf.js_from_string(tenant_id),
  ])
  (structured, js_result)
}
