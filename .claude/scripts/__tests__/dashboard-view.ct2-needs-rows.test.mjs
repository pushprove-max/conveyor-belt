// SPDX-License-Identifier: Apache-2.0
// Needs you's rows, in Control Tower v2's Action Dock (index.html), through a new snapshot of the same card: what the
// owner started in a row (a Close clicked once, the focus in a field) is still there after it. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { deliver, next, settle, full, cases } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// Needs you as the dock shows it (shown() throws when the page hides the panel).
const needs = (w) => shown(w, 'needs');

// Bug: the blocked row's key changed when the snapshot marked its branch on main, so the row was drawn anew with a
// new Close; the Close clicked once was gone, and the second click only armed the new one.
test('v2 Needs you: a Close clicked once on a blocked card still closes it after the snapshot marks its branch on main', async () => {
  const w = v2({ list: ['needs'] });
  const d = full();
  deliver(w, d);
  const close = () => needs(w).querySelector('li[data-key="blocked:c2-13"] button[data-act="close"]');
  close().click();
  await settle();
  assert.deepEqual(w.posts, [], 'the first click sends nothing');
  d.panels.needs.data.cards.blocked[0].onMain = true;
  next(w, d);
  assert.ok(needs(w).querySelector('li[data-key="blocked:c2-13"] .on-main'), 'the row says its branch is on main');
  close().click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'close', args: ['13'], repo: 'sample' } }]);
});

// Bug: the full snapshot's row replaced the row of a card first drawn from its records, and the focus in its Condition
// field was dropped with the old row: the row is kept, its field the same node (#1935).
test('v2 Needs you: the full snapshot of a card drawn from its records keeps the focus on its Condition field', () => {
  const w = v2({ list: ['needs'] });
  const d = full(), c = d.panels.needs.data.cards.waiting[0];
  const field = () => needs(w).querySelector(`li[data-key^="waiting:${c.card}"] input[aria-label="Condition for the yes to #${c.issue}"]`);
  c.fromRecords = true;
  deliver(w, d);
  const was = field();
  was.focus();
  next(w, full());
  assert.equal(field(), was, 'the row and its field are kept');
  assert.equal(field().closest('li').dataset.key, `waiting:${c.card}`, 'the full card\'s row');
  assert.equal(w.document.activeElement, field(), 'the focus is on the row\'s Condition field');
});

// Bug: a records-only blocked row was replaced by the full row when the snapshot first gave the whole card (with
// onMain true); the Close clicked once was on the old row, so the next click on the new row only armed it.
test('v2 Needs you: a Close clicked once on a records-only blocked card still closes it after the full snapshot', async () => {
  const w = v2({ list: ['needs'] });
  const d = full();
  d.panels.needs.data.cards.blocked[0].fromRecords = true;
  deliver(w, d);
  const close = () => needs(w).querySelector('li[data-key^="blocked:c2-13"] button[data-act="close"]');
  close().click();
  await settle();
  assert.deepEqual(w.posts, [], 'the first click sends nothing');
  const d2 = full();
  d2.panels.needs.data.cards.blocked[0].onMain = true;
  next(w, d2);
  assert.equal(close().closest('li').dataset.key, 'blocked:c2-13', 'the full card\'s row');
  close().click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'close', args: ['13'], repo: 'sample' } }]);
});

// Bug: the Close was armed again when the full snapshot came, so its five-second window started again: a Close clicked
// once, then again six seconds later, closed the card. The window ends five seconds after the first click: the row and
// its Close are kept (#1935), so the first click's own window ends it.
test('v2 Needs you: the full snapshot of a records-only blocked card keeps the end of its Close window', async () => {
  const w = v2({ list: ['needs'] });
  const d = full();
  d.panels.needs.data.cards.blocked[0].fromRecords = true;
  deliver(w, d);
  const close = () => needs(w).querySelector('li[data-key^="blocked:c2-13"] button[data-act="close"]');
  const was = close();
  w.timeouts = [];
  was.click();
  const arm = w.timeouts.slice();
  assert.equal(arm.length, 1, `the first click starts one window: ${JSON.stringify(arm.map((t) => t.ms))}`);
  w.clock += 4000;
  w.timeouts = [];
  next(w, full());
  assert.equal(close(), was, 'the full card\'s row keeps its Close');
  assert.ok(close().hasAttribute('data-armed'), 'the Close is still armed');
  assert.deepEqual(w.timeouts.map((t) => t.ms), [], 'the full snapshot starts no new window');
  w.clock += 1000;
  arm[0].fn();
  assert.ok(!close().hasAttribute('data-armed'), 'the window ended');
  close().click();
  await settle();
  assert.deepEqual(w.posts, [], 'a click six seconds after the first only arms Close again');
});

// Bug: the issue link of a records-only waiting or blocked row lost the focus when the full snapshot came: the row is
// kept, its link the same node (#1935).
for (const kind of ['waiting', 'blocked']) {
  test(`v2 Needs you: the full snapshot of a ${kind} card drawn from its records keeps the focus on its issue link`, () => {
    const w = v2({ list: ['needs'] });
    const d = full(), c = d.panels.needs.data.cards[kind][0];
    const link = () => needs(w).querySelector(`li[data-key^="${kind}:${c.card}"] a.issue`);
    c.fromRecords = true;
    deliver(w, d);
    const was = link();
    was.focus();
    assert.equal(w.document.activeElement, was, 'the link took the focus');
    next(w, full());
    assert.equal(link(), was, 'the row and its link are kept');
    assert.equal(w.document.activeElement, link(), 'the focus is on the row\'s issue link');
  });
}

// Bug: a card with no issue (issue 0) and no name from the snapshot, such as a Tests page card, showed "branch" in its
// row, so the owner saw its card id only after starting an action. Its row names it by its card id; a main-red fix
// card keeps the name the snapshot gives it.
test('v2 Needs you: a waiting or blocked card with no issue and no name is named by its card id', () => {
  const w = v2({ list: ['needs'] });
  const d = full(), { waiting, blocked } = d.panels.needs.data.cards;
  Object.assign(waiting[0], { issue: 0, url: null });
  Object.assign(blocked[0], { issue: 0, url: null });
  blocked.push({ ...blocked[0], card: 'c2-14', name: 'Main is red (0123456789ab)' });
  deliver(w, d);
  const label = (key) => needs(w).querySelector(`li[data-key^="${key}"] .row-main .issue`).textContent;
  assert.equal(label('waiting:c1-12'), 'card c1-12', 'the waiting Tests page card');
  assert.equal(label('blocked:c2-13'), 'card c2-13', 'the blocked card with no issue');
  assert.equal(label('blocked:c2-14'), 'Main is red (0123456789ab)', 'the main-red fix card keeps its name');
});
