///|
/// Cloudflare `request.cf` metadata with typed accessors for common fields and
/// zero-serialization access to the raw V8 object (`@cf_sys.JsValue`).
pub(all) struct CfProperties {
  colo : String?
  country : String?
  city : String?
  region : String?
  continent : String?
  timezone : String?
  asn : Int?
  as_organization : String?
  http_protocol : String?
  tls_version : String?
  raw : @cf_sys.JsValue
}

///|
extern "js" fn js_cf_is_object(v : @cf_sys.JsValue) -> Bool =
  #| (v) => v !== null && v !== undefined && typeof v === "object" && !Array.isArray(v)

///|
extern "js" fn js_cf_prop_string(
  obj : @cf_sys.JsValue,
  key : String,
) -> @cf_sys.JsValue =
  #| (o, k) => {
  #|   const v = o[k];
  #|   return typeof v === "string" ? v : undefined;
  #| }

///|
extern "js" fn js_cf_prop_asn(obj : @cf_sys.JsValue) -> @cf_sys.JsValue =
  #| (o) => {
  #|   const v = o.asn;
  #|   if (typeof v === "number" && Number.isFinite(v)) return Math.trunc(v);
  #|   if (typeof v === "string") return v;
  #|   return undefined;
  #| }

///|
extern "js" fn js_cf_is_number(v : @cf_sys.JsValue) -> Bool =
  #| (v) => typeof v === "number"

///|
fn cf_js_get_string(raw : @cf_sys.JsValue, keys : Array[String]) -> String? {
  for key in keys {
    let v = js_cf_prop_string(raw, key)
    if !@cf_sys.js_is_nullish(v) {
      return Some(@cf_sys.js_as_string(v))
    }
  }
  None
}

///|
fn cf_js_get_asn(raw : @cf_sys.JsValue) -> Int? {
  let v = js_cf_prop_asn(raw)
  if @cf_sys.js_is_nullish(v) {
    None
  } else if js_cf_is_number(v) {
    Some(@cf_sys.js_as_int(v))
  } else {
    @runtime.parse_int(@cf_sys.js_as_string(v))
  }
}

///|
fn continent_code_to_string(c : @cf_sys.ContinentCode) -> String {
  @cf_sys.js_as_string(c.to_js_value())
}

///|
/// Decode Cloudflare `request.cf` metadata directly from its native V8 object
/// with zero `JSON.stringify` overhead, preserving the original value in `raw`.
pub fn CfProperties::from_js_value(raw : @cf_sys.JsValue) -> CfProperties {
  if !js_cf_is_object(raw) {
    return {
      colo: None,
      country: None,
      city: None,
      region: None,
      continent: None,
      timezone: None,
      asn: None,
      as_organization: None,
      http_protocol: None,
      tls_version: None,
      raw,
    }
  }
  let typed : @cf_sys.IncomingRequestCfProperties? = Some(
    @cf_sys.IncomingRequestCfProperties::from_js_value(raw),
  ) catch {
    _ => None
  }
  match typed {
    Some(p) =>
      {
        colo: Some(p.colo),
        country: p.country,
        city: p.city,
        region: p.region,
        continent: p.continent.map(continent_code_to_string),
        timezone: p.timezone,
        asn: p.asn.map(fn(n) { n.to_int() }),
        as_organization: p.as_organization,
        http_protocol: Some(p.http_protocol),
        tls_version: Some(p.tls_version),
        raw,
      }
    None =>
      {
        colo: cf_js_get_string(raw, ["colo"]),
        country: cf_js_get_string(raw, ["country"]),
        city: cf_js_get_string(raw, ["city"]),
        region: cf_js_get_string(raw, ["region"]),
        continent: cf_js_get_string(raw, ["continent"]),
        timezone: cf_js_get_string(raw, ["timezone"]),
        asn: cf_js_get_asn(raw),
        as_organization: cf_js_get_string(raw, ["asOrganization", "as_organization"]),
        http_protocol: cf_js_get_string(raw, ["httpProtocol", "http_protocol"]),
        tls_version: cf_js_get_string(raw, ["tlsVersion", "tls_version"]),
        raw,
      }
  }
}

///|
/// Decode `raw` into the full generated `@cf_sys.IncomingRequestCfProperties`
/// struct.
pub fn CfProperties::as_incoming(
  self : CfProperties,
) -> @cf_sys.IncomingRequestCfProperties raise @cf_sys.CfError {
  @cf_sys.IncomingRequestCfProperties::from_js_value(self.raw)
}

///|
/// Parse Cloudflare `cf` metadata from a JSON object. Unknown or absent
/// fields are represented as `None`.
pub fn CfProperties::from_json(j : @json.Json) -> CfProperties {
  CfProperties::from_js_value(@runtime.json_to_js_val(j))
}
