// SPDX-License-Identifier: Apache-2.0
// Order first on held issues in All open issues (issue 2089), on Control Tower v2's page (index.html). Bug: Order first
// sent only `control order`, so a held issue stayed in the record's held list with a pin, the engine skipped it, and
// the Board said nothing of it. Order first now releases each plain hold of yours after the pin, keeps every other
// hold, and the Board tags a pin that is still held. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { deliver, settle, full, act, bcard, record, issuesP, expand, cases } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// v2's page at Open Issues, the view of All open issues.
const page = () => v2({ query: '?tab=overview&view=issues' });
const bodies = (w) => w.posts.splice(0).map((p) => p.body);
// The line's words, without the Undo button on it.
const note = (w) => expand(w, 'rules-issues').querySelector('.board-note').textContent.replace(/\s*Undo$/, '');
const P = 'https://github.com/example/sample/issues';
// The host answers the Board's posts with these, one a post in turn, the last for each post after it; a later
// w.reply = ... sets the answer to each post from then on.
const answers = (w, ...rs) => Object.defineProperty(w, 'reply', { configurable: true,
  get: () => (rs.length > 1 ? rs.shift() : rs[0]), set: (r) => { rs = [r]; } });
const issue = (issue) => ({ repo: 'sample', issue, title: `Issue ${issue}`, priority: 'P2', labels: ['P2'], created: '2026-11-01T00:00:00Z' });
// The snapshot with #30 to #33 held by you and listed in All open issues: #30 a plain hold, #31 a split umbrella,
// #32 opened by someone outside the project, #33 held again after an edit; #34, when the record holds it, is a hold the
// snapshot's held list does not show yet. held and order: the record's.
function heldSnap(held, order) {
  const d = full(), r = d.panels.rules.data, b = d.panels.board.data;
  for (const c of [r.control, b.control]) { c.held = held.slice(); c.order = order.slice(); }
  r.open.issues = [20, 21, 22, 30, 31, 32, 33, 34].map(issue);
  const you = { 30: { kind: 'you' }, 31: { kind: 'you' }, 32: { kind: 'you', outside: true }, 33: { kind: 'you', changed: 'someone' } };
  r.open.held = r.open.held.filter((x) => x.issue !== 76)
    .concat([30, 31, 32, 33].map((n) => Object.assign(issue(n), { url: `${P}/${n}`, reasons: [you[n]] }, n === 31 ? { umbrella: [40, 41] } : {})));
  b.held = [30, 31].map((n) => ({ repo: 'sample', card: null, issue: n, title: `Issue ${n}`, url: `${P}/${n}` }));
  return d;
}
// heldSnap's snapshot with 51 more plain holds of yours, #1000 to #1050: more than one release takes (RELEASE_MAX, 50).
function many(ns) {
  const d = heldSnap(ns, []), r = d.panels.rules.data;
  r.open.issues = r.open.issues.concat(ns.map(issue));
  r.open.held = r.open.held.concat(ns.map((n) => Object.assign(issue(n), { url: `${P}/${n}`, reasons: [{ kind: 'you' }] })));
  return d;
}
const orderFirst = (w, ns) => {
  for (const n of ns) {
    const b = issuesP(w).querySelector(`.rules-issue[data-issue="${n}"] [data-act="pick"]`);
    b.checked = true; b.dispatchEvent(new w.Event('change'));
  }
  act(issuesP(w), 'bulk-order').click();
};

// Bug it catches: Order first of a held issue sent only the pin, so #30 sat pinned and held and never built. Its
// Undo then put back only the pins, so #30 stayed released.
test('v2 Open Issues: Order first of a plain held issue pins it, then releases it, and its Undo holds it again and unpins it', async () => {
  const w = page();
  deliver(w, heldSnap([30], [21]));
  answers(w, record({ held: [30], order: [30, 21] }), record({ held: [], order: [30, 21] }));
  orderFirst(w, [30]);
  for (let i = 0; i < 4; i += 1) await settle();
  assert.deepEqual(bodies(w), [
    { action: 'order', args: ['--was', '["21"]', '30', '21'], repo: 'sample' },
    { action: 'release', args: ['--plain', '30'], repo: 'sample' },
  ], 'Order first of #30 (held by you, plain) over order [21]: the pin, then the release');
  assert.equal(note(w), 'Done. Queue forecast updates in about a minute.', 'Order first of #30: no pinned issue is still held');
  w.reply = record({ held: [30], order: [30, 21] });
  expand(w, 'rules-issues').querySelector('.board-note [data-act="undo"]').click();
  await settle(); await settle(); await settle();
  assert.deepEqual(bodies(w), [
    { action: 'hold', args: ['30'], repo: 'sample' },
    { action: 'unpin', args: ['30'], repo: 'sample' },
  ], 'Undo of Order first of #30 over order [21]: #30 held again, then its pin taken off, #21 kept');
});

// Bug it catches: Order first released every pinned issue, or said "Done" of the ones it left held. A split umbrella
// (a release clears the split's hold and builds nothing), an issue opened by someone outside the project and one
// changed after your yes stay held, and the line says how many.
// A hold whose reason the snapshot does not show yet (#34) is not known to be plain, so it stays too.
test('v2 Open Issues: Order first keeps a split, an outside and a changed hold, releases only the plain one, and counts the held ones', async () => {
  const w = page();
  deliver(w, heldSnap([30, 31, 32, 33, 34], []));
  const order = [30, 31, 32, 33, 34];
  answers(w, record({ held: order, order, released: { 33: { at: '2026-11-30T00:00:00Z', changed: 'someone' } } }), record({ held: [31, 32, 33, 34], order }));
  orderFirst(w, [30, 31, 32, 33, 34]);
  for (let i = 0; i < 4; i += 1) await settle();
  assert.deepEqual(bodies(w), [
    { action: 'order', args: ['--was', '[]', '30', '31', '32', '33', '34'], repo: 'sample' },
    { action: 'release', args: ['--plain', '30'], repo: 'sample' },
  ], 'Order first of #30 (plain), #31 (split), #32 (outside), #33 (changed), #34 (no reason listed), all held by you, over no pins');
  assert.equal(note(w), 'Done. 4 pinned issues are still held: Queue them to build them.', 'the line after Order first of #30-#34');
});

// Bug it catches: the line for one issue still held said "1 pinned issues ... Queue them".
test('v2 Open Issues: Order first with one pinned issue still held says so of one issue', async () => {
  const w = page();
  deliver(w, heldSnap([31], []));
  w.reply = record({ held: [31], order: [31] });
  orderFirst(w, [31]);
  for (let i = 0; i < 4; i += 1) await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '[]', '31'], repo: 'sample' }], 'Order first of #31 (split, held by you), over no pins');
  assert.equal(note(w), 'Done. 1 pinned issue is still held: Queue it to build it.', 'the line after Order first of #31');
});

// Bug it catches: Order first chose its releases and its count from the snapshot shown, not from the host's answer to
// the pin. #30, a plain hold on screen, was held again after an edit since (the record's released.30.changed), and
// #20, not held on screen, was held from the CLI since: the Board released #30 and said nothing of either.
test('v2 Open Issues: Order first releases and counts from the host\'s answer to the pin, not from the snapshot shown', async () => {
  const w = page();
  deliver(w, heldSnap([30], []));
  w.reply = record({ held: [20, 30], order: [30, 20], released: { 30: { at: '2026-11-30T00:00:00Z', changed: 'someone' } } });
  orderFirst(w, [30, 20]);
  for (let i = 0; i < 4; i += 1) await settle();
  assert.deepEqual(bodies(w), [{ action: 'order', args: ['--was', '[]', '20', '30'], repo: 'sample' }],
    'Order first of #20 and #30 (snapshot: #30 a plain hold, #20 not held; answer: both held, #30 changed): the pin alone');
  assert.equal(note(w), 'Done. 2 pinned issues are still held: Queue them to build them.', 'the line after Order first of #20 and #30');
});

// Bug it catches: Order first of more plain holds than one release takes (RELEASE_MAX, 50) sent them in one release,
// which the host refuses (dashboard_server_control.py), and its Undo held them again in one request too.
test('v2 Open Issues: Order first of 51 plain holds releases them 50 a request, and its Undo holds them again 50 a request', async () => {
  const w = page(), ns = Array.from({ length: 51 }, (_, i) => 1000 + i), s = ns.map(String);
  deliver(w, many(ns));
  answers(w, record({ held: ns, order: ns }), record({ held: [1050], order: ns }), record({ held: [], order: ns }));
  orderFirst(w, ns);
  for (let i = 0; i < 5; i += 1) await settle();
  assert.deepEqual(bodies(w), [
    { action: 'order', args: ['--was', '[]'].concat(s), repo: 'sample' },
    { action: 'release', args: ['--plain'].concat(s.slice(0, 50)), repo: 'sample' },
    { action: 'release', args: ['--plain', '1050'], repo: 'sample' },
  ], 'Order first of #1000-#1050 (all plain holds) over no pins: the pin, then two releases');
  w.reply = record({ held: ns, order: ns });
  expand(w, 'rules-issues').querySelector('.board-note [data-act="undo"]').click();
  for (let i = 0; i < 5; i += 1) await settle();
  assert.deepEqual(bodies(w), [
    { action: 'hold', args: s.slice(0, 50), repo: 'sample' },
    { action: 'hold', args: ['1050'], repo: 'sample' },
    { action: 'unpin', args: s.slice(0, 50), repo: 'sample' },
    { action: 'unpin', args: ['1050'], repo: 'sample' },
  ], 'Undo of Order first of #1000-#1050 over no pins: two holds, then two unpins');
});

// Bug it catches: each release batch after the first used the host's answer to the pin. #1050 was released from the
// CLI, edited by its collaborator and held again by Conveyor (released.1050.changed) before the second batch, and the
// Board released it again; its Undo also held an issue Order first did not release.
test('v2 Open Issues: Order first of 51 plain holds checks each release batch against the host\'s last answer', async () => {
  const w = page(), ns = Array.from({ length: 51 }, (_, i) => 1000 + i), s = ns.map(String);
  deliver(w, many(ns));
  answers(w, record({ held: ns, order: ns }),
    record({ held: [1050], order: ns, released: { 1050: { at: '2026-11-30T00:00:00Z', sum: 'a'.repeat(64), changed: 'someone' } } }));
  orderFirst(w, ns);
  for (let i = 0; i < 5; i += 1) await settle();
  assert.deepEqual(bodies(w), [
    { action: 'order', args: ['--was', '[]'].concat(s), repo: 'sample' },
    { action: 'release', args: ['--plain'].concat(s.slice(0, 50)), repo: 'sample' },
  ], 'Order first of #1000-#1050 (pin answer: all held; first release answer: #1050 held again after an edit): no second release');
  assert.equal(note(w), 'Done. 1 pinned issue is still held: Queue it to build it.', 'the line after Order first of #1000-#1050, #1050 held again');
  w.reply = record({ held: ns, order: ns });
  expand(w, 'rules-issues').querySelector('.board-note [data-act="undo"]').click();
  for (let i = 0; i < 5; i += 1) await settle();
  assert.deepEqual(bodies(w), [
    { action: 'hold', args: s.slice(0, 50), repo: 'sample' },
    { action: 'unpin', args: s.slice(0, 50), repo: 'sample' },
    { action: 'unpin', args: ['1050'], repo: 'sample' },
  ], 'Undo of Order first of #1000-#1050 with #1050 left held: one hold of the 50 released, then two unpins');
});

// Bug it catches: the second release batch was a plain release. The first batch's answer still held #1050 plainly;
// then #1050 was released from the CLI, edited by its collaborator and held again by Conveyor before the second batch
// came, and that release cleared the new hold. The batch now goes as `release --plain`, which the host refuses for a
// hold set again after an edit (t_holdlogplain, conveyor/tests/holdlog.test.sh); here the host answers that it kept
// #1050 held, and the Board must neither count #1050 as queued nor hold it again on Undo.
test('v2 Open Issues: Order first of 51 plain holds sends each release as --plain and believes the host\'s answer that it kept one held', async () => {
  const w = page(), ns = Array.from({ length: 51 }, (_, i) => 1000 + i), s = ns.map(String);
  deliver(w, many(ns));
  answers(w, record({ held: ns, order: ns }), record({ held: [1050], order: ns }),
    record({ held: [1050], order: ns, released: { 1050: { at: '2026-11-30T00:00:00Z', sum: 'a'.repeat(64), changed: 'someone' } } }));
  orderFirst(w, ns);
  for (let i = 0; i < 5; i += 1) await settle();
  assert.deepEqual(bodies(w), [
    { action: 'order', args: ['--was', '[]'].concat(s), repo: 'sample' },
    { action: 'release', args: ['--plain'].concat(s.slice(0, 50)), repo: 'sample' },
    { action: 'release', args: ['--plain', '1050'], repo: 'sample' },
  ], 'Order first of #1000-#1050 (first release answer: #1050 a plain hold; second: #1050 held again after an edit): two --plain releases');
  assert.equal(note(w), 'Done. 1 pinned issue is still held: Queue it to build it.', 'the line after Order first of #1000-#1050, #1050 kept held by the host');
  w.reply = record({ held: ns, order: ns });
  expand(w, 'rules-issues').querySelector('.board-note [data-act="undo"]').click();
  for (let i = 0; i < 5; i += 1) await settle();
  assert.deepEqual(bodies(w), [
    { action: 'hold', args: s.slice(0, 50), repo: 'sample' },
    { action: 'unpin', args: s.slice(0, 50), repo: 'sample' },
    { action: 'unpin', args: ['1050'], repo: 'sample' },
  ], 'Undo of Order first of #1000-#1050 with #1050 kept held by the second release: one hold of the 50 released, then two unpins');
});

// Bug it catches: a pinned issue that is still held showed nothing on its row or its card, so the owner could not see
// why it did not build. The row is read on Open Issues, the card on Held & Queued, each as the owner shows it.
test('v2 page: a pinned held issue shows Pinned, still held on its row and its card; a pinned queued one does not', () => {
  const w = page();
  deliver(w, heldSnap([30, 31], [30, 21]));
  const tagged = (el) => Array.from(el.querySelectorAll('.chip')).some((c) => c.textContent.trim().endsWith('Pinned, still held'));
  const row = (n) => issuesP(w).querySelector(`.rules-issue[data-issue="${n}"]`);
  assert.ok(tagged(row(30)), 'row of #30 (held [30, 31], order [30, 21]) has the tag');
  assert.ok(!tagged(row(21)), 'row of #21 (pinned, queued) has no tag');
  assert.ok(!tagged(row(31)), 'row of #31 (held, not pinned) has no tag');
  shown(w, 'board');
  assert.ok(tagged(bcard(w, 30)), 'card of #30 (held [30, 31], order [30, 21]) has the tag');
  assert.ok(!tagged(bcard(w, 21)), 'card of #21 (pinned, queued) has no tag');
  assert.ok(!tagged(bcard(w, 31)), 'card of #31 (held, not pinned) has no tag');
});
