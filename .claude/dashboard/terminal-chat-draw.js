// SPDX-License-Identifier: Apache-2.0
// Lazy diagram (Mermaid in sandboxed iframe), code highlighting (highlight.js), and math (KaTeX) renderer
// for the /terminal Chat view. No vendor library loads until a message near the viewport needs it.
(() => {
  'use strict';

  const MERMAID_URL = '/vendor/mermaid/mermaid.min.js';
  const HIGHLIGHT_URL = '/vendor/highlight/highlight.min.js';
  const KATEX_JS_URL = '/vendor/katex/katex.min.js';
  const KATEX_CSS_URL = '/vendor/katex/katex.min.css';
  const MAX_DIAGRAM_CHARS = 50000;
  const MAX_CODE_LINES = 2000;
  const MAX_CODE_BYTES = 200 * 1024;
  const MAX_DIAGRAM_HEIGHT = 480;
  const INLINE_DIAGRAM_PADDING = 8;
  const DIAGRAM_MIN_HEIGHT = 40;
  const KATEX_MAX_EXPAND = 1000;
  const KATEX_MAX_SIZE = 10;
  const SAFE_HLJS_CLASS = /^hljs-[a-z0-9-]+$/i;
  const DIAGRAM_RESULT_KEYS = new Set(['type', 'id', 'ok', 'height']);
  const DIAGRAM_CSP = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; font-src data:; connect-src 'none'; base-uri 'none'; form-action 'none'";

  let mermaidPromise = null;
  let highlightPromise = null;
  let katexPromise = null;
  let diagramSeq = 0;
  let themeObserverBound = false;
  let messageListenerBound = false;
  let streamObserver = null;
  let observedStreams = new WeakSet();
  const activeFrames = new Map(); // id -> { frame, onResult }
  const renderedDiagrams = new Set(); // live diagram wrappers to re-theme

  function byteLength(str) {
    const s = String(str || '');
    if (typeof window.TextEncoder === 'function') {
      return new window.TextEncoder().encode(s).length;
    }
    return s.length;
  }

  function countLines(str) {
    const s = String(str || '');
    if (!s) return 0;
    let n = 1;
    for (let i = 0; i < s.length; i += 1) {
      if (s.charCodeAt(i) === 10) n += 1;
    }
    return n;
  }

  function currentTheme() {
    const root = document.documentElement;
    const explicit = root && root.getAttribute ? root.getAttribute('data-theme') : '';
    if (explicit === 'light' || explicit === 'dark') return explicit;
    if (typeof window.matchMedia === 'function') {
      try {
        if (window.matchMedia('(prefers-color-scheme: light)').matches) return 'light';
      } catch {
        // Ignore matchMedia errors in minimal environments.
      }
    }
    return 'dark';
  }

  function themeVarsFor(theme) {
    if (typeof window.getComputedStyle !== 'function' || !document.documentElement) return null;
    try {
      const cs = window.getComputedStyle(document.documentElement);
      const readVar = (name) => String(cs.getPropertyValue(name) || '').trim();
      const bg = readVar('--chrome-bg');
      const card = readVar('--chrome-2');
      const card3 = readVar('--chrome-3');
      const border = readVar('--chrome-border');
      const text = readVar('--chrome-text');
      const muted = readVar('--chrome-muted');
      const accent = readVar('--accent');
      if (!bg || !text || !accent) return null;
      return {
        darkMode: theme === 'dark',
        background: bg,
        primaryColor: card3 || card || bg,
        primaryTextColor: text,
        primaryBorderColor: border || accent,
        lineColor: muted || text,
        secondaryColor: card || bg,
        secondaryTextColor: text,
        secondaryBorderColor: border || muted,
        tertiaryColor: bg,
        tertiaryTextColor: text,
        tertiaryBorderColor: border || muted,
        textColor: text,
        mainBkg: card || bg,
        nodeBorder: border || accent,
        clusterBkg: card || bg,
        clusterBorder: border || muted,
        titleColor: text,
        edgeLabelBackground: bg,
        actorBkg: card || bg,
        actorBorder: accent,
        actorTextColor: text,
        signalColor: text,
        signalTextColor: text,
        noteBkgColor: card3 || card || bg,
        noteTextColor: text,
        noteBorderColor: border || muted,
      };
    } catch {
      return null;
    }
  }

  function buildDiagramSrcdoc(theme) {
    const scheme = theme === 'light' ? 'light' : 'dark';
    return [
      '<!doctype html>',
      '<html>',
      '<head>',
      '<meta charset="utf-8">',
      `<meta name="color-scheme" content="${scheme}">`,
      `<meta http-equiv="Content-Security-Policy" content="${DIAGRAM_CSP}">`,
      '<style>',
      'html,body{margin:0;padding:0;background:transparent;overflow:hidden}',
      `#out{display:flex;align-items:center;justify-content:center;width:100%;padding:${INLINE_DIAGRAM_PADDING}px;box-sizing:border-box}`,
      '#out svg{display:block;max-width:100%;width:100%;height:auto;margin:0 auto}',
      `body.mode-inline #out svg{max-height:${MAX_DIAGRAM_HEIGHT - INLINE_DIAGRAM_PADDING * 2}px}`,
      'body.mode-large #out{padding:16px;min-height:100vh}',
      'body.mode-large #out svg{max-height:calc(100vh - 32px)}',
      '</style>',
      '</head>',
      '<body>',
      '<div id="out"></div>',
      '<script>',
      '(function(){',
      '"use strict";',
      'var loaded=false;',
      'var renderSeq=0;',
      'function postResult(id,ok,height){',
      'var h=Number.isFinite(height)&&height>0?Math.ceil(height):0;',
      'window.parent.postMessage({type:"diagram-result",id:id,ok:Boolean(ok),height:h},"*");',
      '}',
      'window.addEventListener("message",async function(ev){',
      'if(ev.source!==window.parent)return;',
      'var msg=ev.data;',
      'if(!msg||typeof msg!=="object"||msg.type!=="render")return;',
      'var id=typeof msg.id==="string"?msg.id:"";',
      'var source=typeof msg.source==="string"?msg.source:"";',
      `if(!id||!source||source.length>${MAX_DIAGRAM_CHARS}){postResult(id,false,0);return;}`,
      'document.body.className=msg.mode==="large"?"mode-large":"mode-inline";',
      'var seq=(renderSeq+=1);',
      'try{',
      'if(!loaded&&typeof msg.lib==="string"&&msg.lib){',
      'var s=document.createElement("script");',
      's.textContent=msg.lib;',
      'document.head.appendChild(s);',
      'loaded=true;',
      '}',
      'if(!window.mermaid||typeof window.mermaid.render!=="function"){postResult(id,false,0);return;}',
      'var theme=msg.theme==="dark"?"dark":"default";',
      'var csMeta=document.querySelector("meta[name=\\"color-scheme\\"]");if(csMeta)csMeta.content=msg.theme==="light"?"light":"dark";',
      'var cfg={startOnLoad:false,securityLevel:"strict",suppressErrorRendering:true,theme:theme,flowchart:{useMaxWidth:true},sequence:{useMaxWidth:true}};',
      'if(msg.themeVars&&typeof msg.themeVars==="object"){cfg.theme="base";cfg.themeVariables=msg.themeVars;}',
      'window.mermaid.initialize(cfg);',
      'var rid="m_"+id.replace(/[^a-zA-Z0-9_-]/g,"")+"_"+seq;',
      'var res=await window.mermaid.render(rid,source);',
      'if(seq!==renderSeq)return;',
      'var out=document.getElementById("out");',
      'out.innerHTML=res&&typeof res.svg==="string"?res.svg:"";',
      'var svg=out.querySelector("svg");',
      'if(!svg){postResult(id,false,0);return;}',
      `var maxH=msg.mode==="large"?Math.max(240,window.innerHeight-32):${MAX_DIAGRAM_HEIGHT};`,
      'var rect=out.getBoundingClientRect();',
      `var h=rect&&rect.height?Math.min(maxH,Math.max(${DIAGRAM_MIN_HEIGHT},rect.height)):200;`,
      'postResult(id,true,h);',
      '}catch(e){',
      'var outEl=document.getElementById("out");',
      'if(outEl)outEl.textContent="";',
      'postResult(id,false,0);',
      '}',
      '});',
      '})();',
      '</script>',
      '</body>',
      '</html>',
    ].join('\n');
  }

  function ensureMessageListener() {
    if (messageListenerBound) return;
    messageListenerBound = true;
    window.addEventListener('message', (ev) => {
      const d = ev && ev.data;
      if (!d || typeof d !== 'object' || d.type !== 'diagram-result') return;
      const keys = Object.keys(d);
      if (keys.length !== 4 || keys.some((k) => !DIAGRAM_RESULT_KEYS.has(k))) return;
      if (typeof d.id !== 'string' || typeof d.ok !== 'boolean') return;
      if (d.ok && (typeof d.height !== 'number' || !Number.isFinite(d.height) || d.height < 0)) return;
      const entry = activeFrames.get(d.id);
      if (!entry || !entry.frame || ev.source !== entry.frame.contentWindow) return;
      entry.onResult({ ok: d.ok, height: d.height });
    });
  }

  function ensureThemeObserver() {
    if (themeObserverBound) return;
    themeObserverBound = true;
    const redrawAll = () => {
      for (const wrap of Array.from(renderedDiagrams)) {
        if (!wrap.isConnected) {
          renderedDiagrams.delete(wrap);
          continue;
        }
        if (typeof wrap._redrawDiagram === 'function') wrap._redrawDiagram();
      }
    };
    if (typeof window.MutationObserver === 'function' && document.documentElement) {
      const mo = new window.MutationObserver(redrawAll);
      mo.observe(document.documentElement, { attributes: true, attributeFilter: ['data-theme'] });
    }
    if (typeof window.matchMedia === 'function') {
      try {
        const mq = window.matchMedia('(prefers-color-scheme: light)');
        if (mq && typeof mq.addEventListener === 'function') mq.addEventListener('change', redrawAll);
      } catch {
        // Ignore matchMedia listener errors in minimal environments.
      }
    }
  }

  function loadScriptOnce(url, globalName) {
    if (window[globalName]) return Promise.resolve(window[globalName]);
    return new Promise((resolve, reject) => {
      const existing = document.querySelector(`script[src="${url}"]`);
      if (existing) {
        if (window[globalName]) {
          resolve(window[globalName]);
          return;
        }
        existing.addEventListener('load', () => resolve(window[globalName]), { once: true });
        existing.addEventListener('error', () => reject(new Error(`Could not load ${url}`)), { once: true });
        return;
      }
      const script = document.createElement('script');
      script.src = url;
      script.async = true;
      script.addEventListener('load', () => {
        if (window[globalName]) resolve(window[globalName]);
        else reject(new Error(`${url} did not expose ${globalName}`));
      }, { once: true });
      script.addEventListener('error', () => reject(new Error(`Could not load ${url}`)), { once: true });
      (document.head || document.documentElement).appendChild(script);
    });
  }

  function loadStylesheetOnce(url) {
    if (document.querySelector(`link[rel="stylesheet"][href="${url}"]`)) return;
    const link = document.createElement('link');
    link.rel = 'stylesheet';
    link.href = url;
    (document.head || document.documentElement).appendChild(link);
  }

  function loadMermaidSource() {
    if (mermaidPromise) return mermaidPromise;
    if (typeof window.fetch !== 'function') {
      mermaidPromise = Promise.reject(new Error('fetch unavailable'));
      return mermaidPromise;
    }
    mermaidPromise = window.fetch(MERMAID_URL, { credentials: 'same-origin' }).then((resp) => {
      if (!resp || !resp.ok) throw new Error(`HTTP ${resp ? resp.status : 'error'} loading Mermaid`);
      return resp.text();
    }).catch((err) => {
      mermaidPromise = null;
      throw err;
    });
    return mermaidPromise;
  }

  function loadHighlight() {
    if (window.hljs) return Promise.resolve(window.hljs);
    if (!highlightPromise) {
      highlightPromise = loadScriptOnce(HIGHLIGHT_URL, 'hljs').catch((err) => {
        highlightPromise = null;
        throw err;
      });
    }
    return highlightPromise;
  }

  function loadKatex() {
    loadStylesheetOnce(KATEX_CSS_URL);
    if (window.katex) return Promise.resolve(window.katex);
    if (!katexPromise) {
      katexPromise = loadScriptOnce(KATEX_JS_URL, 'katex').catch((err) => {
        katexPromise = null;
        throw err;
      });
    }
    return katexPromise;
  }

  function appendSafeHighlighted(doc, target, html) {
    if (typeof window.DOMParser !== 'function') return false;
    const parsed = new window.DOMParser().parseFromString(String(html || ''), 'text/html');
    const body = parsed && parsed.body;
    if (!body) return false;
    const frag = doc.createDocumentFragment();
    const walk = (src, dst) => {
      for (const child of src.childNodes) {
        if (child.nodeType === 3) {
          dst.appendChild(doc.createTextNode(child.nodeValue || ''));
        } else if (child.nodeType === 1) {
          if (child.tagName === 'SPAN') {
            const span = doc.createElement('span');
            const safeClasses = [];
            for (const cls of String(child.className || '').split(/\s+/)) {
              if (SAFE_HLJS_CLASS.test(cls)) safeClasses.push(cls);
            }
            if (safeClasses.length) span.className = safeClasses.join(' ');
            walk(child, span);
            dst.appendChild(span);
          } else {
            walk(child, dst);
          }
        }
      }
    };
    walk(body, frag);
    target.textContent = '';
    target.appendChild(frag);
    return true;
  }

  function enhanceCodeBlock(codeEl) {
    if (!codeEl || codeEl.dataset.hlDone === '1' || codeEl.dataset.hlPending === '1') return;
    const wrap = codeEl.closest('.chat-code');
    if (!wrap || wrap.dataset.open === '1') return;
    const lang = String(wrap.dataset.lang || '').trim().toLowerCase();
    if (!lang || lang === 'diff' || lang === 'patch' || lang === 'udiff' || lang === 'math') return;
    const raw = codeEl.textContent || '';
    if (countLines(raw) > MAX_CODE_LINES || byteLength(raw) > MAX_CODE_BYTES) {
      codeEl.dataset.hlDone = 'skip';
      return;
    }
    codeEl.dataset.hlPending = '1';
    loadHighlight().then((hljs) => {
      delete codeEl.dataset.hlPending;
      if (!codeEl.isConnected || !hljs || typeof hljs.getLanguage !== 'function') return;
      if (!hljs.getLanguage(lang)) {
        codeEl.dataset.hlDone = 'unknown';
        return;
      }
      const res = hljs.highlight(raw, { language: lang, ignoreIllegals: true });
      if (res && typeof res.value === 'string' && appendSafeHighlighted(codeEl.ownerDocument || document, codeEl, res.value)) {
        codeEl.classList.add('hljs');
        codeEl.dataset.hlDone = '1';
      }
    }, () => {
      delete codeEl.dataset.hlPending;
    });
  }

  function enhanceMathEl(el) {
    if (!el || el.dataset.mathDone === '1' || el.dataset.mathPending === '1') return;
    if (el.dataset.open === '1') return;
    const tex = el.dataset.tex;
    if (typeof tex !== 'string' || !tex.trim()) return;
    const isDisplay = el.dataset.math === 'display';
    el.dataset.mathPending = '1';
    loadKatex().then((katex) => {
      delete el.dataset.mathPending;
      if (!el.isConnected || !katex || typeof katex.render !== 'function') return;
      try {
        katex.render(tex, el, {
          displayMode: isDisplay,
          trust: false,
          maxExpand: KATEX_MAX_EXPAND,
          maxSize: KATEX_MAX_SIZE,
          throwOnError: true,
        });
        el.classList.remove('chat-math-err');
        el.dataset.mathDone = '1';
      } catch {
        el.textContent = el.dataset.mathRaw || tex;
        el.classList.add('chat-math-err');
        el.dataset.mathDone = 'error';
      }
    }, () => {
      delete el.dataset.mathPending;
    });
  }

  function makeDiagramFrame(doc, id) {
    const frame = doc.createElement('iframe');
    frame.className = 'chat-diagram-frame';
    frame.setAttribute('sandbox', 'allow-scripts');
    frame.setAttribute('referrerpolicy', 'no-referrer');
    frame.setAttribute('title', 'Diagram preview');
    frame.style.background = 'transparent';
    frame.dataset.diagramId = id;
    frame.srcdoc = buildDiagramSrcdoc(currentTheme());
    return frame;
  }

  function postDiagramRender(frame, id, lib, source, mode) {
    if (!frame || !frame.contentWindow) return;
    const theme = currentTheme();
    const themeVars = themeVarsFor(theme);
    frame.contentWindow.postMessage({
      type: 'render',
      id,
      lib,
      source,
      theme,
      themeVars,
      mode,
    }, '*');
  }

  function setDiagramView(wrap, mode) {
    const stage = wrap.querySelector('.chat-diagram-stage');
    const pre = wrap.querySelector('.chat-diagram-src');
    const btn = wrap.querySelector('.chat-source-btn');
    const showSource = mode === 'source';
    wrap.dataset.diagramView = showSource ? 'source' : 'diagram';
    if (stage) {
      stage.classList.remove('is-measuring');
      stage.hidden = showSource;
    }
    if (pre) pre.hidden = !showSource;
    if (btn) {
      btn.setAttribute('aria-pressed', String(showSource));
      btn.textContent = showSource ? 'Diagram' : 'Source';
    }
  }

  function showDiagramError(wrap) {
    const stage = wrap.querySelector('.chat-diagram-stage');
    const pre = wrap.querySelector('.chat-diagram-src');
    const err = wrap.querySelector('.chat-diagram-err');
    const btn = wrap.querySelector('.chat-source-btn');
    wrap.dataset.diagramState = 'error';
    if (stage) {
      stage.classList.remove('is-measuring');
      stage.hidden = true;
    }
    if (pre) pre.hidden = false;
    if (err) {
      err.textContent = 'Could not draw this diagram';
      err.hidden = false;
    }
    if (btn) btn.hidden = true;
    renderedDiagrams.delete(wrap);
  }

  function adjustScrollForSwap(wrap, prevHeight) {
    const stream = wrap.closest('.chat-stream');
    if (!stream || stream.dataset.tailFollow === '1') return;
    if (typeof wrap.getBoundingClientRect !== 'function' || typeof stream.getBoundingClientRect !== 'function') return;
    const sRect = stream.getBoundingClientRect();
    const wRect = wrap.getBoundingClientRect();
    if (wRect.top < sRect.top) {
      const nextHeight = wRect.height;
      const delta = nextHeight - prevHeight;
      if (delta) stream.scrollTop += delta;
    }
  }

  function enhanceDiagram(wrap) {
    if (!wrap || wrap.dataset.diagramDone === '1' || wrap.dataset.diagramPending === '1') return;
    if (wrap.dataset.open === '1') return;
    const srcEl = wrap.querySelector('.chat-diagram-src code');
    const source = srcEl ? (srcEl.textContent || '') : '';
    if (!source.trim() || source.length > MAX_DIAGRAM_CHARS) {
      wrap.dataset.diagramDone = 'skip';
      return;
    }
    ensureMessageListener();
    ensureThemeObserver();
    wrap.dataset.diagramPending = '1';
    loadMermaidSource().then((lib) => {
      if (!wrap.isConnected) {
        delete wrap.dataset.diagramPending;
        return;
      }
      const doc = wrap.ownerDocument || document;
      const id = `d-${(diagramSeq += 1)}`;
      const stage = wrap.querySelector('.chat-diagram-stage');
      if (!stage) {
        delete wrap.dataset.diagramPending;
        return;
      }
      const frame = makeDiagramFrame(doc, id);
      let frameLoaded = false;
      let prevHeight = typeof wrap.getBoundingClientRect === 'function' ? wrap.getBoundingClientRect().height : 0;

      const sendRender = () => {
        if (!frameLoaded || !frame.isConnected) return;
        postDiagramRender(frame, id, lib, source, 'inline');
      };

      activeFrames.set(id, {
        frame,
        onResult: (res) => {
          delete wrap.dataset.diagramPending;
          wrap.dataset.diagramDone = '1';
          if (!res.ok) {
            activeFrames.delete(id);
            showDiagramError(wrap);
            return;
          }
          const h = Math.min(MAX_DIAGRAM_HEIGHT, Math.max(DIAGRAM_MIN_HEIGHT, Math.ceil(res.height || 160)));
          frame.style.height = `${h}px`;
          const err = wrap.querySelector('.chat-diagram-err');
          if (err) err.hidden = true;
          const btn = wrap.querySelector('.chat-source-btn');
          if (btn) btn.hidden = false;
          wrap.dataset.diagramState = 'drawn';
          renderedDiagrams.add(wrap);
          const wantedSource = wrap.dataset.diagramView === 'source';
          if (!wantedSource) setDiagramView(wrap, 'diagram');
          adjustScrollForSwap(wrap, prevHeight);
          prevHeight = typeof wrap.getBoundingClientRect === 'function' ? wrap.getBoundingClientRect().height : prevHeight;
          const stream = wrap.closest('.chat-stream');
          if (stream && typeof stream._chatOnDiagramLoad === 'function') {
            stream._chatOnDiagramLoad();
          }
        },
      });

      frame.addEventListener('load', () => {
        frameLoaded = true;
        sendRender();
      }, { once: true });

      wrap._redrawDiagram = () => {
        if (!frame.isConnected) return;
        sendRender();
      };

      stage.querySelectorAll('iframe.chat-diagram-frame').forEach((old) => {
        const oldId = old.dataset.diagramId;
        if (oldId) activeFrames.delete(oldId);
        old.remove();
      });
      // Render offscreen instead of display:none so Mermaid can measure SVG layout at real message width.
      if (stage.hidden && wrap.dataset.diagramView !== 'diagram') {
        stage.classList.add('is-measuring');
        stage.hidden = false;
      }
      stage.insertBefore(frame, stage.firstChild);
      // In case a mock/browser already marked the frame ready without firing load synchronously.
      window.setTimeout(() => {
        if (frame.isConnected && !frameLoaded && frame.contentDocument && frame.contentDocument.readyState === 'complete') {
          frameLoaded = true;
          sendRender();
        }
      }, 0);
    }, () => {
      delete wrap.dataset.diagramPending;
      wrap.dataset.diagramDone = 'error';
      if (wrap.isConnected) showDiagramError(wrap);
    });
  }

  function enhanceContainer(root) {
    if (!root || typeof root.querySelectorAll !== 'function') return;
    if (root.matches && root.matches('.chat-diagram')) enhanceDiagram(root);
    for (const d of root.querySelectorAll('.chat-diagram')) enhanceDiagram(d);
    for (const c of root.querySelectorAll('.chat-code .chat-code-pre code')) enhanceCodeBlock(c);
    for (const m of root.querySelectorAll('.chat-math[data-tex]')) enhanceMathEl(m);
  }

  function ensureStreamObserver() {
    if (streamObserver || typeof window.IntersectionObserver !== 'function') return streamObserver;
    streamObserver = new window.IntersectionObserver((entries) => {
      for (const ent of entries) {
        if (!ent.isIntersecting && ent.intersectionRatio <= 0) continue;
        const target = ent.target;
        streamObserver.unobserve(target);
        enhanceContainer(target);
      }
    }, { rootMargin: '200px 0px' });
    return streamObserver;
  }

  function hasEnhanceable(node) {
    if (!node || typeof node.querySelector !== 'function') return false;
    return Boolean(
      node.querySelector('.chat-diagram:not([data-open="1"]):not([data-diagram-done]):not([data-diagram-pending])')
      || node.querySelector('.chat-code[data-lang]:not([data-open="1"]) .chat-code-pre code:not([data-hl-done]):not([data-hl-pending])')
      || node.querySelector('.chat-math[data-tex]:not([data-open="1"]):not([data-math-done]):not([data-math-pending])'),
    );
  }

  function makeEl(doc, tag, cls, text) {
    const el = doc.createElement(tag);
    if (cls) el.className = cls;
    if (text !== undefined && text !== null) el.textContent = String(text);
    return el;
  }

  function buildMathEl(doc, tex, displayMode, raw, closed = true) {
    const tag = displayMode ? 'div' : 'span';
    const cls = displayMode ? 'chat-math chat-math-display' : 'chat-math chat-math-inline';
    const text = raw !== undefined ? raw : (displayMode ? `$$${tex}$$` : `\\(${tex}\\)`);
    const el = makeEl(doc, tag, cls, text);
    el.dataset.math = displayMode ? 'display' : 'inline';
    el.dataset.mathRaw = text;
    if (!closed || !String(tex || '').trim()) {
      el.dataset.open = '1';
    } else {
      el.dataset.tex = tex;
    }
    return el;
  }

  function matchMathBlock(lines, i) {
    const line = lines[i];
    if (!line) return null;
    const isDollar = /^ {0,3}\$\$(.*)$/.exec(line);
    const isBracket = !isDollar ? /^ {0,3}\\\[(.*)$/.exec(line) : null;
    const m = isDollar || isBracket;
    if (!m) return null;
    const closeToken = isDollar ? '$$' : '\\]';
    const rest = m[1];
    const sameIdx = rest.indexOf(closeToken);
    if (sameIdx !== -1) {
      const after = rest.slice(sameIdx + closeToken.length);
      if (after.trim()) return null;
      const inner = rest.slice(0, sameIdx);
      if (!inner.trim()) return null;
      return { tex: inner.trim(), raw: line, next: i + 1, closed: true };
    }
    const innerLines = [];
    if (rest.trim()) innerLines.push(rest);
    for (let j = i + 1; j < lines.length; j += 1) {
      const cIdx = lines[j].indexOf(closeToken);
      if (cIdx !== -1 && !lines[j].slice(cIdx + closeToken.length).trim()) {
        const before = lines[j].slice(0, cIdx);
        if (before.trim()) innerLines.push(before);
        const tex = innerLines.join('\n').trim();
        if (!tex) return null;
        return { tex, raw: lines.slice(i, j + 1).join('\n'), next: j + 1, closed: true };
      }
      innerLines.push(lines[j]);
    }
    return null;
  }

  function buildDiagramBody(doc, wrap, body, low, closed, onOpenLightbox) {
    const eligible = Boolean(closed && body.trim() && body.length <= MAX_DIAGRAM_CHARS);
    if (!closed) wrap.dataset.open = '1';
    let srcBtn = null;
    if (eligible) {
      srcBtn = makeEl(doc, 'button', 'tbtn chat-source-btn', 'Source');
      srcBtn.type = 'button';
      srcBtn.hidden = true;
      srcBtn.setAttribute('aria-pressed', 'false');
      srcBtn.addEventListener('click', () => {
        const nextMode = wrap.dataset.diagramView === 'source' ? 'diagram' : 'source';
        setDiagramView(wrap, nextMode);
      });
    }
    const stage = makeEl(doc, 'div', 'chat-diagram-stage');
    stage.hidden = true;
    const openBtn = makeEl(doc, 'button', 'chat-diagram-open');
    openBtn.type = 'button';
    openBtn.setAttribute('aria-label', `Enlarge ${low} diagram`);
    openBtn.addEventListener('click', () => {
      if (typeof onOpenLightbox === 'function') {
        onOpenLightbox({ kind: 'diagram', source: body, alt: `${low} diagram`, opener: openBtn });
      }
    });
    stage.append(openBtn);
    const err = makeEl(doc, 'p', 'chat-diagram-err');
    err.hidden = true;
    const pre = makeEl(doc, 'pre', 'chat-diagram-src');
    pre.append(makeEl(doc, 'code', `language-${low}`, body));
    return { srcBtn, stage, err, pre };
  }

  function textHash(s) {
    let h = 2166136261;
    const str = String(s || '');
    for (let i = 0; i < str.length; i += 1) {
      h ^= str.charCodeAt(i);
      h = Math.imul(h, 16777619);
    }
    return (h >>> 0).toString(36);
  }

  function eventSigPart(ev) {
    if (!ev || typeof ev !== 'object') return '';
    const imgs = Array.isArray(ev.images) ? ev.images.map((im) => `${im && im.ref ? im.ref : ''}:${im && im.path ? im.path : ''}:${im && im.tooLarge ? 1 : 0}`).join(',') : '';
    const atts = Array.isArray(ev.attachments) ? ev.attachments.map((a) => (typeof a === 'string' ? a : `${a && a.path ? a.path : ''}:${a && a.size ? a.size : ''}`)).join(',') : '';
    const files = Array.isArray(ev.files) ? ev.files.map((f) => `${f && f.path ? f.path : ''}:${f && f.size ? f.size : ''}`).join(',') : '';
    const inp = ev.input !== undefined && ev.input !== null ? textHash(typeof ev.input === 'string' ? ev.input : JSON.stringify(ev.input)) : '';
    return [
      ev.kind || '',
      ev.id || '',
      Number.isFinite(ev.rev) ? ev.rev : '',
      ev.status || '',
      ev.isError ? 1 : 0,
      Number.isInteger(ev.exitCode) ? ev.exitCode : '',
      ev.tool || '',
      ev.label || '',
      ev.metaType || '',
      ev.ts || '',
      Number.isFinite(ev.durationSec) ? ev.durationSec : '',
      String(ev.text || '').length,
      textHash(ev.text),
      String(ev.detail || '').length,
      textHash(ev.detail),
      String(ev.output || '').length,
      textHash(ev.output),
      inp,
      imgs,
      atts,
      files,
    ].join('|');
  }

  function reconcileStream(stream, nextFrag) {
    const incoming = Array.from(nextFrag.children);
    const existingByKey = new Map();
    for (const child of Array.from(stream.children)) {
      const k = child.dataset && child.dataset.groupKey;
      if (k) existingByKey.set(k, child);
    }
    const desired = [];
    for (const el of incoming) {
      const k = el.dataset && el.dataset.groupKey;
      const sig = el.dataset && el.dataset.groupSig;
      const prev = k ? existingByKey.get(k) : null;
      if (prev && prev.dataset && prev.dataset.groupSig === sig) {
        desired.push(prev);
        existingByKey.delete(k);
      } else {
        desired.push(el);
      }
    }
    let cursor = stream.firstChild;
    for (const node of desired) {
      if (node === cursor) {
        cursor = cursor.nextSibling;
      } else {
        stream.insertBefore(node, cursor);
      }
    }
    while (cursor) {
      const next = cursor.nextSibling;
      stream.removeChild(cursor);
      cursor = next;
    }
  }

  function observe(stream, entry) {
    if (!stream) return;
    if (entry && entry.chat) {
      stream.dataset.tailFollow = entry.chat.tailFollow ? '1' : '0';
    }
    const io = ensureStreamObserver();
    if (!io) {
      for (const child of stream.children) {
        if (hasEnhanceable(child)) enhanceContainer(child);
      }
      return;
    }
    if (!observedStreams.has(stream)) observedStreams.add(stream);
    for (const child of stream.children) {
      if (hasEnhanceable(child)) io.observe(child);
    }
  }

  function mountLightboxDiagram(container, source) {
    if (!container || !source || source.length > MAX_DIAGRAM_CHARS) return () => {};
    ensureMessageListener();
    ensureThemeObserver();
    const doc = container.ownerDocument || document;
    const id = `lb-${(diagramSeq += 1)}`;
    const frame = makeDiagramFrame(doc, id);
    frame.className = 'chat-lightbox-diagram';
    container.textContent = '';
    container.hidden = false;
    container.appendChild(frame);
    let active = true;
    let frameLoaded = false;
    let libText = null;
    const send = () => {
      if (!active || !frameLoaded || !libText || !frame.isConnected) return;
      postDiagramRender(frame, id, libText, source, 'large');
    };
    activeFrames.set(id, {
      frame,
      onResult: (res) => {
        if (!active) return;
        if (!res.ok) {
          container.textContent = '';
          const msg = doc.createElement('div');
          msg.className = 'chat-diagram-err';
          msg.textContent = 'Could not draw this diagram';
          container.appendChild(msg);
          return;
        }
        const h = Math.max(240, Math.ceil(res.height || 360));
        frame.style.height = `${h}px`;
      },
    });
    const redrawWrap = {
      isConnected: true,
      _redrawDiagram: send,
    };
    renderedDiagrams.add(redrawWrap);
    frame.addEventListener('load', () => {
      frameLoaded = true;
      send();
    }, { once: true });
    loadMermaidSource().then((lib) => {
      libText = lib;
      send();
    }, () => {
      if (!active) return;
      container.textContent = '';
      const msg = doc.createElement('div');
      msg.className = 'chat-diagram-err';
      msg.textContent = 'Could not draw this diagram';
      container.appendChild(msg);
    });
    return () => {
      active = false;
      redrawWrap.isConnected = false;
      renderedDiagrams.delete(redrawWrap);
      activeFrames.delete(id);
      container.textContent = '';
      container.hidden = true;
    };
  }

  function buildFenceEl(doc, lang, body, closed, opts, helpers) {
    const { h, copyCodeText, buildDiffEl, parseDiffLines, diagramLangs, diffLangs } = helpers;
    const low = String(lang || '').trim().toLowerCase();
    const isDiagram = diagramLangs.has(low);
    const isMath = low === 'math';
    const wrap = h(doc, isDiagram ? 'figure' : 'div', isDiagram ? 'chat-diagram' : (isMath ? 'chat-code chat-math-block' : 'chat-code'));
    if (isDiagram) wrap.dataset.diagram = low;
    else if (low) wrap.dataset.lang = low;
    if (!closed) wrap.dataset.open = '1';
    const head = h(doc, 'div', 'chat-code-head');
    head.append(h(doc, 'span', 'chat-code-lang', low || 'text'));
    const acts = h(doc, 'span', 'chat-code-acts');
    const copyBtn = h(doc, 'button', 'tbtn chat-copy-btn', 'Copy code');
    copyBtn.type = 'button';
    copyBtn.addEventListener('click', () => copyCodeText(copyBtn, body));
    if (isDiagram) {
      const { srcBtn, stage, err, pre } = buildDiagramBody(doc, wrap, body, low, closed, opts && opts.onOpenLightbox);
      if (srcBtn) acts.append(srcBtn);
      acts.append(copyBtn);
      head.append(acts);
      wrap.append(head, stage, err, pre);
      return wrap;
    }
    acts.append(copyBtn);
    head.append(acts);
    wrap.append(head);
    if (diffLangs.has(low)) {
      wrap.append(buildDiffEl(doc, parseDiffLines(body)));
    } else if (isMath && closed) {
      wrap.append(buildMathEl(doc, body, true, body, true));
    } else {
      const pre = h(doc, 'pre', 'chat-code-pre');
      pre.append(h(doc, 'code', low ? `language-${low}` : null, body));
      wrap.append(pre);
    }
    return wrap;
  }

  window.DASH_TERM_CHAT_DRAW = Object.freeze({
    MAX_DIAGRAM_CHARS,
    MAX_CODE_LINES,
    MAX_CODE_BYTES,
    MAX_DIAGRAM_HEIGHT,
    DIAGRAM_CSP,
    observe,
    enhanceContainer,
    setDiagramView,
    mountLightboxDiagram,
    buildDiagramSrcdoc,
    buildMathEl,
    matchMathBlock,
    buildDiagramBody,
    buildFenceEl,
    eventSigPart,
    textHash,
    reconcileStream,
  });
})();
