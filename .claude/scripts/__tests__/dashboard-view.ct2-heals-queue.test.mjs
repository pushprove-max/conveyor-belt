// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab's Real bug rows (parts/heals-page.js, fillRow, detailEl, barEl): a Real bug row gets Queue harm
// card on its meta line and in its detail panel, which sends `heals harm <id>` on its second click, and the selection
// bar reads Queue N harm cards with only Real bug rows checked (issue 3052, part 2). Also the batch sheet's count of
// cards (parts/heals-cards.js countOf): asked once for a set of entries kept, never while a filing is on its way.
// Shared setup: dashboard-view.helpers.mjs (the snapshot, the posts) and dashboard-view.ct2-helpers.mjs (the page).
import assert from 'node:assert/strict';
import { T0, full, deliver, refresh, settle, cases } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const AT = new Date(T0 - 86400000).toISOString();
// An entry of the list with its judge's effect (harm: a Real bug), found at src/<id>.js:4.
const ENTRY = (id, effect) => ({ repo: 'sample', id, area: 'area:board', effect, why: 'w', time: AT, finding: `[P1] src/${id}.js:4 the ${id} row lags` });
// The page with the three entries, or page w given a new snapshot of them; bug1: what bug1 carries more (a check mark);
// now: the snapshot's time.
function show(w = v2({ query: '?tab=selfheals' }), bug1 = {}, now = T0) {
  const d = full(now);
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [],
    entries: [{ ...ENTRY('bug1', 'harm'), ...bug1 }, ENTRY('bug2', 'harm'), ENTRY('cln', 'cleanup')], docs: { areas: [], entries: [] }, dropped: [] }];
  deliver(w, d);
  return w;
}
// The list's rows by their entry id (read from the place each row shows).
const rows = (w) => new Map(Array.from(w.document.querySelectorAll('.sh-entries .sh-rows > li.sh-row'), (li) => [/src\/(\w+)\.js/.exec(li.querySelector('.sh-at').textContent)[1], li]));
const queue = (li) => li.querySelector('.sh-row-meta button[data-act="harm"]');
const barUp = (w) => w.document.querySelector('.sh-bar button[data-act="harm"]');
const check = (w, id) => { const b = rows(w).get(id).querySelector('.sh-check'); b.checked = true; b.dispatchEvent(new w.Event('change')); };

// Bug it catches: a Real bug row with no button of its own, or one drawn on a row of another kind.
test('Real bug row: Queue harm card on its meta line, none on a row of another kind', () => {
  const rs = rows(show());
  assert.equal(queue(rs.get('bug1')) && queue(rs.get('bug1')).textContent, 'Queue harm card');
  assert.ok(queue(rs.get('bug1')).matches('button.btn'), 'Queue harm card is a site button');
  assert.equal(rs.get('cln').querySelector('.sh-row-meta button'), null, 'a Cleanup row has no button');
});

// Bug it catches: Queue harm card files on its first click (a stray tap), a refresh or the row's own click that drops
// the armed state, or a command other than `heals harm <id>`.
test('Real bug row: Queue harm card sends heals harm <id> on its second click only', async () => {
  const w = show();
  w.posts.splice(0);
  queue(rows(w).get('bug1')).click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [], 'the first click sends nothing');
  assert.equal(queue(rows(w).get('bug1')).textContent, 'Click again to file its own follow-up card');
  queue(rows(w).get('bug1')).click();
  await settle(); await settle(); await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => [p.url, p.body]), [['control', { action: 'heals', args: ['harm', 'bug1'], repo: 'sample' }]]);
  assert.equal(w.document.querySelector('.sh-entries .sh-note').textContent, 'Moved up to harm: sent to main');
});

// Bug it catches (review E1): a refresh between the two clicks that puts a check chip before the button (Check which
// are fixed marks the entry open) shifted the unkeyed button, so the second click armed a new one and sent nothing.
test('Real bug row: a refresh that adds a check chip keeps Queue harm card armed', async () => {
  const w = show();
  w.posts.splice(0);
  queue(rows(w).get('bug1')).click();
  refresh(w); show(w, { check: { verdict: 'open', time: AT } });
  await settle();
  assert.ok(rows(w).get('bug1').querySelector('.sh-row-meta > .chip'), 'the refresh drew the check chip');
  assert.equal(queue(rows(w).get('bug1')).textContent, 'Click again to file its own follow-up card');
  queue(rows(w).get('bug1')).click();
  await settle(); await settle(); await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => [p.url, p.body]), [['control', { action: 'heals', args: ['harm', 'bug1'], repo: 'sample' }]]);
});

// Bug it catches: the detail panel of a Real bug (its button, or its hint: review E3) still reads Move up to harm, or
// another kind's panel reads Queue harm card.
test('Detail panel: a Real bug reads Queue harm card, another kind keeps Move up to harm', () => {
  const w = show(), up = () => w.document.querySelector('.sh-detail button[data-act="harm"]').textContent;
  const hint = () => w.document.querySelector('.sh-detail .sh-acts + .sh-hint').textContent;
  rows(w).get('bug2').querySelector('.sh-open').click();
  assert.equal(up(), 'Queue harm card');
  assert.match(hint(), /^Queue its harm card when/);
  rows(w).get('cln').querySelector('.sh-open').click();
  assert.equal(up(), 'Move up to harm');
  assert.match(hint(), /^Move up to harm when/);
});

// Bug it catches: the bar keeps Move up to harm with only Real bug rows checked, or says Queue harm cards for mixed rows.
test('Selection bar: Queue 2 harm cards with two Real bug rows checked, Move up to harm with mixed rows', () => {
  const w = show();
  check(w, 'bug1'); check(w, 'bug2');
  assert.equal(barUp(w).textContent, 'Queue 2 harm cards');
  check(w, 'cln');
  assert.equal(barUp(w).textContent, 'Move up to harm');
});

// Bug it catches (issue 3139): the sheet asked `heals batch --count` again on each redraw of a new snapshot, and while
// its filing was on its way; each count of a large batch is a long run on the build machine under the list's lock.
test('Batch sheet: 5 draws of one set of kept entries send 1 count, and none while the filing is on its way', async () => {
  const w = v2({ query: '?tab=selfheals&sheet=batch%7Csample%7Carea%3Aboard' });
  let answer;
  w.replies = { control: new Promise((r) => { answer = r; }) };
  // Each count asked: its command, then its ids sorted (the sheet sends them in its own order).
  const counts = () => w.posts.filter((p) => p.url === 'control' && p.body.args.includes('--count')).map((p) => [...p.body.args.slice(0, 3), ...p.body.args.slice(3).sort()]);
  for (let i = 0; i < 5; i += 1) { if (i) refresh(w); show(w, {}, T0 + i * 60000); await settle(); }
  assert.deepEqual(counts(), [['batch', 'area:board', '--count', 'bug1', 'bug2', 'cln']]);
  answer({ ok: true, status: 200, text: () => Promise.resolve('2') });
  await settle(); await settle(); await settle();
  const queueBtn = () => w.document.querySelector('.sh-sheet [data-act="sheet-queue"]');
  assert.equal(queueBtn().textContent, 'File 2 batch cards and queue');
  let filed;
  w.replies.control = new Promise((r) => { filed = r; });
  w.posts.splice(0);
  queueBtn().click(); await settle();
  queueBtn().click(); await settle();
  assert.equal(w.posts.length, 1, 'the second click sends the filing');
  assert.ok(w.posts[0].body.args.includes('--queue'));
  // A new set of kept entries and a new snapshot while the filing is on its way: no count is asked.
  const box = w.document.querySelector('.sh-sheet-row[data-key="sample:cln"] input.sh-check');
  box.checked = false; box.dispatchEvent(new w.Event('change'));
  refresh(w); show(w, {}, T0 + 5 * 60000); await settle();
  assert.deepEqual(counts(), [], 'no count while the filing is on its way');
  w.replies.control = Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('1') });
  filed({ ok: false, status: 500, text: () => Promise.resolve('refused') });
  await settle(); await settle(); await settle();
  assert.deepEqual(counts(), [['batch', 'area:board', '--count', 'bug1', 'bug2']],'the set kept now is counted once the filing ends');
});
