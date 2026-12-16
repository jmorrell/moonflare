use serde::{Deserialize, Serialize};
use worker::*;

#[derive(Deserialize)]
struct TransformBody {
    id: i64,
    message: String,
    values: Vec<i64>,
}

#[derive(Serialize)]
struct TransformResponse {
    id: i64,
    reversed: String,
    sum: i64,
    count: usize,
    runtime: &'static str,
}

#[derive(Serialize)]
struct ComputeResponse {
    limit: i32,
    count: i32,
    sum: i64,
    runtime: &'static str,
}

fn sieve_primes(limit: i32) -> (i32, i64) {
    if limit < 2 {
        return (0, 0);
    }
    let mut composite = vec![0u8; (limit + 1) as usize];
    let mut count = 0i32;
    let mut sum = 0i64;
    for i in 2..=limit {
        if composite[i as usize] == 0 {
            count += 1;
            sum += i as i64;
            if (i as i64) * (i as i64) <= limit as i64 {
                let mut j = i * i;
                while j <= limit {
                    composite[j as usize] = 1;
                    j += i;
                }
            }
        }
    }
    (count, sum)
}

fn escape_char(c: char) -> &'static str {
    match c {
        '&' => "&amp;",
        '<' => "&lt;",
        '>' => "&gt;",
        '"' => "&quot;",
        _ => "",
    }
}

fn push_escaped(out: &mut String, c: char) {
    let escaped = escape_char(c);
    if escaped.is_empty() {
        out.push(c);
    } else {
        out.push_str(escaped);
    }
}

fn escape_html(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        push_escaped(&mut out, c);
    }
    out
}

fn write_escaped_range(chars: &[char], start: usize, end: usize, out: &mut String) {
    for &c in &chars[start..end] {
        push_escaped(out, c);
    }
}

fn render_inline_range(chars: &[char], start: usize, end: usize, out: &mut String) {
    let mut i = start;
    while i < end {
        let c = chars[i];
        match c {
            '`' => {
                let mut close = None;
                let mut j = i + 1;
                while j < end {
                    if chars[j] == '`' {
                        close = Some(j);
                        break;
                    }
                    j += 1;
                }
                if let Some(close_idx) = close {
                    out.push_str("<code>");
                    write_escaped_range(chars, i + 1, close_idx, out);
                    out.push_str("</code>");
                    i = close_idx + 1;
                } else {
                    out.push('`');
                    i += 1;
                }
            }
            '*' => {
                if i + 1 < end && chars[i + 1] == '*' {
                    let mut close = None;
                    let mut j = i + 2;
                    while j + 1 < end {
                        if chars[j] == '*' && chars[j + 1] == '*' {
                            close = Some(j);
                            break;
                        }
                        j += 1;
                    }
                    if let Some(close_idx) = close {
                        out.push_str("<strong>");
                        render_inline_range(chars, i + 2, close_idx, out);
                        out.push_str("</strong>");
                        i = close_idx + 2;
                    } else {
                        out.push('*');
                        i += 1;
                    }
                } else {
                    let mut close = None;
                    let mut j = i + 1;
                    while j < end {
                        if chars[j] == '*' {
                            close = Some(j);
                            break;
                        }
                        j += 1;
                    }
                    if let Some(close_idx) = close {
                        if close_idx > i + 1 {
                            out.push_str("<em>");
                            render_inline_range(chars, i + 1, close_idx, out);
                            out.push_str("</em>");
                            i = close_idx + 1;
                        } else {
                            out.push('*');
                            i += 1;
                        }
                    } else {
                        out.push('*');
                        i += 1;
                    }
                }
            }
            '[' => {
                let mut rb = None;
                let mut j = i + 1;
                while j < end {
                    if chars[j] == ']' {
                        rb = Some(j);
                        break;
                    }
                    j += 1;
                }
                let mut rendered_link = false;
                if let Some(rb_idx) = rb {
                    if rb_idx + 1 < end && chars[rb_idx + 1] == '(' {
                        let mut rp = None;
                        let mut k = rb_idx + 2;
                        while k < end {
                            if chars[k] == ')' {
                                rp = Some(k);
                                break;
                            }
                            k += 1;
                        }
                        if let Some(rp_idx) = rp {
                            out.push_str("<a href=\"");
                            write_escaped_range(chars, rb_idx + 2, rp_idx, out);
                            out.push_str("\">");
                            render_inline_range(chars, i + 1, rb_idx, out);
                            out.push_str("</a>");
                            i = rp_idx + 1;
                            rendered_link = true;
                        }
                    }
                }
                if !rendered_link {
                    out.push('[');
                    i += 1;
                }
            }
            _ => {
                push_escaped(out, c);
                i += 1;
            }
        }
    }
}

fn render_inline(text: &str) -> String {
    let chars: Vec<char> = text.chars().collect();
    let mut out = String::new();
    render_inline_range(&chars, 0, chars.len(), &mut out);
    out
}

fn split_lines(md: &str) -> Vec<String> {
    md.split('\n')
        .map(|line| line.strip_suffix('\r').unwrap_or(line).to_string())
        .collect()
}

fn heading_level(line: &str) -> usize {
    let chars: Vec<char> = line.chars().collect();
    let mut level = 0usize;
    while level < chars.len() && level < 6 && chars[level] == '#' {
        level += 1;
    }
    if level > 0 && level < chars.len() && chars[level] == ' ' {
        level
    } else {
        0
    }
}

fn is_list_line(line: &str) -> bool {
    line.starts_with("- ") || line.starts_with("* ")
}

fn is_quote_line(line: &str) -> bool {
    line == ">" || line.starts_with("> ")
}

fn is_block_start(line: &str) -> bool {
    line.starts_with("```") || heading_level(line) > 0 || is_list_line(line) || is_quote_line(line)
}

fn is_blank(line: &str) -> bool {
    line.trim().is_empty()
}

fn render_markdown(md: &str) -> String {
    let lines = split_lines(md);
    let total = lines.len();
    let mut out = String::new();
    let mut i = 0usize;
    while i < total {
        let line = lines[i].clone();
        if is_blank(&line) {
            i += 1;
            continue;
        }
        if line.starts_with("```") {
            i += 1;
            let mut code_lines: Vec<String> = Vec::new();
            while i < total && !lines[i].starts_with("```") {
                code_lines.push(lines[i].clone());
                i += 1;
            }
            if i < total && lines[i].starts_with("```") {
                i += 1;
            }
            out.push_str("<pre><code>");
            out.push_str(&escape_html(&code_lines.join("\n")));
            out.push_str("</code></pre>");
        } else {
            let level = heading_level(&line);
            if level > 0 {
                let content: String = line.chars().skip(level + 1).collect();
                out.push_str(&format!("<h{}>", level));
                out.push_str(&render_inline(content.trim()));
                out.push_str(&format!("</h{}>", level));
                i += 1;
            } else if is_list_line(&line) {
                out.push_str("<ul>");
                while i < total && is_list_line(&lines[i]) {
                    let item: String = lines[i].chars().skip(2).collect();
                    out.push_str("<li>");
                    out.push_str(&render_inline(item.trim()));
                    out.push_str("</li>");
                    i += 1;
                }
                out.push_str("</ul>");
            } else if is_quote_line(&line) {
                let mut quote_parts: Vec<String> = Vec::new();
                while i < total && is_quote_line(&lines[i]) {
                    let raw = lines[i].clone();
                    let content = if raw == ">" {
                        String::new()
                    } else {
                        raw.chars().skip(2).collect::<String>().trim().to_string()
                    };
                    if !content.is_empty() {
                        quote_parts.push(content);
                    }
                    i += 1;
                }
                out.push_str("<blockquote>");
                out.push_str(&render_inline(&quote_parts.join(" ")));
                out.push_str("</blockquote>");
            } else {
                let mut paragraph_parts: Vec<String> = Vec::new();
                while i < total && !is_blank(&lines[i]) && !is_block_start(&lines[i]) {
                    paragraph_parts.push(lines[i].trim().to_string());
                    i += 1;
                }
                out.push_str("<p>");
                out.push_str(&render_inline(&paragraph_parts.join(" ")));
                out.push_str("</p>");
            }
        }
    }
    out
}

fn with_timing(response: &mut Response, start_ms: f64, content_type: &str) -> Result<()> {
    response.headers_mut().set("content-type", content_type)?;
    let elapsed = Date::now().as_millis() - start_ms;
    response
        .headers_mut()
        .set("server-timing", &format!("handler;dur={:.3}", elapsed))?;
    Ok(())
}

#[event(fetch)]
pub async fn main(req: Request, env: Env, _ctx: worker::Context) -> Result<Response> {
    let router = Router::new();

    router
        .get_async("/plaintext", |_req, _ctx| async move {
            let start = Date::now().as_millis();
            let mut response = Response::ok("Hello, World!")?;
            with_timing(&mut response, start, "text/plain; charset=utf-8")?;
            Ok(response)
        })
        .post_async("/json", |mut req, _ctx| async move {
            let start = Date::now().as_millis();
            let raw = req.text().await?;
            let body: TransformBody = serde_json::from_str(&raw)
                .map_err(|err| worker::Error::RustError(err.to_string()))?;
            let reversed: String = body.message.chars().rev().collect();
            let sum: i64 = body.values.iter().sum();
            let result = TransformResponse {
                id: body.id,
                reversed,
                sum,
                count: body.values.len(),
                runtime: "rust",
            };
            let mut response = Response::from_json(&result)?;
            with_timing(&mut response, start, "application/json; charset=utf-8")?;
            Ok(response)
        })
        .get_async("/compute", |req, _ctx| async move {
            let start = Date::now().as_millis();
            let url = req.url()?;
            let raw = url
                .query_pairs()
                .find(|(k, _)| k == "n")
                .map(|(_, v)| v.into_owned());
            let parsed = raw
                .and_then(|value| value.parse::<i32>().ok())
                .unwrap_or(50000);
            let limit = parsed.clamp(2, 500000);
            let (count, sum) = sieve_primes(limit);
            let result = ComputeResponse {
                limit,
                count,
                sum,
                runtime: "rust",
            };
            let mut response = Response::from_json(&result)?;
            with_timing(&mut response, start, "application/json; charset=utf-8")?;
            Ok(response)
        })
        .get_async("/kv/:key", |_req, ctx| async move {
            let start = Date::now().as_millis();
            let key = ctx.param("key").cloned().unwrap_or_default();
            let kv = ctx.env.kv("BENCH_KV")?;
            match kv.get(key.as_str()).text().await? {
                Some(value) => {
                    let mut response = Response::ok(value)?;
                    with_timing(&mut response, start, "text/plain; charset=utf-8")?;
                    Ok(response)
                }
                None => {
                    let mut response = Response::ok("Not Found")?.with_status(404);
                    with_timing(&mut response, start, "text/plain; charset=utf-8")?;
                    Ok(response)
                }
            }
        })
        .put_async("/kv/:key", |mut req, ctx| async move {
            let start = Date::now().as_millis();
            let key = ctx.param("key").cloned().unwrap_or_default();
            let value = req.text().await?;
            let kv = ctx.env.kv("BENCH_KV")?;
            kv.put(key.as_str(), value)?.execute().await?;
            let mut response = Response::ok("OK")?;
            with_timing(&mut response, start, "text/plain; charset=utf-8")?;
            Ok(response)
        })
        .post_async("/markdown", |mut req, _ctx| async move {
            let start = Date::now().as_millis();
            let source = req.text().await?;
            let mut response = Response::ok(render_markdown(&source))?;
            with_timing(&mut response, start, "text/html; charset=utf-8")?;
            Ok(response)
        })
        .post_async("/echo", |mut req, _ctx| async move {
            let start = Date::now().as_millis();
            let bytes = req.bytes().await?;
            let mut response = Response::from_bytes(bytes)?;
            with_timing(&mut response, start, "application/octet-stream")?;
            Ok(response)
        })
        .run(req, env)
        .await
}
