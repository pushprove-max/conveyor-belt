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
