// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab's two sub-tabs (parts/heals-docs.js, drawn with the tab bar of parts/health-tuning.js): Self-heals
// list (N) and Docs (N) under the title block; Docs shows the Docs areas and none of the list's controls, and the
// address keeps the sub-tab as ?list=docs (issue 3052, part 3).
// Shared setup: dashboard-view.helpers.mjs (the snapshot) and dashboard-view.ct2-helpers.mjs (the page).
import assert from 'node:assert/strict';
import { T0, full, deliver, refresh, settle, cases } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const AT = new Date(T0 - 86400000).toISOString();
const ENTRY = (id, area) => ({ repo: 'sample', id, area, effect: 'self-heals', heal: 'wait', why: 'w', time: AT, finding: `[P2] src/${id}.js:4 the ${id} row lags` });
// The page with three entries on the list and two docs entries in two areas; query: the address it opens at.
function show(query = '?tab=selfheals') {
  const w = v2({ query }), d = full();
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [], dropped: [],
    entries: [ENTRY('a1', 'area:board'), ENTRY('a2', 'area:board'), ENTRY('a3', 'area:engine')],
    docs: { areas: [], entries: [ENTRY('d1', 'area:docs'), ENTRY('d2', 'area:guide')] } }];
  deliver(w, d);
  return w;
}
const $ = (w, sel) => w.document.querySelector(sel);
const tabs = (w) => Array.from(w.document.querySelectorAll('.sh-head + [role="tablist"] > [role="tab"]'), (b) => [b.textContent, b.getAttribute('aria-selected')]);
// Shown: in the page and in no hidden part of it (the sub-tab not picked is hidden).
const shown = (n) => Boolean(n) && !n.closest('[hidden]');
// What the Self-heals list sub-tab holds: none of it may show on Docs.
const LIST = ['.sh-search', '.sh-sort', '.sh-chips', '.sh-tiles', '.sh-entries .sh-row', '.sh-detail', '.sh-areas'];
const listShown = (w) => LIST.filter((sel) => shown($(w, sel)));

// Bug it catches: no tab list under the title block, a tab without its count, or a page that opens on Docs (or on
// both) with no list parameter.
test('Sub-tabs: Self-heals list (3) and Docs (2) under the title block, the list picked with no list parameter', () => {
  const w = show();
  assert.deepEqual(tabs(w), [['Self-heals list (3)', 'true'], ['Docs (2)', 'false']]);
  assert.deepEqual(listShown(w), LIST, 'the list sub-tab shows the search field, Sort, chips, tiles, rows and detail panel');
  assert.equal(shown($(w, '.sh-docs-area')), false, 'the Docs areas are not shown on the list sub-tab');
});

// Bug it catches: Docs that still shows the list's search field, chips, tiles or rows, draws no Docs area, or is not
// kept in the address (a reload would open the list again).
test('Sub-tabs: a click on Docs shows the Docs areas alone and writes list=docs to the address', async () => {
  const w = show();
  $(w, '[role="tab"][data-tab="docs"]').click();
  await settle();
  assert.equal(new URL(w.location.href).searchParams.get('list'), 'docs');
  assert.deepEqual(tabs(w), [['Self-heals list (3)', 'false'], ['Docs (2)', 'true']]);
  assert.deepEqual(Array.from(w.document.querySelectorAll('.sh-docs-area'), (a) => [a.dataset.area, shown(a)]), [['area:docs', true], ['area:guide', true]]);
  assert.equal(Array.from(w.document.querySelectorAll('.sh-doc')).filter(shown).length, 2, 'both Docs rows are shown');
  assert.deepEqual(listShown(w), [], 'Docs shows none of the list controls');
  $(w, '[role="tab"][data-tab="list"]').click();
  await settle();
  assert.equal(new URL(w.location.href).searchParams.get('list'), null, 'the list sub-tab has no list parameter');
  assert.deepEqual(listShown(w), LIST);
});

// Bug it catches: a page opened (a reload, a link, Back) at an address with list=docs that opens on the list.
test('Sub-tabs: list=docs in the address opens the page on Docs', () => {
  const w = show('?tab=selfheals&list=docs');
  assert.deepEqual(tabs(w), [['Self-heals list (3)', 'false'], ['Docs (2)', 'true']]);
  assert.equal(shown($(w, '.sh-docs-area')), true);
  assert.deepEqual(listShown(w), []);
});

// Bug it catches: a Docs row that a check marked shows no check chip, or a fixed-unchanged one has no Last check and no
// Drop as fixed and Keep, so the owner cannot act on the Docs entries the check found fixed (issue 3158).
test('Docs rows: the check chip of each checked entry, and Last check with Drop as fixed and Keep on a fixed-unchanged one', async () => {
  const w = v2({ query: '?tab=selfheals&list=docs' }), d = full();
  const check = (verdict) => ({ run: 'r1', time: AT, sha: 'abcdef1234', verdict, why: 'The page now names the flag.', by: 'second', ...(verdict === 'fixed-unchanged' ? { file: 'docs/d1.md' } : {}) });
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [], dropped: [], entries: [],
    docs: { areas: [], entries: [{ ...ENTRY('d1', 'area:docs'), check: check('fixed-unchanged') }, { ...ENTRY('d2', 'area:docs'), check: check('open') }, ENTRY('d3', 'area:docs')] } }];
  deliver(w, d);
  const row = (id) => Array.from(w.document.querySelectorAll('.sh-doc')).find((li) => li.textContent.includes(`src/${id}.js`));
  const chip = (id) => (row(id).querySelector('.sh-row-meta > .chip') || {}).textContent || null;
  assert.equal(chip('d1'), 'Check: fixed, file unchanged');
  assert.match(chip('d2'), /^Check: open · /);
  assert.equal(chip('d3'), null, 'an entry with no check has no chip');
  assert.equal(row('d2').querySelector('.sh-last-check'), null, 'only a fixed-unchanged row shows its Last check');
  const last = row('d1').querySelector('.sh-last-check');
  assert.match(last.textContent, /Fixed, file unchanged/);
  assert.match(last.textContent, /The page now names the flag\./);
  w.posts.splice(0);
  last.querySelector('[data-act="heals-keep"]').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => [p.body.action, p.body.args, p.body.repo]), [['heals', ['keep', 'd1'], 'sample']]);
  const drop = row('d1').querySelector('[data-act="heals-fixed"]');
  drop.click(); drop.click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => [p.body.action, p.body.args, p.body.repo]), [['heals', ['fixed', 'd1'], 'sample']]);
});

// Bug it catches (#3637): hidden Docs sub-tab built Docs DOM while inactive, rebuilt unchanged Docs rows on checkbox
// toggle or failed to invalidate rowSig on entry/check/date changes, or left stale keys in picks after a snapshot removed them.
test('Docs lazy render, rowSig memoization, and Set picks pruning: hidden Docs builds zero DOM until opened and skips rebuilding unchanged rows', async () => {
  const MIN = 60000;
  const checkOf = (verdict, time = AT, extra = {}) => ({ run: 'r1', time, sha: 'abcdef1234', verdict, why: 'The page now names the flag.', by: 'second', ...extra });
  const mkDoc = (id, area, idx, extra = {}) => ({
    ...ENTRY(id, area),
    time: new Date(T0 - (idx + 1) * MIN).toISOString(),
    finding: `[P3] docs/${id}.md:4 the ${id} page leaves out a flag`,
    ...extra,
  });
  const snapWith = (docs) => {
    const d = full();
    d.panels.declined.data.heals = [{
      repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [], dropped: [],
      entries: [ENTRY('a1', 'area:board')],
      docs: { areas: [], entries: docs },
    }];
    return d;
  };
  const docsInit = [
    mkDoc('d0', 'area:docs', 0, { check: checkOf('fixed-unchanged', AT, { file: 'docs/d0.md' }) }),
    mkDoc('d1', 'area:docs', 1, { check: checkOf('open', new Date(T0 - MIN).toISOString()) }),
    ...Array.from({ length: 58 }, (_, i) => mkDoc(`d${i + 2}`, 'area:docs', i + 2)),
    ...Array.from({ length: 5 }, (_, i) => mkDoc(`g${i}`, 'area:guide', i)),
  ];

  // 1. Opening on Self-heals list (now !== 'docs') builds zero Docs DOM, including across a live refresh.
  const w = v2({ query: '?tab=selfheals' }), doc = w.document;
  deliver(w, snapWith(docsInit));
  assert.deepEqual(tabs(w), [['Self-heals list (1)', 'true'], ['Docs (65)', 'false']]);
  assert.equal($(w, '.sh-pane-docs .sh-docs'), null, 'hidden Docs builds no .sh-docs container');
  assert.equal(doc.querySelectorAll('.sh-docs-area').length, 0, 'hidden Docs builds no area sections');
  assert.equal(doc.querySelectorAll('.sh-doc').length, 0, 'hidden Docs builds zero row nodes');
  refresh(w);
  deliver(w, snapWith(docsInit));
  assert.equal($(w, '.sh-pane-docs .sh-docs'), null, 'live refresh while Docs is hidden still builds zero Docs DOM');

  // 2. Switching to Docs renders lazily and paginates large areas at 50 rows while leaving small areas unpaginated.
  $(w, '[role="tab"][data-tab="docs"]').click();
  await settle();
  const docsArea = $(w, '.sh-docs-area[data-area="area:docs"]');
  const guideArea = $(w, '.sh-docs-area[data-area="area:guide"]');
  assert.equal(docsArea.querySelectorAll('.sh-doc').length, 50, 'area:docs renders first 50 rows of 60');
  assert.equal(docsArea.querySelector('.show-more .show-more-count').textContent, 'Showing 50 of 60');
  assert.equal(guideArea.querySelectorAll('.sh-doc').length, 5, 'small area renders all 5 rows');
  assert.equal(guideArea.querySelector('.show-more').hidden, true, 'small area hides pagination bar');

  const d0Row = () => $(w, '.sh-doc[data-key="sample:d0"]');
  const d1Row = () => $(w, '.sh-doc[data-key="sample:d1"]');
  const d2Row = () => $(w, '.sh-doc[data-key="sample:d2"]');
  const d0Title = d0Row().querySelector('.sh-row-title'), d2Title = d2Row().querySelector('.sh-row-title');
  const dropBtn = d0Row().querySelector('[data-act="heals-fixed"]');
  dropBtn.click();
  assert.equal(dropBtn.textContent, 'Click again to drop it as fixed', 'Drop as fixed armed on d0');

  // 3. Checkbox toggles and Show more skip rebuilding unchanged Docs rows via rowSig.
  let docTitleFills = 0;
  const origFill = w.DASH_APP.text.fill;
  w.DASH_APP.text.fill = function (el, ...rest) {
    if (el && el.classList && el.classList.contains('sh-row-title') && el.closest && !el.closest('.sh-entries')) docTitleFills += 1;
    return origFill.call(this, el, ...rest);
  };
  try {
    docsArea.querySelector('.show-more [data-act="list-more"]').click();
    await settle();
    assert.equal(docsArea.querySelectorAll('.sh-doc').length, 60, 'Show 50 more reveals remaining 10 rows');
    assert.equal(docsArea.querySelector('.show-more .show-more-count').textContent, 'Showing all 60');
    assert.equal(docTitleFills, 10, 'Show 50 more builds only the 10 newly revealed rows, skipping the 50 unchanged ones');
    assert.equal(d0Row().querySelector('.sh-row-title'), d0Title);

    docTitleFills = 0;
    for (const li of [d0Row(), d1Row()]) {
      const box = li.querySelector('.sh-check');
      box.checked = true;
      box.dispatchEvent(new w.Event('change'));
    }
    await settle();
    assert.equal($(w, '.sh-docs > .sh-bar .sh-bar-n').textContent, '2 selected');
    assert.equal(docTitleFills, 0, 'row checkbox toggles skip rebuilding unchanged Docs rows');
    assert.equal(d0Row().querySelector('.sh-row-title'), d0Title);
    assert.equal(d2Row().querySelector('.sh-row-title'), d2Title);
    assert.equal(dropBtn.textContent, 'Click again to drop it as fixed', 'armed Drop as fixed survives checkbox toggle');

    const guideAll = guideArea.querySelector('.sh-docs-head .sh-check');
    guideAll.checked = true;
    guideAll.dispatchEvent(new w.Event('change'));
    await settle();
    assert.equal($(w, '.sh-docs > .sh-bar .sh-bar-n').textContent, '7 selected');
    assert.equal(docTitleFills, 0, 'area checkbox toggle skips rebuilding unchanged Docs rows');

    // 4. Switching back to Self-heals list skips drawDocs during live refreshes, while Set-pruning picks.
    $(w, '[role="tab"][data-tab="list"]').click();
    await settle();
    const docsNext = [
      mkDoc('d0', 'area:docs', 0, { finding: '[P2] docs/d0.md:9 the d0 page updated', check: checkOf('fixed-unchanged', AT, { file: 'docs/d0.md' }) }),
      mkDoc('d2', 'area:docs', 2, { check: checkOf('open', new Date(T0 - MIN).toISOString()) }),
      ...docsInit.slice(3),
    ];
    refresh(w);
    deliver(w, snapWith(docsNext));
    assert.equal(docTitleFills, 0, 'live refresh while Docs is hidden does zero Docs DOM work');
  } finally {
    w.DASH_APP.text.fill = origFill;
  }

  // 5. Reopening Docs reflects Set-pruned picks and rowSig invalidation for changed rows without rebuilding unchanged ones.
  $(w, '[role="tab"][data-tab="docs"]').click();
  await settle();
  assert.equal($(w, '.sh-docs > .sh-bar .sh-bar-n').textContent, '6 selected', 'Set pruning dropped removed d1 and kept d0 + 5 guide rows');
  assert.equal(d1Row(), null);
  assert.match(d0Row().querySelector('.sh-row-title').textContent, /the d0 page updated/, 'rowSig invalidates when Docs finding changes');
  assert.match(d2Row().querySelector('.sh-row-meta').textContent, /Check: open/, 'rowSig invalidates when Docs check chip changes');

  // 6. Changing Preferences > Date invalidates Docs rowSig so check chips redraw in the new date format.
  const beforeDate = w.DASH_APP.stamp(T0 - MIN, { date: true, time: false });
  assert.ok(d2Row().querySelector('.sh-row-meta').textContent.includes(`Check: open · ${beforeDate}`));
  doc.querySelector('#customize-open').click();
  const ddmm = doc.querySelector('#customize input[name="choice-date"][value="dd/mm/yyyy"]');
  ddmm.checked = true;
  ddmm.dispatchEvent(new w.Event('change', { bubbles: true }));
  const afterDate = w.DASH_APP.stamp(T0 - MIN, { date: true, time: false });
  assert.notEqual(afterDate, beforeDate);
  assert.ok(d2Row().querySelector('.sh-row-meta').textContent.includes(`Check: open · ${afterDate}`), 'Docs rowSig invalidates when Preferences > Date changes');
});
