// SPDX-License-Identifier: Apache-2.0
// A waiting card's screenshots on Needs you (panels/needs.js, which asks for them by name: DASH_APP.use), above its
// Approve: the project's own screenshots of the change (its shots: keepshots(), conveyor/lib/push.sh), each with its
// Before screenshot of the card's base commit when one was taken (beforeFile and baseCommit: beforeshots()), or paired
// by its name with the project's own Before screenshot (pairShots()).
(() => {
  'use strict';
  // Each file is named by its content, so it is read by that name only; a commit is a full hash.
  const SHOT = /^[0-9a-f]{40,64}\.(png|jpg|gif|webp)$/, COMMIT = /^[0-9a-f]{40,64}$/;
  // The screenshots of card c, only while they were kept for its kept patch as it is now (shots.patch is the card's
  // patch): an image of an older patch of the card is not shown as the current one. {base, list}: base is the commit
  // its Before screenshots show (null with none), and each of list is {file, caption, before}: before is its Before
  // image, null where none was taken, its name is not of a kept file, or the base commit is not given, as an image
  // with no commit could show any earlier main.
  function shotsOf(c) {
    const s = c && c.shots;
    if (!s || typeof s !== 'object' || typeof c.patch !== 'string' || c.patch === '' || s.patch !== c.patch || !Array.isArray(s.shots)) return { base: null, list: [] };
    const base = typeof s.baseCommit === 'string' && COMMIT.test(s.baseCommit) ? s.baseCommit : null;
    const list = s.shots.filter((x) => x && typeof x.file === 'string' && SHOT.test(x.file)).map((x) => ({
      file: x.file,
      caption: typeof x.caption === 'string' && x.caption ? x.caption : x.file,
      before: base && typeof x.beforeFile === 'string' && SHOT.test(x.beforeFile) ? x.beforeFile : null,
    }));
    return { base: list.some((x) => x.before) ? base : null, list };
  }
  // The side (before or after) and the pair key of a screenshot by its path in the folder (its caption): a name
  // <name>.before.<ext> or <name>.after.<ext>, or a file under a folder before/ or after/. null for any other path.
  const SUFFIX = /^(.+)\.(before|after)(\.(?:png|jpe?g|gif|webp))$/i, FOLDER = /^((?:.*\/)?)(before|after)\/(.+)$/i;
  function sideOf(path) {
    let m = SUFFIX.exec(path);
    if (m) return { side: m[2].toLowerCase(), key: m[1] + m[3], via: 'suffix (.before / .after)' };
    m = FOLDER.exec(path);
    return m ? { side: m[2].toLowerCase(), key: m[1] + m[3], via: 'folder (before/ + after/)' } : null;
  }
  // The screenshots of shotsOf()'s list as groups, in the order of their first screenshot. A group is {pair: false,
  // shot} or {pair: true, name, via, before, after, same}: via is how the two were paired, before and after are {file,
  // caption}, and same is true when the two files are one image (each file is named by its content), as the change
  // shows no visible change there. A
  // screenshot with a Before one of the base commit (before) is a pair of its own; the others pair by their paths
  // (sideOf()). keepshots() keeps at most 8 files, so at most 4 such pairs. A second screenshot for a side that is
  // already taken, and a side with no other, each stay a single screenshot: none is dropped. A file name not of a kept
  // file (SHOT) is not shown.
  function pairShots(list) {
    const slots = [], keys = new Map(), one = (x) => ({ file: x.file, caption: x.caption });
    for (const x of Array.isArray(list) ? list : []) {
      if (!x || typeof x.file !== 'string' || !SHOT.test(x.file)) continue;
      const own = typeof x.before === 'string' && SHOT.test(x.before), k = own ? null : sideOf(String(x.caption || ''));
      if (own) slots.push({ pair: true, name: x.caption, via: 'Option B (beforeFile)', before: { file: x.before, caption: x.caption }, after: one(x) });
      else if (!k || (keys.has(k.key) && keys.get(k.key)[k.side])) slots.push({ pair: false, shot: one(x) });
      else if (keys.has(k.key)) keys.get(k.key)[k.side] = one(x);
      else { const b = { key: k.key, via: k.via, [k.side]: one(x) }; keys.set(k.key, b); slots.push(b); }
    }
    return slots.map((s) => {
      if ('pair' in s) return s.pair ? { ...s, same: s.before.file === s.after.file } : s;
      if (!s.before || !s.after) return { pair: false, shot: s.before || s.after };
      return { pair: true, name: s.key, via: s.via, before: s.before, after: s.after, same: s.before.file === s.after.file };
    });
  }
  // The screenshots of card c drawn into its row li at each refresh, above its Approve: the row is kept. Each image
  // comes from the page's own server (GET /shot), which reads it from the card's kept folder on Conveyor's host.
  function shotsIn(li, c, ctx) {
    const h = ctx.h, { base, list } = shotsOf(c), old = li.querySelector(':scope > .yes-shots'), sig = JSON.stringify([c.repo, c.card, base, list]);
    if (old && old.dataset.sig === sig) return;
    if (old) old.remove();
    if (!list.length) return;
    const box = h('div', 'yes-shots'), ul = h('ul', 'shots');
    box.dataset.sig = sig;
    box.append(h('p', 'row-meta', `Screenshots from your project's run of this change (${list.length}):`));
    if (base) box.append(ctx.text.fill(h('p', 'row-meta'), `Each Before screenshot that Conveyor took shows the base commit \`${base.slice(0, 12)}\`, the main that the card was built on.`, null, new Set(), 'why'));
    const srcOf = (file) => `shot?${new URLSearchParams({ repo: c.repo, card: c.card, file })}`;
    const fig = (file, cap, label) => {
      const src = srcOf(file);
      const f = h('figure'), a = h('a'), img = h('img');
      a.href = src; a.target = '_blank'; a.rel = 'noopener';
      img.src = src; img.alt = label ? `${label}: ${cap}` : cap; img.loading = 'lazy';
      a.append(img);
      f.append(a, h('figcaption', null, label ? `${label}: ${cap}` : cap));
      return f;
    };
    ul.append(...pairShots(list).map((g) => {
      if (g.pair) return pairEl(h, c, ctx, g, fig, srcOf, box);
      const item = h('li', 'shot');
      // On a page with an overlay slot (index.html) a single screenshot opens its dialog (view()), as the mockup draws it.
      item.append(window.CT_OVERLAYS ? thumb(h, srcOf(g.shot.file), g.shot.caption, (b) => view(h, c, ctx, g.shot, srcOf, box, b)) : fig(g.shot.file, g.shot.caption, ''));
      return item;
    }));
    box.append(ul);
    li.querySelector(':scope > .yes').before(box);
  }
  // ---- pure rules for Compare & annotations (tested in dashboard-view.ct2-shots.test.mjs) ----
  const COORD_MAX = 10000;
  const clamp = (v, lo, hi) => Math.max(lo, Math.min(hi, v));
  // Reuse diff-notes.js canonical formatter (which guards non-finite inputs) without duplicating it.
  const fmtPct = (v) => {
    const fn = window.DASH_APP.use('diff-notes', null)?.rules?.fmtPct;
    if (typeof fn !== 'function') throw new Error('diff-notes rules.fmtPct is not loaded');
    return fn(v);
  };

  // Actual drawn image box inside an <img> rect, excluding letterbox gutters under object-fit: contain.
  function drawnImageRect(rect, natW, natH, objectFit = 'contain') {
    if (!rect || !(rect.width > 0) || !(rect.height > 0)) return null;
    if (objectFit !== 'contain' || !(natW > 0) || !(natH > 0)) {
      return { left: rect.left, top: rect.top, width: rect.width, height: rect.height };
    }
    const natRatio = natW / natH;
    const boxRatio = rect.width / rect.height;
    if (natRatio > boxRatio) {
      const dh = rect.width / natRatio;
      return { left: rect.left, top: rect.top + (rect.height - dh) / 2, width: rect.width, height: dh };
    }
    if (natRatio < boxRatio) {
      const dw = rect.height * natRatio;
      return { left: rect.left + (rect.width - dw) / 2, top: rect.top, width: dw, height: rect.height };
    }
    return { left: rect.left, top: rect.top, width: rect.width, height: rect.height };
  }

  // Map client pointer coordinates into normalized integer 0..10000 coordinates inside imgRect.
  // Returns null when outside imgRect (such as letterbox gutters) unless clampInside is true.
  function toNormPoint(clientX, clientY, imgRect, clampInside = false) {
    if (!imgRect || !(imgRect.width > 0) || !(imgRect.height > 0)) return null;
    const rx = (clientX - imgRect.left) / imgRect.width;
    const ry = (clientY - imgRect.top) / imgRect.height;
    if (!clampInside && (rx < 0 || rx > 1 || ry < 0 || ry > 1)) return null;
    return { x: Math.round(clamp(rx, 0, 1) * COORD_MAX), y: Math.round(clamp(ry, 0, 1) * COORD_MAX) };
  }

  function boxFromCorners(a, b) {
    const x1 = clamp(Math.round(a.x), 0, COORD_MAX);
    const y1 = clamp(Math.round(a.y), 0, COORD_MAX);
    const x2 = clamp(Math.round(b.x), 0, COORD_MAX);
    const y2 = clamp(Math.round(b.y), 0, COORD_MAX);
    return { x: Math.min(x1, x2), y: Math.min(y1, y2), w: Math.abs(x2 - x1), h: Math.abs(y2 - y1) };
  }

  function resizeBox(box, corner, pt) {
    const anchor = {
      x: corner.includes('w') ? box.x + box.w : box.x,
      y: corner.includes('n') ? box.y + box.h : box.y,
    };
    const next = boxFromCorners(anchor, pt);
    return { x: next.x, y: next.y, w: Math.max(1, next.w), h: Math.max(1, next.h) };
  }

  function nudgeMark(mark, dx, dy) {
    if (mark.kind === 'box') {
      return { x: clamp(mark.x + dx, 0, COORD_MAX - mark.w), y: clamp(mark.y + dy, 0, COORD_MAX - mark.h) };
    }
    return { x: clamp(mark.x + dx, 0, COORD_MAX), y: clamp(mark.y + dy, 0, COORD_MAX) };
  }

  function dimensionMismatch(beforeW, beforeH, afterW, afterH) {
    if (!(beforeW > 0 && beforeH > 0 && afterW > 0 && afterH > 0)) {
      return { mismatch: false, pending: true, reason: '' };
    }
    if (beforeW === afterW && beforeH === afterH) {
      return { mismatch: false, pending: false, reason: '' };
    }
    return {
      mismatch: true,
      pending: false,
      reason: `Opacity comparison is unavailable because image dimensions differ (Before ${beforeW}×${beforeH}, After ${afterW}×${afterH}).`,
    };
  }

  // A pair of screenshots (pairShots()) as one item, as the mockup draws it: its name, a Before / After chip, "No
  // visible change" when the two are one image, a Compare button and the Before and After images side by side, each
  // of which opens Compare too. Compare is a modal of the page's overlay slot (CT_OVERLAYS, index.html): on a page with
  // none, the pair has no Compare and each image is a link to the image.
  function pairEl(h, c, ctx, g, fig, srcOf, box) {
    const item = h('li', 'shot shot-pair'), head = h('div', 'shot-head'), side = h('div', 'shot-side');
    head.append(h('code', 'shot-name', g.name), h('span', 'chip chip-info', 'Before / After'));
    if (g.same) head.append(h('span', 'chip chip-warn', 'No visible change'));
    item.append(head, side);
    if (!window.CT_OVERLAYS) { side.append(fig(g.before.file, g.before.caption, 'Before'), fig(g.after.file, g.after.caption, 'After')); return item; }
    const opener = (b) => compare(h, c, ctx, g, srcOf, box, b);
    const open = h('button', 'btn btn-quiet', 'Compare');
    open.type = 'button'; open.setAttribute('aria-haspopup', 'dialog'); open.addEventListener('click', () => opener(open));
    head.append(open);
    for (const [label, s] of [['Before', g.before], ['After', g.after]]) side.append(thumb(h, srcOf(s.file), `${label}: ${s.caption}`, opener));
    return item;
  }
  // A screenshot as a button that opens a dialog (open(button)), its text under it.
  function thumb(h, src, text, open) {
    const f = h('figure'), b = h('button', 'shot-thumb'), img = h('img');
    b.type = 'button'; b.setAttribute('aria-haspopup', 'dialog'); b.addEventListener('click', () => open(b));
    img.src = src; img.alt = text; img.loading = 'lazy';
    b.append(img);
    f.append(b, h('figcaption', null, text));
    return f;
  }
  // A dialog of the row's screenshots, wide, one at a time (#shot-compare), in the page's one overlay slot
  // (CT_OVERLAYS.dialog: Esc and Done close it and give the focus back to the control that opened it), with its title
  // (label names it), its body and its files above Done. Once the row's screenshot box leaves the page (a refresh found
  // them stale, or the card left Needs you), the dialog closes and goes.
  function sheet(h, box, from, title, label, body, files, onCleanup) {
    const OV = window.CT_OVERLAYS, doc = box.ownerDocument, was = doc.getElementById('shot-compare');
    if (was) was.remove();
    const card = h('div', 'modal-card wide shot-compare'), head = h('header', 'sheet-head'), foot = h('footer', 'sheet-foot');
    card.id = 'shot-compare';
    card.setAttribute('role', 'dialog'); card.setAttribute('aria-modal', 'true'); card.setAttribute('aria-label', label);
    const done = h('button', 'btn btn-quiet', 'Done');
    done.type = 'button';
    done.addEventListener('click', () => OV.close(true));
    head.append(h('h2', null, title));
    foot.append(h('span', 'shot-files', files), done);
    card.append(head, body, foot);
    OV.dialog(card, 'modal', null, from);
    const watch = new window.MutationObserver(() => {
      if (box.isConnected && card.isConnected && !card.hidden) return;
      watch.disconnect();
      if (typeof onCleanup === 'function') onCleanup();
      if (OV.shows(card)) OV.close(false);
      card.remove();
    });
    watch.observe(doc.body, { childList: true, subtree: true });
    watch.observe(card, { attributes: true, attributeFilter: ['hidden'] });
    return card;
  }
  const setBoxStyle = (el, b) => {
    el.style.left = `${b.x / 100}%`;
    el.style.top = `${b.y / 100}%`;
    el.style.width = `${b.w / 100}%`;
    el.style.height = `${b.h / 100}%`;
  };
  const setPinStyle = (el, p) => {
    el.style.left = `${p.x / 100}%`;
    el.style.top = `${p.y / 100}%`;
  };
  function imgFitOf(img) {
    try { return (window.getComputedStyle && window.getComputedStyle(img).objectFit) || 'contain'; } catch { return 'contain'; }
  }
  function imgBox(img) {
    const r = img.getBoundingClientRect();
    return drawnImageRect(r, img.naturalWidth, img.naturalHeight, imgFitOf(img));
  }
  // Shared annotation session controller mounted inside Compare and single-shot dialogs.
  function createAnnotator(h, c, ctx, onExternalChange) {
    const DN = window.DASH_APP.use('diff-notes', null);
    const patchSha = (c && typeof c.patch === 'string') ? c.patch : '';
    const draft = (DN && typeof DN.getDraft === 'function' && c)
      ? DN.getDraft(c.repo, c.card, patchSha)
      : { notes: [], nextId: 1, sel: null, editingId: null, editorText: '', customText: '', publicComment: false, stale: null, status: null, busy: false };
    const state = {
      tool: 'pan',
      selectedId: null,
      pending: null,     // { kind: 'pin'|'box', file, caption, side, x, y, w?, h?, text: '' }
      corner1: null,     // { file, caption, side, x, y }
      dragging: null,    // { file, caption, side, anchor, img, moved, ghost }
      ghostRect: null,
      surfaces: [],
    };
    const composerHost = h('div', 'shot-composer-host');
    const trayHost = h('div', 'shot-tray-host');
    const toolGroup = h('div', 'rules-seg shot-tools');
    toolGroup.setAttribute('role', 'group');
    toolGroup.setAttribute('aria-label', 'Annotation tool');

    const notify = () => {
      syncAll();
      if (typeof onExternalChange === 'function') onExternalChange();
    };
    const setTool = (t) => {
      state.tool = t;
      if (t !== 'box') { state.corner1 = null; state.dragging = null; state.ghostRect = null; }
      for (const b of toolGroup.children) b.setAttribute('aria-pressed', String(b.dataset.tool === t));
      syncAll();
    };
    for (const [k, label] of [['pan', 'Pan'], ['pin', 'Pin'], ['box', 'Box']]) {
      const b = h('button', 'btn rules-tog', label);
      b.type = 'button'; b.dataset.tool = k; b.setAttribute('aria-pressed', String(k === 'pan'));
      b.addEventListener('click', () => setTool(k));
      toolGroup.append(b);
    }

    let endActiveDrag = null;
    const cancelPending = () => {
      const had = Boolean(state.pending || state.corner1 || state.dragging);
      if (endActiveDrag) endActiveDrag();
      state.pending = null;
      state.corner1 = null;
      state.dragging = null;
      state.ghostRect = null;
      if (had) syncAll();
      return had;
    };

    const removeMark = (id) => {
      draft.notes = draft.notes.filter((x) => x.id !== id);
      if (state.selectedId === id) state.selectedId = null;
      if (draft.editingId === id) { draft.editingId = null; draft.editorText = ''; }
      notify();
    };

    const renderComposer = () => {
      composerHost.replaceChildren();
      if (state.corner1 && !state.pending) {
        const bar = h('div', 'shot-pending-bar');
        bar.append(
          h('span', 'chip chip-warn', `Corner 1 set (${fmtPct(state.corner1.x)}, ${fmtPct(state.corner1.y)}). Tap opposite corner.`),
        );
        const cancel = h('button', 'btn btn-quiet shot-cancel', 'Cancel');
        cancel.type = 'button'; cancel.addEventListener('click', () => cancelPending());
        bar.append(cancel);
        composerHost.append(bar);
        return;
      }
      if (!state.pending) return;
      const p = state.pending;
      const box = h('div', 'dn-editor shot-composer');
      const coords = p.kind === 'box'
        ? `${p.side} (${fmtPct(p.x)}, ${fmtPct(p.y)}, ${fmtPct(p.w)}×${fmtPct(p.h)})`
        : `${p.side} (${fmtPct(p.x)}, ${fmtPct(p.y)})`;
      box.append(h('strong', 'dn-editor-title', `Add ${p.kind === 'box' ? 'box' : 'pin'} #${draft.nextId} · ${coords}`));
      const ta = h('textarea', 'field shot-note-text');
      ta.rows = 2; ta.maxLength = 4000;
      ta.placeholder = 'Describe the visual issue here…';
      ta.setAttribute('aria-label', 'Screenshot note text');
      ta.value = p.text || '';
      ta.addEventListener('input', () => { p.text = ta.value; });
      const row = h('div', 'dn-row');
      const save = h('button', 'btn btn-primary shot-save', p.kind === 'box' ? 'Save box' : 'Save pin');
      save.type = 'button';
      save.addEventListener('click', () => {
        const text = ta.value.trim();
        if (!text) {
          box.append(h('p', 'dn-status dn-status-bad', 'Enter note text first.'));
          return;
        }
        const entry = p.kind === 'box'
          ? { id: draft.nextId, kind: 'box', file: p.file, caption: p.caption, side: p.side, x: p.x, y: p.y, w: p.w, h: p.h, text }
          : { id: draft.nextId, kind: 'pin', file: p.file, caption: p.caption, side: p.side, x: p.x, y: p.y, text };
        draft.notes.push(entry);
        draft.nextId += 1;
        state.selectedId = entry.id;
        state.pending = null;
        notify();
      });
      const cancel = h('button', 'btn btn-quiet shot-cancel', 'Cancel');
      cancel.type = 'button';
      cancel.addEventListener('click', () => cancelPending());
      row.append(save, cancel);
      box.append(ta, row);
      composerHost.append(box);
      if (ctx?.focusQuiet) ctx.focusQuiet(ta);
      else window.DASH_FOCUS?.focusQuiet?.(ta);
    };

    const renderTrayHost = () => {
      if (!DN || typeof DN.renderTray !== 'function' || !ctx || !c) { trayHost.replaceChildren(); return; }
      const meta = { patchSha };
      const tray = DN.renderTray(ctx, c, meta, draft, {
        visual: true,
        onSelectMark: (id) => { state.selectedId = id; syncAll(); },
      }, notify);
      trayHost.replaceChildren(tray);
    };

    const onMarkKey = (e, note, layer) => {
      const step = e.shiftKey ? 500 : 100;
      const delta = { ArrowLeft: [-step, 0], ArrowRight: [step, 0], ArrowUp: [0, -step], ArrowDown: [0, step] }[e.key];
      if (delta) {
        e.preventDefault(); e.stopPropagation();
        Object.assign(note, nudgeMark(note, delta[0], delta[1]));
        notify();
        const next = layer && layer.querySelector(`[data-mark-id="${note.id}"]`);
        if (next) (ctx?.focusQuiet ? ctx.focusQuiet(next) : window.DASH_FOCUS?.focusQuiet?.(next));
        return;
      }
      if (e.key === 'Delete' || e.key === 'Backspace') {
        e.preventDefault(); e.stopPropagation();
        removeMark(note.id);
      }
    };

    const syncSurface = (s) => {
      const interactive = state.tool === 'pin' || state.tool === 'box';
      s.stage.style.touchAction = interactive ? 'none' : '';
      s.stage.dataset.tool = state.tool;
      const sr = s.stage.getBoundingClientRect();
      const ir = imgBox(s.img);
      if (sr.width > 0 && sr.height > 0 && ir && ir.width > 0 && ir.height > 0) {
        s.layer.style.left = `${((ir.left - sr.left) / sr.width) * 100}%`;
        s.layer.style.top = `${((ir.top - sr.top) / sr.height) * 100}%`;
        s.layer.style.width = `${(ir.width / sr.width) * 100}%`;
        s.layer.style.height = `${(ir.height / sr.height) * 100}%`;
        s.layer.style.right = 'auto';
        s.layer.style.bottom = 'auto';
      }
      s.layer.replaceChildren();
      const marks = draft.notes.filter((n) => (n.kind === 'pin' || n.kind === 'box') && n.file === s.shot.file && n.side === s.side);
      for (const note of marks) {
        if (note.kind === 'pin') {
          const el = h('button', `shot-pin${state.selectedId === note.id ? ' is-selected' : ''}`, String(note.id));
          el.type = 'button';
          el.dataset.markId = String(note.id);
          el.setAttribute('aria-label', `Pin ${note.id} on ${note.side} at ${fmtPct(note.x)}, ${fmtPct(note.y)}: ${note.text}`);
          setPinStyle(el, note);
          el.addEventListener('click', (e) => {
            e.stopPropagation(); state.selectedId = note.id; syncAll();
            const again = s.layer.querySelector(`[data-mark-id="${note.id}"]`);
            if (again) (ctx?.focusInto ? ctx.focusInto(again) : window.DASH_FOCUS?.focusInto?.(again));
          });
          el.addEventListener('keydown', (e) => onMarkKey(e, note, s.layer));
          s.layer.append(el);
        } else {
          const el = h('div', `shot-box${state.selectedId === note.id ? ' is-selected' : ''}`);
          el.tabIndex = 0;
          el.dataset.markId = String(note.id);
          el.setAttribute('role', 'group');
          el.setAttribute('aria-label', `Box ${note.id} on ${note.side} at ${fmtPct(note.x)}, ${fmtPct(note.y)}, ${fmtPct(note.w)} by ${fmtPct(note.h)}: ${note.text}`);
          setBoxStyle(el, note);
          el.append(h('span', 'shot-box-tag', `Box ${note.id}`));
          el.addEventListener('click', (e) => {
            e.stopPropagation(); state.selectedId = note.id; syncAll();
            const again = s.layer.querySelector(`[data-mark-id="${note.id}"]`);
            if (again) (ctx?.focusInto ? ctx.focusInto(again) : window.DASH_FOCUS?.focusInto?.(again));
          });
          el.addEventListener('keydown', (e) => onMarkKey(e, note, s.layer));
          for (const corner of ['nw', 'ne', 'sw', 'se']) {
            const handle = h('button', `shot-handle h-${corner}`);
            handle.type = 'button';
            handle.dataset.corner = corner;
            handle.setAttribute('aria-label', `Resize box ${note.id} ${corner} corner`);
            handle.addEventListener('pointerdown', (e) => {
              e.preventDefault(); e.stopPropagation();
              state.selectedId = note.id;
              const startRect = imgBox(s.img);
              if (!startRect) return;
              const onMove = (ev) => {
                const pt = toNormPoint(ev.clientX, ev.clientY, startRect, true);
                if (!pt) return;
                Object.assign(note, resizeBox(note, corner, pt));
                setBoxStyle(el, note);
              };
              const onUp = () => {
                s.stage.ownerDocument.removeEventListener('pointermove', onMove);
                s.stage.ownerDocument.removeEventListener('pointerup', onUp);
                notify();
              };
              s.stage.ownerDocument.addEventListener('pointermove', onMove);
              s.stage.ownerDocument.addEventListener('pointerup', onUp);
            });
            el.append(handle);
          }
          s.layer.append(el);
        }
      }
      // Pending mark preview.
      if (state.pending && state.pending.file === s.shot.file && state.pending.side === s.side) {
        if (state.pending.kind === 'pin') {
          const el = h('span', 'shot-pin is-pending', String(draft.nextId));
          setPinStyle(el, state.pending);
          s.layer.append(el);
        } else {
          const el = h('div', 'shot-box shot-ghost');
          setBoxStyle(el, state.pending);
          el.append(h('span', 'shot-box-tag', `Box ${draft.nextId}`));
          s.layer.append(el);
        }
      }
      // In-progress drag or two-tap ghost preview.
      if (state.ghostRect && state.ghostRect.file === s.shot.file && state.ghostRect.side === s.side) {
        const el = h('div', 'shot-box shot-ghost');
        setBoxStyle(el, state.ghostRect);
        s.layer.append(el);
      }
      if (state.corner1 && state.corner1.file === s.shot.file && state.corner1.side === s.side) {
        const dot = h('span', 'shot-corner-dot');
        setPinStyle(dot, state.corner1);
        s.layer.append(dot);
      }
    };

    const syncAll = () => {
      for (const s of state.surfaces) syncSurface(s);
      renderComposer();
      renderTrayHost();
    };

    const attachSurface = (stage, img, shot, side) => {
      img.style.objectFit = 'contain';
      const layer = h('div', 'shot-marks');
      stage.append(layer);
      const s = { stage, img, shot, side, layer };
      state.surfaces.push(s);
      img.addEventListener('load', () => syncSurface(s));

      stage.addEventListener('pointerdown', (e) => {
        if (state.tool === 'pan') return;
        if (e.target && e.target.closest && e.target.closest('.shot-pin, .shot-box, .shot-handle')) return;
        const rect = imgBox(img);
        const pt = toNormPoint(e.clientX, e.clientY, rect, false);
        if (!pt) return;
        if (state.tool === 'pin') {
          e.preventDefault();
          state.corner1 = null; state.ghostRect = null;
          state.pending = { kind: 'pin', file: shot.file, caption: shot.caption, side, x: pt.x, y: pt.y, text: '' };
          syncAll();
          return;
        }
        // Box tool: touch uses two-corner tap; mouse/pen supports drag (and click-click fallback when < 3px moved).
        e.preventDefault();
        if (e.pointerType === 'touch') {
          if (!state.corner1 || state.corner1.file !== shot.file || state.corner1.side !== side) {
            state.pending = null;
            state.corner1 = { file: shot.file, caption: shot.caption, side, x: pt.x, y: pt.y };
            state.ghostRect = { file: shot.file, side, x: pt.x, y: pt.y, w: 0, h: 0 };
            syncAll();
          } else {
            const box = boxFromCorners(state.corner1, pt);
            state.corner1 = null; state.ghostRect = null;
            if (box.w > 0 && box.h > 0) {
              state.pending = { kind: 'box', file: shot.file, caption: shot.caption, side, ...box, text: '' };
            }
            syncAll();
          }
          return;
        }
        const d = { file: shot.file, caption: shot.caption, side, anchor: pt, startX: e.clientX, startY: e.clientY, rect, moved: false };
        state.dragging = d;
        const doc = stage.ownerDocument;
        const detachDrag = () => {
          doc.removeEventListener('pointermove', onDragMove);
          doc.removeEventListener('pointerup', onDragUp);
          doc.removeEventListener('pointercancel', onDragCancel);
          if (endActiveDrag === detachDrag) endActiveDrag = null;
        };
        const finishDrag = (ev, cancelled) => {
          detachDrag();
          if (state.dragging !== d) return;
          state.dragging = null;
          if (cancelled) {
            state.ghostRect = null;
            syncAll();
            return;
          }
          const endPt = toNormPoint(ev.clientX, ev.clientY, d.rect, true);
          if (!d.moved && endPt) {
            // Click without drag acts as two-corner tap fallback.
            if (!state.corner1 || state.corner1.file !== shot.file || state.corner1.side !== side) {
              state.pending = null;
              state.corner1 = { file: shot.file, caption: shot.caption, side, x: d.anchor.x, y: d.anchor.y };
              state.ghostRect = { file: shot.file, side, x: d.anchor.x, y: d.anchor.y, w: 0, h: 0 };
            } else {
              const box = boxFromCorners(state.corner1, endPt);
              state.corner1 = null; state.ghostRect = null;
              if (box.w > 0 && box.h > 0) state.pending = { kind: 'box', file: shot.file, caption: shot.caption, side, ...box, text: '' };
            }
            syncAll();
            return;
          }
          state.corner1 = null;
          state.ghostRect = null;
          if (endPt) {
            const box = boxFromCorners(d.anchor, endPt);
            if (box.w > 0 && box.h > 0) state.pending = { kind: 'box', file: shot.file, caption: shot.caption, side, ...box, text: '' };
          }
          syncAll();
        };
        const onDragMove = (ev) => {
          if (state.dragging !== d) return;
          if (Math.hypot(ev.clientX - d.startX, ev.clientY - d.startY) >= 3) {
            d.moved = true;
            state.corner1 = null;
          }
          const movePt = toNormPoint(ev.clientX, ev.clientY, d.rect, true);
          if (!movePt) return;
          const box = boxFromCorners(d.anchor, movePt);
          state.ghostRect = { file: shot.file, side, ...box };
          syncSurface(s);
        };
        const onDragUp = (ev) => finishDrag(ev, false);
        const onDragCancel = (ev) => finishDrag(ev, true);
        if (endActiveDrag) endActiveDrag();
        endActiveDrag = detachDrag;
        doc.addEventListener('pointermove', onDragMove);
        doc.addEventListener('pointerup', onDragUp);
        doc.addEventListener('pointercancel', onDragCancel);
      });

      stage.addEventListener('pointermove', (e) => {
        if (state.tool === 'box' && state.corner1 && state.corner1.file === shot.file && state.corner1.side === side) {
          const pt = toNormPoint(e.clientX, e.clientY, imgBox(img), true);
          if (!pt) return;
          const box = boxFromCorners(state.corner1, pt);
          state.ghostRect = { file: shot.file, side, ...box };
          syncSurface(s);
        }
      });

      syncSurface(s);
    };

    const cleanup = () => {
      if (endActiveDrag) endActiveDrag();
      window.removeEventListener('keydown', onWinKey, true);
    };
    const onWinKey = (e) => {
      if (e.key !== 'Escape') return;
      if (!toolGroup.isConnected || toolGroup.closest('[hidden]')) { cleanup(); return; }
      if (cancelPending()) { e.preventDefault(); e.stopImmediatePropagation(); return; }
      if (state.selectedId !== null) {
        state.selectedId = null;
        syncAll();
        e.preventDefault(); e.stopImmediatePropagation();
      }
    };
    window.addEventListener('keydown', onWinKey, true);

    renderComposer();
    renderTrayHost();
    return { toolGroup, composerHost, trayHost, attachSurface, syncAll, cleanup, hasTray: Boolean(DN && ctx && c) };
  }
  const HELPER_TEXT = 'Pan preserves native scroll and pinch zoom. Box supports drag on desktop or two-corner tap on touch with 44px corner handles. Marked PNGs copy to .shots.d/feedback/ privately.';
  // The dialog of a single screenshot s of card c (the mockup's M6652-6666): the card's issue and project, the image,
  // annotation tools, and shared Review Notes tray.
  function view(h, c, ctx, s, srcOf, box, from, onChange) {
    const body = h('div', 'sheet-body'), tags = h('div', 'shot-head'), img = h('img'), stage = h('div', 'shot-stage shot-single-stage');
    const ann = createAnnotator(h, c, ctx, onChange);
    tags.append(ctx.issueLink(c), ctx.tag(c.repo), ann.toolGroup);
    img.src = srcOf(s.file); img.alt = s.caption;
    stage.append(img);
    ann.attachSurface(stage, img, s, 'after');
    const left = h('div', 'shot-col');
    left.append(stage, h('code', 'shot-name', s.caption), ann.composerHost, h('p', 'shot-hint', HELPER_TEXT));
    const grid = h('div', ann.hasTray ? 'dn-grid' : 'shot-only');
    grid.append(left);
    if (ann.hasTray) grid.append(ann.trayHost);
    body.append(tags, grid);
    sheet(h, box, from, 'Screenshot', `Screenshot: ${s.caption}`, body, s.file, ann.cleanup);
  }
  // The Compare dialog of pair g (sheet()): Side by side, Curtain slider, and Opacity comparison with Pan/Pin/Box tools.
  function compare(h, c, ctx, g, srcOf, box, from, onChange) {
    const body = h('div', 'sheet-body');
    const tags = h('div', 'shot-head'), modes = h('div', 'rules-seg shot-modes');
    const ann = createAnnotator(h, c, ctx, onChange);
    const split = splitOf(h, g, srcOf, ann), curtain = h('div', 'shot-curtain'), opacity = h('div', 'shot-opacity');
    const mismatchMsg = h('div', 'why-block shot-mismatch');
    mismatchMsg.setAttribute('role', 'status'); mismatchMsg.hidden = true;
    tags.append(h('code', 'shot-name', g.name), h('span', 'chip chip-info', `Auto-paired (${g.via})`));
    if (g.same) tags.append(h('span', 'chip chip-warn', 'No visible change'));
    modes.setAttribute('role', 'group'); modes.setAttribute('aria-label', 'Compare mode');
    curtain.append(...curtainOf(h, g, srcOf, ann)); curtain.hidden = true;
    const op = opacityOf(h, g, srcOf, ann);
    opacity.append(...op.nodes); opacity.hidden = true;
    let activeMode = 'split';
    const modeBtns = {};
    const setMode = (m) => {
      activeMode = m;
      split.hidden = m !== 'split';
      curtain.hidden = m !== 'curtain';
      opacity.hidden = m !== 'opacity';
      for (const [k, b] of Object.entries(modeBtns)) b.setAttribute('aria-pressed', String(k === m));
      ann.syncAll();
    };
    for (const [k, label] of [['split', 'Side by side'], ['curtain', 'Curtain'], ['opacity', 'Opacity']]) {
      const b = h('button', 'btn rules-tog', label);
      b.type = 'button'; b.dataset.mode = k; b.setAttribute('aria-pressed', String(k === 'split'));
      b.addEventListener('click', () => { if (!b.disabled) setMode(k); });
      modeBtns[k] = b; modes.append(b);
    }
    const checkDims = () => {
      const r = dimensionMismatch(op.before.naturalWidth, op.before.naturalHeight, op.after.naturalWidth, op.after.naturalHeight);
      modeBtns.opacity.disabled = r.mismatch;
      op.range.disabled = r.mismatch;
      mismatchMsg.hidden = !r.mismatch;
      mismatchMsg.textContent = r.reason;
      if (r.mismatch) {
        modeBtns.opacity.title = r.reason;
        if (activeMode === 'opacity') setMode('split');
      } else {
        modeBtns.opacity.title = '';
      }
    };
    op.before.addEventListener('load', checkDims);
    op.after.addEventListener('load', checkDims);
    checkDims();
    tags.append(modes, ann.toolGroup);
    const left = h('div', 'shot-col');
    left.append(split, curtain, opacity, ann.composerHost, h('p', 'shot-hint', HELPER_TEXT));
    const grid = h('div', ann.hasTray ? 'dn-grid' : 'shot-only');
    grid.append(left);
    if (ann.hasTray) grid.append(ann.trayHost);
    const patchChip = c && typeof c.patch === 'string' && c.patch ? ` · Patch ${c.patch.slice(0, 8)}` : '';
    body.append(tags, mismatchMsg, grid);
    sheet(h, box, from, `Before / After${patchChip}`, `Before / After: ${g.name}`, body, `${g.before.file} → ${g.after.file}`, ann.cleanup);
  }
  // The side by side view of pair g: each image under its Before or After chip and its path.
  function splitOf(h, g, srcOf, ann) {
    const split = h('div', 'shot-split');
    for (const [label, side, cls, s] of [['Before', 'before', 'chip-quiet', g.before], ['After', 'after', 'chip-ok', g.after]]) {
      const box = h('div', 'shot-card'), tag = h('div', 'shot-head'), stage = h('div', 'shot-stage'), img = h('img');
      tag.append(h('span', `chip ${cls}`, label), h('code', 'shot-name', s.caption));
      img.src = srcOf(s.file); img.alt = `${label}: ${s.caption}`;
      stage.append(img);
      if (ann) ann.attachSurface(stage, img, s, side);
      box.append(tag, stage);
      split.append(box);
    }
    return split;
  }
  // The curtain view of pair g: the After image over the Before one, shown left of the place the Curtain slider (a
  // range of 0 to 100) gives, with a line at that place, an After chip at the left and a Before chip at the right. The
  // two images share one grid cell, so the taller one sets the height, and each is cut to its own side of that place:
  // at 100% only After shows, at 0% only Before, whatever their sizes. The cuts are set with CSSOM (no style
  // attribute), so they also work under pulse.html's `style-src 'self'` CSP.
  function curtainOf(h, g, srcOf, ann) {
    const stage = h('div', 'shot-stage'), under = h('img'), back = h('div', 'shot-clip'), clip = h('div', 'shot-clip'), over = h('img'), line = h('div', 'shot-line'), range = h('input');
    under.src = srcOf(g.before.file); under.alt = `Before: ${g.before.caption}`;
    over.src = srcOf(g.after.file); over.alt = `After: ${g.after.caption}`;
    back.append(under); clip.append(over);
    stage.append(back, clip, line, h('span', 'chip chip-ok shot-tag-after', 'After'), h('span', 'chip chip-quiet shot-tag-before', 'Before'));
    if (ann) ann.attachSurface(stage, over, g.after, 'after');
    Object.assign(range, { type: 'range', min: '0', max: '100', value: '50' });
    range.setAttribute('aria-label', 'Curtain slider');
    const bar = h('div', 'shot-range'), out = h('span', 'shot-pct');
    bar.append(h('span', null, 'Before'), range, out);
    const cut = () => {
      const p = Number(range.value);
      clip.style.clipPath = `inset(0 ${100 - p}% 0 0)`; back.style.clipPath = `inset(0 0 0 ${p}%)`; line.style.left = `${p}%`;
      out.textContent = `After (${p}%)`; range.setAttribute('aria-valuetext', `After ${p}%`);
    };
    range.addEventListener('input', cut); cut();
    return [stage, bar];
  }
  // The opacity view of pair g: Before under After at 0-100% opacity set via CSSOM (no style attribute).
  function opacityOf(h, g, srcOf, ann) {
    const stage = h('div', 'shot-stage shot-opacity-stage'), before = h('img'), after = h('img'), range = h('input');
    before.src = srcOf(g.before.file); before.alt = `Before: ${g.before.caption}`;
    after.src = srcOf(g.after.file); after.alt = `After: ${g.after.caption}`;
    before.className = 'shot-layer'; after.className = 'shot-layer shot-layer-over';
    const badge = h('span', 'chip chip-info shot-tag-after', 'Before / After Opacity (55%)');
    stage.append(before, after, badge);
    if (ann) ann.attachSurface(stage, after, g.after, 'after');
    Object.assign(range, { type: 'range', min: '0', max: '100', value: '55' });
    range.setAttribute('aria-label', 'Opacity slider');
    const bar = h('div', 'shot-range'), out = h('span', 'shot-pct');
    bar.append(h('span', null, 'Before'), range, out);
    const apply = () => {
      const p = clamp(Number(range.value), 0, 100);
      after.style.opacity = String(p / 100);
      badge.textContent = `Before / After Opacity (${p}%)`;
      out.textContent = `After (${p}%)`;
      range.setAttribute('aria-valuetext', `After ${p}%`);
    };
    range.addEventListener('input', apply); apply();
    return { nodes: [stage, bar], before, after, range };
  }
  window.NEEDS_SHOTS_RULES = { drawnImageRect, toNormPoint, boxFromCorners, resizeBox, nudgeMark, dimensionMismatch, fmtPct };
  window.DASH_APP.part('needs-shots', () => ({ shotsOf, pairShots, shotsIn, sheet, compare, view, rules: window.NEEDS_SHOTS_RULES }));
})();
