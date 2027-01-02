import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { Miniflare } from "miniflare";
import { build as esbuild } from "esbuild";
import { moonflare } from "../vite-plugin/index.mjs";
import crypto from "node:crypto";
import fs from "node:fs";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import zlib from "node:zlib";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, "..");

// ---------------------------------------------------------------------------
// Real PostgreSQL v3 Wire-Protocol Mock Server (Node net.createServer)
// Supports Cleartext, MD5, SCRAM-SHA-256, Parse/Bind/Describe/Execute/Sync,
// real BEGIN/COMMIT/ROLLBACK state, SQLSTATE 23505 ErrorResponse, Terminate.
// ---------------------------------------------------------------------------

function frameMsg(tagChar, payloadBuf) {
  const out = Buffer.allocUnsafe(5 + payloadBuf.length);
  out[0] = tagChar.charCodeAt(0);
  out.writeInt32BE(4 + payloadBuf.length, 1);
  payloadBuf.copy(out, 5);
  return out;
}

function cstrBuf(str) {
  return Buffer.concat([Buffer.from(str, "utf8"), Buffer.from([0])]);
}

function buildAuthMsg(code, extra = Buffer.alloc(0)) {
  const b = Buffer.allocUnsafe(4 + extra.length);
  b.writeInt32BE(code, 0);
  extra.copy(b, 4);
  return frameMsg("R", b);
}

function buildParamStatus(k, v) {
  return frameMsg("S", Buffer.concat([cstrBuf(k), cstrBuf(v)]));
}

function buildBackendKey(pid, secret) {
  const b = Buffer.allocUnsafe(8);
  b.writeInt32BE(pid, 0);
  b.writeInt32BE(secret, 4);
  return frameMsg("K", b);
}

function buildReady(statusChar) {
  return frameMsg("Z", Buffer.from(statusChar, "ascii"));
}

function buildError({
  severity = "ERROR",
  code,
  message,
  detail,
  hint,
  constraint,
  schema,
  table,
  column,
  datatype,
}) {
  const parts = [
    Buffer.from("V"),
    cstrBuf(severity),
    Buffer.from("S"),
    cstrBuf(severity),
    Buffer.from("C"),
    cstrBuf(code),
    Buffer.from("M"),
    cstrBuf(message),
  ];
  if (detail) {
    parts.push(Buffer.from("D"), cstrBuf(detail));
  }
  if (hint) {
    parts.push(Buffer.from("H"), cstrBuf(hint));
  }
  if (constraint) {
    parts.push(Buffer.from("n"), cstrBuf(constraint));
  }
  if (schema) {
    parts.push(Buffer.from("s"), cstrBuf(schema));
  }
  if (table) {
    parts.push(Buffer.from("t"), cstrBuf(table));
  }
  if (column) {
    parts.push(Buffer.from("c"), cstrBuf(column));
  }
  if (datatype) {
    parts.push(Buffer.from("d"), cstrBuf(datatype));
  }
  parts.push(Buffer.from([0]));
  return frameMsg("E", Buffer.concat(parts));
}

function buildRowDescription(cols) {
  const parts = [];
  const hdr = Buffer.allocUnsafe(2);
  hdr.writeInt16BE(cols.length, 0);
  parts.push(hdr);
  for (let i = 0; i < cols.length; i++) {
    const col = cols[i];
    parts.push(cstrBuf(col.name));
    const meta = Buffer.allocUnsafe(18);
    meta.writeInt32BE(0, 0); // table oid
    meta.writeInt16BE(i + 1, 4); // attr num
    meta.writeInt32BE(col.oid, 6); // type oid
    meta.writeInt16BE(-1, 10); // type size
    meta.writeInt32BE(-1, 12); // type mod
    meta.writeInt16BE(0, 16); // text format
    parts.push(meta);
  }
  return frameMsg("T", Buffer.concat(parts));
}

function buildDataRow(cells) {
  const parts = [];
  const hdr = Buffer.allocUnsafe(2);
  hdr.writeInt16BE(cells.length, 0);
  parts.push(hdr);
  for (const cell of cells) {
    if (cell === null || cell === undefined) {
      const lenBuf = Buffer.allocUnsafe(4);
      lenBuf.writeInt32BE(-1, 0);
      parts.push(lenBuf);
    } else {
      const valBuf = Buffer.from(String(cell), "utf8");
      const lenBuf = Buffer.allocUnsafe(4);
      lenBuf.writeInt32BE(valBuf.length, 0);
      parts.push(lenBuf, valBuf);
    }
  }
  return frameMsg("D", Buffer.concat(parts));
}

function buildCommandComplete(tag) {
  return frameMsg("C", cstrBuf(tag));
}

function md5Hex(buf) {
  return crypto.createHash("md5").update(buf).digest("hex");
}

function hmacSha256(key, data) {
  return crypto.createHmac("sha256", key).update(data).digest();
}

function sha256(data) {
  return crypto.createHash("sha256").update(data).digest();
}

function xorBuf(a, b) {
  const out = Buffer.allocUnsafe(a.length);
  for (let i = 0; i < a.length; i++) {
    out[i] = a[i] ^ b[i];
  }
  return out;
}

function startMockPgServer() {
  const state = {
    rows: new Map([
      [
        1,
        {
          id: 1,
          name: "alpha",
          active: true,
          bio: null,
          meta: '{"tags":["edge","pg"],"rank":1}',
        },
      ],
      [
        2,
        {
          id: 2,
          name: "beta",
          active: false,
          bio: "second user",
          meta: '{"tags":["workers"],"rank":2}',
        },
      ],
    ]),
    authLog: [],
    queryLog: [],
    terminatedCount: 0,
  };

  const ITEM_COLS = [
    { name: "id", oid: 23 },
    { name: "name", oid: 25 },
    { name: "active", oid: 16 },
    { name: "bio", oid: 25 },
    { name: "meta", oid: 3802 },
  ];

  const rowToCells = (r) => [
    String(r.id),
    r.name,
    r.active ? "t" : "f",
    r.bio,
    r.meta,
  ];

  const server = net.createServer((socket) => {
    let buf = Buffer.alloc(0);
    let phase = "startup"; // startup | auth_clear | auth_md5 | auth_scram_init | auth_scram_final | ready
    let connUser = "";
    let connDb = "";
    let md5Salt = null;
    let scram = null;
    let txStatus = "I";
    let txSnapshot = null; // Map clone while in tx
    let savepoints = []; // stack of { name, rows, txStatus }
    let currentSql = "";
    let currentParams = [];
    let pendingResponses = [];
    let hadPipelineError = false;

    const activeRows = () => (txSnapshot ? txSnapshot : state.rows);

    const finishStartup = () => {
      phase = "ready";
      socket.write(
        Buffer.concat([
          buildAuthMsg(0),
          buildParamStatus("server_version", "16.4"),
          buildParamStatus("client_encoding", "UTF8"),
          buildParamStatus("standard_conforming_strings", "on"),
          buildBackendKey(4242, 9999),
          buildReady("I"),
        ]),
      );
    };

    const failFatal = (code, message) => {
      socket.end(buildError({ severity: "FATAL", code, message }));
    };

    const execBoundQuery = (sql, params) => {
      state.queryLog.push({ sql, params: [...params] });
      const trimmed = sql.replace(/^\/\*[\s\S]*?\*\/\s*/, "").trim();
      const upper = trimmed.toUpperCase();

      if (upper === "BEGIN") {
        txStatus = "T";
        txSnapshot = new Map(state.rows);
        savepoints.length = 0;
        return [frameMsg("n", Buffer.alloc(0)), buildCommandComplete("BEGIN")];
      }
      if (upper.startsWith("SAVEPOINT ")) {
        if (txStatus === "E") {
          return [
            buildError({
              code: "25P02",
              message: "current transaction is aborted, commands ignored until end of transaction block",
            }),
          ];
        }
        const spName = trimmed.slice("SAVEPOINT ".length).trim();
        savepoints.push({
          name: spName,
          rows: new Map(activeRows()),
        });
        return [frameMsg("n", Buffer.alloc(0)), buildCommandComplete("SAVEPOINT")];
      }
      if (upper.startsWith("RELEASE SAVEPOINT ")) {
        if (txStatus === "E") {
          return [
            buildError({
              code: "25P02",
              message: "current transaction is aborted, commands ignored until end of transaction block",
            }),
          ];
        }
        const spName = trimmed.slice("RELEASE SAVEPOINT ".length).trim();
        const idx = savepoints.findIndex((s) => s.name === spName);
        if (idx >= 0) {
          savepoints.length = idx;
        }
        return [frameMsg("n", Buffer.alloc(0)), buildCommandComplete("RELEASE")];
      }
      if (upper.startsWith("ROLLBACK TO SAVEPOINT ")) {
        const spName = trimmed.slice("ROLLBACK TO SAVEPOINT ".length).trim();
        const idx = savepoints.findIndex((s) => s.name === spName);
        if (idx >= 0) {
          txSnapshot = new Map(savepoints[idx].rows);
          savepoints.length = idx + 1;
          txStatus = "T";
        }
        return [frameMsg("n", Buffer.alloc(0)), buildCommandComplete("ROLLBACK")];
      }
      if (upper === "COMMIT") {
        if (txStatus === "E") {
          txSnapshot = null;
          savepoints.length = 0;
          txStatus = "I";
          return [frameMsg("n", Buffer.alloc(0)), buildCommandComplete("ROLLBACK")];
        }
        if (txSnapshot) {
          state.rows = txSnapshot;
          txSnapshot = null;
        }
        savepoints.length = 0;
        txStatus = "I";
        return [frameMsg("n", Buffer.alloc(0)), buildCommandComplete("COMMIT")];
      }
      if (upper === "ROLLBACK") {
        txSnapshot = null;
        savepoints.length = 0;
        txStatus = "I";
        return [frameMsg("n", Buffer.alloc(0)), buildCommandComplete("ROLLBACK")];
      }
      if (upper.startsWith("INSERT INTO ITEMS")) {
        const id = Number(params[0]);
        const name = params[1];
        const active = params[2] === "1" || params[2] === "true" || params[2] === "t";
        const bio = params[3];
        const meta = params[4];
        const tbl = activeRows();
        if (tbl.has(id)) {
          if (txStatus === "T") txStatus = "E";
          return [
            buildError({
              code: "23505",
              message: 'duplicate key value violates unique constraint "items_pkey"',
              detail: `Key (id)=(${id}) already exists.`,
              constraint: "items_pkey",
              schema: "public",
              table: "items",
              column: "id",
              datatype: "int4",
            }),
          ];
        }
        const rec = { id, name, active, bio, meta };
        tbl.set(id, rec);
        if (upper.includes("RETURNING")) {
          return [
            buildRowDescription(ITEM_COLS),
            buildDataRow(rowToCells(rec)),
            buildCommandComplete("INSERT 0 1"),
          ];
        }
        return [frameMsg("n", Buffer.alloc(0)), buildCommandComplete("INSERT 0 1")];
      }
      if (upper.includes("SELECT COUNT(*)")) {
        const count = activeRows().size;
        return [
          buildRowDescription([{ name: "total", oid: 20 }]),
          buildDataRow([String(count)]),
          buildCommandComplete("SELECT 1"),
        ];
      }
      if (upper.startsWith("UPDATE ITEMS SET BIO = $1 WHERE ID = $2")) {
        const tbl = activeRows();
        const id = Number(params[1]);
        const existing = tbl.get(id);
        if (!existing) {
          return [frameMsg("n", Buffer.alloc(0)), buildCommandComplete("UPDATE 0")];
        }
        tbl.set(id, { ...existing, bio: params[0] });
        return [frameMsg("n", Buffer.alloc(0)), buildCommandComplete("UPDATE 1")];
      }
      if (upper.startsWith("SELECT INT_WIDTHS")) {
        return [
          buildRowDescription([
            { name: "small_i64", oid: 21 },
            { name: "int_i64", oid: 23 },
            { name: "big_i64", oid: 20 },
          ]),
          buildDataRow(["7", "42", "9001"]),
          buildDataRow(["-2", "100", "9223372036854775807"]),
          buildDataRow(["0", "1", "-5"]),
          buildCommandComplete("SELECT 3"),
        ];
      }
      if (upper.includes("SELECT $1::BYTEA")) {
        return [
          buildRowDescription([{ name: "payload", oid: 17 }]),
          buildDataRow([params[0]]),
          buildCommandComplete("SELECT 1"),
        ];
      }
      if (upper.startsWith("SELECT") && upper.includes("FROM ITEMS")) {
        const tbl = activeRows();
        let matched;
        if (upper.includes("WHERE ID IN (SELECT NULL WHERE FALSE)")) {
          return [
            buildError({
              code: "42883",
              message: "operator does not exist: integer = text",
            }),
          ];
        } else if (upper.includes("WHERE ID = ANY('{}')")) {
          matched = [];
        } else if (upper.includes("WHERE ID <> ALL('{}')")) {
          matched = [...tbl.values()];
        } else if (upper.includes("WHERE ID IN")) {
          const wanted = new Set(params.map((p) => Number(p)));
          matched = [...tbl.values()].filter((r) => wanted.has(r.id));
        } else if (upper.includes("WHERE ACTIVE = $1")) {
          const wantActive = params[0] === "1" || params[0] === "true" || params[0] === "t";
          matched = [...tbl.values()].filter((r) => r.active === wantActive);
        } else if (upper.includes("WHERE ID = $1")) {
          const rec = tbl.get(Number(params[0]));
          matched = rec ? [rec] : [];
        } else {
          matched = [...tbl.values()];
        }
        matched.sort((a, b) => a.id - b.id);
        const frames = [buildRowDescription(ITEM_COLS)];
        for (const r of matched) {
          frames.push(buildDataRow(rowToCells(r)));
        }
        frames.push(buildCommandComplete(`SELECT ${matched.length}`));
        return frames;
      }
      return [
        buildError({
          code: "42601",
          message: `Unhandled mock SQL: ${sql}`,
        }),
      ];
    };

    socket.on("data", (chunk) => {
      buf = Buffer.concat([buf, chunk]);
      while (true) {
        if (phase === "startup") {
          if (buf.length < 8) return;
          const len = buf.readInt32BE(0);
          if (buf.length < len) return;
          const packet = buf.subarray(0, len);
          buf = buf.subarray(len);
          const code = packet.readInt32BE(4);
          if (code === 80877103) {
            // SSLRequest -> decline TLS for local plaintext TCP test
            socket.write(Buffer.from("N", "ascii"));
            continue;
          }
          // Parse StartupMessage params
          const params = {};
          let pos = 8;
          while (pos < packet.length) {
            const z1 = packet.indexOf(0, pos);
            if (z1 < 0 || z1 === pos) break;
            const k = packet.subarray(pos, z1).toString("utf8");
            pos = z1 + 1;
            const z2 = packet.indexOf(0, pos);
            if (z2 < 0) break;
            const v = packet.subarray(pos, z2).toString("utf8");
            pos = z2 + 1;
            params[k] = v;
          }
          connUser = params.user || "";
          connDb = params.database || "";

          if (connDb === "db_clear") {
            phase = "auth_clear";
            socket.write(buildAuthMsg(3));
          } else if (connDb === "db_md5") {
            phase = "auth_md5";
            md5Salt = crypto.randomBytes(4);
            socket.write(buildAuthMsg(5, md5Salt));
          } else if (connDb === "db_scram") {
            phase = "auth_scram_init";
            socket.write(
              buildAuthMsg(10, Buffer.concat([cstrBuf("SCRAM-SHA-256"), Buffer.from([0])])),
            );
          } else {
            state.authLog.push({ mode: "trust", user: connUser, db: connDb });
            finishStartup();
          }
          continue;
        }

        // Framed client message: 1 byte tag + 4 byte len (including itself)
        if (buf.length < 5) return;
        const tag = String.fromCharCode(buf[0]);
        const msgLen = buf.readInt32BE(1);
        if (buf.length < 1 + msgLen) return;
        const payload = buf.subarray(5, 1 + msgLen);
        buf = buf.subarray(1 + msgLen);

        if (phase === "auth_clear") {
          const z = payload.indexOf(0);
          const pwd = payload.subarray(0, z >= 0 ? z : payload.length).toString("utf8");
          if (pwd === "clear-pass") {
            state.authLog.push({ mode: "cleartext", user: connUser, db: connDb });
            finishStartup();
          } else {
            failFatal("28P01", "password authentication failed");
          }
          continue;
        }

        if (phase === "auth_md5") {
          const z = payload.indexOf(0);
          const got = payload.subarray(0, z >= 0 ? z : payload.length).toString("utf8");
          const inner = md5Hex(Buffer.from("md5-pass" + connUser, "utf8"));
          const expected = "md5" + md5Hex(Buffer.concat([Buffer.from(inner, "utf8"), md5Salt]));
          if (got === expected) {
            state.authLog.push({ mode: "md5", user: connUser, db: connDb });
            finishStartup();
          } else {
            failFatal("28P01", "md5 password authentication failed");
          }
          continue;
        }

        if (phase === "auth_scram_init") {
          const z = payload.indexOf(0);
          const mech = payload.subarray(0, z).toString("utf8");
          const dataLen = payload.readInt32BE(z + 1);
          const clientFirst = payload.subarray(z + 5, z + 5 + dataLen).toString("utf8");
          if (mech !== "SCRAM-SHA-256" || !clientFirst.startsWith("n,,")) {
            failFatal("28000", "invalid SASLInitialResponse");
            continue;
          }
          const clientFirstBare = clientFirst.slice(3);
          const parts = Object.fromEntries(
            clientFirstBare.split(",").map((p) => [p[0], p.slice(2)]),
          );
          const salt = crypto.randomBytes(16);
          const iterations = 4096;
          const serverNonce = parts.r + crypto.randomBytes(12).toString("base64");
          const serverFirst = `r=${serverNonce},s=${salt.toString("base64")},i=${iterations}`;
          scram = { clientFirstBare, serverFirst, serverNonce, salt, iterations };
          phase = "auth_scram_final";
          socket.write(buildAuthMsg(11, Buffer.from(serverFirst, "utf8")));
          continue;
        }

        if (phase === "auth_scram_final") {
          const clientFinal = payload.toString("utf8");
          const proofIdx = clientFinal.lastIndexOf(",p=");
          const clientFinalNoProof = clientFinal.slice(0, proofIdx);
          const clientProofB64 = clientFinal.slice(proofIdx + 3);
          const salted = crypto.pbkdf2Sync(
            "scram-secret",
            scram.salt,
            scram.iterations,
            32,
            "sha256",
          );
          const clientKey = hmacSha256(salted, "Client Key");
          const storedKey = sha256(clientKey);
          const authMsg = `${scram.clientFirstBare},${scram.serverFirst},${clientFinalNoProof}`;
          const clientSig = hmacSha256(storedKey, authMsg);
          const expectedProof = xorBuf(clientKey, clientSig);
          const gotProof = Buffer.from(clientProofB64, "base64");
          if (
            gotProof.length !== expectedProof.length ||
            !crypto.timingSafeEqual(gotProof, expectedProof)
          ) {
            failFatal("28P01", "SCRAM-SHA-256 authentication failed");
            continue;
          }
          const serverKey = hmacSha256(salted, "Server Key");
          const serverSig = hmacSha256(serverKey, authMsg);
          const serverFinal = `v=${serverSig.toString("base64")}`;
          state.authLog.push({ mode: "scram-sha-256", user: connUser, db: connDb });
          socket.write(buildAuthMsg(12, Buffer.from(serverFinal, "utf8")));
          finishStartup();
          continue;
        }

        // Ready phase
        if (tag === "X") {
          state.terminatedCount += 1;
          socket.end();
          return;
        }
        if (tag === "P") {
          if (hadPipelineError) continue;
          const z1 = payload.indexOf(0);
          const z2 = payload.indexOf(0, z1 + 1);
          currentSql = payload.subarray(z1 + 1, z2).toString("utf8");
          pendingResponses.push(frameMsg("1", Buffer.alloc(0)));
        } else if (tag === "B") {
          if (hadPipelineError) continue;
          let pos = 0;
          pos = payload.indexOf(0, pos) + 1; // portal
          pos = payload.indexOf(0, pos) + 1; // stmt
          const fmtCount = payload.readInt16BE(pos);
          pos += 2 + fmtCount * 2;
          const paramCount = payload.readInt16BE(pos);
          pos += 2;
          currentParams = [];
          for (let i = 0; i < paramCount; i++) {
            const plen = payload.readInt32BE(pos);
            pos += 4;
            if (plen === -1) {
              currentParams.push(null);
            } else {
              currentParams.push(payload.subarray(pos, pos + plen).toString("utf8"));
              pos += plen;
            }
          }
          pendingResponses.push(frameMsg("2", Buffer.alloc(0)));
        } else if (tag === "D") {
          // Describe portal handled together with Execute below
        } else if (tag === "E") {
          if (hadPipelineError) continue;
          const frames = execBoundQuery(currentSql, currentParams);
          if (frames.length > 0 && frames[0][0] === "E".charCodeAt(0)) {
            hadPipelineError = true;
          }
          pendingResponses.push(...frames);
        } else if (tag === "S") {
          pendingResponses.push(buildReady(txStatus));
          const combined = Buffer.concat(pendingResponses);
          pendingResponses = [];
          hadPipelineError = false;
          // Fragment responses into small chunks when query has /* chunked */ hint
          // to stress-test ByteReader over real TCP boundaries in workerd!
          if (currentSql.includes("/* chunked */")) {
            let off = 0;
            const sendNext = () => {
              if (off >= combined.length || socket.destroyed) return;
              const end = Math.min(off + 3, combined.length);
              socket.write(combined.subarray(off, end));
              off = end;
              if (off < combined.length) setTimeout(sendNext, 1);
            };
            sendNext();
          } else {
            socket.write(combined);
          }
        }
      }
    });
  });

  return new Promise((resolve) => {
    server.listen(0, "127.0.0.1", () => {
      const addr = server.address();
      resolve({ server, port: addr.port, state });
    });
  });
}

// ---------------------------------------------------------------------------
// MoonBit Worker exercising @pg over real cloudflare:sockets TCP in workerd
// ---------------------------------------------------------------------------

const PG_E2E_WORKER_MBT = String.raw`
///|
#derive(ToJson, FromJson, Eq, Debug)
struct Item {
  id : Int
  name : String
  active : Bool
  bio : String?
  meta : @json.Json
}

///|
#derive(ToJson, FromJson, Eq, Debug)
struct CountRow {
  total : Int
}

///|
#derive(ToJson, FromJson, Eq, Debug)
struct ByteaRow {
  payload : @pg.Bytea
}

///|
#derive(ToJson, FromJson, Eq, Debug)
struct WidthRow {
  small_i64 : Int64
  int_i64 : Int64
  big_i64 : Int64
}

///|
pub async fn fetch(
  req : @http.Request,
  env : @workers.Env,
  _ctx : @workers.ExecutionContext,
) -> @http.Response {
  let _ = env
  let port = req.query_int("port", 5432)
  match req.url.pathname {
    "/hyperdrive" => {
      let hd = @cf.Hyperdrive::from_env(env, "DB")
      let client = @pg.Client::connect_hyperdrive(hd)
      let q = @workers.SqlQuery::new()
      q <+ "SELECT id, name, active, bio, meta FROM items WHERE id = \{1}"
      let item : Item? = client.first_as(q)
      let host = client.host()
      let db = client.database()
      client.close()
      @http.Response::json({
        "found": item is Some(_),
        "name": match item {
          Some(it) => it.name
          None => ""
        },
        "host": host,
        "database": db,
      })
    }
    "/cleartext-and-query" => {
      let client = @pg.Client::connect(
        host="127.0.0.1",
        port~,
        user="alice",
        password="clear-pass",
        database="db_clear",
        ssl=Off,
      )
      // Parameterized SqlQuery <+ with chunked TCP response + typed rows_as()
      let ids : Array[Int] = [1, 2]
      let q = @workers.SqlQuery::new()
      q <+ "/* chunked */ SELECT id, name, active, bio, meta FROM items WHERE id IN (\{q => q.write_in(ids)})"
      let rows : Array[Item] = client.query(q).rows_as()

      // Empty write_in([]) rewrites IN (SELECT NULL WHERE 0) -> = ANY('{}')
      let empty : Array[Int] = []
      let q_empty = @workers.SqlQuery::new()
      q_empty <+ "SELECT id, name, active, bio, meta FROM items WHERE id IN (\{q => q.write_in(empty)})"
      let empty_rows : Array[Item] = client.query(q_empty).rows_as()

      // INT8 COUNT(*) decoded into Int via first_as()
      let count_row : CountRow? = client.query_sql("SELECT count(*) AS total FROM items").first_as()

      // BYTEA round-trip via SqlValue::Blob -> \x... -> Base64 -> decode_base64
      let b_res = client.query_sql("SELECT $1::bytea AS payload", params=[
        @workers.SqlValue::Blob(b"\x00\xde\xad\xbe\xef\xff"),
      ])
      let b_roundtrip = match b_res.rows[0][0] {
        String(b64) => @pg.decode_base64(b64) == b"\x00\xde\xad\xbe\xef\xff"
        _ => false
      }

      let server_ver = client.server_param("server_version").unwrap_or("")
      let pid = client.backend_pid()
      client.close()

      @http.Response::json({
        "rows": @json.ToJson::to_json(rows),
        "empty_count": empty_rows.length(),
        "total": match count_row {
          Some(c) => c.total
          None => -1
        },
        "bytea_ok": b_roundtrip,
        "server_version": server_ver,
        "pid": pid,
      })
    }
    "/scram-auth" => {
      let url = "postgres://bob:scram-secret@127.0.0.1:\{port}/db_scram?sslmode=disable&application_name=pg-e2e"
      let client = @pg.Client::connect_url(url)
      let q = @workers.SqlQuery::new()
      q <+ "SELECT id, name, active, bio, meta FROM items WHERE active = \{true}"
      let active_items : Array[Item] = client.query_as(q)
      client.close()
      @http.Response::json({
        "count": active_items.length(),
        "first_name": if active_items.length() > 0 { active_items[0].name } else { "" },
        "first_active": if active_items.length() > 0 { active_items[0].active } else { false },
      })
    }
    "/md5-auth" => {
      let client = @pg.Client::connect(
        host="127.0.0.1",
        port~,
        user="carol",
        password="md5-pass",
        database="db_md5",
        ssl=Off,
      )
      let q = @workers.SqlQuery::new()
      q <+ "SELECT id, name, active, bio, meta FROM items WHERE id = \{2}"
      let item : Item? = client.first_as(q)
      client.close()
      @http.Response::json({
        "found": item is Some(_),
        "bio": match item {
          Some(it) => it.bio.unwrap_or("")
          None => ""
        },
      })
    }
    "/transactions" => {
      let client = @pg.Client::connect(
        host="127.0.0.1",
        port~,
        user="alice",
        password="clear-pass",
        database="db_clear",
        ssl=Off,
      )
      // 1. Committed transaction
      let inserted_id = client.transaction(async fn(tx) {
        let q = @workers.SqlQuery::new()
        let meta_json : @json.Json = { "tags": ["tx"], "rank": 3 }
        q <+ "INSERT INTO items (id, name, active, bio, meta) VALUES (\{10}, \{"committed-item"}, \{true}, \{Some("saved")}, \{meta_json}) RETURNING id, name, active, bio, meta"
        let res = tx.query(q)
        let row : Item? = res.first_as()
        match row {
          Some(r) => r.id
          None => -1
        }
      })

      // 2. Rolled-back transaction on thrown error
      let rolled_back = try {
        let _ : Int = client.transaction(async fn(tx) {
          let q = @workers.SqlQuery::new()
          let meta_json : @json.Json = { "tags": ["temp"] }
          q <+ "INSERT INTO items (id, name, active, bio, meta) VALUES (\{11}, \{"aborted-item"}, \{false}, \{(None : String?)}, \{meta_json})"
          let _ = tx.exec(q)
          fail("force rollback")
        })
        false
      } catch {
        _ => true
      }

      // Verify id=10 exists and id=11 does NOT exist
      let q10 = @workers.SqlQuery::new()
      q10 <+ "SELECT id, name, active, bio, meta FROM items WHERE id = \{10}"
      let found_10 : Item? = client.first_as(q10)

      let q11 = @workers.SqlQuery::new()
      q11 <+ "SELECT id, name, active, bio, meta FROM items WHERE id = \{11}"
      let found_11 : Item? = client.first_as(q11)

      client.close()
      @http.Response::json({
        "inserted_id": inserted_id,
        "rolled_back": rolled_back,
        "committed_present": found_10 is Some(_),
        "aborted_absent": found_11 is None,
      })
    }
    "/error-recovery" => {
      let client = @pg.Client::connect(
        host="127.0.0.1",
        port~,
        user="alice",
        password="clear-pass",
        database="db_clear",
        ssl=Off,
      )
      // Trigger duplicate key violation (SQLSTATE 23505) on existing id=1
      let q_dup = @workers.SqlQuery::new()
      let meta : @json.Json = { "dup": true }
      q_dup <+ "INSERT INTO items (id, name, active, bio, meta) VALUES (\{1}, \{"dup"}, \{true}, \{(None : String?)}, \{meta})"
      let err_info : Ref[(String, String, String, String, String, String, String, Bool)] = {
        val: ("", "", "", "", "", "", "", false),
      }
      let _ = try {
        let _ = client.exec(q_dup)
        ()
      } catch {
        @pg.PgError::PgError(..) as err =>
          err_info.val = (
            err.code(),
            err.constraint().unwrap_or(""),
            err.message(),
            err.schema().unwrap_or(""),
            err.table().unwrap_or(""),
            err.column().unwrap_or(""),
            err.datatype().unwrap_or(""),
            err.kind() == @pg.PgErrorKind::UniqueViolation,
          )
        _ => err_info.val = ("unexpected", "", "", "", "", "", "", false)
      }

      // Connection MUST remain healthy for the next query!
      let q_next = @workers.SqlQuery::new()
      q_next <+ "SELECT id, name, active, bio, meta FROM items WHERE id = \{1}"
      let recovered : Item? = client.first_as(q_next)
      client.close()

      @http.Response::json({
        "code": err_info.val.0,
        "constraint": err_info.val.1,
        "has_message": err_info.val.2.length() > 0,
        "schema": err_info.val.3,
        "table": err_info.val.4,
        "column": err_info.val.5,
        "datatype": err_info.val.6,
        "is_unique_violation": err_info.val.7,
        "recovered_name": match recovered {
          Some(r) => r.name
          None => ""
        },
      })
    }
    "/p1-helpers" => {
      let url = "postgres://alice:clear-pass@127.0.0.1:\{port}/db_clear?sslmode=disable"
      @pg.Client::with_url(url, async fn(client) {
        // 1. one_as returns decoded row
        let q_hit = @workers.SqlQuery::new()
        q_hit <+ "SELECT id, name, active, bio, meta FROM items WHERE id = \{1}"
        let hit : Item = client.one_as(q_hit)

        // 2. one_as raises PgError(P0002) on 0 rows
        let q_miss = @workers.SqlQuery::new()
        q_miss <+ "SELECT id, name, active, bio, meta FROM items WHERE id = \{9999}"
        let miss_code = try {
          let _ : Item = client.one_as(q_miss)
          "unexpected"
        } catch {
          @pg.PgError::PgError(..) as err => err.code()
          _ => "other"
        }

        // 3. execute returns affected row count (Int)
        let q_upd = @workers.SqlQuery::new()
        q_upd <+ "UPDATE items SET bio = \{"updated bio"} WHERE id = \{2}"
        let affected = client.execute(q_upd)

        let q_upd_miss = @workers.SqlQuery::new()
        q_upd_miss <+ "UPDATE items SET bio = \{"nope"} WHERE id = \{9999}"
        let affected_miss = client.execute(q_upd_miss)

        // 4. INT2 / INT4 / INT8 columns decoded into Int64 fields
        let q_widths = @workers.SqlQuery::new()
        q_widths <+ "SELECT int_widths"
        let widths : Array[WidthRow] = client.query_as(q_widths)

        @http.Response::json({
          "hit_name": hit.name,
          "miss_code": miss_code,
          "affected": affected,
          "affected_miss": affected_miss,
          "width_count": widths.length(),
          "w0_small": widths[0].small_i64.to_string(),
          "w0_int": widths[0].int_i64.to_string(),
          "w1_big": widths[1].big_i64.to_string(),
          "w2_small": widths[2].small_i64.to_string(),
        })
      })
    }
    "/starttls-declined" => {
      let msg = try {
        let _ = @pg.Client::connect(
          host="127.0.0.1",
          port~,
          user="alice",
          password="clear-pass",
          database="db_clear",
          ssl=StartTls,
        )
        "unexpected-success"
      } catch {
        err => "\{err}"
      }
      @http.Response::json({ "error": msg })
    }
    "/tx-silent-rollback" => {
      let url = "postgres://alice:clear-pass@127.0.0.1:\{port}/db_clear?sslmode=disable"
      let (code, message) = @pg.Client::with_url(url, async fn(client) {
        try {
          let _ = client.transaction(async fn(tx) {
            let meta : @json.Json = { "tags": ["dup"] }
            let q_dup = @workers.SqlQuery::new()
            q_dup <+ "INSERT INTO items (id, name, active, bio, meta) VALUES (\{1}, \{"dup"}, \{true}, \{(None : String?)}, \{meta})"
            let _ = tx.exec(q_dup) catch {
              _ => {
                columns: [],
                rows: [],
                row_count: 0,
                command_tag: "",
              }
            }
            "should-not-commit"
          })
          ("", "unexpected-commit")
        } catch {
          @pg.PgError::PgError(code~, message~, ..) => (code, message)
          other => ("other", "\{other}")
        }
      })
      @http.Response::json({ "code": code, "message": message })
    }
    "/tx-nested-savepoints" => {
      let url = "postgres://alice:clear-pass@127.0.0.1:\{port}/db_clear?sslmode=disable"
      let result = @pg.Client::with_url(url, async fn(client) {
        client.transaction(async fn(tx) {
          let meta : @json.Json = { "tags": ["sp"] }
          let q20 = @workers.SqlQuery::new()
          q20 <+ "INSERT INTO items (id, name, active, bio, meta) VALUES (\{20}, \{"outer"}, \{true}, \{(None : String?)}, \{meta})"
          let _ = tx.exec(q20)

          let _ = tx.transaction(async fn(sp1) {
            let q21 = @workers.SqlQuery::new()
            q21 <+ "INSERT INTO items (id, name, active, bio, meta) VALUES (\{21}, \{"sp1-ok"}, \{true}, \{(None : String?)}, \{meta})"
            let _ = sp1.exec(q21)
          })

          let _ = tx.transaction(async fn(sp2) {
            let q22 = @workers.SqlQuery::new()
            q22 <+ "INSERT INTO items (id, name, active, bio, meta) VALUES (\{22}, \{"sp2-rb"}, \{true}, \{(None : String?)}, \{meta})"
            let _ = sp2.exec(q22)
            fail("rollback savepoint 2")
          }) catch {
            _ => ()
          }

          let _ = tx.transaction(async fn(sp3) {
            let q23 = @workers.SqlQuery::new()
            q23 <+ "INSERT INTO items (id, name, active, bio, meta) VALUES (\{23}, \{"sp3-ok"}, \{true}, \{(None : String?)}, \{meta})"
            let _ = sp3.exec(q23)
          })

          "ok"
        })
      })
      let (has20, has21, has22, has23) = @pg.Client::with_url(url, async fn(
        client,
      ) {
        let check = async fn(id : Int) -> Bool {
          let q = @workers.SqlQuery::new()
          q <+ "SELECT id, name, active, bio, meta FROM items WHERE id = \{id}"
          let r : Item? = client.first_as(q)
          r is Some(_)
        }
        (check(20), check(21), check(22), check(23))
      })
      @http.Response::json({
        "result": result,
        "has20": has20,
        "has21": has21,
        "has22": has22,
        "has23": has23,
      })
    }
    "/bytea-struct" => {
      let url = "postgres://alice:clear-pass@127.0.0.1:\{port}/db_clear?sslmode=disable"
      let raw = b"\x00\xde\xad\xbe\xef\xff"
      let (roundtrip_ok, hex_ok) = @pg.Client::with_url(url, async fn(client) {
        let q = @workers.SqlQuery::new()
        q <+ "SELECT \{@pg.Bytea(raw)}::bytea AS payload"
        let row : ByteaRow? = client.first_as(q)
        let ok = match row {
          Some(r) => r.payload == @pg.Bytea(raw) && r.payload.to_bytes() == raw
          None => false
        }
        let from_hex : @pg.Bytea = @json.from_json(
          Json::string("\\x00deadbeefff"),
        )
        (ok, from_hex == @pg.Bytea(raw))
      })
      @http.Response::json({ "roundtrip_ok": roundtrip_ok, "hex_ok": hex_ok })
    }
    "/with-hyperdrive" => {
      let hd = @cf.Hyperdrive::from_env(env, "DB")
      let name = @pg.Client::with_hyperdrive(hd, async fn(client) {
        let q = @workers.SqlQuery::new()
        q <+ "SELECT id, name, active, bio, meta FROM items WHERE id = \{1}"
        let item : Item? = client.first_as(q)
        match item {
          Some(it) => it.name
          None => ""
        }
      })
      @http.Response::json({ "name": name })
    }
    "/with-url-error" => {
      let url = "postgres://alice:clear-pass@127.0.0.1:\{port}/db_clear?sslmode=disable"
      let caught = try {
        let _ : Unit = @pg.Client::with_url(url, (_client) => {
          fail("boom inside with_url")
        })
        false
      } catch {
        _ => true
      }
      @http.Response::json({ "caught": caught })
    }
    _ => @http.Response::not_found()
  }
}
`;

const BASELINE_BUNDLE_WORKER_MBT = String.raw`
///|
#derive(ToJson, FromJson, Eq, Debug)
struct Row {
  id : Int
  name : String
  bio : String?
}

///|
pub async fn fetch(
  req : @http.Request,
  _env : @workers.Env,
  _ctx : @workers.ExecutionContext,
) -> @http.Response {
  let r : Row = req.json_as()
  @http.Response::json({ "row": @json.ToJson::to_json(r) })
}
`;

const WITH_PG_BUNDLE_WORKER_MBT = String.raw`
///|
#derive(ToJson, FromJson, Eq, Debug)
struct Row {
  id : Int
  name : String
  bio : String?
}

///|
pub async fn fetch(
  req : @http.Request,
  env : @workers.Env,
  _ctx : @workers.ExecutionContext,
) -> @http.Response {
  let hd = @cf.Hyperdrive::from_env(env, "DB")
  let client = @pg.Client::connect_hyperdrive(hd)
  let q = @workers.SqlQuery::new()
  q <+ "SELECT id, name, bio FROM users WHERE path = \{req.url.pathname}"
  let rows : Array[Row] = client.query(q).rows_as()
  client.close()
  @http.Response::json({ "rows": @json.ToJson::to_json(rows) })
}
`;

async function compileAndBundle(tmpRoot, name, mbtSource, imports, { release, minify }) {
  const appDir = path.join(tmpRoot, name);
  fs.mkdirSync(appDir, { recursive: true });
  fs.writeFileSync(
    path.join(appDir, "moon.mod"),
    [
      `name = "${name}"`,
      'version = "0.1.0"',
      'supported_targets = "js"',
      "import {",
      '  "jmorrell/moonflare@0.1.0",',
      "}",
      "",
    ].join("\n"),
  );
  fs.writeFileSync(
    path.join(appDir, "moon.pkg"),
    ["import {", ...imports.map((imp) => `  "${imp}",`), "}", ""].join("\n"),
  );
  const workerMbt = path.join(appDir, "worker.mbt");
  fs.writeFileSync(workerMbt, mbtSource);

  const plugin = moonflare({ release });
  const entrySource = await plugin.load.call({ addWatchFile() {} }, workerMbt);
  const bundled = await esbuild({
    stdin: {
      contents: entrySource,
      resolveDir: appDir,
      sourcefile: "worker-entry.mjs",
    },
    bundle: true,
    minify,
    format: "esm",
    target: "es2022",
    platform: "neutral",
    write: false,
    external: ["cloudflare:workers", "cloudflare:sockets"],
  });
  return bundled.outputFiles[0].text;
}

describe("Moonflare @pg PostgreSQL v3 wire-protocol E2E in workerd / Miniflare 5", () => {
  let tmpDir;
  let mf;
  let pgServer;
  let pgPort;
  let pgState;

  beforeAll(async () => {
    const started = await startMockPgServer();
    pgServer = started.server;
    pgPort = started.port;
    pgState = started.state;

    tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "moonflare-pg-e2e-"));
    fs.writeFileSync(
      path.join(tmpDir, "moon.work"),
      [
        "members = [",
        `  ${JSON.stringify(path.join(ROOT, "packages", "cf_sys"))},`,
        `  ${JSON.stringify(path.join(ROOT, "packages", "moonflare"))},`,
        '  "./app",',
        '  "./base_size",',
        '  "./pg_size",',
        "]",
        "",
      ].join("\n"),
    );

    // Pre-create stub dirs so moon.work members all exist before first compile
    for (const sub of ["app", "base_size", "pg_size"]) {
      const dir = path.join(tmpDir, sub);
      fs.mkdirSync(dir, { recursive: true });
      fs.writeFileSync(
        path.join(dir, "moon.mod"),
        `name = "${sub}"\nversion = "0.1.0"\nsupported_targets = "js"\nimport {\n  "jmorrell/moonflare@0.1.0",\n}\n`,
      );
      fs.writeFileSync(path.join(dir, "moon.pkg"), 'import {\n  "jmorrell/moonflare/workers",\n}\n');
      fs.writeFileSync(path.join(dir, "worker.mbt"), "");
    }

    const e2eBundle = await compileAndBundle(
      tmpDir,
      "app",
      PG_E2E_WORKER_MBT,
      [
        "jmorrell/moonflare/cf",
        "jmorrell/moonflare/http",
        "jmorrell/moonflare/workers",
        "jmorrell/moonflare/pg",
        "moonbitlang/core/json",
      ],
      { release: false, minify: false },
    );

    mf = new Miniflare({
      workers: [
        {
          config: {
            name: "moonflare-pg-e2e",
            compatibilityDate: "2026-03-01",
            env: {
              DB: {
                type: "hyperdrive",
                id: "pg-e2e-hd",
                dev: {
                  connectionString: `postgres://bob:scram-secret@127.0.0.1:${pgPort}/db_scram`,
                },
              },
            },
            manifest: {
              mainModule: "index.js",
              modules: {
                "index.js": {
                  type: "esm",
                  contents: e2eBundle,
                },
              },
            },
          },
        },
      ],
    });
  }, 120_000);

  afterAll(async () => {
    if (mf) {
      await Promise.race([
        mf.dispose(),
        new Promise((r) => setTimeout(r, 5_000)),
      ]);
    }
    if (pgServer) {
      await new Promise((r) => pgServer.close(r));
    }
    if (tmpDir) {
      fs.rmSync(tmpDir, { recursive: true, force: true });
    }
  });

  it("connects via real Cloudflare Hyperdrive binding (Client::connect_hyperdrive) through Miniflare 5 Hyperdrive proxy + SCRAM-SHA-256", async () => {
    const resp = await mf.dispatchFetch("https://example.com/hyperdrive");
    const text = await resp.text();
    expect(resp.status, text).toBe(200);
    const data = JSON.parse(text);
    expect(data.found).toBe(true);
    expect(data.name).toBe("alpha");
    expect(data.database).toBe("db_scram");
    expect(data.host.length).toBeGreaterThan(0);
  });

  it("connects via Cleartext auth over real cloudflare:sockets TCP, handles chunked framing, SqlQuery <+, write_in, BYTEA, and typed rows_as()", async () => {
    const resp = await mf.dispatchFetch(
      `https://example.com/cleartext-and-query?port=${pgPort}`,
    );
    const text = await resp.text();
    expect(resp.status, text).toBe(200);
    expect(JSON.parse(text)).toEqual({
      rows: [
        {
          id: 1,
          name: "alpha",
          active: true,
          meta: { tags: ["edge", "pg"], rank: 1 },
        },
        {
          id: 2,
          name: "beta",
          active: false,
          bio: "second user",
          meta: { tags: ["workers"], rank: 2 },
        },
      ],
      empty_count: 0,
      total: 2,
      bytea_ok: true,
      server_version: "16.4",
      pid: 4242,
    });
    expect(pgState.authLog.some((a) => a.mode === "cleartext" && a.user === "alice")).toBe(true);
    expect(pgState.terminatedCount).toBeGreaterThanOrEqual(1);
  });

  it("authenticates with SCRAM-SHA-256 against real workerd crypto.subtle via Client::connect_url", async () => {
    const resp = await mf.dispatchFetch(
      `https://example.com/scram-auth?port=${pgPort}`,
    );
    const text = await resp.text();
    expect(resp.status, text).toBe(200);
    expect(JSON.parse(text)).toEqual({
      count: 1,
      first_name: "alpha",
      first_active: true,
    });
    expect(pgState.authLog.some((a) => a.mode === "scram-sha-256" && a.user === "bob")).toBe(true);
  });

  it("authenticates with MD5 password hashing over real TCP", async () => {
    const resp = await mf.dispatchFetch(
      `https://example.com/md5-auth?port=${pgPort}`,
    );
    const text = await resp.text();
    expect(resp.status, text).toBe(200);
    expect(JSON.parse(text)).toEqual({
      found: true,
      bio: "second user",
    });
    expect(pgState.authLog.some((a) => a.mode === "md5" && a.user === "carol")).toBe(true);
  });

  it("commits successful transactions and automatically rolls back on error", async () => {
    const resp = await mf.dispatchFetch(
      `https://example.com/transactions?port=${pgPort}`,
    );
    const text = await resp.text();
    expect(resp.status, text).toBe(200);
    expect(JSON.parse(text)).toEqual({
      inserted_id: 10,
      rolled_back: true,
      committed_present: true,
      aborted_absent: true,
    });
  });

  it("surfaces PgError SQLSTATE 23505 with kind() and schema/table/column/datatype and leaves the connection healthy", async () => {
    const resp = await mf.dispatchFetch(
      `https://example.com/error-recovery?port=${pgPort}`,
    );
    const text = await resp.text();
    expect(resp.status, text).toBe(200);
    expect(JSON.parse(text)).toEqual({
      code: "23505",
      constraint: "items_pkey",
      has_message: true,
      schema: "public",
      table: "items",
      column: "id",
      datatype: "int4",
      is_unique_violation: true,
      recovered_name: "alpha",
    });
  });

  it("supports Client::one_as (P0002 on 0 rows), Client::execute row count, and INT2/INT4 -> Int64 decoding", async () => {
    const resp = await mf.dispatchFetch(
      `https://example.com/p1-helpers?port=${pgPort}`,
    );
    const text = await resp.text();
    expect(resp.status, text).toBe(200);
    expect(JSON.parse(text)).toEqual({
      hit_name: "alpha",
      miss_code: "P0002",
      affected: 1,
      affected_miss: 0,
      width_count: 3,
      w0_small: "7",
      w0_int: "42",
      w1_big: "9223372036854775807",
      w2_small: "0",
    });
  });

  it("reports a clear error when server declines StartTLS SSLRequest ('N')", async () => {
    const resp = await mf.dispatchFetch(
      `https://example.com/starttls-declined?port=${pgPort}`,
    );
    const text = await resp.text();
    expect(resp.status, text).toBe(200);
    const body = JSON.parse(text);
    expect(body.error).toContain("declined SSL/TLS");
  });

  it("raises PgError(25P02) when COMMIT returns command_tag ROLLBACK after a caught PgError", async () => {
    const resp = await mf.dispatchFetch(
      `https://example.com/tx-silent-rollback?port=${pgPort}`,
    );
    const text = await resp.text();
    expect(resp.status, text).toBe(200);
    const body = JSON.parse(text);
    expect(body.code).toBe("25P02");
    expect(body.message).toContain("ROLLBACK");
  });

  it("uses unique SAVEPOINT / RELEASE / ROLLBACK TO SAVEPOINT for nested transactions", async () => {
    pgState.queryLog.length = 0;
    const resp = await mf.dispatchFetch(
      `https://example.com/tx-nested-savepoints?port=${pgPort}`,
    );
    const text = await resp.text();
    expect(resp.status, text).toBe(200);
    expect(JSON.parse(text)).toEqual({
      result: "ok",
      has20: true,
      has21: true,
      has22: false,
      has23: true,
    });
    const txSqls = pgState.queryLog
      .map((entry) => entry.sql.trim())
      .filter((s) =>
        /^(BEGIN|COMMIT|ROLLBACK|SAVEPOINT |RELEASE SAVEPOINT |ROLLBACK TO SAVEPOINT )/.test(
          s,
        ),
      );
    expect(txSqls).toEqual([
      "BEGIN",
      "SAVEPOINT mf_sp_1",
      "RELEASE SAVEPOINT mf_sp_1",
      "SAVEPOINT mf_sp_2",
      "ROLLBACK TO SAVEPOINT mf_sp_2",
      "SAVEPOINT mf_sp_3",
      "RELEASE SAVEPOINT mf_sp_3",
      "COMMIT",
    ]);
  });

  it("round-trips @pg.Bytea through SqlQuery bind, OID_BYTEA result, and FromJson", async () => {
    const resp = await mf.dispatchFetch(
      `https://example.com/bytea-struct?port=${pgPort}`,
    );
    const text = await resp.text();
    expect(resp.status, text).toBe(200);
    expect(JSON.parse(text)).toEqual({ roundtrip_ok: true, hex_ok: true });
  });

  it("supports Client::with_hyperdrive and Client::with_url (closing on error too)", async () => {
    const beforeTerminated = pgState.terminatedCount;
    const r1 = await mf.dispatchFetch(
      `https://example.com/with-hyperdrive?port=${pgPort}`,
    );
    const t1 = await r1.text();
    expect(r1.status, t1).toBe(200);
    expect(JSON.parse(t1)).toEqual({ name: "alpha" });

    const r2 = await mf.dispatchFetch(
      `https://example.com/with-url-error?port=${pgPort}`,
    );
    const t2 = await r2.text();
    expect(r2.status, t2).toBe(200);
    expect(JSON.parse(t2)).toEqual({ caught: true });

    await new Promise((r) => setTimeout(r, 50));
    expect(pgState.terminatedCount).toBeGreaterThanOrEqual(beforeTerminated + 2);
  });

  it("adds minimal gzipped bundle-size overhead when importing @pg in release builds", async () => {
    const baseJs = await compileAndBundle(
      tmpDir,
      "base_size",
      BASELINE_BUNDLE_WORKER_MBT,
      [
        "jmorrell/moonflare/http",
        "jmorrell/moonflare/workers",
        "moonbitlang/core/json",
      ],
      { release: true, minify: true },
    );
    const pgJs = await compileAndBundle(
      tmpDir,
      "pg_size",
      WITH_PG_BUNDLE_WORKER_MBT,
      [
        "jmorrell/moonflare/cf",
        "jmorrell/moonflare/http",
        "jmorrell/moonflare/workers",
        "jmorrell/moonflare/pg",
        "moonbitlang/core/json",
      ],
      { release: true, minify: true },
    );

    const baseGzip = zlib.gzipSync(Buffer.from(baseJs, "utf8")).length;
    const pgGzip = zlib.gzipSync(Buffer.from(pgJs, "utf8")).length;
    const deltaGzip = pgGzip - baseGzip;

    console.log(
      `[@pg bundle size] baseline=${(baseGzip / 1024).toFixed(2)} KiB gzip, with-@pg=${(pgGzip / 1024).toFixed(2)} KiB gzip, overhead=+${(deltaGzip / 1024).toFixed(2)} KiB gzip (raw delta=+${((pgJs.length - baseJs.length) / 1024).toFixed(2)} KiB)`,
    );
    expect(deltaGzip).toBeGreaterThan(0);
    expect(deltaGzip).toBeLessThan(23 * 1024);
  }, 120_000);
});
