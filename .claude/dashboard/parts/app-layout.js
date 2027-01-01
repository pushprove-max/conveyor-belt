// SPDX-License-Identifier: Apache-2.0
// The layout of each tab: its order, widths, lengths, collapsed and hidden panels, and the density, theme, time and
// date; and a panel's length, each panel cut to it (arrange()). Part of app.js, which hands it `app` (its
// names, and its state through getters and setters) as it loads (DASH_APP.core); boot.js loads it before the panels.
(() => {
  'use strict';
  // What this part uses of app.js and of its other parts, each bound as it loads (app.bind, at the end).
  let app, FOLD_MS, MOTION_MS, ROW_PX, ROW_SEL, SIZES, STORE_KEY, TABS, TIME_SENT_KEY, byId, doc,
    drawCustomize, drawTabs, histDue, icon, modules, motion, olderShown, panels, placeTip, post, prefsOf, readHistory,
    redrawAll, refit, rowsAbove, setAttr, setData, setHidden, setStyle, setText, stored, tick;
  const bindNames = () => ({ FOLD_MS, MOTION_MS, ROW_PX, ROW_SEL, SIZES, STORE_KEY, TABS, TIME_SENT_KEY, byId,
    doc, drawCustomize, drawTabs, histDue, icon, modules, motion, olderShown, panels, placeTip, post, prefsOf,
    readHistory, redrawAll, refit, rowsAbove, setAttr, setData, setHidden, setStyle, setText, stored, tick } = app);

  // ---- the layout: each tab's order, widths, lengths, collapsed and hidden panels; density, theme, time and date ----
  const tabOf = (id) => modules.get(id).tab;
  // The part a panel is drawn from: its own, or the part of the panel file that registered it (part, panel()).
  const partOf = (id) => modules.get(id).part || id;
  // The other parts a panel shows a fact of (reads, panel()); [] for most.
  const readsOf = (id) => modules.get(id).reads || [];
  // Whether a panel is drawn from part (its own, or one it reads): a change of that part draws it again.
  const drawsFrom = (id, part) => partOf(id) === part || readsOf(id).includes(part);
  // A panel that states alwaysShown (Needs you) has no hide control and no hide box, and a kept layout cannot hide it.
  const hideable = (id) => modules.get(id).alwaysShown !== true;
  // A panel that states collapsible: false (Plan) has no collapse control, and a kept layout cannot collapse it.
  const collapsible = (id) => modules.get(id).collapsible !== false;
  const widthsOf = (id) => modules.get(id).widths || SIZES;  // the widths a panel can take (panel(); every size for a missing one)
  const idsOf = (t) => Array.from(modules.keys()).filter((id) => tabOf(id) === t);
  // On a phone (700 px wide or less) the page is one long column: the report panels that say phoneFolded start as
  // their headings, so what needs the owner is not sixteen screens long (issue 413). A panel that says closed starts as
  // its heading at every width. A layout the owner kept is theirs.
  function defaults(t) {
    const ids = idsOf(t), phone = typeof window.matchMedia === 'function' && window.matchMedia('(max-width: 700px)').matches;
    return { order: ids, sizes: Object.fromEntries(ids.map((id) => [id, modules.get(id).size])), lengths: {},
      collapsed: ids.filter((id) => collapsible(id) && (modules.get(id).closed === true || (phone && modules.get(id).phoneFolded === true))), hidden: [] };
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
      collapsed: (Array.isArray(s.collapsed) ? known(s.collapsed) : d.collapsed).filter(collapsible), hidden: known(s.hidden).filter(hideable),
    };
  }
  // Notification settings also follow changes from other tabs.
  let ownPrefs = {};
  const clonePrefs = (p) => ({ ...p, notify: window.CT_NOTIFY_RULES.normalizePrefs(p.notify) });
  function readLayout() {
    const s = stored();
    // A layout kept before the tabs was the Overview's.
    const kept = s.tabs && typeof s.tabs === 'object' ? s.tabs : { overview: s };
    app.layouts = Object.fromEntries(TABS.map(([t]) => [t, tidy(t, kept[t])]));
    app.prefs = prefsOf(s);
    ownPrefs = clonePrefs(app.prefs);
    if (app.prefs.timezone !== '') {
      try {
        if (typeof app.prefs.timezone !== 'string') throw new TypeError('Expected an IANA name');
        Intl.DateTimeFormat('en-US', { timeZone: app.prefs.timezone });
      } catch (error) {
        app.zoneError = `Cannot use the saved timezone: ${error.message}. Auto is on. Choose a timezone in Account & Security.`;
        app.prefs.timezone = '';
      }
    }
  }
  window.addEventListener('storage', ev => {
    if (!app?.prefs || !window.CT_NOTIFY || (ev.key !== STORE_KEY && ev.key !== null)) return;
    const notify = prefsOf(stored()).notify;
    if (window.CT_NOTIFY_RULES.samePrefs(app.prefs.notify, notify)) return;
    app.prefs.notify = notify;
    ownPrefs.notify = notify;
    doc.querySelector('.notify-prefs')?.replaceWith(window.CT_NOTIFY.renderPrefs(app));
  });
  // The Time goes to the server (time.json) for the plugin's Build pane on its machine; a send that fails leaves the pane on
  // its own `time` option or the Time sent before. Until the server saves it, this browser keeps the change as not sent
  // (TIME_SENT_KEY 'change'), and the next visit sends it again (app.js sendKeptTime); once saved, as sent ('1').
  let timeSeq = 0;
  function replyText(r) {
    if (!r || typeof r.text !== 'function') return Promise.resolve('');
    return Promise.resolve(r.text()).then((t) => String(t || '').trim(), () => '');
  }
  function sendTime() {
    const mark = (v) => { try { window.localStorage.setItem(TIME_SENT_KEY, v); } catch { /* no store: nothing to send again */ } };
    const time = app.prefs.time, seq = ++timeSeq;
    const af = typeof window !== 'undefined' ? window.ACT_FEEDBACK : null;
    if (af?.isRunning?.('prefs:time')) af.clear('prefs:time');
    const anchor = doc.querySelector('[data-focus="prefs:time"]');
    const ctrl = af ? af.start({
      key: 'prefs:time', focus: 'prefs:time', btn: anchor, inline: true,
      repo: '', page: 'Preferences', dest: '', sub: '', running: 'Saving', done: 'Saved',
      onShow: () => { const s = byId('customize'), o = byId('customize-open'); if (s?.hidden && o) o.click(); },
      onDraw: drawCustomize,
    }) : null;
    mark('change');
    const fail = (why) => {
      if (seq !== timeSeq) return;
      const msg = `Time was not saved: ${why}`;
      ctrl?.fail({ reason: msg });
      say(msg);
    };
    // An answer to an older send, after the Time changed again in this tab or another (its kept preferences, save()),
    // leaves the newer change not sent.
    post('time', { time }).then(async (r) => {
      if (r && r.ok) {
        if (app.prefs.time === time && stored().time === time) {
          mark('1');
          if (seq === timeSeq) ctrl?.ok();
        } else if (seq === timeSeq) {
          af?.clear('prefs:time');
        }
        return;
      }
      fail(await replyText(r) || (r && r.status ? `HTTP ${r.status}` : 'the server did not answer'));
    }).catch((err) => fail(err?.message || 'the server did not answer'));
  }
  // A page with a fixed layout (index.html: parts/ct-shell.js sets app.fixedLayout) saves its preferences alone: the
  // layout kept in the same store (each tab's order, hidden panels, lengths and collapsed ones) stays as it was saved.
  // A preference this tab did not change since it last read or saved it keeps the stored value: a Date saved here does
  // not write this tab's old Time over a Time another tab set (the next visit would send that old Time: sendKeptTime).
  function save() {
    const s = stored(), keep = app.fixedLayout ? s : { tabs: app.layouts }, now = prefsOf(s);
    const same = (k, v) => (k === 'notify' ? window.CT_NOTIFY_RULES.samePrefs(v, ownPrefs[k]) : v === ownPrefs[k]);
    const prefs = Object.fromEntries(Object.entries(app.prefs).map(([k, v]) => [k, same(k, v) ? now[k] : v]));
    ownPrefs = clonePrefs(app.prefs);
    try { window.localStorage.setItem(STORE_KEY, JSON.stringify({ ...keep, ...prefs })); } catch { /* the layout then lasts for this visit */ }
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
  // The density and theme kept in Customize (Preferences), on the page's root.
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
    // Live Floor keeps the loop's own frame and controls in the belt toolbar, even on a belt read error.
    const belt = app.fixedLayout && panels.get('belt');
    let i = 0;
    l.order.forEach((id) => {
      const p = panels.get(id);
      const canCollapse = collapsible(id), collapsed = l.collapsed.includes(id), size = l.sizes[id];
      const was = p.el.dataset.collapsed;  // undefined until the layout has been applied once
      if (id === 'board-loop' && belt) {
        const head = belt.heading.parentElement;
        if (p.el.parentElement !== head) head.append(p.el);
      } else {
        if (app.grid.children[i] !== p.el) app.grid.insertBefore(p.el, app.grid.children[i] || null);
        i++;
      }
      p.el.hidden = l.hidden.includes(id);
      p.el.dataset.size = size;
      p.tools.size.value = size;
      p.el.dataset.collapsed = String(collapsed);
      if (!collapsed) {
        p.body.classList.remove('folding');
        // A panel not drawn while collapsed (draw(): its body hidden) is drawn with its latest part before its body shows,
        // unless a shell view still hides it (data-ct-off).
        if (p.dirty && !p.el.hasAttribute('data-ct-off')) app.draw(p, p.later, true);
        p.body.hidden = false;
        // Expanding a clean panel does not run its render.
        if (was === 'true') p.mod.expanded?.();
      }
      else if (was === 'false' && !p.el.hidden && !p.body.hidden && motion()) fold(id, p);
      else if (!p.body.classList.contains('folding')) p.body.hidden = true;
      p.tools.collapse.hidden = !canCollapse;
      p.tools.collapse.disabled = !canCollapse;
      p.tools.collapse.setAttribute('aria-expanded', String(!collapsed));
      p.tools.collapse.setAttribute('aria-label', `${collapsed ? 'Expand' : 'Collapse'} ${p.mod.title}`);
      p.tools.collapse.replaceChildren(icon(collapsed ? 'right' : 'down'));
    });
    // A panel this layout leaves out of view (another tab's, hidden, collapsed or data-ct-off) is told so (its module's
    // away(), when it has one): Health's Performance tab cancels its read in flight.
    panels.forEach((p, id) => {
      if (typeof p.mod.away !== 'function' || (tabOf(id) === app.tab && !l.hidden.includes(id) && !l.collapsed.includes(id) && !p.el.hasAttribute('data-ct-off'))) return;
      try { p.mod.away(); } catch { /* the layout is applied all the same */ }
    });
    const vis = shown();
    vis.forEach((id, i) => {
      const t = panels.get(id).tools;
      t.up.disabled = i === 0; t.down.disabled = i === vis.length - 1;
    });
    drawTabs();
    drawCustomize();
    arrange();
    if (focused && focused !== doc.activeElement && app.grid.contains(focused) && !focused.disabled) DASH_FOCUS.focusQuiet(focused);
  }
  // Collapsing with motion on: the body fades and lifts first, then it is taken out and the panels below slide up.
  // The layout already says collapsed; a panel opened again before the fade ends stays open.
  function fold(id, p) {
    p.body.classList.add('folding');
    window.setTimeout(() => {
      if (!p.body.classList.contains('folding')) return;
      p.body.classList.remove('folding');
      // The collapse is the owner's change of the layout: once the body is out, the panels below move up.
      if (app.layouts[tabOf(id)].collapsed.includes(id)) flip(() => { p.body.hidden = true; clip(p); arrange(); });
    }, FOLD_MS);
  }
  function change(fn, message) {
    const was = app.form();
    flip(() => { fn(); applyLayout(); });
    refit();  // a new Density changes the tiles' padding and figures: the head is fitted again
    save();
    // A new Time or Date shows at once: each panel's times are written when it is drawn, so every panel is drawn again
    // (the other tabs' when they are opened), with the head and its clock.
    if (app.form() !== was) {
      redrawAll();
      window.DASH_LOCAL_ISSUES?.refreshTimes();
      tick();
    }
    // The project choice is in the first panel shown (pickBlock): a panel hidden, shown or moved changes which one.
    else if (idsOf(app.tab).some((id) => app.needsPick(modules.get(id)))) redrawAll();
    // A new Time also goes to the server.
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
    const id = p.mod.id, l = app.layouts[tabOf(id)];
    const open = p.state === 'ready' && !l.collapsed.includes(id) && !p.body.hidden;
    // Audit tabs page their own findings. Other Self-heals panes stay mounted.
    if (id === 'selfheals' && p.body.dataset.healsView === 'audits') {
      return { want: 'all', open, n: 0, limit: 0, total: null, cut: false, max: '' };
    }
    const want = wantOf(p);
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
    // counted: a list of the panel's rows says its own count above them (ctx.more at 'before', #2986), so the foot under
    // them does not say it again.
    const counted = lists.some((b) => b.dataset.at === 'before');
    return { want, open, rows, n, limit, total, listCtl: lists.some((b) => !b.hidden), cut: n > limit, max: '', past, counted };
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
  function clipApply(p, { want, open, n, limit, total, listCtl, cut, max, past, counted }) {
    p.body.classList.toggle('scrolls', cut);
    // Each value is written only when it differs (setText and the others): a draw that changes nothing writes nothing.
    setStyle(p.body, 'maxHeight', max);
    setData(p.el, 'rows', n);
    setData(p.el, 'length', want);
    if (total !== null) {
      setText(p.rowsNote, open && !counted && limit < total ? `${limit} of ${total}` : '');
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

  // ---- a round: each panel of the tab in view cut to its length ----
  // The panels are in one column, in the layout's order, at their own height (ct-shell.css): a round places none.
  // One pass reads every cut (clipMeasure), and only then one pass writes: a read after a write lays the page out
  // again, so measuring the panels one by one laid it out once a panel, each refresh, and a scroll stuttered (#562).
  // A panel whose cut is as the last round wrote it (p.cut) is not written again: a refresh that changes nothing
  // writes nothing (#1972).
  function arrange() {
    if (!app.grid || app.arranging) return;
    app.arranging = true;
    try {
      // A panel the tab's view or shell view leaves out (data-view-off: parts/rules-studio.js; data-ct-off: parts/ct-shell.js) is not cut.
      const vis = shown().map((id) => panels.get(id)).filter((p) => !p.el.hasAttribute('data-view-off') && !p.el.hasAttribute('data-ct-off'));
      const cuts = vis.map((p) => {
        const c = clipPlan(p);
        clipMeasure(p, c);
        return { p, c, cut: JSON.stringify([c.want, c.open, c.n, c.limit, c.total, c.listCtl, c.cut, c.max, Boolean(c.past), c.counted]) };
      });
      cuts.forEach(({ p, c, cut }) => { if (p.cut !== cut) { clipApply(p, c); p.cut = cut; } });
      // An open tip follows its item to where this draw put it, at the next frame: placeTip reads the item's box, and a
      // read here, after the writes above, would lay the page out a second time in this round.
      if (app.tipAt && app.tipAt.isConnected) nextFrame(() => { if (app.tipAt && app.tipAt.isConnected) placeTip(app.tipAt); });
    } finally { app.arranging = false; }
    const fns = afterArrange.splice(0);
    fns.forEach((fn) => { try { fn(); } catch { /* one caller's failure does not stop the others */ } });
  }
  // arranged(fn): fn runs once, at the end of the next arrange() round (one round: none runs again), when each
  // panel is cut to its length. While the page scrolls that round waits for the scroll to end (holdArrange), and fn
  // with it: a frame count does not wait for it.
  const afterArrange = [];
  function arranged(fn) { afterArrange.push(fn); }
  // A resize of panel p's head or body (from app.js's panel()) asks for a round: its rows can now end elsewhere, so its
  // cut is measured again.
  function watchPanel(p, head) {
    if (typeof window.ResizeObserver !== 'function') return;
    const ro = new window.ResizeObserver(() => arrangeSoon(p));
    ro.observe(head); ro.observe(p.body);
  }
  // Once a frame, when a panel's content changed its height. Given panel p (its observer saw it resized), a panel out
  // of the page asks for no round. While the page scrolls, the round waits for the scroll to end (parts/app-hold.js),
  // which runs one.
  function arrangeSoon(p) {
    if (p && !p.el.isConnected) return;
    if (app.holdArrange()) return;
    if (app.queued) return;
    app.queued = true;
    // A scroll that starts after the frame was asked for, and before it runs, holds it too.
    nextFrame(() => { app.queued = false; if (!app.holdArrange()) arrange(); });
  }
  // fn at the next frame; with no frames (no requestAnimationFrame), now.
  function nextFrame(fn) { if (typeof window.requestAnimationFrame === 'function') window.requestAnimationFrame(fn); else fn(); }
  // Last, so that every name above is set before app.js reads what this part gives back.
  window.DASH_APP.core((given) => {
    app = given;
    app.bind(bindNames);
    return { wantOf, setLength, tabOf, partOf, readsOf, drawsFrom, arrangeSoon, arranged, idsOf, say, applyLayout, applyLook, arrange, widthsOf, save, lay,
      flip, change, move, toggle, expand, inRow, clip, lengthDrag, hideable, lengthOk, readLayout, sendTime, watchPanel };
  });
})();
