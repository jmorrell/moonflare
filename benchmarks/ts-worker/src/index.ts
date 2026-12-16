export interface Env {
  BENCH_KV: KVNamespace;
}

interface TransformBody {
  id: number;
  message: string;
  values: number[];
}

interface SieveResult {
  count: number;
  sum: number;
}

function sievePrimes(limit: number): SieveResult {
  if (limit < 2) {
    return { count: 0, sum: 0 };
  }
  const composite = new Uint8Array(limit + 1);
  let count = 0;
  let sum = 0;
  for (let i = 2; i <= limit; i++) {
    if (composite[i] === 0) {
      count++;
      sum += i;
      if (i * i <= limit) {
        for (let j = i * i; j <= limit; j += i) {
          composite[j] = 1;
        }
      }
    }
  }
  return { count, sum };
}

function escapeChar(c: string): string {
  switch (c) {
    case "&":
      return "&amp;";
    case "<":
      return "&lt;";
    case ">":
      return "&gt;";
    case '"':
      return "&quot;";
    default:
      return c;
  }
}

function escapeHtml(text: string): string {
  let out = "";
  for (const c of text) {
    out += escapeChar(c);
  }
  return out;
}

function writeEscapedRange(chars: string[], start: number, end: number, out: string[]): void {
  for (let i = start; i < end; i++) {
    out.push(escapeChar(chars[i]));
  }
}

function renderInlineRange(chars: string[], start: number, end: number, out: string[]): void {
  let i = start;
  while (i < end) {
    const c = chars[i];
    if (c === "`") {
      let close = -1;
      for (let j = i + 1; j < end; j++) {
        if (chars[j] === "`") {
          close = j;
          break;
        }
      }
      if (close >= 0) {
        out.push("<code>");
        writeEscapedRange(chars, i + 1, close, out);
        out.push("</code>");
        i = close + 1;
      } else {
        out.push("`");
        i++;
      }
    } else if (c === "*") {
      if (i + 1 < end && chars[i + 1] === "*") {
        let close = -1;
        for (let j = i + 2; j + 1 < end; j++) {
          if (chars[j] === "*" && chars[j + 1] === "*") {
            close = j;
            break;
          }
        }
        if (close >= 0) {
          out.push("<strong>");
          renderInlineRange(chars, i + 2, close, out);
          out.push("</strong>");
          i = close + 2;
        } else {
          out.push("*");
          i++;
        }
      } else {
        let close = -1;
        for (let j = i + 1; j < end; j++) {
          if (chars[j] === "*") {
            close = j;
            break;
          }
        }
        if (close > i + 1) {
          out.push("<em>");
          renderInlineRange(chars, i + 1, close, out);
          out.push("</em>");
          i = close + 1;
        } else {
          out.push("*");
          i++;
        }
      }
    } else if (c === "[") {
      let rb = -1;
      for (let j = i + 1; j < end; j++) {
        if (chars[j] === "]") {
          rb = j;
          break;
        }
      }
      if (rb >= 0 && rb + 1 < end && chars[rb + 1] === "(") {
        let rp = -1;
        for (let k = rb + 2; k < end; k++) {
          if (chars[k] === ")") {
            rp = k;
            break;
          }
        }
        if (rp >= 0) {
          out.push('<a href="');
          writeEscapedRange(chars, rb + 2, rp, out);
          out.push('">');
          renderInlineRange(chars, i + 1, rb, out);
          out.push("</a>");
          i = rp + 1;
        } else {
          out.push("[");
          i++;
        }
      } else {
        out.push("[");
        i++;
      }
    } else {
      out.push(escapeChar(c));
      i++;
    }
  }
}

function renderInline(text: string): string {
  const chars = Array.from(text);
  const out: string[] = [];
  renderInlineRange(chars, 0, chars.length, out);
  return out.join("");
}

function splitLines(md: string): string[] {
  return md.split("\n").map((line) => (line.endsWith("\r") ? line.slice(0, -1) : line));
}

function headingLevel(line: string): number {
  const chars = Array.from(line);
  let level = 0;
  while (level < chars.length && level < 6 && chars[level] === "#") {
    level++;
  }
  if (level > 0 && level < chars.length && chars[level] === " ") {
    return level;
  }
  return 0;
}

function isListLine(line: string): boolean {
  return line.startsWith("- ") || line.startsWith("* ");
}

function isQuoteLine(line: string): boolean {
  return line === ">" || line.startsWith("> ");
}

function isBlockStart(line: string): boolean {
  return (
    line.startsWith("```") ||
    headingLevel(line) > 0 ||
    isListLine(line) ||
    isQuoteLine(line)
  );
}

function isBlank(line: string): boolean {
  return line.trim().length === 0;
}

function renderMarkdown(md: string): string {
  const lines = splitLines(md);
  const total = lines.length;
  const out: string[] = [];
  let i = 0;
  while (i < total) {
    const line = lines[i];
    if (isBlank(line)) {
      i++;
      continue;
    }
    if (line.startsWith("```")) {
      i++;
      const code: string[] = [];
      while (i < total && !lines[i].startsWith("```")) {
        code.push(lines[i]);
        i++;
      }
      if (i < total && lines[i].startsWith("```")) {
        i++;
      }
      out.push("<pre><code>");
      out.push(escapeHtml(code.join("\n")));
      out.push("</code></pre>");
    } else {
      const level = headingLevel(line);
      if (level > 0) {
        const content = line.slice(level + 1).trim();
        out.push(`<h${level}>`);
        out.push(renderInline(content));
        out.push(`</h${level}>`);
        i++;
      } else if (isListLine(line)) {
        out.push("<ul>");
        while (i < total && isListLine(lines[i])) {
          const item = lines[i].slice(2).trim();
          out.push("<li>");
          out.push(renderInline(item));
          out.push("</li>");
          i++;
        }
        out.push("</ul>");
      } else if (isQuoteLine(line)) {
        const quoteParts: string[] = [];
        while (i < total && isQuoteLine(lines[i])) {
          const raw = lines[i];
          const content = raw === ">" ? "" : raw.slice(2).trim();
          if (content.length > 0) {
            quoteParts.push(content);
          }
          i++;
        }
        out.push("<blockquote>");
        out.push(renderInline(quoteParts.join(" ")));
        out.push("</blockquote>");
      } else {
        const paragraphParts: string[] = [];
        while (i < total && !isBlank(lines[i]) && !isBlockStart(lines[i])) {
          paragraphParts.push(lines[i].trim());
          i++;
        }
        out.push("<p>");
        out.push(renderInline(paragraphParts.join(" ")));
        out.push("</p>");
      }
    }
  }
  return out.join("");
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const start = performance.now();
    const respond = (body: BodyInit | null, init: ResponseInit = {}): Response => {
      const headers = new Headers(init.headers);
      headers.set("server-timing", `handler;dur=${(performance.now() - start).toFixed(3)}`);
      return new Response(body, { ...init, headers });
    };

    const url = new URL(request.url);
    const path = url.pathname;
    const method = request.method.toUpperCase();

    if (method === "GET" && path === "/plaintext") {
      return respond("Hello, World!", {
        headers: { "content-type": "text/plain; charset=utf-8" },
      });
    }

    if (method === "POST" && path === "/json") {
      const body = (await request.json()) as TransformBody;
      const reversed = Array.from(body.message).reverse().join("");
      const sum = body.values.reduce((acc, value) => acc + value, 0);
      const result = {
        id: body.id,
        reversed,
        sum,
        count: body.values.length,
        runtime: "typescript",
      };
      return respond(JSON.stringify(result), {
        headers: { "content-type": "application/json; charset=utf-8" },
      });
    }

    if (method === "GET" && path === "/compute") {
      const raw = url.searchParams.get("n");
      const parsed = raw === null ? 50000 : Number.parseInt(raw, 10);
      const requested = Number.isNaN(parsed) ? 50000 : parsed;
      const limit = Math.min(500000, Math.max(2, requested));
      const { count, sum } = sievePrimes(limit);
      const result = { limit, count, sum, runtime: "typescript" };
      return respond(JSON.stringify(result), {
        headers: { "content-type": "application/json; charset=utf-8" },
      });
    }

    if (path.startsWith("/kv/")) {
      const key = decodeURIComponent(path.slice("/kv/".length));
      if (method === "PUT") {
        const value = await request.text();
        await env.BENCH_KV.put(key, value);
        return respond("OK", {
          headers: { "content-type": "text/plain; charset=utf-8" },
        });
      }
      if (method === "GET") {
        const value = await env.BENCH_KV.get(key);
        if (value === null) {
          return respond("Not Found", {
            status: 404,
            headers: { "content-type": "text/plain; charset=utf-8" },
          });
        }
        return respond(value, {
          headers: { "content-type": "text/plain; charset=utf-8" },
        });
      }
    }

    if (method === "POST" && path === "/markdown") {
      const source = await request.text();
      return respond(renderMarkdown(source), {
        headers: { "content-type": "text/html; charset=utf-8" },
      });
    }

    if (method === "POST" && path === "/echo") {
      const body = await request.arrayBuffer();
      return respond(body, {
        headers: { "content-type": "application/octet-stream" },
      });
    }

    return respond("Not Found", {
      status: 404,
      headers: { "content-type": "text/plain; charset=utf-8" },
    });
  },
};
