import { emptyBody, getBinding, ok } from "./common.mjs";
import { allocHandle, getHandle, releaseHandle } from "./handles.mjs";
import { cancelAndUnlockStream } from "./stream.mjs";

function r2Summary(obj, key, preconditionFailed = false) {
  return {
    found: true,
    key: obj && obj.key !== undefined ? obj.key : key,
    size: obj && obj.size !== undefined ? obj.size : 0,
    etag: obj && obj.etag !== undefined ? obj.etag : "",
    httpMetadata: (obj && obj.httpMetadata) || {},
    customMetadata: (obj && obj.customMetadata) || {},
    preconditionFailed,
  };
}

function r2ListObject(obj) {
  return {
    key: obj.key,
    size: obj.size !== undefined ? obj.size : 0,
    etag: obj.etag !== undefined ? obj.etag : "",
    uploaded:
      obj.uploaded instanceof Date
        ? obj.uploaded.toISOString()
        : obj.uploaded !== undefined
          ? obj.uploaded
          : null,
    httpMetadata: obj.httpMetadata || {},
    customMetadata: obj.customMetadata || {},
  };
}

function r2GetOptions(meta) {
  const options = {};
  if (
    (meta.rangeOffset !== undefined && meta.rangeOffset !== null) ||
    (meta.rangeLength !== undefined && meta.rangeLength !== null) ||
    (meta.range && typeof meta.range === "object")
  ) {
    const range = {};
    if (meta.range && typeof meta.range === "object") {
      Object.assign(range, meta.range);
    }
    if (meta.rangeOffset !== undefined && meta.rangeOffset !== null) {
      range.offset = meta.rangeOffset;
    }
    if (meta.rangeLength !== undefined && meta.rangeLength !== null) {
      range.length = meta.rangeLength;
    }
    options.range = range;
  }
  if (
    (meta.onlyIfEtag !== undefined && meta.onlyIfEtag !== null) ||
    (meta.onlyIf && typeof meta.onlyIf === "object")
  ) {
    const onlyIf = {};
    if (meta.onlyIf && typeof meta.onlyIf === "object") {
      Object.assign(onlyIf, meta.onlyIf);
    }
    if (meta.onlyIfEtag !== undefined && meta.onlyIfEtag !== null) {
      onlyIf.etagMatches = String(meta.onlyIfEtag);
    }
    options.onlyIf = onlyIf;
  }
  return options;
}

export async function dispatchR2Op(op, meta, body, context) {
  switch (op) {
    case "r2.get": {
      const bucket = getBinding(context, meta.binding, op);
      const key = String(meta.key);
      const options = r2GetOptions(meta);
      const obj =
        Object.keys(options).length > 0
          ? await bucket.get(key, options)
          : await bucket.get(key);
      if (obj === null || obj === undefined) return ok({ found: false });
      const hasBody = typeof obj.arrayBuffer === "function";
      const resBody = hasBody
        ? new Uint8Array(await obj.arrayBuffer())
        : emptyBody();
      return ok(r2Summary(obj, key, !hasBody), resBody);
    }
    case "r2.get_stream": {
      const bucket = getBinding(context, meta.binding, op);
      const key = String(meta.key);
      const options = r2GetOptions(meta);
      const obj =
        Object.keys(options).length > 0
          ? await bucket.get(key, options)
          : await bucket.get(key);
      if (obj === null || obj === undefined) return ok({ found: false });
      const httpMetadata =
        obj.httpMetadata && typeof obj.httpMetadata === "object"
          ? obj.httpMetadata
          : {};
      const contentType =
        httpMetadata.contentType !== undefined &&
        httpMetadata.contentType !== null
          ? String(httpMetadata.contentType)
          : null;
      const streamHandle = allocHandle(obj.body, {
        kind: "stream-readable",
        scope: context?.handleScope,
        onRelease: cancelAndUnlockStream,
      });
      return ok({
        found: true,
        key: obj.key !== undefined ? obj.key : key,
        size: obj.size !== undefined ? obj.size : 0,
        etag: obj.etag !== undefined ? obj.etag : "",
        contentType,
        customMetadata: (obj && obj.customMetadata) || {},
        streamHandle,
      });
    }
    case "r2.put_stream": {
      const bucket = getBinding(context, meta.binding, op);
      const key = String(meta.key);
      const options = {};
      if (meta.httpMetadata !== undefined && meta.httpMetadata !== null) {
        options.httpMetadata = meta.httpMetadata;
      }
      if (meta.customMetadata !== undefined && meta.customMetadata !== null) {
        options.customMetadata = meta.customMetadata;
      }
      const handle =
        meta.streamHandle !== undefined && meta.streamHandle !== null
          ? Number(meta.streamHandle)
          : 0;
      let uploadBody = body;
      if (handle > 0) {
        const readable = getHandle(handle, "stream-readable");
        if (!readable) {
          throw new Error(
            `[moonflare] r2.put_stream: invalid stream handle ${handle}`,
          );
        }
        uploadBody = readable;
      }
      try {
        const res = await bucket.put(key, uploadBody, options);
        const resHttpMetadata =
          res && res.httpMetadata && typeof res.httpMetadata === "object"
            ? res.httpMetadata
            : {};
        const reqHttpMetadata =
          options.httpMetadata && typeof options.httpMetadata === "object"
            ? options.httpMetadata
            : {};
        const contentType =
          resHttpMetadata.contentType !== undefined &&
          resHttpMetadata.contentType !== null
            ? resHttpMetadata.contentType
            : reqHttpMetadata.contentType !== undefined &&
                reqHttpMetadata.contentType !== null
              ? reqHttpMetadata.contentType
              : null;
        const customMetadata =
          res && res.customMetadata && Object.keys(res.customMetadata).length > 0
            ? res.customMetadata
            : options.customMetadata || {};
        return ok({
          key: res && res.key !== undefined ? res.key : key,
          size:
            res && res.size !== undefined
              ? res.size
              : body && body.byteLength !== undefined
                ? body.byteLength
                : 0,
          etag: res && res.etag !== undefined ? res.etag : "",
          contentType,
          customMetadata,
        });
      } finally {
        if (handle > 0) {
          releaseHandle(handle, "stream-readable");
        }
      }
    }
    case "r2.put": {
      const bucket = getBinding(context, meta.binding, op);
      const options = {};
      if (meta.httpMetadata !== undefined && meta.httpMetadata !== null) {
        options.httpMetadata = meta.httpMetadata;
      }
      if (meta.customMetadata !== undefined && meta.customMetadata !== null) {
        options.customMetadata = meta.customMetadata;
      }
      const res = await bucket.put(String(meta.key), body, options);
      return ok({
        key: res && res.key !== undefined ? res.key : String(meta.key),
        size: res && res.size !== undefined ? res.size : body.byteLength,
        etag: res && res.etag !== undefined ? res.etag : "",
      });
    }
    case "r2.delete": {
      const bucket = getBinding(context, meta.binding, op);
      const keys = Array.isArray(meta.keys)
        ? meta.keys.map((k) => String(k))
        : meta.key !== undefined && meta.key !== null
          ? [String(meta.key)]
          : [];
      if (keys.length === 0) return ok({ ok: true });
      await bucket.delete(keys.length === 1 ? keys[0] : keys);
      return ok({ ok: true });
    }
    case "r2.head": {
      const bucket = getBinding(context, meta.binding, op);
      const key = String(meta.key);
      const obj = await bucket.head(key);
      if (obj === null || obj === undefined) return ok({ found: false });
      return ok(r2Summary(obj, key));
    }
    case "r2.list": {
      const bucket = getBinding(context, meta.binding, op);
      const options = {};
      if (meta.prefix !== undefined && meta.prefix !== null) options.prefix = meta.prefix;
      if (meta.limit !== undefined && meta.limit !== null) options.limit = meta.limit;
      if (meta.cursor !== undefined && meta.cursor !== null) options.cursor = meta.cursor;
      if (meta.delimiter !== undefined && meta.delimiter !== null) {
        options.delimiter = meta.delimiter;
      }
      const res = await bucket.list(options);
      const objects = res && Array.isArray(res.objects) ? res.objects.map(r2ListObject) : [];
      return ok({
        objects,
        truncated: Boolean(res && res.truncated),
        cursor: res && res.cursor !== undefined ? res.cursor : null,
        delimitedPrefixes:
          res && Array.isArray(res.delimitedPrefixes) ? res.delimitedPrefixes : [],
      });
    }
    default:
      return undefined;
  }
}
