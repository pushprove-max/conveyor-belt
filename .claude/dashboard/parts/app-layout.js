// SPDX-License-Identifier: Apache-2.0
// The layout of each tab: its order, widths, lengths, collapsed and hidden panels, and the density, theme, time and
// date; a panel's length; and the packing of the panels on the grid. Part of app.js, which hands it `app` (its
// names, and its state through getters and setters) as it loads (DASH_APP.core); boot.js loads it before the panels.
(() => {
  'use strict';
  // What this part uses of app.js and of its other parts, each bound as it loads (app.bind, at the end).
  let app, FOLD_MS, MOTION_MS, PREFS0, ROW_PX, ROW_SEL, SIZES, SNAP, STORE_KEY, TABS, TIME_SENT_KEY, byId, doc,
    drawCustomize, drawTabs, histDue, icon, modules, motion, olderShown, panels, placeTip, post, prefsOf, readHistory,
    redrawAll, refit, rowsAbove, setAttr, setData, setHidden, setStyle, setText, stored, tick;
  const bindNames = () => ({ FOLD_MS, MOTION_MS, PREFS0, ROW_PX, ROW_SEL, SIZES, SNAP, STORE_KEY, TABS, TIME_SENT_KEY, byId,
    doc, drawCustomize, drawTabs, histDue, icon, modules, motion, olderShown, panels, placeTip, post, prefsOf,
    readHistory, redrawAll, refit, rowsAbove, setAttr, setData, setHidden, setStyle, setText, stored, tick } = app);

  // ---- the layout: each tab's order, widths, lengths, collapsed and hidden panels; density, theme, time and date ----
  const tabOf = (id) => modules.get(id).tab;
  // The part a panel is drawn from: its own, or the part of the panel file that registered it (part, panel()).
  const partOf = (id) => modules.get(id).part || id;
  // A panel that states alwaysShown (Needs you) has no hide control and no hide box, and a kept layout cannot hide it.
  const hideable = (id) => modules.get(id).alwaysShown !== true;
  const widthsOf = (id) => modules.get(id).widths || SIZES;  // the widths a panel can take (panel(); every size for a missing one)
  const idsOf = (t) => Array.from(modules.keys()).filter((id) => tabOf(id) === t);
  // On a phone (one column, columns()) the page is one long column: the report panels that say phoneFolded start as
  // their headings, so what needs the owner is not sixteen screens long (issue 413). A panel that says closed starts as
  // its heading at every width. A layout the owner kept is theirs.
  function defaults(t) {
    const ids = idsOf(t), phone = columns() === 1;
    return { order: ids, sizes: Object.fromEntries(ids.map((id) => [id, modules.get(id).size])), lengths: {},
      collapsed: ids.filter((id) => modules.get(id).closed === true || (phone && modules.get(id).phoneFolded === true)), hidden: [] };
  }
  const lengthOk = (v) => v === 'all' || (Number.isInteger(v) && v >= 1 && v <= 1000);
  // A kept layout is read piece by piece: what the page cannot use is dropped, never a broken page.
  function tidy(t, s) {
    const d = defaults(t);
    if (!s || typeof s !== 'object') return d;
    const known = (v) => (Array.isArray(v) ? v.filter((id, i) => modules.has(id) && tabOf(id) === t && v.indexOf(id) === i) : []);
    const order = known(s.order);
    // A panel that took a new place in the default order names (its `movedFrom`) panels only a layout from before then
    // had: in such a layout its kept place is dropped, and it goes before the next panel of the default order.
    const raw = Array.isArray(s.order) ? s.order : [];
    d.order.forEach((id, i) => {
      const was = modules.get(id).movedFrom;
      if (!Array.isArray(was) || !was.some((x) => raw.includes(x)) || !order.includes(id)) return;
      order.splice(order.indexOf(id), 1);
      const next = d.order.slice(i + 1).find((x) => order.includes(x));
      order.splice(next === undefined ? order.length : order.indexOf(next), 0, id);
    });
    // A panel added since the last visit goes last; one whose order is below 0 (placed above every other panel of its
    // tab: All projects on Rules) goes first.
    const added = d.order.filter((id) => !order.includes(id)), top = (id) => modules.get(id).order < 0;
    const lens = s.lengths && typeof s.lengths === 'object' ? s.lengths : {};
    return {
      order: added.filter(top).concat(order, added.filter((id) => !top(id))),
      // A width the panel cannot take is its default.
      sizes: Object.fromEntries(d.order.map((id) => [id, s.sizes && widthsOf(id).includes(s.sizes[id]) ? s.sizes[id] : d.sizes[id]])),
      lengths: Object.fromEntries(d.order.filter((id) => lengthOk(lens[id])).map((id) => [id, lens[id]])),
      // A layout that lists no collapsed panels (nothing kept yet) has the default's: the phone's folded reports.
      collapsed: Array.isArray(s.collapsed) ? known(s.collapsed) : d.collapsed, hidden: known(s.hidden).filter(hideable),
    };
  }
  function readLayout() {
    const s = stored();
    // A layout kept before the tabs was the Overview's.
    const kept = s.tabs && typeof s.tabs === 'object' ? s.tabs : { overview: s };
    app.layouts = Object.fromEntries(TABS.map(([t]) => [t, tidy(t, kept[t])]));
    app.prefs = prefsOf(s);
  }
  // The Time goes to the server (time.json) for the plugin's Build pane on its machine; a send that fails leaves the pane on
  // its own `time` option or the Time sent before.
  function sendTime() {
    try { window.localStorage.setItem(TIME_SENT_KEY, '1'); } catch { /* then a kept 24-hour is sent again on the next visit */ }
    post('time', { time: app.prefs.time }).catch(() => {});
  }
  // A page with a fixed layout (index.html: parts/ct-shell.js sets app.fixedLayout) saves its preferences alone: the
  // layout kept in the same store (each tab's order, hidden panels, lengths and collapsed ones) stays as it was saved.
  function save() {
    const keep = app.fixedLayout ? stored() : { tabs: app.layouts };
    try { window.localStorage.setItem(STORE_KEY, JSON.stringify({ ...keep, ...app.prefs })); } catch { /* the layout then lasts for this visit */ }
  }
  const lay = () => app.layouts[app.tab];
  const shown = () => lay().order.filter((id) => !lay().hidden.includes(id));
  function say(text) { const el = byId('announce'); if (el) el.textContent = text; }

  // Moves every panel from where it was to where the change put it: transform only, and off under reduced motion.
  // Every panel's new place is read before any panel is moved, and the start places are laid out once for all of
  // them: a read after each panel's write laid the page out once a panel.
  function flip(change) {
    const els = Array.from(panels.values()).map((p) => p.el);
    const before = motion() ? new Map(els.map((el) => [el, el.getBoundingClientRect()])) : null;
    // The panels' entrance is over once the owner moves one: a panel put back in the grid would play it again, over the move.
    app.grid.classList.remove('fresh');
    change();
    if (!before) return;
    const moves = els.map((el) => {
      const a = before.get(el), b = el.getBoundingClientRect();
      return { el, a, dx: a.left - b.left, dy: a.top - b.top };
    }).filter(({ el, a, dx, dy }) => (dx || dy) && !el.hidden && el.isConnected && (a.width || a.height));
    if (!moves.length) return;
    moves.forEach(({ el, dx, dy }) => { el.style.transition = 'none'; el.style.transform = `translate(${dx}px, ${dy}px)`; });
    void app.grid.offsetWidth;  // the start places must be laid out before the transition is set
    moves.forEach(({ el }) => {
      el.style.transition = `transform ${MOTION_MS}ms cubic-bezier(.2,.7,.2,1)`;
      el.style.transform = '';
      window.setTimeout(() => { el.style.transition = ''; }, MOTION_MS + 20);
    });
  }
  // The density and theme kept in Customize, on the page's root: the Board's and a page with the head alone (startHead()).
  function applyLook() {
    const root = doc.documentElement;
    root.dataset.density = app.prefs.density;
    if (app.prefs.theme === 'system') delete root.dataset.theme; else root.dataset.theme = app.prefs.theme;
  }
  function applyLayout() {
    const l = lay();
    applyLook();
    // A panel already in its place is left in the page: taking it out and putting it back would drop the keyboard
    // focus from the control the owner just used, and play the body's entrance again. The other tab's panels are not drawn
    // and take no space: they are out of the page.
    const focused = doc.activeElement;
    panels.forEach((p, id) => { if (tabOf(id) !== app.tab && p.el.parentNode === app.grid) p.el.remove(); });
    l.order.forEach((id, i) => {
      const p = panels.get(id);
      const collapsed = l.collapsed.includes(id), size = l.sizes[id];
      const was = p.el.dataset.collapsed;  // undefined until the layout has been applied once
      if (app.grid.children[i] !== p.el) app.grid.insertBefore(p.el, app.grid.children[i] || null);
      p.el.hidden = l.hidden.includes(id);
      p.el.dataset.size = size;
      p.tools.size.value = size;
      p.el.dataset.collapsed = String(collapsed);
      if (!collapsed) {
        p.body.classList.remove('folding');
        // A panel not drawn while collapsed (draw(): its body hidden) is drawn with its latest part before its body shows.
        if (p.dirty) app.draw(p, p.later, true);
        p.body.hidden = false;
      }
      else if (was === 'false' && !p.el.hidden && !p.body.hidden && motion()) fold(id, p);
      else if (!p.body.classList.contains('folding')) p.body.hidden = true;
      p.tools.collapse.setAttribute('aria-expanded', String(!collapsed));
      p.tools.collapse.setAttribute('aria-label', `${collapsed ? 'Expand' : 'Collapse'} ${p.mod.title}`);
      p.tools.collapse.replaceChildren(icon(collapsed ? 'right' : 'down'));
    });
    const vis = shown();
    vis.forEach((id, i) => {
      const t = panels.get(id).tools;
      t.up.disabled = i === 0; t.down.disabled = i === vis.length - 1;
    });
    drawTabs();
    drawCustomize();
    arrange();
    if (focused && focused !== doc.activeElement && app.grid.contains(focused) && !focused.disabled) focused.focus({ preventScroll: true });
  }
  // Collapsing with motion on: the body fades and lifts first, then it is taken out and the panels below slide up.
  // The layout already says collapsed; a panel opened again before the fade ends stays open.
  function fold(id, p) {
    p.body.classList.add('folding');
    window.setTimeout(() => {
      if (!p.body.classList.contains('folding')) return;
      p.body.classList.remove('folding');
      // The collapse is the owner's change of the layout: once the body is out, the panels are placed anew.
      if (app.layouts[tabOf(id)].collapsed.includes(id)) flip(() => { p.body.hidden = true; clip(p); app.placed = null; arrange(); });
    }, FOLD_MS);
  }
  function change(fn, message) {
    const was = `${app.prefs.time} ${app.prefs.date}`;
    flip(() => { fn(); applyLayout(); });
    refit();  // a new Density changes the tiles' padding and figures: the head is fitted again
    save();
    // A new Time or Date shows at once: each panel's times are written when it is drawn, so every panel is drawn again
    // (the other tabs' when they are opened), with the head and its clock.
    if (`${app.prefs.time} ${app.prefs.date}` !== was) { redrawAll(); tick(); }
    // The project choice is in the first panel shown (pickBlock): a panel hidden, shown or moved changes which one.
    else if (idsOf(app.tab).some((id) => app.needsPick(modules.get(id)))) redrawAll();
    // A new Time, from its choice or from Restore, also goes to the server.
    if (!was.startsWith(`${app.prefs.time} `)) sendTime();
    if (message) say(message);
  }
  function move(id, by) {
    const vis = shown(), at = vis.indexOf(id), to = at + by;
    if (at < 0 || to < 0 || to >= vis.length) return;
    const other = vis[to], l = lay(), a = l.order.indexOf(id), b = l.order.indexOf(other);
    change(() => { l.order[a] = other; l.order[b] = id; }, `${modules.get(id).title} moved to place ${to + 1} of ${vis.length}`);
  }
  function toggle(key, id, on) {
    change(() => { const l = lay(); l[key] = l[key].filter((x) => x !== id).concat(on ? [id] : []); });
    // A panel with older entries expanded or shown again reads the history when it is time to (olderShown).
    if (!on && histDue() && olderShown()) readHistory();
  }
  // Panel id opened when it is collapsed, for a control that jumps into it: a panel's ctx.expand and an overlay's (app-feed.js).
  function expand(id) { if (modules.has(id) && app.layouts[tabOf(id)].collapsed.includes(id)) toggle('collapsed', id, false); }
  // Restore puts the tab in view back as it was by default, with the density, theme, time and date. A page with a fixed
  // layout (index.html) keeps its own order: the default order names the panel in its Action Dock, which the grid then took.
  function reset() {
    change(() => {
      const d = defaults(app.tab);
      app.layouts[app.tab] = app.fixedLayout ? { ...d, order: lay().order } : d;
      app.prefs = { ...PREFS0 };
    }, `Default layout of ${TABS.find((x) => x[0] === app.tab)[1]} restored`);
  }

  // ---- a panel's length ----
  // The rows of a panel: what its module counts as one (rowSelector), shown ones only. A panel with none of them (Cost
  // with its figures and empty lists) is measured by the blocks of its body, so its length can still be set, unless
  // its module counts only its rows (rowsOnly: Metrics, whose charts always show): it then has no rows to cut.
  // A row inside a closed group (a <details> not open, as the Board's long Held groups start) is not drawn: its box
  // is empty, so it is not counted, nor measured to as the last row shown.
  const shownOnly = (els) => Array.from(els).filter((r) => !r.closest('[hidden], details:not([open]) > :not(summary)'));
  // A panel with a shared long list (ctx.more) counts its items: a row inside a row (the cards of a batch, a project's
  // changes in Release) is part of that row, not a row of the panel.
  const rowsOf = (p) => {
    const all = Array.from(p.body.querySelectorAll(p.mod.rowSelector || ROW_SEL));
    const rows = shownOnly(listsOf(p).length ? all.filter((r) => !inRow(p, r)) : all);
    return rows.length || p.mod.rowsOnly ? rows : shownOnly(p.body.children);
  };
  const inRow = (p, el) => !!(el.parentElement && el.parentElement.closest(p.mod.rowSelector || ROW_SEL));
  // A panel with a shared long list (ctx.more) of more than one page is not cut by default: that list is its length
  // control (clipPlan). A list that fits on one page has no control, so the panel keeps its default length.
  const listsOf = (p) => Array.from(p.body.querySelectorAll('.show-more[data-items]'));
  const lengthOf = (p) => (listsOf(p).some((b) => Number(b.dataset.items) > Number(b.dataset.step)) ? 'all' : p.mod.rows);
  const wantOf = (p) => { const v = app.layouts[tabOf(p.mod.id)].lengths[p.mod.id]; return v === undefined ? lengthOf(p) : v; };
  // Cuts the body to its length: past it the body scrolls (the head stays), and the foot says how many rows there are
  // in all, with the one control to show all of them (or, when all are shown past the default, to show fewer).
  // In three parts, so that arrange() can measure every panel before it writes to any (one layout, not one a panel):
  // clipPlan reads no layout, clipMeasure only reads it, clipApply only writes.
  // A panel with a shared long list (ctx.more) has that list's "Show <n> more" and "Show all (N)" as its one length
  // control: it is cut only at a length the owner set (its edge), never at its default, and its foot has no Show all
  // while a list of its own rows shows its own, only "<shown> of <total>" in items (rowsOf), the items its lists hold
  // back included. A list inside a row (a project's changes in Release) is part of that row: its Show all shows the
  // rest of that list, not of the panel.
  function clipPlan(p) {
    const id = p.mod.id, l = app.layouts[tabOf(id)], want = wantOf(p);
    const open = p.state === 'ready' && !l.collapsed.includes(id) && !p.body.hidden;
    const rows = open ? rowsOf(p) : [];
    const n = rows.length, limit = want === 'all' ? n : Math.min(n, want);
    const all = listsOf(p), lists = all.filter((b) => !inRow(p, b));
    let total = null;
    if (all.length) {
      // Every item drawn (in a closed group too) and every item a list of the panel's rows holds back.
      const drawn = open ? Array.from(p.body.querySelectorAll(p.mod.rowSelector || ROW_SEL)).filter((r) => !inRow(p, r)).length || n : 0;
      total = open ? drawn + lists.reduce((s, b) => s + Math.max(0, Number(b.dataset.items) - rowsAbove(b).length), 0) : 0;
    }
    // past: a list of the panel's rows shown past its first page (its Show all), its control gone, else null: the
    // foot's Show fewer puts the lists back to their first page (app.js).
    const past = open && n <= limit ? lists.find((b) => b.hidden && Number(b.dataset.items) > Number(b.dataset.step)) || null : null;
    return { want, open, rows, n, limit, total, listCtl: lists.some((b) => !b.hidden), cut: n > limit, max: '', past };
  }
  // Element el's computed style k in px (0 when it has none).
  const pxOf = (el, k) => parseFloat((window.getComputedStyle ? window.getComputedStyle(el)[k] : '') || '') || 0;
  function clipMeasure(p, c) {
    if (!c.cut) return;
    const top = p.body.getBoundingClientRect().top - p.body.scrollTop;
    const pad = pxOf(p.body, 'paddingBottom') || 16;
    c.max = `${Math.max(48, Math.ceil(c.rows[c.limit - 1].getBoundingClientRect().bottom - top + pad))}px`;
  }
  // Panel p cut, its foot and its Show all written now, outside arrange(). The cut arrange() wrote last (p.cut) is no
  // longer what the page shows, so it is cleared: else a later arrange() that plans that same cut again (Show all, then
  // Show fewer) finds nothing changed and leaves this cut's foot in place.
  function clip(p) {
    const c = clipPlan(p);
    p.body.classList.toggle('scrolls', c.cut);
    clipMeasure(p, c);
    clipApply(p, c);
    p.cut = undefined;
  }
  function clipApply(p, { want, open, n, limit, total, listCtl, cut, max, past }) {
    p.body.classList.toggle('scrolls', cut);
    // Each value is written only when it differs (setText and the others): a draw that changes nothing writes nothing.
    setStyle(p.body, 'maxHeight', max);
    setData(p.el, 'rows', n);
    setData(p.el, 'length', want);
    if (total !== null) {
      setText(p.rowsNote, open && limit < total ? `${limit} of ${total}` : '');
      // Cut at its edge with every list shown whole: the foot's Show all is then the one that shows the rest; a list
      // shown past its first page (clipPlan's past): Show fewer.
      const [word, label, lists] = past ? ['Show fewer', `Show the first ${past.dataset.step} rows`, '1'] : ['Show all', `Show all ${total} rows`, ''];
      setHidden(p.showAll, !past && (!cut || listCtl));
      setText(p.showAll, word);
      setAttr(p.showAll, 'aria-label', `${label} of ${p.mod.title}`);
      setData(p.showAll, 'lists', lists);
      setHidden(p.foot, !p.rowsNote.textContent && p.showAll.hidden);
    } else {
      const more = want === 'all' && p.mod.rows !== 'all' && n > p.mod.rows;
      setText(p.rowsNote, cut ? `${limit} of ${n}` : more ? `All ${n}` : '');
      setHidden(p.showAll, !cut && !more);
      setText(p.showAll, cut ? 'Show all' : 'Show fewer');
      setAttr(p.showAll, 'aria-label', cut ? `Show all ${n} rows of ${p.mod.title}` : `Show the first ${p.mod.rows} rows of ${p.mod.title}`);
      setData(p.showAll, 'lists', '');
      setHidden(p.foot, !cut && !more);
    }
    setHidden(p.grip, !open || n === 0);
    setAttr(p.grip, 'aria-valuemin', '1');
    setAttr(p.grip, 'aria-valuemax', Math.max(1, n));
    setAttr(p.grip, 'aria-valuenow', Math.max(1, limit));
    setAttr(p.grip, 'aria-valuetext', `${limit} of ${n} rows shown`);
  }
  function setLength(p, v, message) {
    const id = p.mod.id, l = app.layouts[tabOf(id)];
    change(() => { if (v === lengthOf(p)) delete l.lengths[id]; else l.lengths[id] = v; }, message);
  }
  // By dragging the lower edge: the length is the rows that end above the edge where it is let go.
  function lengthDrag(p, e) {
    if (e.button !== undefined && e.button !== 0) return;
    e.preventDefault();
    const top = p.body.getBoundingClientRect().top - p.body.scrollTop, y0 = e.clientY, h0 = p.body.getBoundingClientRect().height;
    const pick = (y) => {
      const rows = rowsOf(p), edge = h0 + (y - y0);
      const k = rows.filter((r) => r.getBoundingClientRect().bottom - top <= edge + ROW_PX).length;
      return k >= rows.length ? 'all' : Math.max(1, k);
    };
    // The drag draws its edge as a preview; let go, the body is back at its cut before the length is set: arrange()
    // writes nothing when the length and the cut stay as they were, so a preview left in place stayed drawn.
    const was = p.body.style.maxHeight;
    const moveTo = (ev) => { p.body.style.maxHeight = `${Math.max(48, h0 + (ev.clientY - y0))}px`; };
    const end = (ev) => {
      doc.removeEventListener('pointermove', moveTo); doc.removeEventListener('pointerup', end);
      p.body.style.maxHeight = was;
      const v = pick(ev.clientY);
      setLength(p, v, `${p.mod.title} shows ${v === 'all' ? 'all its' : v} rows`);
    };
    doc.addEventListener('pointermove', moveTo); doc.addEventListener('pointerup', end);
  }

  // ---- packing: the panels fill each column from the top, with no empty block between them ----
  // pack(items, cols): items in order, each {id, w (columns), h (rows of the fine grid)}; each is put at the first
  // place it fits, row by row and left to right (so a short panel later in the order fills a hole beside a tall one).
  // Then panels that start on the same row and end within SNAP rows of each other end at the same line, and a panel
  // with at most SNAP free rows under it before the next panel in its columns grows down to meet it. Returns each with
  // {id, col, row, w, h}, h the rows it now takes. `at` (optional, id to column) keeps a panel in the column it names:
  // it is put at the first row free there. The search for a place starts at each column's first free row (`top`), not
  // at row 0: no panel fits above it. `seen` (optional, for tests) is called with (id, row, col) at each place tried.
  function pack(items, cols, at = new Map(), seen = null) {
    const c = Math.max(1, cols), cells = [], top = new Array(c).fill(0);
    const free = (r, x, w, hh) => { for (let i = r; i < r + hh; i++) for (let j = x; j < x + w; j++) if (cells[i] && cells[i][j]) return false; return true; };
    const take = (r, x, w, hh, id) => { for (let i = r; i < r + hh; i++) { cells[i] = cells[i] || []; for (let j = x; j < x + w; j++) cells[i][j] = id; } };
    const out = items.map((it) => {
      const w = Math.min(c, Math.max(1, it.w)), hh = Math.max(1, Math.ceil(it.h));
      const x0 = at.get(it.id), fixed = Number.isInteger(x0) && x0 >= 0 && x0 + w <= c;
      // The lowest row it fits at in each column it can start at, from the first free row of its span; the first
      // column of the lowest row wins, the same place as a search row by row and left to right.
      let row = Infinity, col = 0;
      for (let x = fixed ? x0 : 0; x + w <= (fixed ? x0 + w : c); x++) {
        let r = 0;
        for (let j = x; j < x + w; j++) r = Math.max(r, top[j]);
        for (; r < row; r++) { if (seen) seen(it.id, r, x); if (free(r, x, w, hh)) { row = r; col = x; break; } }
      }
      take(row, col, w, hh, it.id);
      for (let j = col; j < col + w; j++) while (cells[top[j]] && cells[top[j]][j]) top[j]++;
      return { id: it.id, col, row, w, h: hh };
    });
    const grow = (p, to) => { if (to > p.row + p.h && free(p.row + p.h, p.col, p.w, to - p.row - p.h)) { take(p.row + p.h, p.col, p.w, to - p.row - p.h, p.id); p.h = to - p.row; } };
    // The same line: panels of one starting row whose ends are close.
    const starts = new Map();
    out.forEach((p) => starts.set(p.row, (starts.get(p.row) || []).concat([p])));
    starts.forEach((g) => {
      const end = Math.max(...g.map((p) => p.row + p.h));
      g.forEach((p) => { if (end - (p.row + p.h) <= SNAP) grow(p, end); });
    });
    // A small gap to the next panel in the columns a panel takes is closed by growing down to it. A larger one is not:
    // a short or collapsed panel stretched to a tall neighbour's height is an empty box that defeats its length. No
    // panel lower on the page fits such a gap (each was put at the first place it fits), so it is left as it is.
    const height = cells.length;
    out.slice().sort((a, b) => b.row - a.row).forEach((p) => {
      let next = Infinity;
      for (let j = p.col; j < p.col + p.w; j++) for (let i = p.row + p.h; i < height; i++) if (cells[i] && cells[i][j]) { next = Math.min(next, i); break; }
      if (next !== Infinity && next - (p.row + p.h) <= SNAP) grow(p, next);
    });
    return out;
  }
  function columns() {
    const mq = (q) => typeof window.matchMedia === 'function' && window.matchMedia(q).matches;
    return mq('(max-width: 700px)') ? 1 : mq('(max-width: 1080px)') ? 2 : 3;
  }
  const spanOf = (size, cols) => (cols === 1 ? 1 : size === 'full' ? cols : size === 'wide' ? Math.min(2, cols) : 1);
  // The height panel p is drawn at once its body is cut as plan c (clipPlan, clipMeasure) says, read only: arrange()
  // measures every panel before it writes to any.
  function heightOf(p, c) {
    // Its own box, or lower where its head, body or foot is drawn past that box (a body that is not cut draws all of
    // its content, scrollHeight). Its box alone gave a panel too few grid rows when its body reached past it, and the
    // body was drawn over the panels under it. The body is taken at its cut (max) when cut, never under its own
    // min-height (app.css), and the parts under it move by the change of its height.
    // A panel grown to fill its grid rows (its packed height, minHeight) has a box of that height, and its length grip
    // (margin-top: auto) at the box's foot: its own height is then what its parts reach, the grip put under them, and
    // its lower border. Any other panel is at least its box, moved by the change of its body's height.
    const box = p.el.getBoundingClientRect();
    let reach = 0, grip = 0, shift = 0;
    for (const el of Array.from(p.el.children)) {
      if (el.hidden) continue;
      const r = el.getBoundingClientRect();
      if (el === p.grip) { grip = r.height || 0; continue; }
      let end = r.bottom + shift;
      if (el === p.body) {
        const h = c.cut ? Math.max(parseFloat(c.max) || 0, pxOf(el, 'minHeight')) : Math.max(r.height || 0, el.scrollHeight || 0);
        end = r.top + h;
        shift = end - r.bottom;
      }
      reach = Math.max(reach, end - box.top);
    }
    const parts = reach > 0 ? reach + grip + (p.el.clientTop || 0) : 0;
    return p.el.style.minHeight && parts > 0 ? parts : Math.max((box.height || 0) + shift, parts);
  }
  // Panel p as pack() takes it at the height it was measured at last (natural).
  const kept = (p, w, gap) => ({ id: p.mod.id, w, h: Math.max(1, Math.ceil((p.natural + gap) / ROW_PX)) });
  // Places every panel of the tab in view: measured at its own height, packed, and grown to fill where pack says.
  // A refresh that only changes panels' heights keeps each panel in the column it had, so the panel being read does
  // not jump to another column. The panels are placed anew when the first data comes, and when the tab, the column
  // count, the density or the tab's layout (order, widths, lengths, collapsed, hidden: a panel added or removed too)
  // changes.
  function arrange() {
    if (!app.grid || app.arranging) return;
    app.arranging = true;
    let redo = false;
    try {
      const cols = columns(), gap = app.prefs.density === 'compact' ? 12 : 16;
      // A panel the tab's view leaves out (data-view-off: the Rules tab's views, parts/rules-studio.js) takes no rows.
      const vis = shown().map((id) => panels.get(id)).filter((p) => !p.el.hasAttribute('data-view-off'));
      const key = JSON.stringify([app.loaded, app.tab, cols, app.prefs.density, lay(), vis.map((p) => p.mod.id)]);
      const same = Boolean(app.placed && app.placed.key === key), at = same ? app.placed.cols : new Map();
      // One pass reads every panel it measures (each cut, then each height), and only then one pass writes: a read
      // after a write lays the page out again, so measuring the panels one by one laid it out once a panel, each
      // refresh, and a scroll stuttered (#562). What the read pass cannot measure before it is drawn, a panel's new
      // width (its rows wrap anew) or its foot or length grip shown or hidden, is measured again by the next round,
      // which this round queues itself (place()), not left to the panel's observer.
      const cuts = vis.map((p) => {
        const w = spanOf(lay().sizes[p.mod.id], cols), wide = p.el.dataset.w !== `${w}/${cols}`;
        const c = clipPlan(p);
        clipMeasure(p, c);
        const cut = JSON.stringify([c.want, c.open, c.n, c.limit, c.total, c.listCtl, c.cut, c.max, Boolean(c.past)]);
        // Measured again only when its height can have changed since it was measured: a new layout (key), width or
        // cut, a write to what it shows (changed, or the records not yet given to its observer; with no
        // MutationObserver, each draw: renders) or a resize of its head or body (resized; both watchPanel). Any other
        // panel keeps its height (natural) and its packed height (#1972).
        const wrote = p.seen ? p.changed || p.shows(p.seen.takeRecords()) : p.measured !== p.renders;
        const again = !same || wide || p.resized || wrote || p.cut !== cut;
        return { p, w, c, wide, cut, again, natural: again ? heightOf(p, c) : p.natural };
      });
      // Nothing to write when the layout, every width and cut, and every height measured are as the last round left them.
      const still = same && cuts.every((x) => !x.wide && x.p.cut === x.cut && x.natural === x.p.natural);
      cuts.forEach(({ p, again }) => { if (again) { p.resized = false; p.changed = false; p.measured = p.renders; } });
      if (!still) redo = place(cuts, { key, cols, gap, at });
      // An open tip follows its item to where this draw put it.
      if (app.tipAt && app.tipAt.isConnected) placeTip(app.tipAt);
    } finally { app.arranging = false; }
    if (redo) { arrangeSoon(); return; }
    const fns = afterArrange.splice(0);
    fns.forEach((fn) => { try { fn(); } catch { /* one caller's failure does not stop the others */ } });
  }
  // arranged(fn): fn runs once, at the end of the next arrange() round that measures nothing again (no redo), when each
  // panel is cut to its length. While the page scrolls that round waits for the scroll to end (holdArrange), and fn
  // with it: a frame count does not wait for it.
  const afterArrange = [];
  function arranged(fn) { afterArrange.push(fn); }
  // arrange()'s one write pass: each panel's width, cut, place and packed height, from what its read pass measured.
  // Returns true (redo) when a panel is to be measured again (resized) at what this pass drew: a new width, or its foot or
  // grip shown or hidden (a hidden part has no height to read).
  function place(cuts, { key, cols, gap, at }) {
    let redo = false;
    setData(app.grid, 'cols', cols);
    cuts.forEach(({ p, w, c, wide, cut, natural }) => {
      if (wide) p.el.dataset.w = `${w}/${cols}`;
      const parts = [p.foot.hidden, p.grip.hidden];
      clipApply(p, c);
      p.cut = cut;
      p.natural = natural;
      if (wide || parts[0] !== p.foot.hidden || parts[1] !== p.grip.hidden) { p.resized = true; redo = true; }
    });
    const out = pack(cuts.map(({ p, w }) => kept(p, w, gap)), cols, at);
    app.placed = { key, cols: new Map(out.map((x) => [x.id, x.col])) };
    out.forEach((x) => {
      const p = panels.get(x.id);
      setStyle(p.el, 'gridColumn', `${x.col + 1} / span ${x.w}`); setStyle(p.el, 'gridRow', `${x.row + 1} / span ${x.h}`);
      setData(p.el, 'col', x.col); setData(p.el, 'row', x.row); setData(p.el, 'span', x.h);
      const fill = x.h * ROW_PX - gap;
      setStyle(p.el, 'minHeight', fill > p.natural + 1 ? `${fill}px` : '');
    });
    return redo;
  }
  // What makes arrange() measure panel p again, from app.js's panel(): resized, its head or body resized (a
  // ResizeObserver, which lays the tab out again); changed, a write to what it shows (a MutationObserver). A draw that
  // wrote nothing leaves its height as it was. What arrange() writes itself (the panel's place and data, its body's
  // cut, its foot and its grip) is not counted. p.shows(records) is true for a write that counts.
  function watchPanel(p, head) {
    const { el, body, foot, grip } = p;
    if (typeof window.ResizeObserver === 'function') {
      const ro = new window.ResizeObserver(() => arrangeSoon(p));
      ro.observe(head); ro.observe(body);
    }
    p.shows = (ms) => ms.some((m) => !((m.type === 'attributes' && (m.target === el || m.target === body)) || foot.contains(m.target) || grip.contains(m.target)));
    if (typeof window.MutationObserver === 'function') {
      p.seen = new window.MutationObserver((ms) => { if (p.shows(ms)) p.changed = true; });
      p.seen.observe(el, { subtree: true, childList: true, characterData: true, attributes: true });
    }
  }
  // Once a frame, when a panel's content changed its height. Given panel p (its observer saw it resized), the next
  // round measures p again; a panel out of the page asks for no round. While the page scrolls, the round waits for
  // the scroll to end (parts/app-hold.js), which runs one.
  function arrangeSoon(p) {
    if (p) { p.resized = true; if (!p.el.isConnected) return; }
    if (app.holdArrange()) return;
    if (app.queued) return;
    app.queued = true;
    // A scroll that starts after the frame was asked for, and before it runs, holds it too.
    const run = () => { app.queued = false; if (!app.holdArrange()) arrange(); };
    if (typeof window.requestAnimationFrame === 'function') window.requestAnimationFrame(run); else run();
  }
  // Last, so that every name above is set before app.js reads what this part gives back.
  window.DASH_APP.core((given) => {
    app = given;
    app.bind(bindNames);
    return { wantOf, setLength, tabOf, partOf, arrangeSoon, arranged, idsOf, say, applyLayout, applyLook, arrange, widthsOf, save, lay,
      flip, change, move, toggle, expand, inRow, clip, lengthDrag, hideable, reset, lengthOk, readLayout, sendTime, pack, watchPanel };
  });
})();
