// SPDX-License-Identifier: Apache-2.0
// The parts of a parent issue (its GitHub sub-issues, the snapshot's open.umbrellas) on v2's Queue, at Held & Queued:
// one row a parent, with its parts done of all and the part in flight, that opens to every part with its state.
// Shared setup: dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { deliver, next, withOpen, P, cases } from './dashboard-view.helpers.mjs';
import { queue, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

// #90 has three parts: #91 landed (closed, its card in Landed today), #92 building (testing), #93 queued. #95 has the
// blocked #13 (the fixture's Needs you card), #96, still open and not picked, and #97, which waits on #92 (in Queue).
function snap() {
  const d = withOpen({ umbrellas: [
    { repo: 'sample', issue: 90, title: 'Big work', url: `${P}/90`, parts: ['#91', '#92', '#93'], done: 1, all: 3, inFlight: [92], closed: ['#91'] },
    { repo: 'sample', issue: 95, title: 'Other work', url: `${P}/95`, parts: ['#13', '#96', '#97'], done: 0, all: 3, inFlight: [], closed: [] },
  ] });
  const b = d.panels.board.data;
  b.building = [...b.building, { repo: 'sample', card: 'c7-92', issue: 92, title: 'Part two', url: `${P}/92`, step: 'tests', stepAt: b.review[0].stepAt, usd: 1, reading: true }];
  b.queue = [...b.queue, { repo: 'sample', card: null, issue: 93, title: 'Part three', url: `${P}/93`, priority: 'P2', followup: false, retried: false }];
  b.waits = [{ repo: 'sample', card: null, issue: 97, title: 'Part four', url: `${P}/97`, priority: 'P2', followup: false, retried: false, waitsFor: [92] }];
  const day = (i) => ({ repo: 'sample', card: `c9-${80 + i}`, issue: 80 + i, title: `Filler ${i}`, url: `${P}/${80 + i}`, step: 'landed', time: b.landed[0].time, usd: 1, reviews: 1 });
  b.landed = [...b.landed, ...[1, 2, 3].map(day), { ...day(4), card: 'c9-91', issue: 91, title: 'Part one', url: `${P}/91` }];
  return d;
}
// The Board panel in the view that shows it (Held & Queued), so a check never reads or clicks a hidden panel.
const board = (w) => shown(w, 'board');
const row = (w, n) => board(w).querySelector(`.board-parents details.board-parent[data-issue="${n}"]`);
const parts = (det) => Array.from(det.querySelectorAll('.board-part')).map((li) => [li.dataset.part, li.dataset.state]);

// Bug this guards: the parts of a parent were scattered over the columns, with nothing saying how far the whole
// piece of work had got or which part was being built.
test('Board: a parent with three parts is one row: its title, 1 of 3 done with a bar, and the part being built with its step', () => {
  const w = queue();
  deliver(w, snap());
  const det = row(w, 90), head = det.querySelector('summary');
  assert.equal(board(w).querySelectorAll('.board-parent[data-issue="90"]').length, 1, 'one row for the parent');
  assert.match(head.textContent, /Big work/);
  assert.match(head.textContent, /1 of 3 done/);
  assert.equal(head.querySelector('.board-parent-fill').style.width, '33%', 'the bar is a third full');
  assert.equal(head.querySelector('.board-parent-now').textContent, '#92 testing');
  assert.equal(det.open, false, 'the row starts closed');
});

// Bug this guards: the row could not be opened to see each part and where it is.
test('Board: opening a parent row lists its three parts with their states and a link to each card on the Board', () => {
  const w = queue();
  deliver(w, snap());
  const det = row(w, 90);
  det.open = true;
  assert.deepEqual(parts(det), [['#91', 'landed'], ['#92', 'building'], ['#93', 'waiting']]);
  const li = (r) => det.querySelector(`.board-part[data-part="${r}"]`);
  assert.match(li('#92').textContent, /Part two.*building: testing/);
  assert.match(li('#93').textContent, /Part three/);
  li('#93').querySelector('[data-act="part-card"]').click();
  const card = board(w).querySelector('.board-col[data-col="queue"] .bcard[data-issue="93"]');
  assert.equal(w.document.activeElement, card, 'the link brings the part\'s card in the Queue column to the focus');
});

// Bug this guards: a part that waits on another issue had no link though its card was on the Board; Show its card did
// nothing when the filter hid the card. Redesign B: this panel draws Held and Queue only, so a part landed or being
// built has no link to a card the panel does not draw.
test('Board: Show its card on a waiting part shows the card the filter hid; a landed or building part has no link', () => {
  const w = queue();
  deliver(w, snap());
  const link = (n, r) => row(w, n).querySelector(`.board-part[data-part="${r}"] [data-act="part-card"]`);
  assert.equal(link(90, '#91'), null, 'the closed part (in Landed today) has no link');
  assert.equal(link(90, '#92'), null, 'the part being built (on the belt) has no link');
  const text = board(w).querySelector('[data-filter="text"]');
  text.value = '93'; text.dispatchEvent(new w.Event('input'));
  assert.equal(board(w).querySelector('.board-col[data-col="queue"] .bcard[data-issue="97"]'), null, 'the filter hides the waiting part');
  link(95, '#97').click();
  assert.equal(text.value, '', 'the filter is cleared');
  assert.equal(w.document.activeElement, board(w).querySelector('.board-col[data-col="queue"] .bcard[data-issue="97"]'), 'the waiting part\'s card in Queue');
});

// Bug this guards: a new snapshot drew the row again and the focus left its summary, or went to the first part's link;
// the row and its parts are now kept in place (#1936), so the link and the summary are the nodes they were.
test('Board: a new snapshot keeps the focus on a parent row\'s summary and on the same part\'s link', () => {
  const w = queue();
  deliver(w, snap());
  const det = () => row(w, 90);
  det().open = true;
  // Each snapshot differs from the one before (a part's step changes), so the Board draws the row each time rather
  // than skipping an equal snapshot.
  const steps = ['merge', 'review'];
  const again = () => { const d = snap(); d.panels.board.data.building.at(-1).step = steps.shift(); return d; };
  const was = det().querySelector('.board-part[data-part="#93"] [data-act="part-card"]');
  was.focus();
  next(w, again());
  assert.equal(det().querySelector('.board-part[data-part="#93"] [data-act="part-card"]'), was, 'the link is kept in place');
  assert.equal(w.document.activeElement, det().querySelector('.board-part[data-part="#93"] [data-act="part-card"]'), 'the same part\'s link');
  const head = det().querySelector('summary');
  head.focus();
  next(w, again());
  assert.equal(det().querySelector('summary'), head, 'the summary is kept in place');
  assert.equal(w.document.activeElement, det().querySelector('summary'), 'the row\'s summary');
});

// Bug this guards: the parent's own issue link is in the summary but in no part, so a redraw put the focus on the
// summary, not on the link.
test('Board: a new snapshot keeps the focus on a parent row\'s issue link', () => {
  const w = queue();
  deliver(w, snap());
  const det = () => row(w, 90);
  const was = det().querySelector(':scope > summary a.issue');
  was.focus();
  const d = snap();
  d.panels.board.data.building.at(-1).step = 'merge';
  next(w, d);
  assert.equal(det().querySelector(':scope > summary a.issue'), was, 'the link is kept in place (#1936)');
  assert.equal(w.document.activeElement, det().querySelector(':scope > summary a.issue'), 'the parent\'s issue link');
});

// Bug this guards: a blocked part folded into its parent's row was no longer in Needs you, where it is answered.
test('Board: a blocked part shows in its parent\'s row and in Needs you', () => {
  const w = queue();
  deliver(w, snap());
  assert.deepEqual(parts(row(w, 95)), [['#13', 'blocked'], ['#96', 'waiting'], ['#97', 'waiting']]);
  assert.match(row(w, 95).querySelector('summary').textContent, /0 of 3 done.*no part being built/);
  assert.equal(row(w, 95).querySelector('.board-part[data-part="#13"] [data-act="part-card"]'), null, 'no link to a card this panel does not draw');
  assert.ok(shown(w, 'needs').querySelector('li[data-key="blocked:c2-13"]'), 'the blocked part is in the Needs you panel');
});

// Bug this guards: a blocked part that Held also lists (the snapshot gives its open issue a card reason) lost Show
// its card: its state was read from Needs you first, a list this panel does not draw.
test('Board: a blocked part that Held lists keeps Show its card, to its card in Held', () => {
  const w = queue();
  const d = snap();
  d.panels.board.data.open.held.push({ repo: 'sample', issue: 13, title: 'Broken build', url: `${P}/13`, priority: 'P2', labels: [], reasons: [{ kind: 'card', step: 'blocked', card: 'c2-13' }] });
  deliver(w, d);
  assert.deepEqual(parts(row(w, 95))[0], ['#13', 'blocked'], 'the part #13 is still said as blocked');
  const link = row(w, 95).querySelector('.board-part[data-part="#13"] [data-act="part-card"]');
  assert.ok(link, 'the blocked part #13, in Held as card c2-13, has Show its card');
  link.click();
  assert.equal(w.document.activeElement, board(w).querySelector('.board-col[data-col="held"] .bcard[data-issue="13"]'), 'the link brings #13 in Held to the focus');
});
