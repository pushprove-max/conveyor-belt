// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab's two sub-tabs and its Docs list (parts/heals-page.js asks for it by name, DASH_APP.use; issue
// 3052, part 3). Under the title block, a tab list drawn with the tab bar of parts/health-tuning.js: Self-heals list (N),
// the entries on the list, and Docs (N), the entries of the docs list. Self-heals list shows the page's list pane (the
// tiles, the area cards, the search field, Sort, the kind chips, the rows, the detail panel and Dropped entries); Docs
// shows the Docs pane alone: its lede, its areas and their rows, whose entries never expire (no days-left ring). The
// pane not picked is hidden, so each keeps its nodes. The sub-tab is the address's ?list=docs (none: Self-heals list),
// read at each draw, so a reload and the Back button keep it. The tab's count in the top bar does not change.
(() => {
  'use strict';
  const TABS = [['list', 'Self-heals list'], ['docs', 'Docs']];
  let S, h, patch, swap, said, pTag, notesOf, fromOf, areasOf, areaOf, areaHead, areaRows, openSheet, NOT_READ;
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
    drawDocs(m, p.dpane);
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
      box.append(h('h3', 'sh-sub'), h('p', 'sh-lede', 'Guides and READMEs that leave out or misdescribe what the code does. No entry expires.'), h('div', 'sh-docs-areas'));
      pane.append(box);
    }
    ctx.setText(box.firstChild, `Docs (${m.docs.length})`);
    ctx.list(box.lastChild, areasOf(m.docs), (a) => `${m.many}|${a.repo}|${a.area || ''}`, (a) => {
      const place = areaOf(a.area), sec = h('div', 'sh-docs-area'), head = h('p', 'sh-docs-head');
      sec.dataset.area = a.area || '';
      head.append(...areaHead(place), h('span', 'sh-area-n'), ...(m.many ? [S.ctx.tag(a.repo)] : []));
      const sweep = h('button', 'btn sh-docs-sweep', 'File docs sweep card');
      sweep.type = 'button'; sweep.dataset.act = 'heals-docs';
      sweep.addEventListener('click', () => openSheet('docs', a.repo, a.area, areaRows(S.m.docs, a.repo, a.area).sort((x, y) => y.time - x.time).map((r) => r.key)));
      head.append(sweep);
      sec.append(head, h('ul', 'sh-rows'));
      return sec;
    }, (sec, a) => {
      ctx.setText(sec.querySelector('.sh-area-n'), String(a.rs.length));
      ctx.list(sec.lastChild, a.rs.sort((x, y) => y.time - x.time), (r) => r.key, () => { const li = h('li', 'sh-row sh-doc'); li.append(h('div')); return li; }, (li, r) => {
        const main = h('div', 'sh-row-main'), t = h('p', 'sh-open');
        t.append(pTag(r.level), said(h('span', 'sh-row-title'), r.title, r.e));
        const meta = h('p', 'sh-row-meta');
        meta.append(h('code', 'sh-at', r.place || `file ${NOT_READ}`), h('span', 'sh-from', `from ${fromOf(r.e)}`));
        main.append(t, meta, ...notesOf(r.e));
        swap(li.firstChild, main);
      });
    });
  }
  window.DASH_APP.part('heals-docs', (shared) => {
    ({ S, h, patch, swap, said, pTag, notesOf, fromOf, areasOf, areaOf, areaHead, areaRows, openSheet, NOT_READ } = shared);
    return { tabsEl, draw };
  });
})();
