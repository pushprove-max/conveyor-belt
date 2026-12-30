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
  const VIDEO_EXT_RE = /\.(?:mp4|webm|mov)$/i;
  const AUDIO_EXT_RE = /\.(?:mp3|m4a|wav|ogg)$/i;
  const PDF_EXT_RE = /\.pdf$/i;
  const DOC_EXT_RE = /\.(?:pdf|zip|tar|gz|tgz|7z|rar|dmg|pkg|bin|docx?|xlsx?|pptx?|csv)$/i;
  const SVG_NS = 'http://www.w3.org/2000/svg';
  const MEDIA_ICONS = {
    pdf: 'M4 2h6l3 3v9H4zM10 2v3h3M6 9h4M6 11.5h3',
    video: 'M2.5 4h8v8h-8zM10.5 6.5l3-1.5v6l-3-1.5',
    audio: 'M3 6.5h2.5L9 3.5v9L5.5 9.5H3zM11 6a2.5 2.5 0 0 1 0 4',
    file: 'M4 2h6l3 3v9H4zM10 2v3h3',
  };
  const DIAGRAM_LANGS = new Set(['mermaid', 'termaid']);
  const DIFF_LANGS = new Set(['diff', 'patch', 'udiff']);
  const IMAGE_REF_RE = /\[Image:\s*source:\s*([^\]]+?)\]/gi;
  const RUN = window.DASH_TERM_CHAT_RUN;
  const DRAW = window.DASH_TERM_CHAT_DRAW;
  const INLINE_TOKEN_RE = new RegExp(
    `${CODE_SPAN.source}`
    + '|\\$\\$([\\s\\S]+?)\\$\\$'
    + '|(?<!\\\\)\\\\\\[([\\s\\S]+?)\\\\\\]'
    + '|(?<!\\\\)\\\\\\(([\\s\\S]+?)\\\\\\)'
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

  function chatMediaHref(sessionId, ref) {
    if (!sessionId || typeof ref !== 'string' || !ref.trim() || window.CT_TERM.hasControlChar(ref)) return null;
    return `/api/terms/${encodeURIComponent(sessionId)}/chat/media?ref=${encodeURIComponent(ref.trim())}`;
  }

  function hasNoScheme(cleaned) {
    return !/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(cleaned);
  }

  function matchesLocalExt(raw, re) {
    if (typeof raw !== 'string') return false;
    const trimmed = raw.trim();
    return Boolean(trimmed && !window.CT_TERM.hasControlChar(trimmed) && hasNoScheme(trimmed) && re.test(trimmed));
  }

  function isImagePath(raw) {
    return matchesLocalExt(raw, IMAGE_EXT_RE);
  }

  function isVideoPath(raw) {
    return matchesLocalExt(raw, VIDEO_EXT_RE);
  }

  function isAudioPath(raw) {
    return matchesLocalExt(raw, AUDIO_EXT_RE);
  }

  function isPdfPath(raw) {
    return matchesLocalExt(raw, PDF_EXT_RE);
  }

  function mediaKindForPath(raw) {
    if (isImagePath(raw)) return 'image';
    if (isVideoPath(raw)) return 'video';
    if (isAudioPath(raw)) return 'audio';
    if (isPdfPath(raw)) return 'pdf';
    if (matchesLocalExt(raw, DOC_EXT_RE)) return 'file';
    return null;
  }

  function formatBytes(bytes) {
    const n = Number(bytes);
    if (!Number.isFinite(n) || n < 0) return '';
    if (n < 1024) return `${Math.round(n)} B`;
    if (n < 1024 * 1024) return `${(n / 1024).toFixed(n < 10 * 1024 ? 1 : 0)} KiB`;
    return `${(n / (1024 * 1024)).toFixed(1)} MiB`;
  }

  function normImgExt(mimeOrPath) {
    const s = String(mimeOrPath || '').toLowerCase();
    if (s.includes('png') || s.endsWith('.png')) return 'png';
    if (s.includes('jpeg') || s.includes('jpg') || s.endsWith('.jpg') || s.endsWith('.jpeg')) return 'jpg';
    if (s.includes('gif') || s.endsWith('.gif')) return 'gif';
    if (s.includes('webp') || s.endsWith('.webp')) return 'webp';
    if (s.endsWith('.svg')) return 'svg';
    return '';
  }

  function kindSvg(doc, kind, cls) {
    const svg = doc.createElementNS(SVG_NS, 'svg');
    svg.setAttribute('viewBox', '0 0 16 16');
    svg.setAttribute('aria-hidden', 'true');
    if (cls) svg.setAttribute('class', cls);
    const p = doc.createElementNS(SVG_NS, 'path');
    p.setAttribute('d', MEDIA_ICONS[kind] || MEDIA_ICONS.file);
    svg.append(p);
    return svg;
  }

  function baseName(p) {
    const parts = String(p || '').split('/');
    return parts[parts.length - 1] || String(p || '');
  }

  function unescapeSingleQuoted(inner) {
    return inner.replaceAll("'\\''", "'");
  }

  function extractUploadedImages(ev) {
    const refItems = [];
    const pathItems = [];
    const seenRef = new Set();
    const seenPath = new Set();
    const pushRef = (item) => {
      if (!item || typeof item.ref !== 'string' || !item.ref.trim() || seenRef.has(item.ref)) return;
      seenRef.add(item.ref);
      refItems.push({
        ref: item.ref,
        mime: typeof item.mime === 'string' ? item.mime : '',
        size: Number.isFinite(item.size) ? item.size : null,
        name: typeof item.name === 'string' ? item.name : '',
        alt: (typeof item.name === 'string' && item.name) ? item.name : 'Image',
        tooLarge: Boolean(item.tooLarge),
        ext: normImgExt(item.mime || item.name),
      });
    };
    const pushPath = (rawPath, alt, size) => {
      if (!isImagePath(rawPath) || seenPath.has(rawPath)) return;
      seenPath.add(rawPath);
      pathItems.push({
        path: rawPath,
        alt: alt || baseName(rawPath),
        size: Number.isFinite(size) ? size : null,
        ext: normImgExt(rawPath),
      });
    };
    const arrays = [ev && ev.attachments, ev && ev.images];
    for (const arr of arrays) {
      if (!Array.isArray(arr)) continue;
      for (const item of arr) {
        if (typeof item === 'string') pushPath(item, '', null);
        else if (item && typeof item === 'object') {
          if (typeof item.ref === 'string' && item.ref) pushRef(item);
          else if (typeof item.path === 'string') {
            pushPath(item.path, typeof item.name === 'string' ? item.name : '', item.size);
          }
        }
      }
    }
    const text = typeof (ev && ev.text) === 'string' ? ev.text : '';
    for (const m of text.matchAll(IMAGE_REF_RE)) {
      pushPath(m[1].trim(), '', null);
    }
    for (const m of text.matchAll(QUOTED_ABS_PATH_RE)) {
      const p = unescapeSingleQuoted(m[1]);
      if (isImagePath(p)) pushPath(p, '', null);
    }
    for (const m of text.matchAll(BARE_ABS_IMG_RE)) {
      pushPath(m[1], '', null);
    }
    if (!refItems.length) return pathItems;
    // Deduplicate path copies of a pasted picture already present as a transcript ref.
    const usedPathIdx = new Set();
    for (const r of refItems) {
      if (r.name) {
        const matchIdx = pathItems.findIndex((p, idx) => !usedPathIdx.has(idx) && p.alt === r.name);
        if (matchIdx >= 0) usedPathIdx.add(matchIdx);
      }
    }
    for (const r of refItems) {
      if (r.name) continue;
      const matchIdx = pathItems.findIndex((p, idx) => !usedPathIdx.has(idx) && (!r.ext || p.ext === r.ext));
      if (matchIdx >= 0) {
        usedPathIdx.add(matchIdx);
        r.alt = pathItems[matchIdx].alt;
      }
    }
    const out = refItems.slice();
    for (let i = 0; i < pathItems.length; i += 1) {
      if (!usedPathIdx.has(i)) out.push(pathItems[i]);
    }
    return out;
  }

  function dedupedImageSets(imgs) {
    const paths = new Set();
    const names = new Set();
    for (const im of imgs) {
      if (!im) continue;
      if (im.path) paths.add(im.path);
      if (im.ref && im.alt && im.alt !== 'Image') names.add(im.alt);
    }
    return { paths, names };
  }

  function shouldSkipImage(filePath, opts) {
    if (!filePath) return false;
    if (opts.skipImagePaths && opts.skipImagePaths.has(filePath)) return true;
    if (opts.skipImageNames && opts.skipImageNames.has(baseName(filePath))) return true;
    return false;
  }

  function extractAttachedFiles(ev) {
    const out = [];
    const seen = new Set();
    for (const arr of [ev && ev.attachments, ev && ev.files]) {
      if (!Array.isArray(arr)) continue;
      for (const item of arr) {
        const rawPath = typeof item === 'string' ? item : (item && typeof item === 'object' ? item.path : null);
        if (!rawPath || typeof rawPath !== 'string' || !hasNoScheme(rawPath.trim()) || isImagePath(rawPath) || seen.has(rawPath)) continue;
        seen.add(rawPath);
        const name = (item && typeof item === 'object' && typeof item.name === 'string' && item.name) || baseName(rawPath);
        const size = (item && typeof item === 'object' && Number.isFinite(item.size)) ? item.size : null;
        out.push({ path: rawPath, name, size, kind: mediaKindForPath(rawPath) || 'file' });
      }
    }
    return out;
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

  function tooLargeText(size) {
    const sz = formatBytes(size);
    return sz ? `Too large to show here (${sz})` : 'Too large to show here';
  }

  function probeTooLarge(src, onTooLarge, onOther) {
    if (typeof window.fetch !== 'function') {
      onOther();
      return;
    }
    window.fetch(src, { method: 'GET', headers: { Range: 'bytes=0-0' }, credentials: 'same-origin' }).then(
      (resp) => {
        if (resp && resp.status === 413) {
          const hdr = resp.headers && typeof resp.headers.get === 'function' ? resp.headers.get('X-File-Size') : null;
          onTooLarge(hdr ? Number(hdr) : null);
        } else {
          onOther();
        }
      },
      () => onOther(),
    );
  }

  function resolveItemSrc(sessionId, item) {
    if (!item) return null;
    if (item.ref) return chatMediaHref(sessionId, item.ref);
    if (item.path) return fileImageHref(sessionId, item.path);
    return null;
  }

  function buildImageCard(doc, opts) {
    const { sessionId, path, ref, alt, size, tooLarge, className, onOpenLightbox, galleryItems, galleryIndex } = opts;
    const isThumb = className === 'chat-thumb';
    const label = alt || (path ? baseName(path) : 'Image');
    if (tooLarge) {
      const box = h(doc, 'div', `${className || 'chat-img-card'} is-broken`);
      box.append(h(doc, 'span', 'chat-img-err', tooLargeText(size)));
      return box;
    }
    const src = ref ? chatMediaHref(sessionId, ref) : fileImageHref(sessionId, path);
    if (!src) {
      return isThumb
        ? h(doc, 'span', 'chat-img-err', 'Picture not available')
        : h(doc, 'span', null, label);
    }
    const btn = h(doc, 'button', className || 'chat-img-card');
    btn.type = 'button';
    if (path) btn.dataset.imagePath = path;
    if (ref) btn.dataset.imageRef = ref;
    btn.dataset.imageSrc = src;
    btn.setAttribute('aria-label', `Zoom image ${label}`);

    const img = h(doc, 'img', isThumb ? 'chat-thumb-img' : 'chat-img-preview');
    img.src = src;
    img.alt = label;
    img.loading = 'lazy';
    img.decoding = 'async';
    img.addEventListener('load', () => {
      img.classList.add('is-loaded');
    });

    const errNote = h(doc, 'span', 'chat-img-err');
    errNote.hidden = true;
    img.addEventListener('error', () => {
      img.hidden = true;
      btn.classList.add('is-broken');
      if (isThumb) btn.disabled = true;
      errNote.textContent = isThumb ? 'Picture not available' : `Could not load image: ${label}`;
      errNote.hidden = false;
      probeTooLarge(src, (sz) => {
        errNote.textContent = tooLargeText(sz || size);
      }, () => {});
    });

    btn.append(img, errNote);
    if (!isThumb) {
      const cap = h(doc, 'span', 'chat-img-cap');
      cap.append(
        h(doc, 'strong', null, label),
        h(doc, 'span', 'chat-img-hint', size ? `${formatBytes(size)} · Click to zoom ↗` : 'Click to zoom ↗'),
      );
      btn.append(cap);
    }
    btn.addEventListener('click', () => {
      if (btn.classList.contains('is-broken')) return;
      if (typeof onOpenLightbox === 'function') {
        const items = Array.isArray(galleryItems) && galleryItems.length ? galleryItems : [{ src, alt: label }];
        const index = Number.isInteger(galleryIndex) ? galleryIndex : 0;
        onOpenLightbox({ src, alt: label, path, opener: btn, items, index });
      }
    });
    return btn;
  }

  function renderMediaPics(doc, items, opts = {}) {
    const list = Array.isArray(items) ? items : [];
    const pics = h(doc, 'div', list.length >= 2 ? 'chat-pics is-grid' : 'chat-pics');
    const galleryItems = [];
    const resolved = list.map((it) => {
      const src = it && !it.tooLarge ? resolveItemSrc(opts.sessionId, it) : null;
      const alt = (it && (it.alt || it.name || (it.path ? baseName(it.path) : ''))) || 'Image';
      const gIdx = src ? galleryItems.length : -1;
      if (src) galleryItems.push({ src, alt });
      return { it, alt, gIdx };
    });
    for (const { it, alt, gIdx } of resolved) {
      pics.append(buildImageCard(doc, {
        sessionId: opts.sessionId,
        path: it && it.path,
        ref: it && it.ref,
        alt,
        size: it && it.size,
        tooLarge: Boolean(it && it.tooLarge),
        className: opts.className || 'chat-thumb',
        onOpenLightbox: opts.onOpenLightbox,
        galleryItems,
        galleryIndex: gIdx >= 0 ? gIdx : 0,
      }));
    }
    return pics;
  }

  function buildMediaCard(doc, opts) {
    const { sessionId, path, name, size, kind } = opts;
    const href = fileHref(sessionId, path, null);
    const label = name || baseName(path);
    const card = h(doc, 'div', `chat-img-card chat-media-card is-${kind}`);
    const head = h(doc, 'div', 'chat-media-head');
    head.append(kindSvg(doc, kind, 'chat-media-icon'));
    const meta = h(doc, 'span', 'chat-media-meta');
    meta.append(h(doc, 'strong', null, label));
    const szText = formatBytes(size);
    if (szText) meta.append(h(doc, 'span', 'chat-img-hint', szText));
    head.append(meta);
    if (href) {
      const openLink = makeSafeLink(doc, href, 'Open', true);
      openLink.className = 'chat-file-link chat-media-open';
      head.append(openLink);
    }
    card.append(head);

    if (href && (kind === 'video' || kind === 'audio')) {
      const player = h(doc, kind, kind === 'video' ? 'chat-video' : 'chat-audio');
      player.src = href;
      player.controls = true;
      player.autoplay = false;
      player.removeAttribute('autoplay');
      player.preload = 'metadata';
      const errNote = h(doc, 'span', 'chat-img-err chat-media-err');
      errNote.hidden = true;
      player.addEventListener('error', () => {
        player.hidden = true;
        card.classList.add('is-broken');
        errNote.textContent = `Could not load ${label}`;
        errNote.hidden = false;
        probeTooLarge(href, (sz) => {
          errNote.textContent = tooLargeText(sz || size);
        }, () => {});
      });
      card.append(player, errNote);
    }
    return card;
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
        const mkind = mediaKindForPath(m.filePath);
        if (mkind === 'image' && shouldSkipImage(m.filePath, opts)) {
          last = end;
          continue;
        }
        if (href && mkind === 'image' && opts.inlineImages !== false) {
          node.append(buildImageCard(doc, {
            sessionId: opts.sessionId,
            path: m.filePath,
            alt: baseName(m.filePath),
            className: 'chat-img-card',
            onOpenLightbox: opts.onOpenLightbox,
          }));
        } else if (href && (mkind === 'video' || mkind === 'audio' || mkind === 'pdf' || mkind === 'file') && opts.inlineImages !== false) {
          node.append(buildMediaCard(doc, {
            sessionId: opts.sessionId,
            path: m.filePath,
            name: baseName(m.filePath),
            kind: mkind,
          }));
        } else if (href) {
          node.append(makeSafeLink(doc, href, m.text, true));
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
          const mkind = mediaKindForPath(fm.filePath);
          if (href && mkind === 'image' && opts.inlineImages !== false) {
            if (shouldSkipImage(fm.filePath, opts)) {
              node.append(makeSafeLink(doc, href, h(doc, 'code', 'chat-inline-code', codeText), true));
            } else {
              node.append(buildImageCard(doc, {
                sessionId: opts.sessionId,
                path: fm.filePath,
                alt: baseName(fm.filePath),
                className: 'chat-img-card',
                onOpenLightbox: opts.onOpenLightbox,
              }));
            }
          } else if (href && (mkind === 'video' || mkind === 'audio' || mkind === 'pdf' || mkind === 'file') && opts.inlineImages !== false) {
            node.append(buildMediaCard(doc, {
              sessionId: opts.sessionId,
              path: fm.filePath,
              name: baseName(fm.filePath),
              kind: mkind,
            }));
          } else if (href) {
            node.append(makeSafeLink(doc, href, h(doc, 'code', 'chat-inline-code', codeText), true));
          } else {
            node.append(h(doc, 'code', 'chat-inline-code', codeText));
          }
        } else {
          node.append(h(doc, 'code', 'chat-inline-code', codeText));
        }
      } else if (m[3] !== undefined || m[4] !== undefined) {
        const tex = m[3] !== undefined ? m[3] : m[4];
        node.append(DRAW && typeof DRAW.buildMathEl === 'function'
          ? DRAW.buildMathEl(doc, tex.trim(), true, m[0], Boolean(tex.trim()))
          : m[0]);
      } else if (m[5] !== undefined) {
        const tex = m[5];
        node.append(DRAW && typeof DRAW.buildMathEl === 'function'
          ? DRAW.buildMathEl(doc, tex.trim(), false, m[0], Boolean(tex.trim()))
          : m[0]);
      } else if (m[6] !== undefined && m[7] !== undefined) {
        const alt = m[6];
        const target = m[7];
        if (opts.insideLink) {
          node.append(alt || baseName(target));
        } else {
          const imgHref = fileImageHref(opts.sessionId, target);
          if (imgHref && shouldSkipImage(target.trim(), opts)) {
            // Already rendered in .chat-pics above.
          } else if (imgHref) {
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
      } else if (m[8] !== undefined && m[9] !== undefined) {
        const label = m[8];
        const target = m[9];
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
            const mkind = fm ? mediaKindForPath(fm.filePath) : null;
            if (href && (mkind === 'video' || mkind === 'audio' || mkind === 'pdf' || mkind === 'file') && opts.inlineImages !== false) {
              node.append(buildMediaCard(doc, {
                sessionId: opts.sessionId,
                path: fm.filePath,
                name: (typeof label === 'string' && label.trim()) ? label : baseName(fm.filePath),
                kind: mkind,
              }));
            } else if (href) {
              const a = makeSafeLink(doc, href, h(doc, 'span'), true);
              appendInline(doc, a.firstChild, label, innerOpts);
              node.append(a);
            } else {
              appendInline(doc, node, label, opts);
              node.append(` (${target})`);
            }
          }
        }
      } else if (m[10] !== undefined || m[11] !== undefined) {
        const el = h(doc, 'strong');
        appendInline(doc, el, m[10] ?? m[11], opts);
        node.append(el);
      } else if (m[12] !== undefined || m[13] !== undefined) {
        const el = h(doc, 'em');
        appendInline(doc, el, m[12] ?? m[13], opts);
        node.append(el);
      } else if (m[14] !== undefined) {
        const el = h(doc, 'del');
        appendInline(doc, el, m[14], opts);
        node.append(el);
      } else if (m[15] !== undefined) {
        const [cleanUrl, punct] = trimTrailingUrlPunct(m[15]);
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
    return FENCE.test(l) || HEAD.test(l) || RULE.test(l) || QUOTE.test(l) || ITEM.test(l)
      || Boolean(DRAW && DRAW.matchMathBlock(lines, i));
  }

  function fenceEnd(lines, i) {
    const mark = FENCE.exec(lines[i])[1];
    const close = new RegExp(`^ {0,3}${mark[0] === '`' ? '`' : '~'}{${mark.length},}[ \\t]*$`);
    let j = i + 1;
    while (j < lines.length && !close.test(lines[j])) j += 1;
    return [j, j < lines.length];
  }

  function buildFenceEl(doc, lang, body, closed = true, opts = {}) {
    return DRAW.buildFenceEl(doc, lang, body, closed, opts, {
      h, copyCodeText, buildDiffEl, parseDiffLines, diagramLangs: DIAGRAM_LANGS, diffLangs: DIFF_LANGS,
    });
  }

  function cellAlign(sep) {
    const t = String(sep || '').trim();
    const left = t.startsWith(':');
    const right = t.endsWith(':');
    if (left && right) return 'center';
    if (right) return 'right';
    if (left) return 'left';
    return '';
  }

  function buildTableEl(doc, lines, i, opts) {
    const head = cells(lines[i]);
    const aligns = cells(lines[i + 1]).map(cellAlign);
    const wrap = h(doc, 'div', 'chat-table-wrap');
    const table = h(doc, 'table', 'chat-table');
    const thead = h(doc, 'thead');
    const tbody = h(doc, 'tbody');
    const hr = h(doc, 'tr');
    for (let k = 0; k < head.length; k += 1) {
      const th = h(doc, 'th');
      if (aligns[k]) { th.style.textAlign = aligns[k]; th.dataset.align = aligns[k]; }
      hr.append(appendInline(doc, th, head[k], opts));
    }
    thead.append(hr);
    let j = i + 2;
    while (j < lines.length && lines[j].trim() && lines[j].includes('|') && !opensBlock(lines, j)) {
      const row = cells(lines[j]);
      const tr = h(doc, 'tr');
      for (let k = 0; k < head.length; k += 1) {
        const td = h(doc, 'td');
        if (aligns[k]) { td.style.textAlign = aligns[k]; td.dataset.align = aligns[k]; }
        tr.append(appendInline(doc, td, row[k] ?? '', opts));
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
        const [end, closed] = fenceEnd(lines, i);
        const body = lines.slice(i + 1, end).join('\n');
        root.append(buildFenceEl(doc, lang, body, closed, opts));
        i = Math.min(end + 1, lines.length);
        continue;
      }
      const mathBlk = DRAW ? DRAW.matchMathBlock(lines, i) : null;
      if (mathBlk) {
        root.append(DRAW.buildMathEl(doc, mathBlk.tex, true, mathBlk.raw, mathBlk.closed));
        i = mathBlk.next;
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
    if (ev && ev.id) bubble.dataset.evId = ev.id;
    const imgs = extractUploadedImages(ev);
    const files = extractAttachedFiles(ev);
    let text = String((ev && ev.text) || '');
    if (imgs.length) {
      text = text.replace(/[ \t]*(?:\[Image:\s*source:\s*[^\]]+?\]|\[Image\s*#\d+\])[ \t]*/gi, (m) => (/^[ \t]/.test(m) && /[ \t]$/.test(m) ? ' ' : ''));
    }
    text = text.replace(/\n{3,}/g, '\n\n').trim();
    if (imgs.length) {
      bubble.append(renderMediaPics(doc, imgs, Object.assign({}, opts, { className: 'chat-thumb' })));
    }
    for (const f of files) {
      bubble.append(buildMediaCard(doc, {
        sessionId: opts.sessionId,
        path: f.path,
        name: f.name,
        size: f.size,
        kind: f.kind,
      }));
    }
    if (text) {
      const body = h(doc, 'div', 'chat-utext');
      const { paths: skipImagePaths, names: skipImageNames } = dedupedImageSets(imgs);
      const mdOpts = (skipImagePaths.size || skipImageNames.size)
        ? Object.assign({}, opts, { skipImagePaths, skipImageNames })
        : opts;
      body.append(renderMarkdown(doc, text, mdOpts));
      bubble.append(body);
    }
    return bubble;
  }

  function renderAssistantBubble(doc, ev, opts = {}) {
    const box = h(doc, 'article', 'chat-abubble');
    if (ev && ev.id) box.dataset.evId = ev.id;
    const imgs = Array.isArray(ev && ev.images) ? ev.images.filter((im) => im && im.ref) : [];
    if (imgs.length) {
      box.append(renderMediaPics(doc, imgs, Object.assign({}, opts, { className: 'chat-img-card' })));
    }
    if (String((ev && ev.text) || '').trim()) {
      box.append(renderMarkdown(doc, ev && ev.text, opts));
    }
    return box;
  }

  function renderEventGroups(doc, events, opts = {}) {
    const frag = doc.createDocumentFragment();
    const list = attachImageRefs(Array.isArray(events) ? events : []);
    let run = [];
    const tagGroup = (el, key, sig) => {
      if (el && el.dataset) {
        el.dataset.groupKey = key;
        el.dataset.groupSig = sig;
      }
      return el;
    };
    const sigOf = (ev) => (DRAW ? DRAW.eventSigPart(ev) : String((ev && ev.id) || ''));
    const flushRun = () => {
      if (!run.length) return;
      const runEl = renderToolGroup(doc, run, opts);
      const rKey = `run:${(run[0] && run[0].id) || run.length}`;
      const teSig = run.some((item) => item && item.kind === 'tool' && item.status === 'pending')
        ? `|te:${opts.turnEnded ? 1 : 0}` : '';
      tagGroup(runEl, rKey, `${run.map(sigOf).join('||')}${teSig}`);
      frag.append(runEl);
      run = [];
    };
    for (let idx = 0; idx < list.length; idx += 1) {
      const ev = list[idx];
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
        frag.append(tagGroup(metaEl, `m:${ev.id || idx}`, sigOf(ev)));
        continue;
      }
      if (ev.kind === 'assistant') {
        const hasImgs = Array.isArray(ev.images) && ev.images.length > 0;
        if (!String(ev.text || '').trim() && !hasImgs) continue;
        flushRun();
        frag.append(tagGroup(renderAssistantBubble(doc, ev, opts), `a:${ev.id || idx}`, sigOf(ev)));
        continue;
      }
      flushRun();
      if (ev.kind === 'user') {
        frag.append(tagGroup(renderUserBubble(doc, ev, opts), `u:${ev.id || idx}`, sigOf(ev)));
      } else if (ev.kind === 'prompt') {
        const fold = h(doc, 'details', 'chat-fold chat-prompt');
        if (ev.id) fold.dataset.evId = ev.id;
        fold.open = true;
        const heading = 'Question';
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
        let ansText = '';
        if (ans) {
          ansText = String(ans.kind === 'tool' ? ans.output : ans.text).trim();
          body.append(h(doc, 'div', 'chat-prompt-answer', ansText));
        }
        fold.append(body);
        const ansSig = DRAW ? DRAW.textHash(ansText) : ansText;
        frag.append(tagGroup(fold, `p:${ev.id || idx}`, `${sigOf(ev)}|ans:${ansSig}`));
      }
    }
    flushRun();
    return frag;
  }

  window.DASH_TERM_CHAT_MD = Object.freeze({
    safeHttpUrl,
    fileHref,
    fileImageHref,
    chatMediaHref,
    isImagePath,
    isVideoPath,
    isAudioPath,
    isPdfPath,
    mediaKindForPath,
    formatBytes,
    extractUploadedImages,
    renderMediaPics,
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
