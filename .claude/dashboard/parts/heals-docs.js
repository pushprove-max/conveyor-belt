// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab's Docs subribbon pane (parts/heals-page.js asks for it by name, DASH_APP.use): its lede, its
// areas and their rows, whose entries never expire (no days-left ring). The Docs pane renders lazily only when the
// Docs view is active, and hides when switching away so its nodes are kept; each area paginates its rows at ROWS
// (ctx.more), while whole-area selection and filing act on all matching entries of the area.
// Part 4: each Docs row has a check box and each area head one that checks or clears all rows of its area; with a row
// checked, a selection bar (sh-bar, as the Entries view's) files a docs sweep card of the checked entries only.
// Check which are fixed reads the docs list too: a row shows its check chip, and a row marked fixed-unchanged its Last
// check with Drop as fixed and Keep (parts/heals-check.js), as an Entries row does.
(() => {
  'use strict';
  const ROWS = 50;  // the Docs rows drawn at first per area, and added by each Show more (drawDocs)
  // The Docs entries checked, by key: a set of their own, as the page keeps S.checked to the Self-heals list's entries.
  const picks = new Set(), shownByArea = new Map();
  let S, h, patch, swap, said, pTag, notesOf, fromOf, areasOf, areaOf, areaHead, areaRows, openSheet, NOT_READ, chk, makePickBar, matches, filterTools;
  const filters = { kind: 'all', q: '' };
  let filtered = [];
  let pickBar = null, areaOrder = [], allKeys = [], visibleKeys = [];
  const syncPick = () => {
    visibleKeys = areaOrder.flatMap((k) => shownByArea.get(k) || []);
    if (pickBar) pickBar.update(visibleKeys, allKeys);
  };
  const clearFiled = (keys) => { (keys || []).forEach((k) => picks.delete(k)); };
  function draw(m, active) {
    if (picks.size) {
      const keys = new Set(m.docs.map((r) => r.key));
      picks.forEach((k) => { if (!keys.has(k)) picks.delete(k); });
    }
    if (active) drawDocs(m, S.parts.panes.docs);
  }
  const again = () => drawDocs(S.m, S.parts.panes.docs);
  const checkedNow = () => (picks.size ? S.m.docs.filter((r) => picks.has(r.key)) : []);
  // A check box in a label.sh-pick (44px high on a phone, ct-floor.css); set(on) checks or clears what it stands for.
  function pickEl(set) {
    const lab = h('label', 'sh-pick sh-doc-pick'), box = h('input', 'sh-check');
    box.type = 'checkbox';
    box.addEventListener('change', () => { set(box.checked); again(); });
    lab.append(box);
    return lab;
  }
  // The selection bar's parts, as barEl's of parts/heals-page.js: the sheet files for one project and is labelled with
  // the area of the most entries checked; the checked entries of the other areas go in too (sheetOf, parts/heals-cards.js,
  // the Self-heals bar's rule). Rows checked in two projects file no card: the bar says so. Its buttons read the entries
  // checked when clicked.
  function barOf(rs) {
    if (!rs.length) return [];
    const sheetOf = window.DASH_APP.use('heals-cards').sheetOf, many = sheetOf(rs).repos > 1;
    const file = h('button', 'btn btn-primary', 'File docs sweep card'), clear = h('button', 'btn btn-quiet', 'Clear');
    file.type = 'button'; file.dataset.act = 'heals-docs-pick'; file.disabled = many;
    file.addEventListener('click', () => {
      const s = sheetOf(checkedNow());
      if (s) openSheet('docs', s.repo, s.area, s.keys);
    });
    clear.type = 'button'; clear.dataset.act = 'clear';
    clear.addEventListener('click', () => { picks.clear(); again(); });
    return [h('strong', 'sh-bar-n', `${rs.length} selected`), file, clear,
      ...(many ?[h('span', 'sh-hint', 'A docs sweep card is for one project. Check the entries of one project only.')] : [])];
  }
  function docsBoxEl() {
    const box = h('section', 'sh-docs'), sel = h('div', 'sh-bar vfy-dock');
    box.dataset.part = 'docs';
    sel.setAttribute('role', 'region'); sel.setAttribute('aria-label', 'The docs entries checked');
    pickBar = makePickBar('docs-', {
      getVisible: () => visibleKeys,
      getAll: () => allKeys,
      getSet: () => picks,
      setSet: (next) => { picks.clear(); next.forEach((k) => picks.add(k)); },
      onChange: again,
    });
    const tools = filterTools(filters, { all: 'All docs', fixed: 'Fixed-unchanged' }, 'Search docs by finding, file or card', again);
    tools.querySelector('input').placeholder = 'Search docs (/)';
    box.append(tools, sel, pickBar.el, h('p', 'sh-none', 'No docs entry matches these filters.'), h('div', 'sh-docs-areas'));
    return box;
  }
  function areaEl(m, a) {
    const place = areaOf(a.area), sec = h('div', 'sh-docs-area'), head = h('div', 'sh-docs-head');
    sec.dataset.area = a.area || '';
    const all = pickEl((on) => areaRows(filtered, a.repo, a.area).forEach((r) => (on ? picks.add(r.key) : picks.delete(r.key))));
    all.firstChild.setAttribute('aria-label', `Select all of ${place.name}`);
    const title = h('h3', 'sh-sub');
    title.append(...areaHead(place), ' ', h('span', 'sh-area-n chip chip-quiet'));
    head.append(all, title, ...(m.many ? [S.ctx.tag(a.repo)] : []));
    const sweep = h('button', 'btn sh-docs-sweep', 'File docs sweep card');
    sweep.type = 'button'; sweep.dataset.act = 'heals-docs';
    sweep.addEventListener('click', () => openSheet('docs', a.repo, a.area, areaRows(filtered, a.repo, a.area).sort((x, y) => y.time - x.time).map((r) => r.key)));
    head.append(sweep);
    sec.append(head, h('ul', 'sh-rows'));
    return sec;
  }
  function fillArea(sec, a) {
    const ctx = S.ctx, all = sec.querySelector('.sh-docs-head .sh-check');
    ctx.setText(sec.querySelector('.sh-docs-sweep'), `File docs sweep card (${a.rs.length})`);
    ctx.setText(sec.querySelector('.sh-area-n'), String(a.rs.length));
    let n = 0;
    for (const r of a.rs) if (picks.has(r.key)) n += 1;
    if (all.checked !== (n === a.rs.length)) all.checked = n === a.rs.length;
    all.indeterminate = n > 0 && n < a.rs.length;
    const ul = sec.querySelector(':scope > .sh-rows'), prev = sec.querySelector(':scope > .show-more');
    const ak = `${a.repo}|${a.area || ''}`, sorted = a.rs.slice().sort((x, y) => y.time - x.time);
    const more = ctx.more(`docs:${ak}`, sorted, (part) => {
      shownByArea.set(ak, part.map((r) => r.key));
      ctx.list(ul, part, (r) => r.key, (r) => {
        const li = h('li', 'sh-row sh-doc');
        li.append(pickEl((on) => (on ? picks.add(r.key) : picks.delete(r.key))), h('div'));
        return li;
      }, fillRow);
      syncPick();
    }, ROWS, prev, 'before');
    if (more !== prev) { if (prev) prev.replaceWith(more); else ul.before(more); }
  }
  // The docs list, in the Docs pane; with no entry, a line that says so. Its areas (by project and area) and their rows
  // (by key) are kept; a row's text is put in anew only when it changed.
  function drawDocs(m, pane) {
    const ctx = S.ctx, was = pane.querySelector(':scope > .sh-docs'), none = pane.querySelector(':scope > .sh-docs-none');
    ctx.toggle(pane, 'tests-has-selbar', picks.size > 0);
    if (!m.docs.length) {
      if (was) was.remove();
      pickBar = null; shownByArea.clear(); areaOrder = []; allKeys = []; visibleKeys = [];
      if (!none) pane.append(h('p', 'sh-docs-none', 'No docs entry is on the list now.'));
      return;
    }
    if (none) none.remove();
    const box = was || docsBoxEl();
    if (!was) pane.append(box);
    const chips = box.querySelectorAll('.sh-tools .sh-chip');
    for (const chip of chips) {
      const fixed = chip.dataset.filter === 'fixed';
      const count = fixed ? m.docs.filter(r => chk.marked(r.e)).length : m.docs.length;
      ctx.setText(chip, `${fixed ? 'Fixed-unchanged' : 'All docs'} ${count}`);
    }
    const sel = box.querySelector(':scope > .sh-bar'), rs = checkedNow();
    patch(sel, barOf(rs));
    sel.hidden = !rs.length;
    filtered = m.docs.filter((r) => matches(r, filters.q) && (filters.kind === 'all' || chk.marked(r.e)));
    box.querySelector(':scope > .sh-none').hidden = filtered.length > 0;
    const areas = areasOf(filtered), liveAreas = new Set();
    let note = pickBar.el.querySelector('.sh-docs-note');
    if (!note) {
      note = h('span', 'sh-docs-note vfy-utility');
      pickBar.el.append(note);
    }
    ctx.setText(note, `Docs entries never expire · ${areas.length} ${areas.length === 1 ? 'area' : 'areas'}`);
    areaOrder = []; allKeys = [];
    areas.forEach((a) => {
      const ak = `${a.repo}|${a.area || ''}`;
      liveAreas.add(ak); areaOrder.push(ak);
      allKeys.push(...a.rs.slice().sort((x, y) => y.time - x.time).map((r) => r.key));
    });
    shownByArea.forEach((_, ak) => { if (!liveAreas.has(ak)) shownByArea.delete(ak); });
    ctx.list(box.lastChild, areas, (a) => `${m.many}|${a.repo}|${a.area || ''}`, (a) => areaEl(m, a), fillArea);
    syncPick();
  }
  // Content signature for a Docs row: every input that fillRow renders besides checkbox state, so toggling checkboxes
  // or redrawing unchanged Docs rows skips rebuilding titles, metadata, notes and Last check panels.
  function rowSig(r) {
    const e = r.e, c = e.check && typeof e.check === 'object' ? e.check : null, mark = chk.marked(e);
    const rec = mark ? chk.recOf(S.m.lists.find((x) => x.repo === e.repo) || null) : null;
    const chkSig = c ? [c.verdict ?? null, c.time ?? null, window.DASH_APP.form(),
      ...(mark ? [c.sha ?? null, c.why ?? null, c.file ?? null, chk.readBy(c, chk.checkNamesOf(c, rec)), S.busy] : [])] : null;
    return JSON.stringify([String(e.finding || ''), e.why || '', e.repoUrl || '', fromOf(e), S.m.many, chkSig]);
  }
  // A Docs row's text, its check box's state and its check, put in anew only where it changed.
  function fillRow(li, r) {
    const box = li.firstChild.firstChild;
    if (box.checked !== picks.has(r.key)) box.checked = picks.has(r.key);
    const sig = rowSig(r);
    if (li.dataset.rowSig === sig) return;
    S.ctx.setAttr(box, 'aria-label', `Select: ${r.title}`);
    const main = h('div', 'sh-row-main'), t = h('p', 'sh-open');
    t.append(pTag(r.level), said(h('span', 'sh-row-title'), r.title, r.e));
    const meta = h('p', 'sh-row-meta');
    const file = r.place ? window.DASH_APP.text.codeEl(r.e.repoUrl, r.place, new Set(), 'sh-at').el : h('code', 'sh-at', `file ${NOT_READ}`);
    meta.append(file, h('span', 'sh-from', `from ${fromOf(r.e)}`), ...chk.rowChips(r.e));
    if (S.m.many) meta.append(S.ctx.tag(r.e.repo));
    // A row marked fixed-unchanged shows its Last check with Drop as fixed and Keep, as a Self-heals row's detail
    // panel does (parts/heals-check.js); written in place (patch), so a refresh keeps an armed Drop as fixed.
    main.append(meta, t, ...notesOf(r.e), ...(chk.marked(r.e) ? chk.detailEls(r) : []));
    if (li.lastChild.className === 'sh-row-main') patch(li.lastChild, Array.from(main.childNodes)); else swap(li.lastChild, main);
    li.dataset.rowSig = sig;
  }
  window.DASH_APP.part('heals-docs', (shared) => {
    ({ S, h, patch, swap, said, pTag, notesOf, fromOf, areasOf, areaOf, areaHead, areaRows, openSheet, NOT_READ, chk, makePickBar, matches, filterTools } = shared);
    return { draw, clearFiled };
  });
})();
