using System.Diagnostics;
using System.Text;
using System.Text.Json.Serialization;
using SharpFlare;

namespace BenchCSharpWorker;

public sealed record JsonInput(
    [property: JsonPropertyName("id")] int Id,
    [property: JsonPropertyName("message")] string Message,
    [property: JsonPropertyName("values")] int[] Values);

public sealed record JsonOutput(
    [property: JsonPropertyName("id")] int Id,
    [property: JsonPropertyName("reversed")] string Reversed,
    [property: JsonPropertyName("sum")] long Sum,
    [property: JsonPropertyName("count")] int Count,
    [property: JsonPropertyName("runtime")] string Runtime);

public sealed record ComputeOutput(
    [property: JsonPropertyName("limit")] int Limit,
    [property: JsonPropertyName("count")] int Count,
    [property: JsonPropertyName("sum")] long Sum,
    [property: JsonPropertyName("runtime")] string Runtime);

[JsonSerializable(typeof(JsonInput))]
[JsonSerializable(typeof(JsonOutput))]
[JsonSerializable(typeof(ComputeOutput))]
internal partial class BenchJsonContext : JsonSerializerContext;

[Worker]
public sealed class Worker : WorkerEntrypoint
{
#if SHARPFLARE_WASI
    private const string RuntimeName = "csharp-dotnet12-wasi";
#else
    private const string RuntimeName = "csharp-netwasm";
#endif

    private static (int Count, long Sum) SievePrimes(int limit)
    {
        if (limit < 2) return (0, 0);
        var isComposite = new byte[limit + 1];
        for (var p = 2; p * p <= limit; p++)
        {
            if (isComposite[p] == 0)
            {
                for (var m = p * p; m <= limit; m += p)
                {
                    isComposite[m] = 1;
                }
            }
        }
        var count = 0;
        long sum = 0;
        for (var i = 2; i <= limit; i++)
        {
            if (isComposite[i] == 0)
            {
                count++;
                sum += i;
            }
        }
        return (count, sum);
    }

    private static void AppendEscapedChar(StringBuilder sb, char c)
    {
        switch (c)
        {
            case '&': sb.Append("&amp;"); break;
            case '<': sb.Append("&lt;"); break;
            case '>': sb.Append("&gt;"); break;
            case '"': sb.Append("&quot;"); break;
            default: sb.Append(c); break;
        }
    }

    private static void AppendEscaped(StringBuilder sb, string text)
    {
        for (var i = 0; i < text.Length; i++) AppendEscapedChar(sb, text[i]);
    }

    private static void AppendEscapedRange(StringBuilder sb, string text, int start, int end)
    {
        for (var i = start; i < end; i++) AppendEscapedChar(sb, text[i]);
    }

    private static void RenderInlineRange(StringBuilder sb, string text, int start, int end)
    {
        var i = start;
        while (i < end)
        {
            var c = text[i];
            if (c == '`')
            {
                var close = -1;
                for (var j = i + 1; j < end; j++)
                {
                    if (text[j] == '`') { close = j; break; }
                }
                if (close >= 0)
                {
                    sb.Append("<code>");
                    AppendEscapedRange(sb, text, i + 1, close);
                    sb.Append("</code>");
                    i = close + 1;
                }
                else
                {
                    sb.Append('`');
                    i++;
                }
            }
            else if (c == '*')
            {
                if (i + 1 < end && text[i + 1] == '*')
                {
                    var close = -1;
                    for (var j = i + 2; j + 1 < end; j++)
                    {
                        if (text[j] == '*' && text[j + 1] == '*') { close = j; break; }
                    }
                    if (close >= 0)
                    {
                        sb.Append("<strong>");
                        RenderInlineRange(sb, text, i + 2, close);
                        sb.Append("</strong>");
                        i = close + 2;
                    }
                    else
                    {
                        sb.Append('*');
                        i++;
                    }
                }
                else
                {
                    var close = -1;
                    for (var j = i + 1; j < end; j++)
                    {
                        if (text[j] == '*') { close = j; break; }
                    }
                    if (close > i + 1)
                    {
                        sb.Append("<em>");
                        RenderInlineRange(sb, text, i + 1, close);
                        sb.Append("</em>");
                        i = close + 1;
                    }
                    else
                    {
                        sb.Append('*');
                        i++;
                    }
                }
            }
            else if (c == '[')
            {
                var rb = -1;
                for (var j = i + 1; j < end; j++)
                {
                    if (text[j] == ']') { rb = j; break; }
                }
                if (rb >= 0 && rb + 1 < end && text[rb + 1] == '(')
                {
                    var rp = -1;
                    for (var k = rb + 2; k < end; k++)
                    {
                        if (text[k] == ')') { rp = k; break; }
                    }
                    if (rp >= 0)
                    {
                        sb.Append("<a href=\"");
                        AppendEscapedRange(sb, text, rb + 2, rp);
                        sb.Append("\">");
                        RenderInlineRange(sb, text, i + 1, rb);
                        sb.Append("</a>");
                        i = rp + 1;
                    }
                    else
                    {
                        sb.Append('[');
                        i++;
                    }
                }
                else
                {
                    sb.Append('[');
                    i++;
                }
            }
            else
            {
                AppendEscapedChar(sb, c);
                i++;
            }
        }
    }

    private static int HeadingLevel(string line)
    {
        var level = 0;
        while (level < line.Length && level < 6 && line[level] == '#') level++;
        return (level > 0 && level < line.Length && line[level] == ' ') ? level : 0;
    }

    private static bool IsListLine(string line)
        => line.StartsWith("- ", StringComparison.Ordinal) || line.StartsWith("* ", StringComparison.Ordinal);

    private static bool IsQuoteLine(string line)
        => line == ">" || line.StartsWith("> ", StringComparison.Ordinal);

    private static bool IsBlockStart(string line)
        => line.StartsWith("```", StringComparison.Ordinal)
           || HeadingLevel(line) > 0
           || IsListLine(line)
           || IsQuoteLine(line);

    private static string RenderMarkdown(string md)
    {
        var rawLines = md.Split('\n');
        var lines = new string[rawLines.Length];
        for (var idx = 0; idx < rawLines.Length; idx++)
        {
            var l = rawLines[idx];
            lines[idx] = l.EndsWith('\r') ? l[..^1] : l;
        }

        var sb = new StringBuilder(md.Length + 256);
        var i = 0;
        while (i < lines.Length)
        {
            var line = lines[i];
            if (string.IsNullOrWhiteSpace(line))
            {
                i++;
                continue;
            }

            if (line.StartsWith("```", StringComparison.Ordinal))
            {
                i++;
                var codeSb = new StringBuilder();
                var first = true;
                while (i < lines.Length && !lines[i].StartsWith("```", StringComparison.Ordinal))
                {
                    if (!first) codeSb.Append('\n');
                    codeSb.Append(lines[i]);
                    first = false;
                    i++;
                }
                if (i < lines.Length && lines[i].StartsWith("```", StringComparison.Ordinal)) i++;
                sb.Append("<pre><code>");
                AppendEscaped(sb, codeSb.ToString());
                sb.Append("</code></pre>");
                continue;
            }

            var level = HeadingLevel(line);
            if (level > 0)
            {
                var content = line[(level + 1)..].Trim();
                sb.Append("<h").Append(level).Append('>');
                RenderInlineRange(sb, content, 0, content.Length);
                sb.Append("</h").Append(level).Append('>');
                i++;
            }
            else if (IsListLine(line))
            {
                sb.Append("<ul>");
                while (i < lines.Length && IsListLine(lines[i]))
                {
                    var item = lines[i][2..].Trim();
                    sb.Append("<li>");
                    RenderInlineRange(sb, item, 0, item.Length);
                    sb.Append("</li>");
                    i++;
                }
                sb.Append("</ul>");
            }
            else if (IsQuoteLine(line))
            {
                var quoteSb = new StringBuilder();
                while (i < lines.Length && IsQuoteLine(lines[i]))
                {
                    var raw = lines[i];
                    var content = raw == ">" ? "" : raw[2..].Trim();
                    if (content.Length > 0)
                    {
                        if (quoteSb.Length > 0) quoteSb.Append(' ');
                        quoteSb.Append(content);
                    }
                    i++;
                }
                var qt = quoteSb.ToString();
                sb.Append("<blockquote>");
                RenderInlineRange(sb, qt, 0, qt.Length);
                sb.Append("</blockquote>");
            }
            else
            {
                var paraSb = new StringBuilder();
                while (i < lines.Length && !string.IsNullOrWhiteSpace(lines[i]) && !IsBlockStart(lines[i]))
                {
                    if (paraSb.Length > 0) paraSb.Append(' ');
                    paraSb.Append(lines[i].Trim());
                    i++;
                }
                var pt = paraSb.ToString();
                sb.Append("<p>");
                RenderInlineRange(sb, pt, 0, pt.Length);
                sb.Append("</p>");
            }
        }
        return sb.ToString();
    }

    private static readonly CfRouter Router = new CfRouter()
        .Use(async (ctx, next) =>
        {
            var start = Stopwatch.GetTimestamp();
            var response = await next(ctx);
            var elapsedMs = Stopwatch.GetElapsedTime(start).TotalMilliseconds;
            return response.WithHeader("server-timing", $"handler;dur={elapsedMs:F3}");
        })
        .Get("/plaintext", _ => CfResponse.OkText("Hello, World!"))
        .Post("/json", async ctx =>
        {
            var input = await ctx.Request.JsonAsync(BenchJsonContext.Default.JsonInput);
            if (input is null) return CfResponse.BadRequest("Invalid JSON");

            var chars = input.Message.ToCharArray();
            Array.Reverse(chars);
            long sum = 0;
            foreach (var v in input.Values) sum += v;

            var output = new JsonOutput(input.Id, new string(chars), sum, input.Values.Length, RuntimeName);
            return CfResponse.Json(output, BenchJsonContext.Default.JsonOutput);
        })
        .Get("/compute", ctx =>
        {
            var n = int.TryParse(ctx.GetQuery("n"), out var parsed) ? Math.Clamp(parsed, 2, 500_000) : 50_000;
            var (count, sum) = SievePrimes(n);
            return CfResponse.Json(new ComputeOutput(n, count, sum, RuntimeName), BenchJsonContext.Default.ComputeOutput);
        })
        .Put("/kv/:key", async ctx =>
        {
            var kv = ctx.Env.GetKv("BENCH_KV");
            var body = await ctx.Request.TextAsync();
            await kv.PutAsync(ctx.GetRequiredParam("key"), body);
            return CfResponse.OkText("OK");
        })
        .Get("/kv/:key", async ctx =>
        {
            var kv = ctx.Env.GetKv("BENCH_KV");
            var val = await kv.GetTextAsync(ctx.GetRequiredParam("key"));
            return val is null ? CfResponse.NotFound("Not Found") : CfResponse.OkText(val);
        })
        .Post("/markdown", async ctx =>
        {
            var source = await ctx.Request.TextAsync();
            return CfResponse.Html(RenderMarkdown(source));
        })
        .Post("/echo", async ctx =>
        {
            var body = await ctx.Request.BytesAsync();
            return CfResponse.Bytes(body, contentType: "application/octet-stream");
        });

    public override Task<CfResponse> FetchAsync(CfRequest request, CfEnv env, CfExecutionContext ctx)
        => Router.RunAsync(request, env, ctx);
}
