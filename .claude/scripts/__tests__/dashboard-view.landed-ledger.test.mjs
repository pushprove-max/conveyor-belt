// SPDX-License-Identifier: Apache-2.0
// Landed today's own lines (panels/landed.js): each project's line under the day's sum, a row's Inspect on Control
// Tower v2, and a row's Done-when check and seats with every project shown (parts/board-cards.js, foot). Shared
// setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { boot, deliver, next, full, panel, iso, T0, cases } from './dashboard-view.helpers.mjs';
import { v2, two, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const P = 'https://github.com/example/widgetshop/issues';
// A landed card of widgetshop, issue n, at usd.
const shop = (n, usd, more = {}) => ({ repo: 'widgetshop', card: `c7-${n}`, issue: n, title: `Shop ${n}`, url: `${P}/${n}`, step: 'landed', time: iso(T0 - 900000 - n),
  start: iso(T0 - 1800000), tookSec: 900, usd, reviews: 0, followups: [], sha: 'def', pushed: true, ...more });
const lines = (w) => Array.from(panel(w, 'landed').querySelectorAll('.day-totals > p'), (p) => p.textContent);

// Bug it catches: each project's line under the day's sum said only its findings and fix rounds, with no count of the
// cards it landed and no spend, so the owner could not tell which project the day's cards and cost came from. Odd
// data: a project whose count (byRepo) has more landings than its rows read says its cost is not read yet; a part with
// no byRepo counts each project's landing rows; a split umbrella (it landed nothing) is in neither count nor sum.
test('Landed today: each project\'s line counts its landings and their spend, then its findings and fix rounds', () => {
  const w = boot({ tab: 'overview', open: ['landed'] });
  const d = full(), L = d.panels.landed.data;
  L.cards.push(shop(21, 1.25), shop(22, 0.75, { estimate: true }),
    shop(23, 0.4, { step: 'closed', sha: '', split: { result: 'split', slices: 2, filed: [31, 32], cards: null } }));
  Object.assign(L, { count: 4, byRepo: { sample: { count: 2 }, widgetshop: { count: 2 } } });
  deliver(w, d);
  assert.deepEqual(lines(w), ['sample2 cards, $3.00 at list prices, 0 findings accepted, 0 declined, 0 fix rounds',
    'widgetshop2 cards, ~$2.00 at list prices, 0 findings accepted, 0 declined, 0 fix rounds'], 'byRepo sample 2, widgetshop 2');
  assert.equal(panel(w, 'landed').querySelector('[data-act="inspect"]'), null, 'index.html has no Card Inspector, so no Inspect');
  // widgetshop's count names a third landing whose row is not read yet: no sum of the two read as its spend.
  L.byRepo.widgetshop.count = 3; L.count = 5;
  next(w, d);
  assert.equal(lines(w)[1], 'widgetshop3 cards, cost not read for every card yet, 0 findings accepted, 0 declined, 0 fix rounds', 'byRepo widgetshop 3, 2 rows');
  // No byRepo: each project's landing rows.
  delete L.byRepo; L.count = 4;
  next(w, d);
  assert.equal(lines(w)[1], 'widgetshop2 cards, ~$2.00 at list prices, 0 findings accepted, 0 declined, 0 fix rounds', 'no byRepo');
});

// Bug it catches: on Control Tower v2 a Landed today row had no Inspect, so a landed card's Card Inspector (its steps,
// reviews, Done when and seats) could not be opened from it; and once opened, the next draw of the belt (which the
// card is not on) would call it a card that left the belt.
test('Landed today on v2: Inspect opens the card\'s Card Inspector with its reviews, and a belt draw leaves it as it is', () => {
  const w = v2({ tab: 'overview', open: ['landed'] }), d = full();
  const c = d.panels.landed.data.cards[0];
  c.rounds = [{ round: 1, verdict: 'NO-GO', counts: { P0: 0, P1: 1, P2: 0, P3: 0 } }, { round: 2, verdict: 'GO', counts: { P0: 0, P1: 0, P2: 0, P3: 0 } }];
  deliver(w, d);
  const go = Array.from(panel(w, 'landed').querySelectorAll('.rows > li')).find((li) => li.textContent.includes('Landed one')).querySelector('[data-act="inspect"]');
  assert.ok(go, 'the landed row c5-7 has Inspect');
  go.click();
  const insp = $(w, '#card-inspect');
  assert.equal(insp.hidden, false, 'Inspect opens the drawer');
  assert.equal(insp.querySelector('#card-inspect-title').textContent, 'Card Inspector: #7 (sample)');
  assert.deepEqual(Array.from(insp.querySelectorAll('.insp-tabs [role="tab"]'), (b) => b.textContent).slice(0, 2), ['Steps & Timeline', 'Reviews (2)'], 'its rounds are its reviews');
  // A new snapshot whose belt changed: the belt draws again.
  d.panels.belt.data.cards[0].usd += 1;
  next(w, d);
  assert.equal(insp.querySelector('.insp-gone'), null, 'a landed card is not one that left the belt');
});

// Bug it catches: with every project shown, the Board part holds no project, and the row's own lines stopped before
// the Done-when check and the seats, though the landed row carries both.
test('Landed today with every project shown: a row shows its Done-when check and seats from its own record', () => {
  const w = boot({ tab: 'overview', open: ['landed'] }), d = two();
  Object.assign(d.panels.board.data, { repos: ['sample', 'widgetshop'] });
  Object.assign(d.panels.landed.data.cards[0], { doneWhen: { items: 3, met: 2, failed: ['the third'] }, seats: { builder: { model: 'claude-opus-5-5', by: 'judge' } } });
  deliver(w, d);
  const row = Array.from(panel(w, 'landed').querySelectorAll('.rows > li')).find((li) => li.textContent.includes('Landed one'));
  assert.equal(row.querySelector('.board-foot .board-donewhen > summary')?.textContent, 'Done when: 2 of 3 met, 1 failed', 'doneWhen {items: 3, met: 2, failed: 1}');
  assert.ok(row.querySelector('.board-foot .board-seats .board-seats-line'), 'seats {builder}: its seats show');
  assert.equal(row.querySelector('.board-foot button[data-act="seats"]'), null, 'a landed card has no Settings');
  const other = Array.from(panel(w, 'landed').querySelectorAll('.rows > li')).find((li) => li.textContent.includes('Fixed before'));
  assert.equal(other.querySelector('.board-foot'), null, 'a row with no check and no seats has no lines');
});
