// SPDX-License-Identifier: Apache-2.0
// Mobile & tablet Virtual Browser UX for /terminal: touch tap/drag/momentum scroll, strictly local
// pinch zoom & pan, Fit/Responsive toggle, mobile/cellular JPEG profile, synchronous iOS hidden
// textarea keyboard & IME, mobile bottom bar, tappable agent-opened chip, Downloads drawer, and
// HTML file-chooser upload bridge (reusing POST /api/terms/<id>/upload).
(() => {
  'use strict';

  const MIN_ZOOM = 1;
  const MAX_ZOOM = 4;
  const TAP_MOVE_PX = 6;
  const MOMENTUM_MIN_V = 0.15;
  const MOMENTUM_FRICTION = 0.92;
  const SLOW_TYPES = new Set(['slow-2g', '2g', '3g']);

  function isNarrowOrSplit(win, state) {
    const narrow = !window.DASH_TERM_UI.isSplitViewport(win && win.innerWidth);
    return Boolean(narrow || (state && state.splitIds));
  }

  function isMobileViewport(win) {
    return window.DASH_TERM_UI.isTouchViewport(win);
  }

  function isCellularOrSlow(nav) {
    const conn = nav && (nav.connection || nav.mozConnection || nav.webkitConnection);
    if (!conn) return false;
    return Boolean(conn.saveData || SLOW_TYPES.has(String(conn.effectiveType || '').toLowerCase()));
  }

  function streamQualityProfile(win, nav) {
    if (isMobileViewport(win) || isCellularOrSlow(nav)) {
      return { quality: 50, maxWidth: 800, maxHeight: 1280 };
    }
    return { quality: 75 };
  }

  function formatBytes(raw) {
    const n = Number(raw);
    if (!Number.isFinite(n) || n <= 0) return '0 B';
    if (n < 1024) return `${Math.round(n)} B`;
    if (n < 1024 * 1024) return `${Math.max(1, Math.round(n / 1024))} KB`;
    return `${(n / (1024 * 1024)).toFixed(1)} MB`;
  }

  function shortHost(raw) {
    if (!raw || typeof raw !== 'string') return '';
    try {
      const u = new URL(raw);
      return u.host || raw;
    } catch {
      return raw;
    }
  }

  function downloadHref(sessionId, dlId, session) {
    const base = `/api/terms/${encodeURIComponent(sessionId)}/browser/download/${encodeURIComponent(dlId)}`;
    if (window.DASH_TERM_BROWSER.isRemoteSession(session) && typeof session.repo === 'string' && session.repo.trim()) {
      return `${base}?repo=${encodeURIComponent(session.repo.trim())}`;
    }
    return base;
  }

  function clampZoomTransform(tx, ty, scale, width, height) {
    const s = Math.max(MIN_ZOOM, Math.min(MAX_ZOOM, Number(scale) || 1));
    if (s <= 1.01) return { tx: 0, ty: 0, scale: 1 };
    const maxX = Math.max(0, ((Number(width) || 0) * (s - 1)) / 2);
    const maxY = Math.max(0, ((Number(height) || 0) * (s - 1)) / 2);
    return {
      tx: Math.max(-maxX, Math.min(maxX, Number(tx) || 0)),
      ty: Math.max(-maxY, Math.min(maxY, Number(ty) || 0)),
      scale: Math.round(s * 1000) / 1000,
    };
  }

  function unscaledCanvasSize(b, fallbackW, fallbackH) {
    const canvas = b && b.canvas;
    // Layout size is unaffected by CSS transform: scale(...); fallback divides scaled rect.
    if (canvas && canvas.clientWidth > 0 && canvas.clientHeight > 0) {
      return { width: canvas.clientWidth, height: canvas.clientHeight };
    }
    const rect = canvas && typeof canvas.getBoundingClientRect === 'function' ? canvas.getBoundingClientRect() : null;
    const curScale = (b && b.zoom && b.zoom.scale > 0) ? b.zoom.scale : 1;
    if (rect && rect.width > 0 && rect.height > 0) {
      return { width: rect.width / curScale, height: rect.height / curScale };
    }
    return { width: fallbackW, height: fallbackH };
  }

  const paths = {
    back: 'M15 18l-6-6 6-6',
    fwd: 'M9 18l6-6-6-6',
    reload: 'M20 11a8 8 0 1 0-2.3 6.3M20 4v7h-7',
    stop: 'M6 6l12 12M18 6L6 18',
    plus: 'M12 5v14M5 12h14',
    term: 'M5 8l4 4-4 4M12 16h7',
    max: 'M9 4H4v5M15 4h5v5M9 20H4v-5M15 20h5v-5',
    min: 'M4 9h5V4M20 9h-5V4M4 15h5v5M20 15h-5v5',
    hide: 'M6 9l6 6 6-6',
    lock: 'M6 11h12v9H6zM8.5 11V8a3.5 3.5 0 0 1 7 0v3',
    phone: 'M8 3h8a1.5 1.5 0 0 1 1.5 1.5v15A1.5 1.5 0 0 1 16 21H8a1.5 1.5 0 0 1-1.5-1.5v-15A1.5 1.5 0 0 1 8 3zM11 18h2',
    desk: 'M3.5 5h17v11h-17zM9 20h6M12 16v4',
    cam: 'M4 8h3.5L9 5.5h6L16.500 8H20v11H4zM12 16.500a3.200 3.200 0 1 0 0-6.400 3.200 3.200 0 0 0 0 6.400z',
    pen: 'M4 20l1-4.500L16.500 4 20 7.500 8.500 19zM14 6.500l3.500 3.500',
    more: 'M5 12h.01M12 12h.01M19 12h.01',
    kbd: 'M3 6.500h18v11H3zM7 10.500h.01M10.300 10.500h.01M13.700 10.500h.01M17 10.500h.01M8 14h8',
    paste: 'M8 5H6v15h12V5h-2M9 3.500h6v3H9zM9.500 11h5M9.500 15h5',
    down: 'M12 4v11M7.500 11l4.500 4.500 4.500-4.500M5 20h14',
    user: 'M12 12a3.500 3.500 0 1 0 0-7 3.500 3.500 0 0 0 0 7zM5 20a7 7 0 0 1 14 0',
    trash: 'M5 7h14M10 7V4h4v3M7 7l1 13h8l1-13',
    power: 'M12 4v8M7 7a7 7 0 1 0 10 0',
    box: 'M5 6h14v12H5z',
    arrow: 'M5 19L19 5M10 5h9v9',
    pin: 'M12 21s6-6 6-11a6 6 0 0 0-12 0c0 5 6 11 6 11zM12 12a2 2 0 1 0 0-4 2 2 0 0 0 0 4z',
    undo: 'M8 5L4 9l4 4M4 9h10a5 5 0 0 1 0 10h-3',
    send: 'M4 12l16-7-6 15-3-6z',
    img: 'M4 5h16v14H4zM4 16l5-5 4 4 2-2 5 4',
  };

  function icon(name) {
    const ns = 'http://www.w3.org/2000/svg';
    const svg = document.createElementNS(ns, 'svg');
    svg.setAttribute('class', 'browser-icon');
    svg.setAttribute('viewBox', '0 0 24 24');
    svg.setAttribute('aria-hidden', 'true');
    const path = document.createElementNS(ns, 'path');
    path.setAttribute('d', paths[name]);
    if (name === 'more') path.setAttribute('stroke-width', '3');
    svg.append(path);
    return svg;
  }

  function setIcon(button, name, label) {
    if (button.title === label) return;
    button.title = label;
    button.setAttribute('aria-label', label);
    button.replaceChildren(icon(name));
  }

  function iconBtn(name, label, cls = '') {
    const button = mkBtn('', ('browser-btn browser-icon-btn ' + cls).trim());
    setIcon(button, name, label);
    return button;
  }

  function mkBtn(text, cls, title) {
    const el = document.createElement('button');
    el.type = 'button';
    el.className = cls || 'browser-btn';
    el.textContent = text;
    if (title) { el.title = title; el.setAttribute('aria-label', title); }
    return el;
  }

  function touchDist(a, b) {
    return Math.hypot((b.clientX || 0) - (a.clientX || 0), (b.clientY || 0) - (a.clientY || 0));
  }

  function applyCanvasTransform(b) {
    if (!b || !b.canvas) return;
    const z = b.zoom || { tx: 0, ty: 0, scale: 1 };
    if (z.scale <= 1.01) {
      b.canvas.style.transform = '';
      b.canvas.style.transformOrigin = '';
    } else {
      b.canvas.style.transformOrigin = 'center center';
      b.canvas.style.transform = `translate(${Math.round(z.tx)}px, ${Math.round(z.ty)}px) scale(${z.scale})`;
    }
  }

  function buildAnnotBar(annotApi) {
    const annotBar = document.createElement('div');
    annotBar.className = 'browser-strip browser-strip-annot';
    annotBar.hidden = true;
    const toolSeg = document.createElement('div');
    toolSeg.className = 'browser-seg';
    const toolBtns = {};
    for (const [id, label] of [['box', 'Box'], ['arrow', 'Arrow'], ['pen', 'Pen'], ['pin', 'Numbered pin']]) {
      const tb = iconBtn(id, label, id === 'box' ? 'active' : '');
      toolBtns[id] = tb;
      toolSeg.append(tb);
    }
    const swatchWrap = document.createElement('div');
    swatchWrap.style.display = 'inline-flex';
    swatchWrap.style.gap = '4px';
    const swatchBtns = [];
    const swatches = annotApi ? annotApi.SWATCHES : [{ id: 'red', label: 'Red', color: '#ff5c5c' }];
    for (const sw of swatches) {
      const sb = document.createElement('button');
      sb.type = 'button';
      sb.className = `browser-swatch${sw.id === 'red' ? ' active' : ''}`;
      sb.style.backgroundColor = sw.color;
      sb.setAttribute('aria-label', sw.label);
      sb.title = sw.label;
      sb.dataset.color = sw.color;
      swatchBtns.push(sb);
      swatchWrap.append(sb);
    }
    const btnUndo = iconBtn('undo', 'Undo');
    const btnClear = iconBtn('trash', 'Clear');
    const btnAnnotCancel = iconBtn('stop', 'Cancel');
    const btnInsertTerm = iconBtn('term', 'Insert in Terminal');
    const btnAttachChat = iconBtn('send', 'Chat', 'browser-btn-p');
    btnAttachChat.append('Chat');
    const more = iconBtn('more', 'More annotation tools', 'browser-annot-more');
    const extras = document.createElement('div');
    extras.className = 'browser-annot-extras';
    extras.append(swatchWrap, btnClear, btnInsertTerm);
    more.setAttribute('aria-expanded', 'false');
    more.addEventListener('click', () => {
      more.setAttribute('aria-expanded', String(more.getAttribute('aria-expanded') !== 'true'));
    });
    annotBar.addEventListener('click', (ev) => {
      if (!more.contains(ev.target)) more.setAttribute('aria-expanded', 'false');
    });
    annotBar.append(toolSeg, btnUndo, more, extras, btnAnnotCancel, btnAttachChat);
    return { annotBar, toolBtns, swatchBtns, btnUndo, btnClear, btnAnnotCancel, btnInsertTerm, btnAttachChat };
  }

  function buildTouchDom(b) {
    const chipBar = document.createElement('div');
    chipBar.className = 'browser-chipbar';
    chipBar.setAttribute('role', 'status');
    chipBar.hidden = true;
    const chipText = document.createElement('span');
    chipText.className = 'browser-chip-text';
    const chipOpen = mkBtn('Open Browser', 'browser-btn browser-btn-p browser-chip-open', 'Open Virtual Browser');
    const chipClose = iconBtn('stop', 'Dismiss browser notice', 'browser-chip-close');
    const chipActs = document.createElement('div');
    chipActs.className = 'browser-chip-acts';
    chipActs.append(chipOpen, chipClose);
    chipBar.append(chipText, chipActs);

    const btnViewport = iconBtn('desk', 'Desktop layout: tap for phone', 'browser-vp-btn');

    const chooserBar = document.createElement('div');
    chooserBar.className = 'browser-strip browser-strip-info browser-chooser-bar';
    chooserBar.hidden = true;
    const chooserText = document.createElement('span');
    chooserText.textContent = 'Page requested a file';
    const chooserRight = document.createElement('div');
    chooserRight.className = 'browser-strip-right';
    const btnUploadToPage = mkBtn('Upload file to page', 'browser-btn browser-btn-p browser-chooser-btn');
    const btnChooserCancel = mkBtn('Cancel', 'browser-btn browser-chooser-cancel');
    chooserRight.append(btnUploadToPage, btnChooserCancel);
    chooserBar.append(chooserText, chooserRight);

    const fileInput = document.createElement('input');
    fileInput.type = 'file';
    fileInput.className = 'browser-file-input';
    fileInput.hidden = true;

    const kbdProxy = document.createElement('textarea');
    kbdProxy.className = 'browser-kbd-proxy';
    kbdProxy.setAttribute('autocapitalize', 'off');
    kbdProxy.setAttribute('autocomplete', 'off');
    kbdProxy.setAttribute('autocorrect', 'on');
    kbdProxy.setAttribute('spellcheck', 'true');
    kbdProxy.setAttribute('enterkeyhint', 'send');
    kbdProxy.setAttribute('aria-label', 'Browser keyboard input');

    const dlDrawer = document.createElement('div');
    dlDrawer.className = 'browser-dlbar';
    dlDrawer.setAttribute('aria-label', 'Browser downloads');
    dlDrawer.hidden = true;

    const mobileBar = document.createElement('div');
    mobileBar.className = 'browser-mobile-bar';
    mobileBar.setAttribute('role', 'toolbar');
    mobileBar.setAttribute('aria-label', 'Mobile browser controls');
    const btnKbd = iconBtn('kbd', 'Keyboard');
    const btnPaste = iconBtn('paste', 'Paste');
    const btnSnap = iconBtn('cam', 'Snapshot');
    const btnAnnot = iconBtn('pen', 'Annotate');
    const btnDownloads = iconBtn('down', 'Downloads');
    btnDownloads.setAttribute('aria-expanded', 'false');
    for (const button of [btnKbd, btnPaste, btnSnap, btnAnnot, btnDownloads]) {
      button.classList.add('browser-mbar-btn');
      const caption = document.createElement('span');
      caption.textContent = button.title;
      button.append(caption);
    }
    const badge = document.createElement('span');
    badge.className = 'browser-count';
    btnDownloads.append(badge);
    mobileBar.append(btnKbd, btnPaste);

    const menuVpBtn = mkBtn('Viewport: Fit', 'browser-btn browser-menu-vp');

    Object.assign(b, {
      chipBar, chipText, chipOpen, chipClose, chipUrl: '', chipDismissedUrl: '',
      btnViewport, menuVpBtn, viewportMode: null, viewportPending: true,
      chooserBar, chooserText, btnUploadToPage, btnChooserCancel, fileInput, pendingChooser: null,
      kbdProxy, kbdComposing: false, kbdFocused: false,
      dlDrawer, dlOpen: false, downloads: new Map(),
      mobileBar, btnKbd, btnPaste, btnSnap, btnAnnot, btnDownloads, badge,
      zoom: { tx: 0, ty: 0, scale: 1 }, momentumRaf: null,
    });
    return b;
  }

  function layoutControls(b) {
    const mobile = isMobileViewport(window);
    if (b.open && b.viewportMode === null) {
      b.viewportMode = mobile ? 'responsive' : 'fit';
      syncViewportLabel(b);
    }
    const compact = window.innerWidth < 500;
    if (b.compact !== compact) {
      b.compact = compact;
      if (compact) b.btnViewport.before(b.btnReload);
      else b.urlForm.before(b.btnReload);
    }
    if (b.mobile !== mobile) {
      b.mobile = mobile;
      const tools = [b.btnSnap, b.btnAnnot, b.btnDownloads];
      if (mobile) b.mobileBar.append(...tools);
      else b.btnMenu.before(...tools);
      b.mobileBar.hidden = !mobile;
    }
  }

  function syncViewportLabel(b) {
    const isResp = b.viewportMode === 'responsive';
    const label = isResp ? 'Responsive' : 'Fit';
    if (b.btnViewport) {
      setIcon(b.btnViewport, isResp ? 'phone' : 'desk',
        isResp ? 'Phone layout: tap for desktop' : 'Desktop layout: tap for phone');
      b.btnViewport.dataset.viewportMode = b.viewportMode;
      b.btnViewport.setAttribute('aria-pressed', String(isResp));
    }
    if (b.menuVpBtn) b.menuVpBtn.textContent = `Viewport: ${label}`;
  }

  function syncDownloadsBadge(b) {
    if (!b.btnDownloads) return;
    const count = b.downloads.size;
    b.badge.hidden = !count;
    b.badge.textContent = count ? String(count) : '';
    b.btnDownloads.setAttribute('aria-label', count ? `Downloads (${count})` : 'Downloads');
    b.btnDownloads.setAttribute('aria-expanded', String(Boolean(b.dlOpen)));
    b.btnDownloads.classList.toggle('browser-btn-on', Boolean(b.dlOpen));
  }

  function renderDownloads(entry, b, sessionOf, actions) {
    const drawer = b.dlDrawer;
    if (!drawer) return;
    drawer.textContent = '';
    const items = [...b.downloads.values()].sort((a, c) => (Number(c.timestamp) || 0) - (Number(a.timestamp) || 0));
    if (!items.length) {
      const empty = document.createElement('div');
      empty.className = 'browser-muted';
      empty.textContent = 'No downloads yet.';
      drawer.append(empty);
      syncDownloadsBadge(b);
      return;
    }
    const session = sessionOf(entry.id);
    for (const d of items) {
      const row = document.createElement('div');
      row.className = 'browser-dl-row';
      row.dataset.dlId = d.dlId;
      const meta = document.createElement('div');
      meta.className = 'browser-dl-meta';
      const name = document.createElement('strong');
      name.className = d.state === 'completed' ? 'browser-dl-ok' : '';
      const sz = d.totalBytes > 0 ? d.totalBytes : d.receivedBytes;
      name.textContent = `${d.filename || 'download'} · ${formatBytes(sz)}`;
      const pill = document.createElement('span');
      pill.className = `browser-pill${d.state === 'completed' ? '' : ' browser-pill-done'}`;
      pill.textContent = d.state === 'completed' ? 'Ready' : (d.state === 'canceled' ? 'Canceled' : 'Downloading');
      meta.append(name, pill);

      const acts = document.createElement('div');
      acts.className = 'browser-dl-acts';
      if (d.state === 'completed') {
        const save = document.createElement('a');
        save.className = 'browser-btn browser-dl-save';
        save.href = downloadHref(entry.id, d.dlId, session);
        save.download = d.filename || 'download';
        save.textContent = 'Save to device';
        acts.append(save);
      }
      if (d.hostPath) {
        const copy = mkBtn('Copy host path', 'browser-btn browser-dl-copy');
        copy.addEventListener('click', () => {
          const clip = window.navigator && window.navigator.clipboard;
          if (!clip || typeof clip.writeText !== 'function') {
            actions.showNotice && actions.showNotice('Clipboard unavailable. Host path: ' + d.hostPath, entry.id);
            return;
          }
          clip.writeText(d.hostPath).then(
            () => actions.showNotice && actions.showNotice(`Copied host path: ${d.hostPath}`, entry.id),
            () => actions.showNotice && actions.showNotice('Could not copy host path.', entry.id, true),
          );
        });
        acts.append(copy);
      }
      row.append(meta, acts);
      drawer.append(row);
    }
    syncDownloadsBadge(b);
  }

  function applyDownloadEvent(entry, b, raw, sessionOf, actions) {
    if (!raw || typeof raw !== 'object') return;
    const dlId = String(raw.dlId || raw.guid || '').trim();
    if (!dlId) return;
    const prev = b.downloads.get(dlId) || {};
    b.downloads.set(dlId, {
      ...prev,
      ...raw,
      dlId,
      filename: raw.filename || raw.suggestedFilename || prev.filename || 'download',
      state: raw.state || prev.state || 'inProgress',
    });
    if (b.dlOpen || raw.state === 'completed') {
      b.dlOpen = true;
      if (b.dlDrawer) b.dlDrawer.hidden = false;
    }
    renderDownloads(entry, b, sessionOf, actions);
  }

  function setDownloads(entry, b, entries, sessionOf, actions) {
    b.downloads.clear();
    for (const item of Array.isArray(entries) ? entries : []) {
      if (!item || typeof item !== 'object') continue;
      const dlId = String(item.dlId || item.guid || '').trim();
      if (!dlId) continue;
      b.downloads.set(dlId, { ...item, dlId, filename: item.filename || item.suggestedFilename || 'download' });
    }
    renderDownloads(entry, b, sessionOf, actions);
  }

  function showAgentChip(entry, b, rawUrl, state) {
    if (!b || !b.chipBar || b.open) return false;
    if (!isNarrowOrSplit(window, state)) return false;
    const url = String(rawUrl || '').trim();
    if (!url || url === 'about:blank' || b.chipDismissedUrl === url) return false;
    b.chipUrl = url;
    const host = shortHost(url);
    b.chipText.textContent = '';
    b.chipText.append('Agent opened ');
    const code = document.createElement('span');
    code.className = 'browser-mono';
    code.textContent = host;
    b.chipText.append(code);
    b.chipBar.hidden = false;
    return true;
  }

  function hideAgentChip(b, dismiss) {
    if (!b || !b.chipBar) return;
    if (dismiss && b.chipUrl) b.chipDismissedUrl = b.chipUrl;
    b.chipBar.hidden = true;
  }

  function bindTouchGestures(b, send, markActive) {
    const inputApi = window.DASH_TERM_BROWSER_INPUT;
    const canvas = b.canvas;
    if (!canvas) return;
    let single = null;
    let pinch = null;

    const stopMomentum = () => {
      if (b.momentumRaf !== null) {
        if (typeof window.cancelAnimationFrame === 'function') window.cancelAnimationFrame(b.momentumRaf);
        b.momentumRaf = null;
      }
    };
    const rectOf = () => (typeof canvas.getBoundingClientRect === 'function' ? canvas.getBoundingClientRect() : null);
    const unscaledSize = () => unscaledCanvasSize(b, 390, 600);
    const metaOf = () => (b.renderer ? b.renderer.getMeta() : null);
    const coords = (t) => (inputApi && typeof inputApi.mapCanvasCoords === 'function'
      ? inputApi.mapCanvasCoords(t.clientX || 0, t.clientY || 0, rectOf(), metaOf())
      : { x: t.clientX || 0, y: t.clientY || 0 });

    const startMomentum = (vx, vy, pt) => {
      stopMomentum();
      if (typeof window.requestAnimationFrame !== 'function') return;
      let curVx = vx;
      let curVy = vy;
      const step = () => {
        curVx *= MOMENTUM_FRICTION;
        curVy *= MOMENTUM_FRICTION;
        if (Math.hypot(curVx, curVy) < MOMENTUM_MIN_V) {
          b.momentumRaf = null;
          return;
        }
        send({ type: 'mouse', event: 'wheel', x: pt.x, y: pt.y, deltaX: -curVx * 16, deltaY: -curVy * 16, modifiers: 0 });
        b.momentumRaf = window.requestAnimationFrame(step);
      };
      b.momentumRaf = window.requestAnimationFrame(step);
    };

    canvas.addEventListener('touchstart', (ev) => {
      if (b.annotating) return;
      stopMomentum();
      markActive();
      const touches = ev.touches || [];
      if (touches.length === 2) {
        single = null;
        const t0 = touches[0];
        const t1 = touches[1];
        pinch = {
          dist: Math.max(1, touchDist(t0, t1)),
          midX: ((t0.clientX || 0) + (t1.clientX || 0)) / 2,
          midY: ((t0.clientY || 0) + (t1.clientY || 0)) / 2,
          startScale: b.zoom.scale,
          startTx: b.zoom.tx,
          startTy: b.zoom.ty,
        };
        if (ev.cancelable) ev.preventDefault();
        return;
      }
      if (touches.length === 1) {
        pinch = null;
        const t = touches[0];
        single = {
          startX: t.clientX || 0, startY: t.clientY || 0,
          lastX: t.clientX || 0, lastY: t.clientY || 0,
          lastT: Date.now(), vx: 0, vy: 0, moved: false,
          startTx: b.zoom.tx, startTy: b.zoom.ty,
        };
      }
    }, { passive: false });

    canvas.addEventListener('touchmove', (ev) => {
      if (b.annotating) return;
      const touches = ev.touches || [];
      if (pinch && touches.length >= 2) {
        if (ev.cancelable) ev.preventDefault();
        const t0 = touches[0];
        const t1 = touches[1];
        const dist = Math.max(1, touchDist(t0, t1));
        const midX = ((t0.clientX || 0) + (t1.clientX || 0)) / 2;
        const midY = ((t0.clientY || 0) + (t1.clientY || 0)) / 2;
        const size = unscaledSize();
        b.zoom = clampZoomTransform(
          pinch.startTx + (midX - pinch.midX),
          pinch.startTy + (midY - pinch.midY),
          pinch.startScale * (dist / pinch.dist),
          size.width,
          size.height,
        );
        applyCanvasTransform(b);
        return;
      }
      if (!single || touches.length !== 1) return;
      const t = touches[0];
      const now = Date.now();
      const dx = (t.clientX || 0) - single.lastX;
      const dy = (t.clientY || 0) - single.lastY;
      const totalDist = Math.hypot((t.clientX || 0) - single.startX, (t.clientY || 0) - single.startY);
      if (totalDist > TAP_MOVE_PX) single.moved = true;
      if (!single.moved) return;
      if (ev.cancelable) ev.preventDefault();
      if (b.zoom.scale > 1.02) {
        const size = unscaledSize();
        b.zoom = clampZoomTransform(
          single.startTx + ((t.clientX || 0) - single.startX),
          single.startTy + ((t.clientY || 0) - single.startY),
          b.zoom.scale, size.width, size.height,
        );
        applyCanvasTransform(b);
      } else {
        const pt = coords(t);
        send({ type: 'mouse', event: 'wheel', x: pt.x, y: pt.y, deltaX: -dx, deltaY: -dy, modifiers: 0 });
      }
      const dt = Math.max(1, now - single.lastT);
      single.vx = dx / dt;
      single.vy = dy / dt;
      single.lastX = t.clientX || 0;
      single.lastY = t.clientY || 0;
      single.lastT = now;
    }, { passive: false });

    const endTouch = (ev) => {
      if (b.annotating) return;
      const remaining = (ev.touches || []).length;
      if (pinch && remaining < 2) {
        pinch = null;
        return;
      }
      if (!single || remaining > 0) return;
      const st = single;
      single = null;
      const changed = (ev.changedTouches && ev.changedTouches[0]) || { clientX: st.lastX, clientY: st.lastY };
      const pt = coords(changed);
      if (!st.moved) {
        send({ type: 'mouse', event: 'down', x: pt.x, y: pt.y, button: 'left', clickCount: 1, modifiers: 0 });
        send({ type: 'mouse', event: 'up', x: pt.x, y: pt.y, button: 'left', clickCount: 1, modifiers: 0 });
      } else if (b.zoom.scale <= 1.02 && Math.hypot(st.vx, st.vy) >= MOMENTUM_MIN_V) {
        startMomentum(st.vx, st.vy, pt);
      }
    };
    canvas.addEventListener('touchend', endTouch, { passive: true });
    canvas.addEventListener('touchcancel', () => { single = null; pinch = null; stopMomentum(); }, { passive: true });
    b.stopTouchMomentum = stopMomentum;
    b.resetZoom = () => {
      stopMomentum();
      single = null;
      pinch = null;
      b.zoom = { tx: 0, ty: 0, scale: 1 };
      applyCanvasTransform(b);
    };
  }

  function bindKeyboardProxy(b, send, markActive) {
    const proxy = b.kbdProxy;
    if (!proxy) return;
    const inputApi = window.DASH_TERM_BROWSER_INPUT;
    const isMac = inputApi ? inputApi.isMacPlatform(window) : false;

    const sendKey = (key, code, keyCode) => {
      send({ type: 'key', event: 'down', key, code, text: '', modifiers: 0, keyCode });
      send({ type: 'key', event: 'up', key, code, text: '', modifiers: 0, keyCode });
    };

    proxy.addEventListener('focus', () => {
      b.kbdFocused = true;
      if (b.btnKbd) b.btnKbd.classList.add('browser-btn-on');
    });
    proxy.addEventListener('blur', () => {
      b.kbdFocused = false;
      b.kbdComposing = false;
      if (b.btnKbd) b.btnKbd.classList.remove('browser-btn-on');
    });
    proxy.addEventListener('compositionstart', () => {
      b.kbdComposing = true;
    });
    proxy.addEventListener('compositionend', (ev) => {
      b.kbdComposing = false;
      const text = (ev && typeof ev.data === 'string' ? ev.data : '') || proxy.value || '';
      proxy.value = '';
      if (text) {
        markActive();
        send({ type: 'insertText', text });
      }
    });
    proxy.addEventListener('beforeinput', (ev) => {
      if (b.kbdComposing) return;
      const t = ev && ev.inputType;
      if (t === 'deleteContentBackward') {
        ev.preventDefault();
        markActive();
        sendKey('Backspace', 'Backspace', 8);
      } else if (t === 'insertLineBreak' || t === 'insertParagraph') {
        ev.preventDefault();
        markActive();
        sendKey('Enter', 'Enter', 13);
      }
    });
    proxy.addEventListener('input', (ev) => {
      if (b.kbdComposing || (ev && ev.isComposing)) return;
      const text = proxy.value || (ev && typeof ev.data === 'string' ? ev.data : '');
      proxy.value = '';
      if (text) {
        markActive();
        send({ type: 'insertText', text });
      }
    });
    proxy.addEventListener('keydown', (ev) => {
      if (b.kbdComposing || ev.isComposing) return;
      if (inputApi && inputApi.isFocusEscapeKey(ev)) return;
      if (ev.key === 'Backspace' || ev.key === 'Enter' || ev.key === 'Tab' || ev.key === 'Escape'
          || ev.key === 'Delete' || String(ev.key || '').startsWith('Arrow')) {
        const mapped = inputApi ? inputApi.mapKeyEvent(ev, isMac) : null;
        if (!mapped) return;
        ev.preventDefault();
        ev.stopPropagation();
        markActive();
        send(mapped);
        send({ ...mapped, event: 'up' });
      }
    });
    proxy.addEventListener('paste', (ev) => {
      ev.preventDefault();
      ev.stopPropagation();
      const text = ev.clipboardData && typeof ev.clipboardData.getData === 'function'
        ? ev.clipboardData.getData('text/plain')
        : '';
      proxy.value = '';
      if (text) {
        markActive();
        send({ type: 'insertText', text });
      }
    });
  }

  function focusKeyboardSync(b) {
    if (!b || !b.kbdProxy) return;
    // Focus synchronously inside the user gesture so iOS Safari opens the soft keyboard.
    if (window.DASH_FOCUS && typeof window.DASH_FOCUS.focusQuiet === 'function') {
      window.DASH_FOCUS.focusQuiet(b.kbdProxy);
    }
  }

  async function uploadChooserFiles(entry, b, files, state, send, actions) {
    const chooser = b.pendingChooser;
    if (!chooser || !files || !files.length) return;
    const picked = Array.from(files);
    const isAlive = () => (
      !entry.disposed
      && state.tabs.get(entry.id) === entry
      && state.unlocked
      && !state.unloading
      && b.pendingChooser === chooser
    );
    const uploaded = [];
    try {
      for (const file of picked) {
        if (!isAlive()) return;
        const res = await window.fetch(`/api/terms/${encodeURIComponent(entry.id)}/upload`, {
          method: 'POST',
          headers: {
            'Content-Type': 'application/octet-stream',
            'X-File-Name': encodeURIComponent(file.name || 'upload.bin'),
          },
          body: file,
        });
        if (!isAlive()) return;
        if (!res || !res.ok) {
          const msg = res ? await res.text().catch(() => '') : '';
          throw new Error(msg || `Upload failed (${res ? res.status : 'network'})`);
        }
        const data = await res.json();
        if (!isAlive()) return;
        if (!data || typeof data.path !== 'string' || !data.path) {
          throw new Error('Upload returned no saved path.');
        }
        const uploadApi = window.DASH_TERM_UPLOAD;
        uploaded.push(uploadApi && typeof uploadApi.validateUploadPath === 'function'
          ? uploadApi.validateUploadPath(data.path)
          : data.path);
      }
      if (!isAlive()) return;
      send({ type: 'fileChooserResult', backendNodeId: chooser.backendNodeId, files: uploaded });
      b.pendingChooser = null;
      if (b.chooserBar) b.chooserBar.hidden = true;
      if (actions.showNotice) {
        actions.showNotice(`Uploaded ${uploaded.length} file${uploaded.length === 1 ? '' : 's'} to page.`, entry.id);
      }
    } finally {
      if (b.fileInput && (!b.pendingChooser || b.pendingChooser === chooser)) {
        b.fileInput.value = '';
      }
    }
  }

  function handleFileChooser(b, msg) {
    if (!b || !b.chooserBar || !b.fileInput) return;
    if (!msg || !msg.open) {
      b.pendingChooser = null;
      b.chooserBar.hidden = true;
      return;
    }
    b.pendingChooser = {
      backendNodeId: Number(msg.backendNodeId) || 0,
      mode: String(msg.mode || 'selectSingle'),
    };
    b.fileInput.multiple = b.pendingChooser.mode === 'selectMultiple';
    b.chooserText.textContent = b.fileInput.multiple ? 'Page requested files' : 'Page requested a file';
    b.chooserBar.hidden = false;
  }

  function toggleViewportMode(b, send) {
    b.viewportMode = b.viewportMode === 'responsive' ? 'fit' : 'responsive';
    syncViewportLabel(b);
    sendViewport(b, send);
  }

  function sendViewport(b, send) {
    const message = { type: 'viewport', mode: b.viewportMode };
    if (b.viewportMode === 'responsive') {
      // Read unscaled layout size before resetting zoom so scaled getBoundingClientRect() cannot leak.
      const size = unscaledCanvasSize(b, window.innerWidth || 390, window.innerHeight || 844);
      message.width = Math.max(320, Math.round(size.width));
      message.height = Math.max(320, Math.round(size.height));
      message.mobile = message.width < 768;
    }
    if (typeof b.resetZoom === 'function') b.resetZoom();
    b.viewportPending = !send(message);
  }

  function bindTouchControls(entry, b, { state, actions, send, markActive, openBrowser, sessionOf }) {
    bindTouchGestures(b, send, markActive);
    bindKeyboardProxy(b, send, markActive);

    b.chipOpen.addEventListener('click', () => {
      hideAgentChip(b, false);
      openBrowser(entry, { stealFocus: false });
    });
    b.chipClose.addEventListener('click', () => hideAgentChip(b, true));
    b.btnViewport.addEventListener('click', () => toggleViewportMode(b, send));
    b.menuVpBtn.addEventListener('click', () => { b.menuPop.hidden = true; toggleViewportMode(b, send); });

    b.btnKbd.addEventListener('click', () => focusKeyboardSync(b));
    b.btnPaste.addEventListener('click', () => {
      const clip = window.navigator && window.navigator.clipboard;
      if (!clip || typeof clip.readText !== 'function') {
        if (actions.showNotice) actions.showNotice('Clipboard read is unavailable here. Use the keyboard to paste.', entry.id, true);
        return;
      }
      clip.readText().then(
        (text) => {
          if (entry.disposed || state.tabs.get(entry.id) !== entry || !state.unlocked || state.unloading) return;
          if (text) send({ type: 'insertText', text });
        },
        () => {
          if (actions.showNotice) actions.showNotice('Could not read clipboard. Allow paste permission or use Keyboard.', entry.id, true);
        },
      );
    });
    b.btnDownloads.addEventListener('click', () => {
      b.dlOpen = !b.dlOpen;
      b.dlDrawer.hidden = !b.dlOpen;
      if (b.dlOpen && b.connected) send({ type: 'downloads' });
      renderDownloads(entry, b, sessionOf, actions);
    });

    b.btnUploadToPage.addEventListener('click', () => {
      // Synchronous click preserves iOS user activation for <input type="file">.
      b.fileInput.click();
    });
    b.btnChooserCancel.addEventListener('click', () => {
      const chooser = b.pendingChooser;
      b.pendingChooser = null;
      b.chooserBar.hidden = true;
      b.fileInput.value = '';
      if (chooser) send({ type: 'fileChooserResult', backendNodeId: chooser.backendNodeId, files: [] });
    });
    b.fileInput.addEventListener('change', () => {
      const files = b.fileInput.files;
      if (!files || !files.length) return;
      uploadChooserFiles(entry, b, files, state, send, actions).catch((err) => {
        if (actions.showNotice) actions.showNotice(err && err.message ? err.message : 'File upload failed.', entry.id, true);
      });
    });

    renderDownloads(entry, b, sessionOf, actions);
  }

  window.DASH_TERM_BROWSER_TOUCH = Object.freeze({
    MIN_ZOOM,
    MAX_ZOOM,
    isNarrowOrSplit,
    isMobileViewport,
    isCellularOrSlow,
    streamQualityProfile,
    formatBytes,
    shortHost,
    downloadHref,
    clampZoomTransform,
    mkBtn, icon, iconBtn, setIcon, layoutControls,
    buildAnnotBar, buildTouchDom,
    bindTouchControls,
    applyDownloadEvent,
    setDownloads,
    renderDownloads,
    showAgentChip,
    hideAgentChip,
    handleFileChooser,
    focusKeyboardSync,
    toggleViewportMode,
    sendViewport,
  });
})();
