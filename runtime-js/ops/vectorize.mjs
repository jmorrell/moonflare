import { getBinding, ok } from "./common.mjs";

function serializeVector(v) {
  const out = {
    id: String(v && v.id !== undefined ? v.id : ""),
    values: Array.isArray(v && v.values) ? v.values : [],
  };
  if (v && v.namespace !== undefined && v.namespace !== null) {
    out.namespace = v.namespace;
  }
  if (v && v.metadata !== undefined && v.metadata !== null) {
    out.metadata = v.metadata;
  }
  return out;
}

function serializeVectorMatch(m) {
  return {
    id: m && m.id !== undefined ? String(m.id) : "",
    score: m && typeof m.score === "number" ? m.score : 0,
    values: m && Array.isArray(m.values) ? m.values : null,
    metadata: m && m.metadata !== undefined && m.metadata !== null ? m.metadata : null,
  };
}

function serializeVectorRecord(v) {
  return {
    id: v && v.id !== undefined ? String(v.id) : "",
    values: v && Array.isArray(v.values) ? v.values : [],
    namespace:
      v && v.namespace !== undefined && v.namespace !== null ? v.namespace : null,
    metadata:
      v && v.metadata !== undefined && v.metadata !== null ? v.metadata : null,
  };
}

function getIndex(context, meta, op) {
  const idx = getBinding(context, meta.binding, op);
  if (!idx) {
    throw new Error(`[moonflare] Missing Vectorize index for host op "${op}"`);
  }
  return idx;
}

export async function dispatchVectorizeOp(op, meta, _body, context) {
  switch (op) {
    case "vectorize.query": {
      const idx = getIndex(context, meta, op);
      const options = {
        topK: meta.topK === undefined || meta.topK === null ? 5 : meta.topK,
        returnValues: Boolean(meta.returnValues),
        returnMetadata:
          meta.returnMetadata === undefined || meta.returnMetadata === null
            ? "none"
            : meta.returnMetadata,
      };
      if (meta.filter !== undefined && meta.filter !== null) {
        options.filter = meta.filter;
      }
      const res = await idx.query(meta.vector, options);
      const rawMatches = Array.isArray(res)
        ? res
        : res && Array.isArray(res.matches)
          ? res.matches
          : [];
      return ok({ matches: rawMatches.map(serializeVectorMatch) });
    }
    case "vectorize.insert": {
      const idx = getIndex(context, meta, op);
      const vectors = Array.isArray(meta.vectors) ? meta.vectors.map(serializeVector) : [];
      const res = await idx.insert(vectors);
      return ok({ result: res === undefined ? null : res });
    }
    case "vectorize.upsert": {
      const idx = getIndex(context, meta, op);
      const vectors = Array.isArray(meta.vectors) ? meta.vectors.map(serializeVector) : [];
      const res = await idx.upsert(vectors);
      return ok({ result: res === undefined ? null : res });
    }
    case "vectorize.get_by_ids": {
      const idx = getIndex(context, meta, op);
      const ids = Array.isArray(meta.ids) ? meta.ids.map((id) => String(id)) : [];
      const res = await idx.getByIds(ids);
      const vectors = Array.isArray(res) ? res.map(serializeVectorRecord) : [];
      return ok({ vectors });
    }
    case "vectorize.delete_by_ids": {
      const idx = getIndex(context, meta, op);
      const ids = Array.isArray(meta.ids) ? meta.ids.map((id) => String(id)) : [];
      const res = await idx.deleteByIds(ids);
      return ok({ result: res === undefined ? null : res });
    }
    default:
      return undefined;
  }
}
