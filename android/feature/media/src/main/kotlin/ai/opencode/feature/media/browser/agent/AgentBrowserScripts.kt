package ai.opencode.feature.media.browser.agent

/**
 * Self-contained DOM instrumentation, async JS runner, accessibility-style snapshot/ref engine,
 * and element action helpers injected into [android.webkit.WebView] tabs driven by `@opencode/plugin-browser`.
 */
internal object AgentBrowserScripts {
    /**
     * Installed at document start (and idempotently re-checked after load) to instrument fetch/XHR,
     * unhandled JS errors, and maintain element `@eN` refs scoped to the live document.
     */
    val INSTRUMENTATION_SCRIPT: String = """
        (() => {
          if (window.__ocInstalled) return;
          window.__ocInstalled = true;
          const refs = new Map();
          const elemToRef = new WeakMap();
          let nextRef = 1;
          let netSeq = 1;

          const bridge = () => (typeof __ocBridge !== "undefined" ? __ocBridge : null);
          const emitNet = (payload) => {
            try { bridge()?.onNetworkEvent(JSON.stringify(payload)); } catch (_) {}
          };
          const emitConsole = (level, text, url, line, col) => {
            try {
              bridge()?.onConsoleEvent(JSON.stringify({
                level: level || "error",
                text: String(text || ""),
                url: url || location.href,
                line: Number(line || 0),
                col: Number(col || 0)
              }));
            } catch (_) {}
          };

          const excerpt = (text, max) => {
            const str = String(text == null ? "" : text).replace(/\s+/g, " ").trim();
            return str.length <= max ? str : str.slice(0, max) + "… [+" + (str.length - max) + " chars]";
          };

          const isVisible = (el) => {
            if (!el || !el.isConnected) return false;
            if (el.getAttribute && el.getAttribute("aria-hidden") === "true") return false;
            try {
              if (typeof el.checkVisibility === "function") {
                return el.checkVisibility({ checkOpacity: false, checkVisibilityCSS: true });
              }
            } catch (_) {}
            const style = window.getComputedStyle(el);
            if (!style || style.display === "none" || style.visibility === "hidden") return false;
            return true;
          };

          const INTERACTIVE_ROLES = new Set([
            "button", "link", "textbox", "searchbox", "combobox", "listbox",
            "checkbox", "radio", "switch", "tab", "menuitem", "menuitemcheckbox",
            "menuitemradio", "slider", "spinbutton", "option", "treeitem"
          ]);
          const HEADING_TAGS = new Set(["H1", "H2", "H3", "H4", "H5", "H6"]);
          const LANDMARK_ROLES = new Set(["alert", "alertdialog", "dialog", "main", "form", "search", "region", "navigation", "banner", "contentinfo", "complementary"]);

          const roleOf = (el) => {
            const explicit = (el.getAttribute && el.getAttribute("role") || "").trim().toLowerCase().split(/\s+/)[0];
            if (explicit) return explicit;
            const tag = el.tagName;
            if (!tag) return "text";
            if (tag === "A" && el.hasAttribute("href")) return "link";
            if (tag === "BUTTON" || (tag === "INPUT" && ["button", "submit", "reset", "image"].includes((el.type || "").toLowerCase()))) return "button";
            if (tag === "INPUT") {
              const t = (el.type || "text").toLowerCase();
              if (t === "checkbox") return "checkbox";
              if (t === "radio") return "radio";
              if (t === "search") return "searchbox";
              if (t === "range") return "slider";
              if (t === "number") return "spinbutton";
              if (t === "file") return "button";
              return "textbox";
            }
            if (tag === "TEXTAREA") return "textbox";
            if (tag === "SELECT") return "combobox";
            if (tag === "OPTION") return "option";
            if (HEADING_TAGS.has(tag)) return "heading";
            if (tag === "IMG") return "img";
            if (tag === "NAV") return "navigation";
            if (tag === "MAIN") return "main";
            if (tag === "FORM") return "form";
            if (tag === "DIALOG") return "dialog";
            if (tag === "UL" || tag === "OL") return "list";
            if (tag === "LI") return "listitem";
            if (tag === "TABLE") return "table";
            if (tag === "TR") return "row";
            if (tag === "SUMMARY") return "button";
            if (el.isContentEditable) return "textbox";
            return "generic";
          };

          const labelForInput = (el) => {
            if (el.labels && el.labels.length) {
              return Array.from(el.labels).map((l) => l.innerText || l.textContent || "").join(" ").trim();
            }
            const id = el.getAttribute && el.getAttribute("id");
            if (id) {
              const lbl = document.querySelector('label[for="' + CSS.escape(id) + '"]');
              if (lbl) return (lbl.innerText || lbl.textContent || "").trim();
            }
            return "";
          };

          const ownText = (el) => {
            if (el.tagName === "INPUT" || el.tagName === "TEXTAREA" || el.tagName === "SELECT") return "";
            let out = "";
            for (const ch of el.childNodes) {
              if (ch.nodeType === 3) out += ch.textContent || "";
            }
            return out.replace(/\s+/g, " ").trim();
          };

          const accessibleName = (el, role) => {
            const aria = el.getAttribute && el.getAttribute("aria-label");
            if (aria && aria.trim()) return aria.trim();
            const labelled = el.getAttribute && el.getAttribute("aria-labelledby");
            if (labelled) {
              const txt = labelled.split(/\s+/).map((id) => document.getElementById(id)?.innerText || "").join(" ").trim();
              if (txt) return txt;
            }
            if (el.tagName === "IMG") return (el.getAttribute("alt") || el.getAttribute("title") || "").trim();
            if (el.tagName === "INPUT" || el.tagName === "TEXTAREA" || el.tagName === "SELECT") {
              return labelForInput(el) || el.getAttribute("placeholder") || el.getAttribute("title") || el.getAttribute("name") || (INTERACTIVE_ROLES.has(role) ? (el.value && el.type !== "password" && el.tagName !== "INPUT" ? "" : (el.type === "submit" || el.type === "button" ? el.value || "" : "")) : "");
            }
            if (INTERACTIVE_ROLES.has(role) || HEADING_TAGS.has(el.tagName)) {
              return (el.innerText || el.textContent || el.getAttribute("title") || "").replace(/\s+/g, " ").trim();
            }
            return ownText(el);
          };

          const assignRef = (el) => {
            let r = elemToRef.get(el);
            if (!r || refs.get(r) !== el) {
              r = "e" + (nextRef++);
              refs.set(r, el);
              elemToRef.set(el, r);
            }
            return r;
          };

          const resolve = (rawRef) => {
            const key = String(rawRef || "").replace(/^@/, "");
            const el = refs.get(key);
            if (!el || !el.isConnected) {
              return {
                ok: false,
                code: "stale_ref",
                message: "Element ref " + rawRef + " is stale or missing from the page. Refresh with browser.snapshot({ tabID })."
              };
            }
            return { ok: true, key, el };
          };

          const safeJson = (val) => {
            const seen = new WeakSet();
            return JSON.stringify(val === undefined ? null : val, (_, v) => {
              if (typeof v === "bigint") return Number(v);
              if (typeof v === "number" && !Number.isFinite(v)) return null;
              if (typeof v === "object" && v !== null) {
                if (v instanceof Element) return "<Element " + v.tagName + ">";
                if (seen.has(v)) return "<Circular>";
                seen.add(v);
              }
              return v;
            });
          };

          window.__ocAgent = {
            resolve,
            evalAsync: async (callId, scriptSrc, refOrNull, isExprOnly) => {
              try {
                let val;
                if (refOrNull) {
                  const res = resolve(refOrNull);
                  if (!res.ok) {
                    bridge()?.resolveAsync(callId, JSON.stringify(res));
                    return;
                  }
                  const fn = (0, eval)("(" + scriptSrc + ")");
                  if (typeof fn !== "function") {
                    bridge()?.resolveAsync(callId, JSON.stringify({
                      ok: false,
                      code: "operation_failed",
                      message: "evaluate with ref requires a JavaScript function (element) => ..."
                    }));
                    return;
                  }
                  val = await fn(res.el);
                } else {
                  const res = (0, eval)(scriptSrc);
                  val = await res;
                }
                bridge()?.resolveAsync(callId, safeJson({ ok: true, value: val === undefined ? null : val }));
              } catch (err) {
                bridge()?.resolveAsync(callId, JSON.stringify({
                  ok: false,
                  code: (err && err.__ocCode) || "operation_failed",
                  message: String((err && err.message) || err)
                }));
              }
            },
            snapshot: (opts) => {
              opts = opts || {};
              let root = document.body || document.documentElement;
              if (opts.ref) {
                const res = resolve(opts.ref);
                if (!res.ok) return res;
                root = res.el;
              }
              if (!root) return { ok: true, content: "[RootWebArea] \"\"", truncated: false };
              const maxLines = Math.max(1, Number(opts.maxLines || 400));
              const maxChars = Math.min(100000, Math.max(1000, Number(opts.maxChars || 20000)));
              const maxDepth = opts.depth != null ? Number(opts.depth) : Infinity;
              const interactiveOnly = Boolean(opts.interactive);
              const includeBoxes = Boolean(opts.boxes);
              const query = opts.query ? String(opts.query).toLowerCase() : null;
              const lines = [];
              let chars = 0;
              let omitted = 0;
              let interactiveCount = 0;

              if (!opts.ref && !interactiveOnly && !query) {
                const header = "[RootWebArea] " + JSON.stringify(excerpt(document.title || "", 160));
                lines.push(header);
                chars += header.length;
              }

              const walk = (node, level) => {
                if (!node || node.nodeType !== 1) return;
                if (node.tagName === "SCRIPT" || node.tagName === "STYLE" || node.tagName === "NOSCRIPT") return;
                if (!isVisible(node)) return;
                const role = roleOf(node);
                const interactive = INTERACTIVE_ROLES.has(role);
                const isHeading = role === "heading";
                const isLandmark = LANDMARK_ROLES.has(role);
                const name = accessibleName(node, role);
                const includeNode = interactiveOnly
                  ? interactive
                  : (interactive || isHeading || isLandmark || role === "img" || Boolean(name));

                if (includeNode && level <= maxDepth) {
                  if (interactive) interactiveCount++;
                  const flags = [];
                  if (node.disabled || node.getAttribute("aria-disabled") === "true") flags.push("disabled=true");
                  if (typeof node.checked === "boolean" && (role === "checkbox" || role === "radio" || role === "switch")) {
                    flags.push("checked=" + node.checked);
                  }
                  if (node.getAttribute("aria-expanded") != null) flags.push("expanded=" + node.getAttribute("aria-expanded"));
                  if (node.required) flags.push("required=true");
                  if (node.readOnly) flags.push("readonly=true");
                  if (document.activeElement === node) flags.push("focused=true");

                  let valuePart = "";
                  if (interactive && (node.tagName === "INPUT" || node.tagName === "TEXTAREA" || node.tagName === "SELECT")) {
                    const isSecret = node.tagName === "INPUT" && (node.type || "").toLowerCase() === "password";
                    const val = isSecret ? "<hidden>" : (node.tagName === "SELECT"
                      ? Array.from(node.selectedOptions || []).map((o) => o.value).join(",")
                      : String(node.value || ""));
                    if (val !== "") {
                      valuePart = isSecret ? " value=<hidden>" : " value=" + JSON.stringify(excerpt(val, 160));
                    }
                  } else if (node.isContentEditable) {
                    const ceText = (node.innerText || "").trim();
                    if (ceText) valuePart = " value=" + JSON.stringify(excerpt(ceText, 160));
                  }

                  let boxPart = "";
                  if (includeBoxes) {
                    const rect = node.getBoundingClientRect();
                    boxPart = " [" + Math.round(rect.left) + "," + Math.round(rect.top) + " " + Math.round(rect.width) + "x" + Math.round(rect.height) + "]";
                  }

                  const pad = interactiveOnly ? "" : "  ".repeat(Math.min(12, level));
                  const needsRef = interactive || Boolean(opts.ref && node === root) || isLandmark;
                  const refId = needsRef ? "@" + assignRef(node) + " " : "";
                  const label = pad + refId + "[" + role + "] " + JSON.stringify(excerpt(name, interactive ? 300 : 160)) + (flags.length ? " " + flags.join(" ") : "") + valuePart + boxPart;
                  const matches = !query || label.toLowerCase().includes(query) || name.toLowerCase().includes(query);
                  if (matches) {
                    const nextChars = chars + (lines.length > 0 ? 1 : 0) + label.length;
                    if (lines.length < maxLines && nextChars <= maxChars) {
                      lines.push(label);
                      chars = nextChars;
                    } else {
                      omitted++;
                    }
                  }
                } else if (level > maxDepth && (interactive || name)) {
                  omitted++;
                }

                if (node.tagName === "INPUT" || node.tagName === "TEXTAREA") return;
                const nextLevel = includeNode ? level + 1 : level;
                if (nextLevel > maxDepth + 4) return;
                for (const child of node.children) {
                  walk(child, nextLevel);
                }
              };

              walk(root, opts.ref ? 0 : 1);
              let content = lines.join("\n");
              let truncated = omitted > 0;
              if (truncated) {
                const note = "\n… " + omitted + " nodes omitted (" + interactiveCount + " interactive). Use find, snapshot({tabID, ref}), or raise maxChars/maxLines.";
                if (content.length + note.length <= maxChars) content += note;
              }
              return { ok: true, content, truncated };
            },
            locatePoint: (rawRef, armProbe) => {
              const res = resolve(rawRef);
              if (!res.ok) return res;
              const el = res.el;
              try { el.scrollIntoView({ block: "center", inline: "center", behavior: "instant" }); } catch (_) {}
              const rect = el.getBoundingClientRect();
              if (rect.width <= 0 && rect.height <= 0) {
                return { ok: false, code: "operation_failed", message: "Element " + rawRef + " has zero size and cannot be targeted." };
              }
              const vv = window.visualViewport;
              const x = rect.left + rect.width / 2;
              const y = rect.top + rect.height / 2;
              if (armProbe) {
                window.__ocLastClickHit = false;
                if (window.__ocClickProbe) {
                  try { window.removeEventListener("click", window.__ocClickProbe, true); } catch (_) {}
                }
                window.__ocClickProbe = () => { window.__ocLastClickHit = true; };
                window.addEventListener("click", window.__ocClickProbe, { capture: true, once: true });
              }
              return {
                ok: true,
                x,
                y,
                ox: vv ? vv.offsetLeft : 0,
                oy: vv ? vv.offsetTop : 0,
                vw: vv ? vv.width : (window.innerWidth || 0),
                width: rect.width,
                height: rect.height,
                tag: el.tagName || ""
              };
            },
            mouseAction: (rawRef, kind, opts) => {
              const res = resolve(rawRef);
              if (!res.ok) return res;
              const el = res.el;
              try { el.scrollIntoView({ block: "center", inline: "center", behavior: "instant" }); } catch (_) {}
              const rect = el.getBoundingClientRect();
              if (rect.width <= 0 && rect.height <= 0) {
                return { ok: false, code: "operation_failed", message: "Element " + rawRef + " has zero size and cannot be targeted." };
              }
              const x = rect.left + rect.width / 2;
              const y = rect.top + rect.height / 2;
              const mods = new Set((opts && opts.modifiers) || []);
              const btn = (opts && opts.button) === "right" ? 2 : (opts && opts.button) === "middle" ? 1 : 0;
              const buttons = btn === 2 ? 2 : btn === 1 ? 4 : 1;
              const base = {
                bubbles: true, cancelable: true, view: window,
                clientX: x, clientY: y, button: btn,
                altKey: mods.has("Alt"), ctrlKey: mods.has("Control"),
                metaKey: mods.has("Meta"), shiftKey: mods.has("Shift")
              };
              if (kind === "hover") {
                if (typeof PointerEvent === "function") {
                  el.dispatchEvent(new PointerEvent("pointerover", { ...base, buttons: 0, pointerType: "mouse", isPrimary: true }));
                  el.dispatchEvent(new PointerEvent("pointermove", { ...base, buttons: 0, pointerType: "mouse", isPrimary: true }));
                }
                el.dispatchEvent(new MouseEvent("mouseover", { ...base, buttons: 0 }));
                el.dispatchEvent(new MouseEvent("mousemove", { ...base, buttons: 0 }));
                return { ok: true };
              }
              const count = Math.max(1, Number((opts && opts.count) || 1));
              try { el.focus?.(); } catch (_) {}
              for (let i = 0; i < count; i++) {
                if (typeof PointerEvent === "function") {
                  el.dispatchEvent(new PointerEvent("pointerdown", { ...base, buttons, pointerType: "touch", isPrimary: true }));
                }
                el.dispatchEvent(new MouseEvent("mousedown", { ...base, buttons, detail: i + 1 }));
                if (typeof PointerEvent === "function") {
                  el.dispatchEvent(new PointerEvent("pointerup", { ...base, buttons: 0, pointerType: "touch", isPrimary: true }));
                }
                el.dispatchEvent(new MouseEvent("mouseup", { ...base, buttons: 0, detail: i + 1 }));
                if (btn === 0 && mods.size === 0 && typeof el.click === "function") {
                  el.click();
                } else {
                  el.dispatchEvent(new MouseEvent(btn === 2 ? "contextmenu" : "click", { ...base, buttons: 0, detail: i + 1 }));
                }
              }
              if (count >= 2 && btn === 0) {
                el.dispatchEvent(new MouseEvent("dblclick", { ...base, buttons: 0, detail: 2 }));
              }
              return { ok: true };
            },
            fill: (rawRef, value) => {
              const res = resolve(rawRef);
              if (!res.ok) return res;
              const el = res.el;
              if (el.disabled || el.readOnly) {
                return { ok: false, code: "operation_failed", message: "Target element is disabled or read-only." };
              }
              try { el.scrollIntoView({ block: "center", inline: "center", behavior: "instant" }); } catch (_) {}
              try { el.focus?.(); } catch (_) {}
              const str = String(value == null ? "" : value);
              if (el.isContentEditable) {
                el.textContent = str;
              } else {
                const proto = el.tagName === "TEXTAREA" ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
                const setter = Object.getOwnPropertyDescriptor(proto, "value")?.set;
                if (setter) setter.call(el, str); else el.value = str;
              }
              el.dispatchEvent(new Event("input", { bubbles: true, cancelable: true }));
              el.dispatchEvent(new Event("change", { bubbles: true }));
              return { ok: true };
            },
            select: (rawRef, values) => {
              const res = resolve(rawRef);
              if (!res.ok) return res;
              const el = res.el;
              if (el.tagName !== "SELECT") {
                return { ok: false, code: "operation_failed", message: "select requires a <select> element." };
              }
              const wanted = new Set((values || []).map(String));
              let matched = 0;
              for (const opt of el.options) {
                const hit = wanted.has(opt.value);
                opt.selected = hit;
                if (hit) matched++;
              }
              if (!matched && el.options.length) {
                return { ok: false, code: "operation_failed", message: "No <option> matched requested values: " + Array.from(wanted).join(", ") };
              }
              el.dispatchEvent(new Event("input", { bubbles: true }));
              el.dispatchEvent(new Event("change", { bubbles: true }));
              return { ok: true };
            },
            check: (rawRef, checked) => {
              const res = resolve(rawRef);
              if (!res.ok) return res;
              const el = res.el;
              const role = roleOf(el);
              if (el.tagName === "INPUT" && (el.type === "checkbox" || el.type === "radio")) {
                if (Boolean(el.checked) !== Boolean(checked)) {
                  el.click();
                  if (Boolean(el.checked) !== Boolean(checked)) {
                    el.checked = Boolean(checked);
                    el.dispatchEvent(new Event("input", { bubbles: true }));
                    el.dispatchEvent(new Event("change", { bubbles: true }));
                  }
                }
                return { ok: true };
              }
              if (role === "checkbox" || role === "switch" || role === "radio") {
                const cur = el.getAttribute("aria-checked") === "true";
                if (cur !== Boolean(checked)) el.click();
                return { ok: true };
              }
              return { ok: false, code: "operation_failed", message: "check requires a checkbox, radio button, or switch element." };
            },
            fillForm: (fields) => {
              for (const f of fields || []) {
                let r;
                if (f.type === "text") r = window.__ocAgent.fill(f.ref, f.value);
                else if (f.type === "select") r = window.__ocAgent.select(f.ref, f.values);
                else if (f.type === "check") r = window.__ocAgent.check(f.ref, f.checked);
                if (r && !r.ok) return r;
              }
              return { ok: true };
            },
            drag: (fromRef, toRef) => {
              const a = resolve(fromRef);
              if (!a.ok) return a;
              const b = resolve(toRef);
              if (!b.ok) return b;
              const ra = a.el.getBoundingClientRect();
              const rb = b.el.getBoundingClientRect();
              const ax = ra.left + ra.width / 2, ay = ra.top + ra.height / 2;
              const bx = rb.left + rb.width / 2, by = rb.top + rb.height / 2;
              const dt = new DataTransfer();
              a.el.dispatchEvent(new MouseEvent("mousedown", { bubbles: true, clientX: ax, clientY: ay }));
              a.el.dispatchEvent(new DragEvent("dragstart", { bubbles: true, cancelable: true, clientX: ax, clientY: ay, dataTransfer: dt }));
              b.el.dispatchEvent(new DragEvent("dragenter", { bubbles: true, cancelable: true, clientX: bx, clientY: by, dataTransfer: dt }));
              b.el.dispatchEvent(new DragEvent("dragover", { bubbles: true, cancelable: true, clientX: bx, clientY: by, dataTransfer: dt }));
              b.el.dispatchEvent(new DragEvent("drop", { bubbles: true, cancelable: true, clientX: bx, clientY: by, dataTransfer: dt }));
              a.el.dispatchEvent(new DragEvent("dragend", { bubbles: true, cancelable: true, clientX: bx, clientY: by, dataTransfer: dt }));
              b.el.dispatchEvent(new MouseEvent("mouseup", { bubbles: true, clientX: bx, clientY: by }));
              return { ok: true };
            },
            uploadFiles: (rawRef, isDrop, files) => {
              const res = resolve(rawRef);
              if (!res.ok) return res;
              const el = res.el;
              const dt = new DataTransfer();
              for (const f of files || []) {
                const raw = atob(f.b64);
                const bytes = new Uint8Array(raw.length);
                for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
                dt.items.add(new File([bytes], f.name, { type: f.mime || "application/octet-stream" }));
              }
              if (!isDrop) {
                if (el.tagName !== "INPUT" || el.type !== "file") {
                  return { ok: false, code: "operation_failed", message: "files.upload requires an <input type='file'> element." };
                }
                el.files = dt.files;
                el.dispatchEvent(new Event("input", { bubbles: true }));
                el.dispatchEvent(new Event("change", { bubbles: true }));
              } else {
                const rect = el.getBoundingClientRect();
                const cx = rect.left + rect.width / 2, cy = rect.top + rect.height / 2;
                el.dispatchEvent(new DragEvent("dragenter", { bubbles: true, cancelable: true, clientX: cx, clientY: cy, dataTransfer: dt }));
                el.dispatchEvent(new DragEvent("dragover", { bubbles: true, cancelable: true, clientX: cx, clientY: cy, dataTransfer: dt }));
                el.dispatchEvent(new DragEvent("drop", { bubbles: true, cancelable: true, clientX: cx, clientY: cy, dataTransfer: dt }));
              }
              return { ok: true };
            },
            frames: () => {
              const out = [{ id: "main", url: location.href, name: window.name || "" }];
              const frames = document.querySelectorAll("iframe, frame");
              frames.forEach((f, idx) => {
                let fUrl = f.src || "about:blank";
                let fName = f.name || f.id || "";
                try {
                  if (f.contentWindow && f.contentWindow.location) fUrl = f.contentWindow.location.href || fUrl;
                } catch (_) {}
                out.push({ id: "frame_" + (idx + 1), parentID: "main", url: fUrl, name: fName });
              });
              return out;
            }
          };

          window.addEventListener("error", (ev) => {
            emitConsole("error", ev.message || "Uncaught error", ev.filename, ev.lineno, ev.colno);
          });
          window.addEventListener("unhandledrejection", (ev) => {
            emitConsole("error", "Unhandled promise rejection: " + String(ev.reason || ""), location.href, 0, 0);
          });

          if (typeof window.fetch === "function") {
            const origFetch = window.fetch.bind(window);
            window.fetch = async (input, init) => {
              const reqId = "net_" + (netSeq++);
              const url = typeof input === "string" ? input : (input && input.url) || "";
              const method = ((init && init.method) || (typeof input !== "string" && input && input.method) || "GET").toUpperCase();
              const started = Date.now();
              const reqHeaders = [];
              try {
                const h = (init && init.headers) || (typeof input !== "string" && input && input.headers);
                if (h) new Headers(h).forEach((v, k) => reqHeaders.push({ name: k, value: v }));
              } catch (_) {}
              let reqBody = null;
              try {
                if (init && typeof init.body === "string") reqBody = init.body.slice(0, 20001);
              } catch (_) {}
              emitNet({ id: reqId, url, method, resourceType: "fetch", timestampMs: started, state: "pending", requestHeaders: reqHeaders, requestBody: reqBody });
              try {
                const resp = await origFetch(input, init);
                const durationMs = Math.max(0, Date.now() - started);
                const respHeaders = [];
                try { resp.headers.forEach((v, k) => respHeaders.push({ name: k, value: v })); } catch (_) {}
                let respBody = null;
                try {
                  const ct = (resp.headers.get("content-type") || "").toLowerCase();
                  if (!ct || ct.includes("json") || ct.includes("text") || ct.includes("xml") || ct.includes("javascript")) {
                    respBody = (await resp.clone().text()).slice(0, 20001);
                  }
                } catch (_) {}
                emitNet({
                  id: reqId, url: resp.url || url, method, resourceType: "fetch",
                  timestampMs: started, statusCode: resp.status, durationMs, state: "completed",
                  requestHeaders: reqHeaders, responseHeaders: respHeaders,
                  requestBody: reqBody, responseBody: respBody
                });
                return resp;
              } catch (err) {
                emitNet({
                  id: reqId, url, method, resourceType: "fetch",
                  timestampMs: started, durationMs: Math.max(0, Date.now() - started),
                  state: "failed", failure: String((err && err.message) || err),
                  requestHeaders: reqHeaders, requestBody: reqBody
                });
                throw err;
              }
            };
          }

          if (typeof XMLHttpRequest !== "undefined") {
            const origOpen = XMLHttpRequest.prototype.open;
            const origSend = XMLHttpRequest.prototype.send;
            const origSetHdr = XMLHttpRequest.prototype.setRequestHeader;
            XMLHttpRequest.prototype.open = function(method, url) {
              this.__ocMeta = {
                id: "net_" + (netSeq++),
                method: String(method || "GET").toUpperCase(),
                url: String(url || ""),
                reqHeaders: []
              };
              return origOpen.apply(this, arguments);
            };
            XMLHttpRequest.prototype.setRequestHeader = function(k, v) {
              if (this.__ocMeta) this.__ocMeta.reqHeaders.push({ name: String(k), value: String(v) });
              return origSetHdr.apply(this, arguments);
            };
            XMLHttpRequest.prototype.send = function(body) {
              const meta = this.__ocMeta;
              if (meta) {
                meta.started = Date.now();
                meta.reqBody = typeof body === "string" ? body.slice(0, 20001) : null;
                emitNet({ id: meta.id, url: meta.url, method: meta.method, resourceType: "xhr", timestampMs: meta.started, state: "pending", requestHeaders: meta.reqHeaders, requestBody: meta.reqBody });
                this.addEventListener("loadend", () => {
                  const durationMs = Math.max(0, Date.now() - meta.started);
                  const ok = this.status > 0;
                  const respHeaders = [];
                  try {
                    const rawH = this.getAllResponseHeaders() || "";
                    rawH.trim().split(/\r?\n/).forEach((line) => {
                      const idx = line.indexOf(":");
                      if (idx > 0) respHeaders.push({ name: line.slice(0, idx).trim(), value: line.slice(idx + 1).trim() });
                    });
                  } catch (_) {}
                  let respBody = null;
                  try {
                    if (!this.responseType || this.responseType === "text") respBody = String(this.responseText || "").slice(0, 20001);
                  } catch (_) {}
                  emitNet({
                    id: meta.id, url: this.responseURL || meta.url, method: meta.method, resourceType: "xhr",
                    timestampMs: meta.started, statusCode: ok ? this.status : undefined, durationMs,
                    state: ok ? "completed" : "failed", failure: ok ? undefined : "Network error",
                    requestHeaders: meta.reqHeaders, responseHeaders: respHeaders,
                    requestBody: meta.reqBody, responseBody: respBody
                  });
                });
              }
              return origSend.apply(this, arguments);
            };
          }
        })();
    """.trimIndent()

    fun evalAsyncCall(callId: String, script: String, ref: String?): String {
        val quotedScript = AgentBrowserProtocol.quoteJson(script)
        val quotedRef = ref?.let(AgentBrowserProtocol::quoteJson) ?: "null"
        return "$INSTRUMENTATION_SCRIPT\nwindow.__ocAgent.evalAsync(${AgentBrowserProtocol.quoteJson(callId)}, $quotedScript, $quotedRef);"
    }
}
