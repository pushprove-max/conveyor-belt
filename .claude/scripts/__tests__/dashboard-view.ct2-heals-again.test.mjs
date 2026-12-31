// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab's Moved up to harm view (parts/heals-page.js, goneEl): each row shows its card's state (the
// snapshot's state on the harm mark, healsended()) as a badge, and a row whose card blocked or has no record gets
// Queue again, which sends `heals harm --again <id>` on its second click (issue 3052, part 1).
// Shared setup: dashboard-view.helpers.mjs (the snapshot, the posts) and dashboard-view.ct2-helpers.mjs (the page).
import assert from 'node:assert/strict';
import { T0, full, deliver, settle, cases } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const DAY = 86400000, AT = new Date(T0 - DAY).toISOString();
// A dropped entry moved up to harm as card c-<id>, its mark with the state st (none: an older engine's snapshot).
const MOVED = (id, st) => ({ repo: 'sample', id, area: 'area:board', effect: 'harm', why: 'w', time: AT, finding: `[P1] src/${id}.js:4 the ${id} row lags`,
  dropped: { why: 'harm', time: AT, filed: `c-${id}`, ended: st === 'landed' || st === 'closed', ...(st ? { state: st } : {}) } });
const STATES = { fly: 'in flight', que: 'queued', blk: 'blocked', nor: 'no record', lan: 'landed', clo: 'closed', old: null };
// A blocked move a later review listed again (healsagain()): its harm mark kept as expired, on the list (exl) or
// dropped again (exd). The engine's heals harm --again finds no dropped harm record for either.
const EXPIRED = (id, dropped) => { const { dropped: mark, ...e } = MOVED(id, 'blocked'); return { ...e, expired: mark, ...(dropped ? { dropped: { why: 'expired', time: AT } } : {}) }; };
function show() {
  const w = v2({ query: '?tab=selfheals' }), d = full();
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [], entries: [EXPIRED('exl', false)],
    docs: { areas: [], entries: [] }, dropped: Object.entries(STATES).map(([id, st]) => MOVED(id, st)).concat(EXPIRED('exd', true)) }];
  deliver(w, d);
  w.document.querySelector('.sh-tile[data-tile="harm"]').click();
  return w;
}
// The harm view's rows by their entry id (read from the place each row shows: src/<id>.js:4).
const rows = (w) => new Map(Array.from(w.document.querySelectorAll('.sh-harm-list > li.sh-harm'), (li) => [/src\/(\w+)\.js/.exec(li.querySelector('.sh-at').textContent)[1], li]));
// The state badge and its tone, read exactly (chip-quiet is the neutral tone): an ok or warn badge is neither.
const badge = (li) => { const c = li.querySelectorAll('.sh-gone-why .chip')[1]; return c ? [c.textContent, { 'chip-quiet': 'neutral', 'chip-bad': 'bad' }[[...c.classList].find((k) => k.startsWith('chip-'))] || 'other'] : null; };
const again = (li) => Array.from(li.querySelectorAll('button')).find((b) => b.dataset.act === 'harm-again') || null;

// Bug it catches: a harm row that does not say its card's state (blocked shown like in flight), a tone that marks a
// running card bad, a badge or a button drawn from an older engine's mark with no state, or Queue again on a card that
// is in flight or queued, which the engine refuses; or Queue again on a blocked move kept only as an expired mark (exl,
// exd: a review listed the finding again), which heals harm --again refuses as "the dropped record has no entry": that
// row still says blocked, with no button.
test('Moved up to harm: each row shows its card state badge, and only blocked and no record rows have Queue again', () => {
  const w = show(), rs = rows(w);
  assert.deepEqual([...rs.keys()].sort(), ['blk', 'exd', 'exl', 'fly', 'nor', 'old', 'que'], 'the landed and closed moves leave the view');
  assert.deepEqual(['fly', 'que', 'blk', 'nor', 'old', 'exl', 'exd'].map((id) => [id, badge(rs.get(id))]),
    [['fly', ['in flight', 'neutral']], ['que', ['queued', 'neutral']], ['blk', ['blocked', 'bad']], ['nor', ['no record', 'bad']], ['old', null],
      ['exl', ['blocked', 'bad']], ['exd', ['blocked', 'bad']]]);
  assert.deepEqual(['fly', 'que', 'blk', 'nor', 'old', 'exl', 'exd'].map((id) => [id, again(rs.get(id)) && again(rs.get(id)).textContent]),
    [['fly', null], ['que', null], ['blk', 'Queue again'], ['nor', 'Queue again'], ['old', null], ['exl', null], ['exd', null]]);
  assert.ok(again(rs.get('blk')).matches('button.btn'), 'Queue again is a site button');
});

// Bug it catches: Queue again sends on its first click (a card filed by a stray tap), sends another command than
// `heals harm --again <id>`, or the host's answer does not show in the page's note line.
test('Moved up to harm: Queue again sends heals harm --again <id> on its second click only, and shows the answer', async () => {
  const w = show();
  w.posts.splice(0);
  again(rows(w).get('nor')).click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [], 'the first click sends nothing');
  assert.equal(again(rows(w).get('nor')).textContent, 'Click again to queue its card');
  again(rows(w).get('nor')).click();
  await settle(); await settle(); await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => [p.url, p.body]), [['control', { action: 'heals', args: ['harm', '--again', 'nor'], repo: 'sample' }]]);
  const btn = again(rows(w).get('nor'));
  assert.match(btn.textContent, /Queued again/);
  assert.equal(btn.nextElementSibling?.textContent, 'sent to main');
  assert.equal(w.document.querySelector('#toast-stack .toast.ok'), null, 'no duplicate toast while button stays visible');
  assert.equal(w.document.querySelector('#panel-selfheals .sh-note').textContent, '', 'no duplicate note line');
  assert.ok(rows(w).get('nor'), 'the row stays in the view');
});

// Bug it catches: the refusal feedback drew the host's answer as plain text, so the command a refusal names in backticks (as
// `retry` says it for a card that waits on an owner decision) showed its backticks and no code span.
test('Moved up to harm: a Queue again refusal shows the command it names as a code span, with no backtick', async () => {
  const w = show(), said = 'The card waits on a decision. Answer it with `conveyor.sh decide c-nor yes` first.';
  w.replies = { control: { ok: false, status: 409, text: () => Promise.resolve(said) } };
  again(rows(w).get('nor')).click();
  again(rows(w).get('nor')).click();
  await settle(); await settle(); await settle();
  const btn = again(rows(w).get('nor'));
  assert.equal(btn.textContent, 'Try again');
  const why = btn.nextElementSibling, input = `Queue again refused with: ${said}`;
  assert.ok(why && why.classList.contains('af-why'), `${input}: refusal shown beside button`);
  assert.deepEqual(Array.from(why.querySelectorAll('code'), (c) => c.textContent), ['conveyor.sh decide c-nor yes'], `${input}: the refusal's code spans`);
  assert.doesNotMatch(why.textContent, /`/, `${input}: the refusal shows a backtick`);
});
