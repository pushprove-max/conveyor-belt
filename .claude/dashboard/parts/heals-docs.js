// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab's two sub-tabs and its Docs list (parts/heals-page.js asks for it by name, DASH_APP.use; issue
// 3052, part 3). Under the title block, a tab list drawn with the tab bar of parts/health-tuning.js: Self-heals list (N),
// the entries on the list, and Docs (N), the entries of the docs list. Self-heals list shows the page's list pane (the
// tiles, the area cards, the search field, Sort, the kind chips, the rows, the detail panel and Dropped entries); Docs
// shows the Docs pane alone: its lede, its areas and their rows, whose entries never expire (no days-left ring). The
// pane not picked is hidden, so each keeps its nodes. The sub-tab is the address's ?list=docs (none: Self-heals list),
// read at each draw, so a reload and the Back button keep it. The tab's count in the top bar does not change.
// Part 4: each Docs row has a check box and each area head one that checks or clears all rows of its area; with a row
// checked, a selection bar (sh-bar, as the Self-heals list's) files a docs sweep card of the checked entries only.
// Check which are fixed reads the docs list too: a row shows its check chip, and a row marked fixed-unchanged its Last
// check with Drop as fixed and Keep (parts/heals-check.js), as a Self-heals row does.
(() => {
  'use strict';
  const TABS = [['list', 'Self-heals list'], ['docs', 'Docs']];
  // The Docs entries checked, by key: a set of their own, as the page keeps S.checked to the Self-heals list's entries.
  const picks = new Set();
  let S, h, patch, swap, said, pTag, notesOf, fromOf, areasOf, areaOf, areaHead, areaRows, openSheet, NOT_READ, chk;
  const picked = (ctx) => (ctx.param('list') === 'docs' ? 'docs' : 'list');
  const bar = (ctx, labels) => window.DASH_APP.use('health-tuning').bar(ctx, 'Self-heals', labels, picked(ctx), (id) => {
    ctx.params({ list: id === 'docs' ? 'docs' : null });
    ctx.redraw();
  });
  // The tab list, made once with the page's frame: draw writes its tabs (their counts, the one picked) in place, so the
  // tab the owner is on keeps the focus.
  const tabsEl = () => bar(S.ctx, TABS);
  function draw(m) {
    const ctx = S.ctx, p = S.parts, now = picked(ctx), n = { list: m.es.length, docs: m.docs.length };
    patch(p.tabs, Array.from(bar(ctx, TABS.map(([id, label]) => [id, `${label} (${n[id]})`])).childNodes));
    p.pane.hidden = now !== 'list';
    p.dpane.hidden = now !== 'docs';
    picks.forEach((k) => { if (!m.docs.some((r) => r.key === k)) picks.delete(k); });
    drawDocs(m, p.dpane);
  }
  const again = () => drawDocs(S.m, S.parts.dpane);
  const checkedNow = () => S.m.docs.filter((r) => picks.has(r.key));
  // A check box in a label.sh-pick (44px high on a phone, ct-shell.css); set(on) checks or clears what it stands for.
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
  // The docs list, in the Docs pane; with no entry, a line that says so. Its areas (by project and area) and their rows
  // (by key) are kept; a row's text is put in anew only when it changed.
  function drawDocs(m, pane) {
    const ctx = S.ctx, was = pane.querySelector(':scope > .sh-docs'), none = pane.querySelector(':scope > .sh-docs-none');
    if (!m.docs.length) { if (was) was.remove(); if (!none) pane.append(h('p', 'sh-docs-none', 'No docs entry is on the list now.')); return; }
    if (none) none.remove();
    let box = was;
    if (!box) {
      box = h('section', 'sh-docs');
      box.dataset.part = 'docs';
      const sel = h('div', 'sh-bar');
      sel.setAttribute('role', 'region'); sel.setAttribute('aria-label', 'The docs entries checked');
      box.append(h('h3', 'sh-sub'), h('p', 'sh-lede', 'Guides and READMEs that leave out or misdescribe what the code does. No entry expires.'), sel, h('div', 'sh-docs-areas'));
      pane.append(box);
    }
    ctx.setText(box.firstChild, `Docs (${m.docs.length})`);
    const sel = box.querySelector(':scope > .sh-bar'), rs = checkedNow();
    patch(sel, barOf(rs));
    sel.hidden = !rs.length;
    ctx.list(box.lastChild, areasOf(m.docs), (a) => `${m.many}|${a.repo}|${a.area || ''}`, (a) => {
      const place = areaOf(a.area), sec = h('div', 'sh-docs-area'), head = h('p', 'sh-docs-head');
      sec.dataset.area = a.area || '';
      const all = pickEl((on) => areaRows(S.m.docs, a.repo, a.area).forEach((r) => (on ? picks.add(r.key) : picks.delete(r.key))));
      all.firstChild.setAttribute('aria-label', `Select all of ${place.name}`);
      head.append(all, ...areaHead(place), h('span', 'sh-area-n'), ...(m.many ? [S.ctx.tag(a.repo)] : []));
      const sweep = h('button', 'btn sh-docs-sweep', 'File docs sweep card');
      sweep.type = 'button'; sweep.dataset.act = 'heals-docs';
      sweep.addEventListener('click', () => openSheet('docs', a.repo, a.area, areaRows(S.m.docs, a.repo, a.area).sort((x, y) => y.time - x.time).map((r) => r.key)));
      head.append(sweep);
      sec.append(head, h('ul', 'sh-rows'));
      return sec;
    }, (sec, a) => {
      ctx.setText(sec.querySelector('.sh-area-n'), String(a.rs.length));
      const all = sec.querySelector('.sh-docs-head .sh-check'), n = a.rs.filter((r) => picks.has(r.key)).length;
      if (all.checked !== (n === a.rs.length)) all.checked = n === a.rs.length;
      all.indeterminate = n > 0 && n < a.rs.length;
      ctx.list(sec.lastChild, a.rs.sort((x, y) => y.time - x.time), (r) => r.key, (r) => {
        const li = h('li', 'sh-row sh-doc');
        li.append(pickEl((on) => (on ? picks.add(r.key) : picks.delete(r.key))), h('div'));
        return li;
      }, fillRow);
    });
  }
  // A Docs row's text, its check box's state and its check, put in anew only where it changed.
  function fillRow(li, r) {
    const box = li.firstChild.firstChild, main = h('div', 'sh-row-main'), t = h('p', 'sh-open');
    if (box.checked !== picks.has(r.key)) box.checked = picks.has(r.key);
    S.ctx.setAttr(box, 'aria-label', `Select: ${r.title}`);
    t.append(pTag(r.level), said(h('span', 'sh-row-title'), r.title, r.e));
    const meta = h('p', 'sh-row-meta');
    meta.append(...chk.rowChips(r.e), h('code', 'sh-at', r.place || `file ${NOT_READ}`), h('span', 'sh-from', `from ${fromOf(r.e)}`));
    // A row marked fixed-unchanged shows its Last check with Drop as fixed and Keep, as a Self-heals row's detail
    // panel does (parts/heals-check.js); written in place (patch), so a refresh keeps an armed Drop as fixed.
    main.append(t, meta, ...notesOf(r.e), ...(chk.marked(r.e) ? chk.detailEls(r) : []));
    if (li.lastChild.className === 'sh-row-main') patch(li.lastChild, Array.from(main.childNodes)); else swap(li.lastChild, main);
  }
  window.DASH_APP.part('heals-docs', (shared) => {
    ({ S, h, patch, swap, said, pTag, notesOf, fromOf, areasOf, areaOf, areaHead, areaRows, openSheet, NOT_READ, chk } = shared);
    return { tabsEl, draw };
  });
})();
