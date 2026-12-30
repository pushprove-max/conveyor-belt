// SPDX-License-Identifier: Apache-2.0
// Pure-DOM Markdown, diff, tool-run, thinking-fold, and inline-image renderer for the /terminal Chat view.
// Uses createElement/textContent/append exclusively (zero innerHTML) and reuses CT_TERM.terminalFileUrl,
// CT_TERM.safeLinkUrl, CT_TERM.hasControlChar, CT_TERM_LINKS.filePaths, and DASH_TERM_PASTE.writeClipboardText.
(() => {
  'use strict';

  // Mirrors CODE and unpad in .claude/dashboard/parts/app-text.js:162-163 (app-text.js cannot load without DASH_APP).
  const CODE_SPAN = /(?<!`)(`+)(?!`)([\s\S]*?[^`])\1(?!`)/g;
  const unpad = (c) => (/^ [\s\S]* $/.test(c) && /\S/.test(c) ? c.slice(1, -1) : c);

  const MAX_MD_CHARS = 200000;
  const FENCE = /^ {0,3}(`{3,}(?=[^`]*$)|~{3,})/;
  const HEAD = /^ {0,3}(#{1,6})[ \t]+(.*?)(?:[ \t]+#+)?[ \t]*$/;
  const RULE = /^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$/;
  const QUOTE = /^ {0,3}>[ \t]?(.*)$/;
  const ITEM = /^( *)([-*+]|\d{1,9}[.)])[ \t]+(.*)$/;
  const TASK = /^\[([ xX])\](?:[ \t]+|$)/;
  const SEP = /^ *\|? *:?-+:? *(?:\| *:?-+:? *)*\|? *$/;
  const IMAGE_EXT_RE = /\.(?:png|jpe?g|gif|webp|svg)$/i;
  const DIAGRAM_LANGS = new Set(['mermaid', 'termaid']);
  const DIFF_LANGS = new Set(['diff', 'patch', 'udiff']);
  const IMAGE_REF_RE = /\[Image:\s*source:\s*([^\]]+?)\]/gi;
  const IMAGE_MARK_RE = /\[Image\s*#\d+\]/gi;
  const RUN = window.DASH_TERM_CHAT_RUN;
  const INLINE_TOKEN_RE = new RegExp(
    `${CODE_SPAN.source}`
    + '|!\\[([^\\]\\n]*)\\]\\(([^)\\s]+)\\)'
    + '|\\[([^\\]\\n]+)\\]\\(([^)\\s]+)\\)'
    + '|\\*\\*(\\S(?:[\\s\\S]*?\\S)?)\\*\\*'
    + '|(?<![\\w/\\\\.])__(\\S(?:(?:(?!__)[\\s\\S])*?\\S)?)__(?![\\w/\\\\]|\\.\\w)'
    + '|\\*(\\S(?:[^*]*?\\S)?)\\*'
    + '|(?<![\\w/\\\\.])_([^\\s_](?:[^_]*?[^\\s_])?)_(?![\\w/\\\\]|\\.\\w)'
    + '|(?<!~)~~(?!~)(\\S(?:(?:(?!~~)[\\s\\S])*?\\S)?)(?<!~)~~(?!~)'
    + '|(https?:\\/\\/[^\\s<>"\'`]+)',
    'g',
  );

  function h(doc, tag, cls, text) {
    const el = doc.createElement(tag);
    if (cls) el.className = cls;
    if (text !== undefined && text !== null) el.textContent = String(text);
    return el;
  }

  const QUOTED_ABS_PATH_RE = /'((?:\/(?:[^']|'\\'')+))'/g;
  const BARE_ABS_IMG_RE = /(?:^|[\s(])(\/[^\s"'<>()]+?\.(?:png|jpe?g|gif|webp|svg))(?=$|[\s),.;:!?])/gi;

  function safeHttpUrl(raw) {
    return window.CT_TERM.safeLinkUrl(raw, {});
  }

  function fileHref(sessionId, filePath, line) {
    if (!sessionId || typeof filePath !== 'string' || !filePath.trim() || window.CT_TERM.hasControlChar(filePath)) return null;
    return window.CT_TERM.terminalFileUrl(sessionId, filePath, line);
  }

  function fileImageHref(sessionId, rawPath) {
    if (!sessionId || typeof rawPath !== 'string') return null;
    const cleaned = rawPath.trim();
    if (!cleaned || window.CT_TERM.hasControlChar(cleaned)) return null;
    if (/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(cleaned)) return null;
    if (!IMAGE_EXT_RE.test(cleaned)) return null;
    return fileHref(sessionId, cleaned, null);
  }

  function isImagePath(raw) {
    if (typeof raw !== 'string') return false;
    const trimmed = raw.trim();
    return Boolean(trimmed && !window.CT_TERM.hasControlChar(trimmed) && !/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(trimmed) && IMAGE_EXT_RE.test(trimmed));
  }

  function baseName(p) {
    const parts = String(p || '').split('/');
    return parts[parts.length - 1] || String(p || '');
  }

  function unescapeSingleQuoted(inner) {
    return inner.replaceAll("'\\''", "'");
  }

  function extractUploadedImages(ev) {
    const found = [];
    const seen = new Set();
    const push = (rawPath, alt) => {
      if (!isImagePath(rawPath) || seen.has(rawPath)) return;
      seen.add(rawPath);
      found.push({ path: rawPath, alt: alt || baseName(rawPath) });
    };
    const arrays = [ev && ev.attachments, ev && ev.images];
    for (const arr of arrays) {
      if (!Array.isArray(arr)) continue;
      for (const item of arr) {
        if (typeof item === 'string') push(item, '');
        else if (item && typeof item === 'object' && typeof item.path === 'string') {
          push(item.path, typeof item.name === 'string' ? item.name : '');
        }
      }
    }
    const text = typeof (ev && ev.text) === 'string' ? ev.text : '';
    for (const m of text.matchAll(IMAGE_REF_RE)) {
      push(m[1].trim(), '');
    }
    for (const m of text.matchAll(QUOTED_ABS_PATH_RE)) {
      const p = unescapeSingleQuoted(m[1]);
      if (isImagePath(p)) push(p, '');
    }
    for (const m of text.matchAll(BARE_ABS_IMG_RE)) {
      push(m[1], '');
    }
    return found;
  }

  function copyCodeText(btn, text) {
    const setCopied = () => {
      btn.textContent = 'Copied';
      btn.disabled = true;
      window.setTimeout(() => {
        btn.textContent = 'Copy code';
        btn.disabled = false;
      }, 1500);
    };
    window.DASH_TERM_PASTE.writeClipboardText(text).then(
      (ok) => {
        if (ok) setCopied();
        else btn.textContent = 'Copy failed';
      },
      () => { btn.textContent = 'Copy failed'; },
    );
  }

  const {
    parseDiffLines,
    buildDiffEl,
    extractTextDiff,
    computeToolSummary,
    renderToolGroup,
    renderThinking,
    renderMeta,
    attachImageRefs,
  } = RUN;

  function buildImageCard(doc, opts) {
    const { sessionId, path, alt, className, onOpenLightbox } = opts;
    const isThumb = className === 'chat-thumb';
    const src = fileImageHref(sessionId, path);
    const label = alt || baseName(path);
    if (!src) {
      return isThumb
        ? h(doc, 'span', 'chat-img-err', 'Picture not available')
        : h(doc, 'span', null, `${label} (${path})`);
    }
    const btn = h(doc, 'button', className || 'chat-img-card');
    btn.type = 'button';
    btn.dataset.imagePath = path;
    btn.dataset.imageSrc = src;
    btn.setAttribute('aria-label', `Zoom image ${label}`);

    const img = h(doc, 'img', isThumb ? 'chat-thumb-img' : 'chat-img-preview');
    img.src = src;
    img.alt = label;
    img.loading = 'lazy';

    const errNote = h(doc, 'span', 'chat-img-err');
    errNote.hidden = true;
    img.addEventListener('error', () => {
      img.hidden = true;
      btn.classList.add('is-broken');
      if (isThumb) btn.disabled = true;
      errNote.textContent = isThumb ? 'Picture not available' : `Could not load image: ${label}`;
      errNote.hidden = false;
    });

    btn.append(img, errNote);
    if (!isThumb) {
      const cap = h(doc, 'span', 'chat-img-cap');
      cap.append(
        h(doc, 'strong', null, label),
        h(doc, 'span', 'chat-img-hint', 'Click to zoom ↗'),
      );
      btn.append(cap);
    }
    btn.addEventListener('click', () => {
      if (btn.classList.contains('is-broken')) return;
      if (typeof onOpenLightbox === 'function') onOpenLightbox({ src, alt: label, path, opener: btn });
    });
    return btn;
  }

  function makeSafeLink(doc, href, label, isFile) {
    const a = h(doc, 'a', isFile ? 'chat-file-link' : 'chat-link');
    a.href = href;
    a.target = '_blank';
    a.rel = 'noopener noreferrer';
    if (isFile) a.dataset.fileLink = '1';
    if (typeof label === 'string') a.textContent = label;
    else a.append(label);
    return a;
  }

  function appendPlainWithFileLinks(doc, node, text, opts) {
    const fpFn = window.CT_TERM_LINKS && window.CT_TERM_LINKS.filePaths;
    if (opts.insideLink || !opts.sessionId || typeof fpFn !== 'function') {
      node.append(text);
      return;
    }
    let last = 0;
    for (const tok of text.matchAll(/\S+/g)) {
      const token = tok[0];
      const matches = Array.from(fpFn(token));
      if (!matches.length) continue;
      for (const m of matches) {
        const start = tok.index + m.index;
        const end = start + m.text.length;
        if (start > last) node.append(text.slice(last, start));
        const href = fileHref(opts.sessionId, m.filePath, m.line);
        if (href && !isImagePath(m.filePath)) {
          node.append(makeSafeLink(doc, href, m.text, true));
        } else if (href && isImagePath(m.filePath) && opts.inlineImages !== false) {
          node.append(buildImageCard(doc, {
            sessionId: opts.sessionId,
            path: m.filePath,
            alt: baseName(m.filePath),
            className: 'chat-img-card',
            onOpenLightbox: opts.onOpenLightbox,
          }));
        } else {
          node.append(m.text);
        }
        last = end;
      }
    }
    if (last < text.length) node.append(text.slice(last));
  }

  function singleFileMatch(text) {
    const fpFn = window.CT_TERM_LINKS && window.CT_TERM_LINKS.filePaths;
    if (typeof fpFn !== 'function') return null;
    const trimmed = text.trim();
    if (!trimmed || /\s/.test(trimmed)) return null;
    const matches = Array.from(fpFn(trimmed));
    if (matches.length !== 1 || matches[0].text !== trimmed) return null;
    return matches[0];
  }

  function trimTrailingUrlPunct(raw) {
    const m = /^(.*?)([.,;:!?)]+)$/.exec(raw);
    if (!m) return [raw, ''];
    const base = m[1];
    const tail = m[2];
    if (tail.includes(')') && base.includes('(')) return [raw, ''];
    return [base, tail];
  }

  function appendInline(doc, node, text, opts) {
    const s = String(text || '');
    let at = 0;
    INLINE_TOKEN_RE.lastIndex = 0;
    for (const m of s.matchAll(INLINE_TOKEN_RE)) {
      if (m.index > at) appendPlainWithFileLinks(doc, node, s.slice(at, m.index), opts);
      if (m[2] !== undefined) {
        const codeText = unpad(m[2]);
        const fm = !opts.insideLink && opts.sessionId ? singleFileMatch(codeText) : null;
        if (fm) {
          const href = fileHref(opts.sessionId, fm.filePath, fm.line);
          if (href && isImagePath(fm.filePath) && opts.inlineImages !== false) {
            node.append(buildImageCard(doc, {
              sessionId: opts.sessionId,
              path: fm.filePath,
              alt: baseName(fm.filePath),
              className: 'chat-img-card',
              onOpenLightbox: opts.onOpenLightbox,
            }));
          } else if (href) {
            node.append(makeSafeLink(doc, href, h(doc, 'code', 'chat-inline-code', codeText), true));
          } else {
            node.append(h(doc, 'code', 'chat-inline-code', codeText));
          }
        } else {
          node.append(h(doc, 'code', 'chat-inline-code', codeText));
        }
      } else if (m[3] !== undefined && m[4] !== undefined) {
        const alt = m[3];
        const target = m[4];
        if (opts.insideLink) {
          node.append(alt || baseName(target));
        } else {
          const imgHref = fileImageHref(opts.sessionId, target);
          if (imgHref) {
            node.append(buildImageCard(doc, {
              sessionId: opts.sessionId,
              path: target,
              alt: alt || baseName(target),
              className: 'chat-img-card',
              onOpenLightbox: opts.onOpenLightbox,
            }));
          } else {
            const safeRemote = safeHttpUrl(target);
            if (safeRemote) node.append(makeSafeLink(doc, safeRemote, alt || target, false));
            else node.append(m[0]);
          }
        }
      } else if (m[5] !== undefined && m[6] !== undefined) {
        const label = m[5];
        const target = m[6];
        if (opts.insideLink) {
          appendInline(doc, node, label, opts);
        } else {
          const innerOpts = Object.assign({}, opts, { insideLink: true });
          const safeUrl = safeHttpUrl(target);
          if (safeUrl) {
            const a = makeSafeLink(doc, safeUrl, h(doc, 'span'), false);
            appendInline(doc, a.firstChild, label, innerOpts);
            node.append(a);
          } else {
            const fm = opts.sessionId ? singleFileMatch(target) : null;
            const href = fm ? fileHref(opts.sessionId, fm.filePath, fm.line) : null;
            if (href) {
              const a = makeSafeLink(doc, href, h(doc, 'span'), true);
              appendInline(doc, a.firstChild, label, innerOpts);
              node.append(a);
            } else {
              appendInline(doc, node, label, opts);
              node.append(` (${target})`);
            }
          }
        }
      } else if (m[7] !== undefined || m[8] !== undefined) {
        const el = h(doc, 'strong');
        appendInline(doc, el, m[7] ?? m[8], opts);
        node.append(el);
      } else if (m[9] !== undefined || m[10] !== undefined) {
        const el = h(doc, 'em');
        appendInline(doc, el, m[9] ?? m[10], opts);
        node.append(el);
      } else if (m[11] !== undefined) {
        const el = h(doc, 'del');
        appendInline(doc, el, m[11], opts);
        node.append(el);
      } else if (m[12] !== undefined) {
        const [cleanUrl, punct] = trimTrailingUrlPunct(m[12]);
        const safeUrl = !opts.insideLink ? safeHttpUrl(cleanUrl) : null;
        if (safeUrl) node.append(makeSafeLink(doc, safeUrl, cleanUrl, false));
        else node.append(cleanUrl);
        if (punct) node.append(punct);
      }
      at = m.index + m[0].length;
    }
    if (at < s.length) appendPlainWithFileLinks(doc, node, s.slice(at), opts);
    return node;
  }

  function cells(line) {
    return line.trim().replace(/^\|/, '').replace(/(?<!\\)\|$/, '').split(/(?<!\\)\|/).map((c) => c.trim().replace(/\\\|/g, '|'));
  }

  function isTable(lines, i) {
    return lines[i].includes('|') && i + 1 < lines.length && SEP.test(lines[i + 1])
      && lines[i + 1].includes('|') && cells(lines[i + 1]).length === cells(lines[i]).length;
  }

  function opensBlock(lines, i) {
    const l = lines[i];
    return FENCE.test(l) || HEAD.test(l) || RULE.test(l) || QUOTE.test(l) || ITEM.test(l);
  }

  function fenceEnd(lines, i) {
    const mark = FENCE.exec(lines[i])[1];
    const close = new RegExp(`^ {0,3}${mark[0] === '`' ? '`' : '~'}{${mark.length},}[ \\t]*$`);
    let j = i + 1;
    while (j < lines.length && !close.test(lines[j])) j += 1;
    return [j, j < lines.length];
  }

  function buildFenceEl(doc, lang, body) {
    const low = String(lang || '').trim().toLowerCase();
    const isDiagram = DIAGRAM_LANGS.has(low);
    const wrap = h(doc, isDiagram ? 'figure' : 'div', isDiagram ? 'chat-diagram' : 'chat-code');
    if (isDiagram) {
      wrap.dataset.diagram = low;
      wrap.dataset.isolated = 'true';
    } else if (low) {
      wrap.dataset.lang = low;
    }
    const head = h(doc, 'div', 'chat-code-head');
    const meta = h(doc, 'span', 'chat-code-lang', low || 'text');
    if (isDiagram) {
      const badge = h(doc, 'span', 'chat-diagram-badge', 'Isolated');
      const left = h(doc, 'span', 'chat-code-left');
      left.append(meta, badge);
      head.append(left);
    } else {
      head.append(meta);
    }
    const copyBtn = h(doc, 'button', 'tbtn chat-copy-btn', 'Copy code');
    copyBtn.type = 'button';
    copyBtn.addEventListener('click', () => copyCodeText(copyBtn, body));
    head.append(copyBtn);
    wrap.append(head);

    if (DIFF_LANGS.has(low)) {
      wrap.append(buildDiffEl(doc, parseDiffLines(body)));
    } else {
      const pre = h(doc, 'pre', isDiagram ? 'chat-diagram-src' : 'chat-code-pre');
      pre.append(h(doc, 'code', low ? `language-${low}` : null, body));
      wrap.append(pre);
    }
    return wrap;
  }

  function buildTableEl(doc, lines, i, opts) {
    const head = cells(lines[i]);
    const wrap = h(doc, 'div', 'chat-table-wrap');
    const table = h(doc, 'table', 'chat-table');
    const thead = h(doc, 'thead');
    const tbody = h(doc, 'tbody');
    const hr = h(doc, 'tr');
    for (const c of head) hr.append(appendInline(doc, h(doc, 'th'), c, opts));
    thead.append(hr);
    let j = i + 2;
    while (j < lines.length && lines[j].trim() && lines[j].includes('|') && !opensBlock(lines, j)) {
      const row = cells(lines[j]);
      const tr = h(doc, 'tr');
      for (let k = 0; k < head.length; k += 1) {
        tr.append(appendInline(doc, h(doc, 'td'), row[k] ?? '', opts));
      }
      tbody.append(tr);
      j += 1;
    }
    table.append(thead, tbody);
    wrap.append(table);
    return [wrap, j];
  }

  function buildListEl(doc, lines, i, opts) {
    const first = ITEM.exec(lines[i]);
    const ordered = /^\d/.test(first[2]);
    const baseIndent = first[1].length;
    const list = h(doc, ordered ? 'ol' : 'ul', 'chat-list');
    let j = i;
    while (j < lines.length) {
      const m = ITEM.exec(lines[j]);
      if (!m || m[1].length !== baseIndent || (/^\d/.test(m[2]) !== ordered)) break;
      const li = h(doc, 'li');
      const task = TASK.exec(m[3]);
      if (task) {
        li.className = 'chat-task';
        const cb = h(doc, 'input', 'chat-check');
        cb.type = 'checkbox';
        cb.checked = task[1].toLowerCase() === 'x';
        cb.disabled = true;
        li.append(cb);
        appendInline(doc, li, m[3].slice(task[0].length), opts);
      } else {
        appendInline(doc, li, m[3], opts);
      }
      list.append(li);
      j += 1;
    }
    return [list, j];
  }

  function renderMarkdown(doc, rawText, opts = {}) {
    const root = h(doc, 'div', 'chat-md');
    const text = String(rawText || '');
    if (text.length > MAX_MD_CHARS) {
      root.append(h(doc, 'pre', 'chat-code-pre', text));
      return root;
    }
    const lines = text.replace(/\r\n?/g, '\n').split('\n');
    let i = 0;
    while (i < lines.length) {
      const line = lines[i];
      if (!line.trim()) { i += 1; continue; }
      const fm = FENCE.exec(line);
      if (fm) {
        const lang = line.slice(fm[0].length).trim().split(/\s+/)[0] || '';
        const [end] = fenceEnd(lines, i);
        const body = lines.slice(i + 1, end).join('\n');
        root.append(buildFenceEl(doc, lang, body));
        i = Math.min(end + 1, lines.length);
        continue;
      }
      const hm = HEAD.exec(line);
      if (hm) {
        const level = Math.min(6, Math.max(1, hm[1].length));
        const heading = h(doc, `h${level}`, 'chat-h');
        appendInline(doc, heading, hm[2], opts);
        root.append(heading);
        i += 1;
        continue;
      }
      if (RULE.test(line)) {
        root.append(h(doc, 'hr', 'chat-hr'));
        i += 1;
        continue;
      }
      if (isTable(lines, i)) {
        const [tableEl, next] = buildTableEl(doc, lines, i, opts);
        root.append(tableEl);
        i = next;
        continue;
      }
      if (QUOTE.test(line)) {
        const qlines = [];
        while (i < lines.length && QUOTE.test(lines[i])) {
          qlines.push(QUOTE.exec(lines[i])[1]);
          i += 1;
        }
        const bq = h(doc, 'blockquote', 'chat-quote');
        bq.append(renderMarkdown(doc, qlines.join('\n'), opts));
        root.append(bq);
        continue;
      }
      if (ITEM.test(line)) {
        const [listEl, next] = buildListEl(doc, lines, i, opts);
        root.append(listEl);
        i = next;
        continue;
      }
      const plines = [line];
      i += 1;
      while (i < lines.length && lines[i].trim() && !opensBlock(lines, i) && !isTable(lines, i)) {
        plines.push(lines[i]);
        i += 1;
      }
      const p = h(doc, 'p', 'chat-p');
      appendInline(doc, p, plines.join('\n'), opts);
      root.append(p);
    }
    return root;
  }

  function renderUserBubble(doc, ev, opts = {}) {
    const bubble = h(doc, 'article', 'chat-ububble');
    const imgs = extractUploadedImages(ev);
    let text = String((ev && ev.text) || '');
    if (imgs.length) {
      text = text.replace(IMAGE_REF_RE, '').replace(IMAGE_MARK_RE, '');
    }
    text = text.replace(/[ \t]{2,}/g, ' ').replace(/\n{3,}/g, '\n\n').trim();
    if (imgs.length) {
      const pics = h(doc, 'div', 'chat-pics');
      for (const img of imgs) {
        pics.append(buildImageCard(doc, {
          sessionId: opts.sessionId,
          path: img.path,
          alt: img.alt,
          className: 'chat-thumb',
          onOpenLightbox: opts.onOpenLightbox,
        }));
      }
      bubble.append(pics);
    }
    if (text) bubble.append(h(doc, 'div', 'chat-utext', text));
    return bubble;
  }

  function renderAssistantBubble(doc, ev, opts = {}) {
    const box = h(doc, 'article', 'chat-abubble');
    box.append(renderMarkdown(doc, ev && ev.text, opts));
    return box;
  }

  function renderEventGroups(doc, events, opts = {}) {
    const frag = doc.createDocumentFragment();
    const list = attachImageRefs(Array.isArray(events) ? events : []);
    let run = [];
    const flushRun = () => {
      if (!run.length) return;
      frag.append(renderToolGroup(doc, run, opts));
      run = [];
    };
    for (const ev of list) {
      if (!ev || typeof ev !== 'object') continue;
      if (ev.kind === 'tool') {
        run.push(ev);
        continue;
      }
      if (ev.kind === 'thinking') {
        if (String(ev.text || '').trim()) run.push(ev);
        continue;
      }
      if (ev.kind === 'meta') {
        const metaEl = renderMeta(doc, ev, opts);
        if (!metaEl) continue;
        flushRun();
        frag.append(metaEl);
        continue;
      }
      if (ev.kind === 'assistant') {
        if (!String(ev.text || '').trim()) continue;
        flushRun();
        frag.append(renderAssistantBubble(doc, ev, opts));
        continue;
      }
      flushRun();
      if (ev.kind === 'user') {
        frag.append(renderUserBubble(doc, ev, opts));
      } else if (ev.kind === 'prompt') {
        const fold = h(doc, 'details', 'chat-fold chat-prompt');
        fold.open = true;
        const heading = ev.tool === 'AskUserQuestion' ? 'Question' : `Prompt · ${ev.tool || 'input'}`;
        fold.append(h(doc, 'summary', 'chat-fold-sum', heading));
        const body = h(doc, 'div', 'chat-fold-body');
        body.append(renderMarkdown(doc, String(ev.text || ''), opts));
        const ans = ev.promptId
          ? list.find((other) => other && other !== ev && (
            (other.kind === 'tool' && other.callId === ev.promptId && other.status !== 'pending'
              && typeof other.output === 'string' && other.output.trim())
            || (other.kind === 'meta' && other.metaType === 'pick'
              && other.decisionId !== undefined && String(other.decisionId) === String(ev.promptId)
              && String(other.text || '').trim())
          ))
          : null;
        if (ans) {
          const ansText = String(ans.kind === 'tool' ? ans.output : ans.text).trim();
          body.append(h(doc, 'div', 'chat-prompt-answer', ansText));
        }
        fold.append(body);
        frag.append(fold);
      }
    }
    flushRun();
    return frag;
  }

  window.DASH_TERM_CHAT_MD = Object.freeze({
    safeHttpUrl,
    fileHref,
    fileImageHref,
    isImagePath,
    extractUploadedImages,
    parseDiffLines,
    extractTextDiff,
    computeToolSummary,
    renderMarkdown,
    renderToolGroup,
    renderThinking,
    renderUserBubble,
    renderAssistantBubble,
    renderEventGroups,
  });
})();
