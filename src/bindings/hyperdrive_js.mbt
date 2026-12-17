///|
extern "js" fn js_hyperdrive_config(hd : @runtime.JsAny) -> @runtime.JsAny =
  #| (hd) => Promise.resolve().then(() => {
  #|   if (!hd || typeof hd !== "object") {
  #|     throw new Error("Missing or invalid Hyperdrive binding");
  #|   }
  #|   const cs =
  #|     hd.connectionString !== undefined && hd.connectionString !== null
  #|       ? String(hd.connectionString)
  #|       : hd.connection_string !== undefined && hd.connection_string !== null
  #|         ? String(hd.connection_string)
  #|         : "";
  #|   let parsed = null;
  #|   if (cs.length > 0) {
  #|     try {
  #|       parsed = new URL(cs);
  #|     } catch {
  #|       parsed = null;
  #|     }
  #|   }
  #|   const pick = (key, alias, fallback) => {
  #|     if (hd[key] !== undefined && hd[key] !== null) return hd[key];
  #|     if (alias && hd[alias] !== undefined && hd[alias] !== null) return hd[alias];
  #|     return fallback;
  #|   };
  #|   const userFallback =
  #|     parsed && parsed.username ? decodeURIComponent(parsed.username) : "";
  #|   const passwordFallback =
  #|     parsed && parsed.password ? decodeURIComponent(parsed.password) : "";
  #|   const databaseFallback =
  #|     parsed && parsed.pathname
  #|       ? decodeURIComponent(
  #|           parsed.pathname.startsWith("/")
  #|             ? parsed.pathname.slice(1)
  #|             : parsed.pathname,
  #|         )
  #|       : "";
  #|   const portFallback =
  #|     parsed && parsed.port
  #|       ? Number(parsed.port)
  #|       : parsed && String(parsed.protocol).startsWith("postgres")
  #|         ? 5432
  #|         : 0;
  #|   return {
  #|     connectionString: cs,
  #|     host: String(pick("host", "hostname", parsed ? parsed.hostname : "")),
  #|     port: Number(pick("port", null, portFallback)) | 0,
  #|     user: String(pick("user", "username", userFallback)),
  #|     password: String(pick("password", null, passwordFallback)),
  #|     database: String(pick("database", "db", databaseFallback)),
  #|   };
  #| })

///|
pub async fn Hyperdrive::config(
  self : Hyperdrive,
) -> HyperdriveConfig raise @runtime.HostError {
  let hd = self.env.js_binding(self.binding)
  let res = @runtime.await_js(js_hyperdrive_config(hd))
  {
    connection_string: js_prop_str_or(res, "connectionString", ""),
    host: js_prop_str_or(res, "host", ""),
    port: js_prop_int_or(res, "port", 0),
    user: js_prop_str_or(res, "user", ""),
    password: js_prop_str_or(res, "password", ""),
    database: js_prop_str_or(res, "database", ""),
  }
}
