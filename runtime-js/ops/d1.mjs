import { getBinding, ok } from "./common.mjs";

function prepareStatement(db, sql, params) {
  if (!db || typeof db.prepare !== "function") {
    throw new Error("[moonflare] D1 binding does not implement prepare()");
  }
  const stmt = db.prepare(String(sql));
  if (Array.isArray(params) && params.length > 0) {
    return stmt.bind(...params);
  }
  return stmt;
}

function serializeD1Result(res) {
  return {
    results: res && Array.isArray(res.results) ? res.results : [],
    success: res && typeof res.success === "boolean" ? res.success : true,
    meta: res && res.meta ? res.meta : {},
  };
}

export async function dispatchD1Op(op, meta, _body, context) {
  switch (op) {
    case "d1.exec": {
      const db = getBinding(context, meta.binding, op);
      if (!db || typeof db.exec !== "function") {
        throw new Error("[moonflare] D1 binding does not implement exec()");
      }
      const res = await db.exec(String(meta.sql));
      return ok({
        count: res && res.count !== undefined ? res.count : 0,
        duration: res && res.duration !== undefined ? res.duration : 0,
      });
    }
    case "d1.all": {
      const db = getBinding(context, meta.binding, op);
      const res = await prepareStatement(db, meta.sql, meta.params).all();
      return ok(serializeD1Result(res));
    }
    case "d1.first": {
      const db = getBinding(context, meta.binding, op);
      const stmt = prepareStatement(db, meta.sql, meta.params);
      const row =
        meta.column !== undefined && meta.column !== null
          ? await stmt.first(String(meta.column))
          : await stmt.first();
      if (row === null || row === undefined) return ok({ found: false });
      return ok({ found: true, result: row });
    }
    case "d1.run": {
      const db = getBinding(context, meta.binding, op);
      const res = await prepareStatement(db, meta.sql, meta.params).run();
      return ok({
        success: res && typeof res.success === "boolean" ? res.success : true,
        meta: (res && res.meta) || {},
      });
    }
    case "d1.batch": {
      const db = getBinding(context, meta.binding, op);
      if (!db || typeof db.batch !== "function") {
        throw new Error("[moonflare] D1 binding does not implement batch()");
      }
      const statements = Array.isArray(meta.statements) ? meta.statements : [];
      const prepared = statements.map((s) => prepareStatement(db, s.sql, s.params));
      const res = await db.batch(prepared);
      const results = Array.isArray(res) ? res.map(serializeD1Result) : [];
      return ok({ results });
    }
    default:
      return undefined;
  }
}
