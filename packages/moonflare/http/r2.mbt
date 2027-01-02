///|
extern "js" fn js_r2_content_range(
  range : @cf_sys.JsValue,
  total_size : Double,
) -> @cf_sys.JsValue =
  #| (range, totalSize) => {
  #|   if (!range || typeof range !== "object") return undefined;
  #|   const offset = range.offset;
  #|   const length = range.length;
  #|   if (typeof offset === "number" && typeof length === "number" && length > 0 && Number.isFinite(totalSize) && totalSize > 0) {
  #|     return `bytes ${offset}-${offset + length - 1}/${totalSize}`;
  #|   }
  #|   return undefined;
  #| }

///|
fn apply_caller_headers(out : Headers, headers : &ToHeaders?) -> Unit {
  match headers {
    Some(h) => {
      let pairs = h.to_header_pairs()
      for pair in pairs {
        out.delete(pair.0)
      }
      for pair in pairs {
        out.append(pair.0, pair.1)
      }
    }
    None => ()
  }
}

///|
fn copy_cf_headers(src : @cf_sys.Headers, dst : Headers) -> Unit {
  let _ = src.for_each(fn(value, name, _parent) { dst.append(name, value) }) catch {
    _ => ()
  }
}

///|
fn build_r2_get_options(req : Request) -> @cf_sys.R2GetOptions {
  let range : @cf_sys.JsValue? = match req.header("range") {
    Some(range_header) if range_header.trim().to_owned().length() > 0 => {
      let h = @cf_sys.Headers::new() catch { _ => return @cf_sys.R2GetOptions::new() }
      let _ = h.set("range", range_header) catch { _ => () }
      Some(h.as_js_value())
    }
    _ => None
  }
  match req.header("if-none-match") {
    Some(inm) =>
      match @cf_sys.R2Conditional::from_if_none_match(inm) {
        Some(cond) => @cf_sys.R2GetOptions::new(only_if=cond, range?)
        None =>
          if inm.trim().to_owned().length() > 0 {
            @cf_sys.R2GetOptions::new(only_if=req.headers(), range?)
          } else {
            @cf_sys.R2GetOptions::new(range?)
          }
      }
    None =>
      if req.header("if-match") is Some(_) ||
        req.header("if-modified-since") is Some(_) ||
        req.header("if-unmodified-since") is Some(_) {
        @cf_sys.R2GetOptions::new(only_if=req.headers(), range?)
      } else {
        @cf_sys.R2GetOptions::new(range?)
      }
  }
}

///|
/// Serve an object from Cloudflare R2 handling `GET` and `HEAD`, conditional
/// `If-None-Match` (`304 Not Modified`), `Range` (`206 Partial Content`),
/// `404 Not Found`, HTTP metadata headers, `etag`, `cache-control`, fallback
/// `content-type`, and caller header overrides.
pub async fn serve_r2(
  req : Request,
  bucket : @cf_sys.R2Bucket,
  key : String,
  cache_control? : String,
  fallback_content_type? : String,
  headers? : &ToHeaders,
) -> Response raise @cf_sys.CfError {
  if req.http_method != Method::Get && req.http_method != Method::Head {
    return Response::error("Method Not Allowed", status=405, headers=[
      ("allow", "GET, HEAD"),
    ])
  }
  let has_range = match req.header("range") {
    Some(r) => r.trim().to_owned().length() > 0
    None => false
  }
  let opts = build_r2_get_options(req)
  match bucket.get_conditional(key, opts) {
    Missing => Response::not_found(headers?)
    PreconditionFailed(meta) => {
      let out = Headers::new()
      let r2_meta_headers = @cf_sys.Headers::new() catch {
        _ => @cf_sys.Headers::from_js_value(@cf_sys.js_undefined())
      }
      if !@cf_sys.js_is_nullish(r2_meta_headers.as_js_value()) {
        let _ = meta.write_http_metadata(r2_meta_headers) catch { _ => () }
        copy_cf_headers(r2_meta_headers, out)
      }
      let etag = meta.http_etag() catch { _ => "" }
      if etag.length() > 0 {
        out.set("etag", etag)
      }
      match cache_control {
        Some(cc) => out.set("cache-control", cc)
        None => ()
      }
      apply_caller_headers(out, headers)
      Response::new(b"", status=304, headers=out)
    }
    Found(body) => {
      let out = Headers::new()
      let r2_meta_headers = @cf_sys.Headers::new() catch {
        _ => @cf_sys.Headers::from_js_value(@cf_sys.js_undefined())
      }
      if !@cf_sys.js_is_nullish(r2_meta_headers.as_js_value()) {
        let _ = body.write_http_metadata(r2_meta_headers) catch { _ => () }
        copy_cf_headers(r2_meta_headers, out)
      }
      match fallback_content_type {
        Some(ct) if !out.has("content-type") => out.set("content-type", ct)
        _ => ()
      }
      let etag = body.http_etag() catch { _ => "" }
      if etag.length() > 0 {
        out.set("etag", etag)
      }
      match cache_control {
        Some(cc) => out.set("cache-control", cc)
        None => ()
      }
      let range_val = if has_range {
        body.range() catch { _ => @cf_sys.js_undefined() }
      } else {
        @cf_sys.js_undefined()
      }
      let is_partial = has_range && !@cf_sys.js_is_nullish(range_val)
      let status : Int32 = if is_partial { 206 } else { 200 }
      if is_partial && !out.has("content-range") {
        let total = body.size() catch { _ => 0.0 }
        let cr = js_r2_content_range(range_val, total)
        if !@cf_sys.js_is_nullish(cr) {
          out.set("content-range", @cf_sys.js_as_string(cr))
        }
      }
      apply_caller_headers(out, headers)
      let stream = body.body()
      if req.http_method == Method::Head {
        let _ = stream.cancel() catch { _ => () }
        Response::new(b"", status~, headers=out)
      } else {
        Response::stream(stream, status~, headers=out)
      }
    }
  }
}
