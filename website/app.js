/* MoonFlare docs client — theme, drawer, tabs, copy buttons, and tiny syntax highlighter. */
(function () {
  "use strict";

  // -------------------------------------------------------------------------
  // Theme toggle
  // -------------------------------------------------------------------------

  var THEME_KEY = "moonflare-theme";

  function currentTheme() {
    return document.documentElement.dataset.theme === "light" ? "light" : "dark";
  }

  function syncThemeButton() {
    var btn = document.querySelector("[data-theme-toggle]");
    if (!btn) return;
    var isLight = currentTheme() === "light";
    var label = isLight ? "Switch to dark theme" : "Switch to light theme";
    btn.setAttribute("aria-label", label);
    btn.setAttribute("title", label);
  }

  function initTheme() {
    syncThemeButton();
    document.querySelectorAll("[data-theme-toggle]").forEach(function (btn) {
      btn.addEventListener("click", function () {
        var next = currentTheme() === "dark" ? "light" : "dark";
        document.documentElement.dataset.theme = next;
        try {
          localStorage.setItem(THEME_KEY, next);
        } catch (e) {
          /* storage may be unavailable */
        }
        syncThemeButton();
      });
    });
  }

  // -------------------------------------------------------------------------
  // Mobile sidebar drawer
  // -------------------------------------------------------------------------

  function initSidebar() {
    var toggle = document.querySelector("[data-sidebar-toggle]");
    var closeBtn = document.querySelector("[data-sidebar-close]");
    var overlay = document.querySelector("[data-sidebar-overlay]");
    var sidebar = document.getElementById("sidebar");
    if (!toggle && !closeBtn) return;

    function setOpen(open) {
      document.body.classList.toggle("sidebar-open", open);
      if (toggle) toggle.setAttribute("aria-expanded", open ? "true" : "false");
      if (sidebar) sidebar.setAttribute("aria-hidden", open ? "false" : "true");
    }

    if (toggle) {
      toggle.addEventListener("click", function () {
        setOpen(!document.body.classList.contains("sidebar-open"));
      });
    }
    if (closeBtn) {
      closeBtn.addEventListener("click", function () {
        setOpen(false);
      });
    }
    if (overlay) {
      overlay.addEventListener("click", function () {
        setOpen(false);
      });
    }
    if (sidebar) {
      sidebar.addEventListener("click", function (event) {
        if (event.target.closest("a") && window.matchMedia("(max-width: 960px)").matches) {
          setOpen(false);
        }
      });
    }
    document.addEventListener("keydown", function (event) {
      if (event.key === "Escape" && document.body.classList.contains("sidebar-open")) {
        setOpen(false);
      }
    });
  }

  // -------------------------------------------------------------------------
  // Generic tabs
  // -------------------------------------------------------------------------

  function initTabs() {
    document.querySelectorAll("[data-tabs-root]").forEach(function (root) {
      var buttons = Array.prototype.slice.call(root.querySelectorAll("[data-tab]"));
      var panels = Array.prototype.slice.call(root.querySelectorAll("[data-tab-panel]"));
      if (!buttons.length) return;

      function activate(id) {
        buttons.forEach(function (btn) {
          var active = btn.getAttribute("data-tab") === id;
          btn.classList.toggle("active", active);
          btn.setAttribute("aria-selected", active ? "true" : "false");
          btn.setAttribute("tabindex", active ? "0" : "-1");
        });
        panels.forEach(function (panel) {
          panel.hidden = panel.getAttribute("data-tab-panel") !== id;
        });
      }

      buttons.forEach(function (btn, idx) {
        btn.addEventListener("click", function () {
          activate(btn.getAttribute("data-tab"));
        });
        btn.addEventListener("keydown", function (event) {
          if (event.key !== "ArrowRight" && event.key !== "ArrowLeft") return;
          event.preventDefault();
          var delta = event.key === "ArrowRight" ? 1 : -1;
          var next = buttons[(idx + delta + buttons.length) % buttons.length];
          next.focus();
          activate(next.getAttribute("data-tab"));
        });
      });

      var initial =
        buttons.filter(function (btn) {
          return btn.classList.contains("active");
        })[0] || buttons[0];
      activate(initial.getAttribute("data-tab"));
    });
  }

  // -------------------------------------------------------------------------
  // Copy buttons
  // -------------------------------------------------------------------------

  function fallbackCopy(text) {
    var ta = document.createElement("textarea");
    ta.value = text;
    ta.setAttribute("readonly", "");
    ta.style.position = "fixed";
    ta.style.opacity = "0";
    document.body.appendChild(ta);
    ta.select();
    var ok = false;
    try {
      ok = document.execCommand("copy");
    } catch (e) {
      ok = false;
    }
    document.body.removeChild(ta);
    return ok;
  }

  function initCopyButtons() {
    document.querySelectorAll("[data-copy]").forEach(function (btn) {
      btn.addEventListener("click", function () {
        var block = btn.closest(".code-block");
        var code = block ? block.querySelector("pre code") : null;
        if (!code) return;
        var text = code.textContent || "";
        var label = btn.querySelector(".copy-label");
        function markCopied(ok) {
          if (!label) return;
          label.textContent = ok ? "Copied!" : "Press ⌘C";
          btn.classList.toggle("copied", ok);
          window.setTimeout(function () {
            label.textContent = "Copy";
            btn.classList.remove("copied");
          }, 1600);
        }
        if (navigator.clipboard && window.isSecureContext) {
          navigator.clipboard.writeText(text).then(
            function () {
              markCopied(true);
            },
            function () {
              markCopied(fallbackCopy(text));
            },
          );
        } else {
          markCopied(fallbackCopy(text));
        }
      });
    });
  }

  // -------------------------------------------------------------------------
  // Lightweight syntax highlighting (MoonBit, TypeScript, Bash, TOML, Rust)
  // -------------------------------------------------------------------------

  function escapeHtml(text) {
    return String(text)
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function span(cls, text) {
    return '<span class="tok-' + cls + '">' + escapeHtml(text) + "</span>";
  }

  function set(words) {
    var out = Object.create(null);
    words.split(/\s+/).forEach(function (word) {
      if (word) out[word] = true;
    });
    return out;
  }

  var LANG_CONFIG = {
    moonbit: {
      lineComment: "//",
      blockComment: false,
      backtick: false,
      keywords: set(
        "async fn pub let mut match struct enum impl trait raise catch suberror derive export_name import if else for in while loop return break continue const priv all type noraise true false Some None test as is extern",
      ),
      builtins: set("Int Int32 Int64 Double String Bytes Bool Array Map Json Unit Result Option Error"),
    },
    typescript: {
      lineComment: "//",
      blockComment: true,
      backtick: true,
      keywords: set(
        "import export from default const let var function return if else for while do switch case break continue async await new class interface type extends implements throw try catch finally typeof instanceof as in of true false null undefined void this super",
      ),
      builtins: set("number string boolean any unknown never object Promise Response Request Headers URL"),
    },
    bash: {
      lineComment: "#",
      blockComment: false,
      backtick: true,
      keywords: set(
        "if then else elif fi for while do done in export cd echo curl npx node moonflare moon moonc wrangler npm pnpm git cat grep",
      ),
      builtins: set("true false"),
    },
    toml: {
      lineComment: "#",
      blockComment: false,
      backtick: false,
      keywords: set("true false"),
      builtins: set(""),
      toml: true,
    },
    rust: {
      lineComment: "//",
      blockComment: true,
      backtick: false,
      keywords: set(
        "fn pub async let mut match struct enum impl trait use mod crate self Self super return if else loop while for in where type const static ref move true false Some None Ok Err unsafe extern as dyn",
      ),
      builtins: set("String str u32 u64 i32 i64 usize isize bool Vec Option Result Box Response Request"),
    },
  };

  function normalizeLang(lang) {
    var l = String(lang || "").toLowerCase();
    if (l === "mbt") return "moonbit";
    if (l === "ts" || l === "js" || l === "javascript") return "typescript";
    if (l === "sh" || l === "shell") return "bash";
    if (l === "rs") return "rust";
    return l;
  }

  function highlightCode(code, lang) {
    var key = normalizeLang(lang);
    var cfg = LANG_CONFIG[key];
    if (!cfg) return escapeHtml(code);
    var out = "";
    var i = 0;
    var n = code.length;

    while (i < n) {
      var rest = code.slice(i);

      var ws = rest.match(/^\s+/);
      if (ws) {
        out += ws[0];
        i += ws[0].length;
        continue;
      }

      if (cfg.lineComment && rest.indexOf(cfg.lineComment) === 0) {
        var lineEnd = code.indexOf("\n", i);
        if (lineEnd === -1) lineEnd = n;
        out += span("com", code.slice(i, lineEnd));
        i = lineEnd;
        continue;
      }

      if (cfg.blockComment && rest.indexOf("/*") === 0) {
        var blockEnd = code.indexOf("*/", i + 2);
        blockEnd = blockEnd === -1 ? n : blockEnd + 2;
        out += span("com", code.slice(i, blockEnd));
        i = blockEnd;
        continue;
      }

      if (rest[0] === '"' || rest[0] === "'" || (cfg.backtick && rest[0] === "`")) {
        var quote = rest[0];
        var j = i + 1;
        var escaped = false;
        while (j < n) {
          var ch = code[j];
          if (escaped) {
            escaped = false;
            j++;
            continue;
          }
          if (ch === "\\") {
            escaped = true;
            j++;
            continue;
          }
          if (ch === quote) {
            j++;
            break;
          }
          if (ch === "\n" && quote !== "`") break;
          j++;
        }
        out += span("str", code.slice(i, j));
        i = j;
        continue;
      }

      if (cfg.toml) {
        var section = rest.match(/^\[[^\]\n]+\]/);
        if (section) {
          out += span("type", section[0]);
          i += section[0].length;
          continue;
        }
        var tomlKey = rest.match(/^[A-Za-z0-9_.-]+(?=\s*=)/);
        if (tomlKey) {
          out += span("attr", tomlKey[0]);
          i += tomlKey[0].length;
          continue;
        }
      }

      var variable = rest.match(/^\$[A-Za-z_][A-Za-z0-9_]*/);
      if (variable) {
        out += span("attr", variable[0]);
        i += variable[0].length;
        continue;
      }

      if (rest[0] === "@" || (rest[0] === "#" && key === "moonbit")) {
        var attr = rest.match(/^[@#][A-Za-z_][A-Za-z0-9_:]*/);
        if (attr) {
          out += span("attr", attr[0]);
          i += attr[0].length;
          continue;
        }
      }

      var number = rest.match(/^(?:0x[0-9a-fA-F]+|\d+(?:\.\d+)?)\b/);
      if (number) {
        out += span("num", number[0]);
        i += number[0].length;
        continue;
      }

      var ident = rest.match(/^[A-Za-z_][A-Za-z0-9_]*/);
      if (ident) {
        var word = ident[0];
        var cls = "";
        if (cfg.keywords[word]) cls = "kw";
        else if (cfg.builtins[word]) cls = "type";
        else if (/^[A-Z][A-Za-z0-9_]*$/.test(word)) cls = "type";
        else if (/^\s*\(/.test(code.slice(i + word.length))) cls = "fn";
        out += cls ? span(cls, word) : escapeHtml(word);
        i += word.length;
        continue;
      }

      if (/[{}()[\];,.:]/.test(rest[0])) {
        out += span("punc", rest[0]);
        i++;
        continue;
      }

      var op = rest.match(/^[=+\-*/<>!&|?%^~]+/);
      if (op) {
        out += span("op", op[0]);
        i += op[0].length;
        continue;
      }

      out += escapeHtml(rest[0]);
      i++;
    }

    return out;
  }

  function initHighlighting() {
    document.querySelectorAll(".code-block pre code").forEach(function (codeEl) {
      var block = codeEl.closest(".code-block");
      var lang = block ? block.getAttribute("data-lang") : "";
      var normalized = normalizeLang(lang);
      if (!LANG_CONFIG[normalized]) return;
      var raw = codeEl.textContent || "";
      codeEl.innerHTML = highlightCode(raw, normalized);
      codeEl.setAttribute("data-highlighted", "true");
    });
  }

  // -------------------------------------------------------------------------
  // Active TOC highlight
  // -------------------------------------------------------------------------

  function initTocSpy() {
    var links = Array.prototype.slice.call(document.querySelectorAll(".toc a[href^='#']"));
    if (!links.length) return;
    var entries = links
      .map(function (link) {
        var id = link.getAttribute("href").slice(1);
        var heading = document.getElementById(id);
        return heading ? { link: link, heading: heading } : null;
      })
      .filter(Boolean);
    if (!entries.length) return;

    var ticking = false;

    function update() {
      ticking = false;
      var offset = 120;
      var active = entries[0];
      entries.forEach(function (entry) {
        if (entry.heading.getBoundingClientRect().top <= offset) active = entry;
      });
      links.forEach(function (link) {
        link.classList.toggle("active", link === active.link);
      });
    }

    function onScroll() {
      if (ticking) return;
      ticking = true;
      window.requestAnimationFrame(update);
    }

    window.addEventListener("scroll", onScroll, { passive: true });
    window.addEventListener("resize", onScroll);
    update();
  }

  function boot() {
    initTheme();
    initSidebar();
    initTabs();
    initCopyButtons();
    initHighlighting();
    initTocSpy();
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", boot);
  } else {
    boot();
  }
})();
