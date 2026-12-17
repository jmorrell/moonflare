///|
/// Cloudflare `request.cf` metadata with typed accessors for common fields.
pub(all) struct CfProperties {
  colo : String?
  country : String?
  city : String?
  region : String?
  continent : String?
  timezone : String?
  asn : Int32?
  as_organization : String?
  http_protocol : String?
  tls_version : String?
  raw : @json.Json
}

///|
fn cf_get_string(obj : Map[String, @json.Json], keys : Array[String]) -> String? {
  for key in keys {
    match obj.get(key) {
      Some(@json.Json::String(s)) => return Some(s)
      _ => ()
    }
  }
  None
}

///|
/// Parse Cloudflare `cf` metadata from a JSON object. Unknown or absent
/// fields are represented as `None`, while the original JSON is preserved in
/// `raw`.
pub fn CfProperties::from_json(j : @json.Json) -> CfProperties {
  match j {
    @json.Json::Object(obj) =>
      {
        colo: cf_get_string(obj, ["colo"]),
        country: cf_get_string(obj, ["country"]),
        city: cf_get_string(obj, ["city"]),
        region: cf_get_string(obj, ["region"]),
        continent: cf_get_string(obj, ["continent"]),
        timezone: cf_get_string(obj, ["timezone"]),
        asn: match obj.get("asn") {
          Some(@json.Json::Number(n, ..)) => Some(n.to_int())
          Some(@json.Json::String(s)) => @runtime.parse_int(s)
          _ => None
        },
        as_organization: cf_get_string(obj, ["asOrganization", "as_organization"]),
        http_protocol: cf_get_string(
          obj,
          ["httpProtocol", "http_protocol"],
        ),
        tls_version: cf_get_string(obj, ["tlsVersion", "tls_version"]),
        raw: j,
      }
    _ =>
      {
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
        raw: j,
      }
  }
}
