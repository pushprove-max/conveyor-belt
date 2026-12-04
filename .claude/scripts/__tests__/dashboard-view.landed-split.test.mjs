// SPDX-License-Identifier: Apache-2.0
// Landed today's word for a closed card: the umbrella of a split (the rule Split large issues On records it closed with
// its parts, splitfile(), conveyor/lib/slices.sh) is not built yet, so it never reads Already fixed. Shared setup:
// dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, deliver, full, panel, iso, T0, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const P = 'https://github.com/example/sample/issues';
// A closed card of issue n with the split line given.
const closed = (n, split) => ({ repo: 'sample', card: `c9-${n}`, issue: n, title: `Closed ${n}`, url: `${P}/${n}`, step: 'closed',
  time: iso(T0 - 600000 - n), start: iso(T0 - 1200000), tookSec: 600, usd: 0.2, reviews: 0, followups: [], sha: '', pushed: null, split });
const CASES = [
  [91, { result: 'split', slices: 2, filed: [101, 102], cards: null }, 'Split, not built', 'parts filed as issues'],
  [92, { result: 'split', slices: 2, filed: null, cards: ['c9-92-1', 'c9-92-2'] }, 'Split, not built', 'parts made cards with no issue'],
  [93, { result: 'split', slices: 3, filed: null, cards: null }, 'Already fixed', 'a shadow split filed nothing'],
  [94, { result: 'split', slices: 2, filed: [], cards: [] }, 'Already fixed', 'a split with no part filed'],
  [95, null, 'Already fixed', 'no split line'],
];  // five: the panel draws its first 5 rows (landed.js, rows)

// Bug it catches: Landed today called every closed card Already fixed, so a split issue whose parts still have to land
// read as done. Only a closed card with parts filed (issues or cards) reads Split, not built.
test('Landed today: a split umbrella reads Split, not built; any other closed card reads Already fixed', () => {
  const w = boot({ tab: 'overview', open: ['landed'] });
  const d = full();
  d.panels.landed.data.cards.unshift(...CASES.map(([n, s]) => closed(n, s)));
  deliver(w, d);
  for (const [n, s, want, what] of CASES) {
    const row = panel(w, 'landed').querySelector(`li[data-key="sample/c9-${n}"]`);
    assert.ok(row, `card c9-${n} (${what}, split ${JSON.stringify(s)}) has its row`);
    const chips = Array.from(row.querySelectorAll('.chip'), (c) => c.textContent);
    assert.ok(chips.includes(want), `card c9-${n} (${what}, split ${JSON.stringify(s)}) reads ${want}: ${chips.join(' | ')}`);
  }
});

// Bug it catches: the split note under a row read only split.filed, so an umbrella whose parts were made cards with no
// issue (Split parts) read "Split, not built" beside "Would have split into 2", as if nothing was made.
test('Landed today: the split note names the parts made, issues or cards, and agrees with the chip', () => {
  const w = boot({ tab: 'overview', open: ['landed'] });
  const d = full();
  d.panels.landed.data.cards.unshift(...CASES.map(([n, s]) => closed(n, s)));
  // The note is drawn from the Board's own landed column (cardFoot, parts/board-cards.js), as the snapshot sends it.
  d.panels.board.data.landed = [...(d.panels.board.data.landed || []), ...CASES.map(([n, s]) => closed(n, s))];
  deliver(w, d);
  const note = (n) => panel(w, 'landed').querySelector(`li[data-key="sample/c9-${n}"] .board-split`)?.textContent;
  assert.equal(note(91), 'Split into #101, #102', 'split {filed: [101, 102]}: the note names the issues filed');
  assert.equal(note(92), 'Split into c9-92-1, c9-92-2', 'split {filed: null, cards: [c9-92-1, c9-92-2]}: the note names the cards made');
  assert.equal(note(93), 'Would have split into 3', 'split {filed: null, cards: null} (shadow): the note says what it would have made');
});

// Bug it catches: the split note under a row built its own text, so a shadow split with no slice count (missing, null
// or not a number) read "Would have split into undefined" (or "null"). The note follows BELT_RULES.splitText: none.
test('Landed today: a shadow split with no slice count shows no split note', () => {
  const w = boot({ tab: 'overview', open: ['landed'] });
  const d = full();
  const SPLITS = [[96, { result: 'split', filed: null, cards: null }], [97, { result: 'split', slices: null, filed: [], cards: [] }],
    [98, { result: 'split', slices: 'x', filed: null, cards: null }]];
  d.panels.landed.data.cards.unshift(...SPLITS.map(([n, s]) => closed(n, s)));
  d.panels.board.data.landed = [...(d.panels.board.data.landed || []), ...SPLITS.map(([n, s]) => closed(n, s))];
  deliver(w, d);
  for (const [n, s] of SPLITS) {
    const row = panel(w, 'landed').querySelector(`li[data-key="sample/c9-${n}"]`);
    assert.ok(row, `card c9-${n} (split ${JSON.stringify(s)}) has its row`);
    assert.equal(row.querySelector('.board-split'), null, `card c9-${n} (split ${JSON.stringify(s)}) shows no split note: ${row.textContent}`);
  }
});
