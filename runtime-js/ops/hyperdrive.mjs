import { getBinding, ok } from "./common.mjs";

function parseConnectionString(cs) {
  if (!cs) return null;
  try {
    return new URL(cs);
  } catch {
    return null;
  }
}

export async function dispatchHyperdriveOp(op, meta, _body, context) {
  if (op !== "hyperdrive.config") return undefined;
  const hd = getBinding(context, meta.binding, op);
  if (!hd) {
    throw new Error("[moonflare] Missing Hyperdrive binding");
  }
  const cs =
    hd.connectionString !== undefined && hd.connectionString !== null
      ? String(hd.connectionString)
      : hd.connection_string !== undefined && hd.connection_string !== null
        ? String(hd.connection_string)
        : "";
  const parsed = parseConnectionString(cs);
  const pick = (key, alias, fallback) => {
    if (hd[key] !== undefined && hd[key] !== null) return hd[key];
    if (alias && hd[alias] !== undefined && hd[alias] !== null) return hd[alias];
    return fallback;
  };
  const userFallback =
    parsed && parsed.username ? decodeURIComponent(parsed.username) : "";
  const passwordFallback =
    parsed && parsed.password ? decodeURIComponent(parsed.password) : "";
  const databaseFallback =
    parsed && parsed.pathname
      ? decodeURIComponent(
          parsed.pathname.startsWith("/") ? parsed.pathname.slice(1) : parsed.pathname,
        )
      : "";
  const portFallback =
    parsed && parsed.port
      ? Number(parsed.port)
      : parsed && String(parsed.protocol).startsWith("postgres")
        ? 5432
        : 0;
  return ok({
    connectionString: cs,
    host: String(pick("host", "hostname", parsed ? parsed.hostname : "")),
    port: Number(pick("port", null, portFallback)) | 0,
    user: String(pick("user", "username", userFallback)),
    password: String(pick("password", null, passwordFallback)),
    database: String(pick("database", "db", databaseFallback)),
  });
}
