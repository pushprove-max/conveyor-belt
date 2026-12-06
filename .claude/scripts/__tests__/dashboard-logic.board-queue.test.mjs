// SPDX-License-Identifier: Apache-2.0
// The Queue's cards with no GitHub issue to build next (nextCards() of parts/app-followups.js, DASH_FOLLOWUPS), with no
// page, and the count of held issues an empty Queue names (heldBack() of parts/board-filters.js). What the page does
// with them: dashboard-view.ct2-queue-4.test.mjs.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { test } from 'node:test';
import vm from 'node:vm';

const FU = fs.readFileSync(new URL('../../dashboard/parts/app-followups.js', import.meta.url), 'utf8');
// Given on a window of its own, so no global is left set.
const F = (() => { const win = {}; new Function('globalThis', FU)(win); return win.DASH_FOLLOWUPS; })();
const card = (id, cardKind, over = {}) => ({ card: id, cardKind, held: false, waitsFor: [], rule: null, ...over });
const ids = (xs) => xs.map((x) => x.card);

// Bug it catches: Queue put the review follow-ups to build next in a group above the other cards with no GitHub issue,
// each group in its own pick order, so after `control order <card id>` pinned a Foreman order, Queue showed an unpinned
// review follow-up first, while pick takes the pinned Foreman order first.
test('nextCards: a pinned Foreman order comes before an unpinned review follow-up, then record order across kinds', () => {
  const cards = [card('c1-fu', 'followup'), card('c1-tp', 'test'), card('c1-fo', 'issue')];
  assert.deepEqual(ids(F.nextCards({ cards, order: ['c1-fo'] })), ['c1-fo', 'c1-fu', 'c1-tp'], `for the cards ${JSON.stringify(cards)} and the order [c1-fo]`);
  assert.deepEqual(ids(F.nextCards({ cards, order: [] })), ['c1-fu', 'c1-tp', 'c1-fo'], 'no pin: record order, whatever the kind');
});

// Bug it catches: a card pick does not take next (held, skipped by a rule, waiting, on the belt), or one card id twice,
// listed to build next; and a list that is missing or not a list that throws.
test('nextCards: odd data: held, waiting, on the belt and repeated cards are left out; no list gives none', () => {
  const cards = [card('c1-h', 'followup', { held: true }), card('c1-r', 'test', { rule: 'never' }), card('c1-w', 'issue', { waitsFor: [20] }),
    card('c1-b', 'followup'), card('c1-d', 'issue'), card('c1-d', 'followup'), null, 'c1-s'];
  assert.deepEqual(ids(F.nextCards({ cards, order: ['c1-h'], belt: [{ card: 'c1-b', followup: true }] })), ['c1-d'], `for the cards ${JSON.stringify(cards)}`);
  assert.deepEqual(F.nextCards({ cards: [] }), []);
  assert.deepEqual(F.nextCards({}), []);
  assert.deepEqual(F.nextCards({ cards: 'c1-a', order: 'c1-a' }), []);
});

// heldBack() of parts/board-filters.js, the count in the empty Queue's "Holds keep N issues back". The part runs alone
// in a sandbox that keeps what it registers; notPushed, which panels/board.js gives it, is a stub that marks a row np.
const BF = (() => {
  const parts = {};
  vm.runInNewContext(fs.readFileSync(new URL('../../dashboard/parts/board-filters.js', import.meta.url), 'utf8'),
    { window: { DASH_APP: { part: (name, fn) => { parts[name] = fn; } } } });
  return parts['board-filters']({ notPushed: (x) => x.np === true });
})();

// Bug it catches: an issue whose pushed card left items unmet (landedOpen), which no hold keeps, counted in "Holds keep
// 1 issue back"; a held issue, one not pushed, a landedOpen of another shape, and no list keep their counts.
test('heldBack: a landed-open issue is not held back; held ones count, odd landedOpen counts as held, no list gives null', () => {
  assert.equal(BF.heldBack([{ issue: 1, landedOpen: 2 }]), 0, 'one issue landed and open for 2 items');
  assert.equal(BF.heldBack([{ issue: 1, landedOpen: 2 }, { issue: 2, landedOpen: null }, { issue: 3, np: true }, { issue: 4, landedOpen: 0 },
    { issue: 5, landedOpen: '2' }]), 3, 'issues 2, 4 and 5 are held back');
  assert.equal(BF.heldBack([]), 0);
  assert.equal(BF.heldBack(null), null);
});
