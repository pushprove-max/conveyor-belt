// SPDX-License-Identifier: Apache-2.0
// The drift watch's rules that use no page (parts/bench-versions.js, window.DASH_BENCH_RULES), called with plain data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

// The part's kit (K, panels/bench.js) as far as meanOf() reads it.
const kit = {
  num: (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null),
  obj: (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : null),
};
const ctx = { window: { DASH_APP: { part(name, fn) { fn(kit); } } } };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/bench-versions.js', import.meta.url), 'utf8'), ctx);

// Bug it catches: the spread of Minutes waited took every card of a group as a sample, though only the cards with a
// wait (waited) have one, so its standard error was too small and a move inside the noise showed as moved. A drift
// from before waited has no count, so the figure is not judged.
test('sampleOf: Minutes waited takes the cards that waited, Reviews to land the landed cards, the rest every card', () => {
  const S = ctx.window.DASH_BENCH_RULES.sampleOf, g = { cards: 5, landed: 3, waited: 4 };
  assert.equal(S(g, 'waits'), 4);
  assert.equal(S(g, 'reviews'), 3);
  assert.equal(S(g, 'minutes'), 5);
  assert.equal(S({ cards: 5, landed: 3 }, 'waits'), undefined);
});

// Bug it catches: meanOf() divided the spread of Minutes waited by the root of every card (g.cards) and not of the
// cards that waited, so its standard error was too small and the drift row said moved for a move inside the noise.
// The group has 16 cards and 4 that waited: spread 8 over the root of 4 is 4; over the root of 16 it would be 2.
test('meanOf: the standard error of Minutes waited takes the cards that waited', () => {
  const M = ctx.window.DASH_BENCH_RULES.meanOf, g = { cards: 16, landed: 9, waited: 4, waits: 12, spread: { waits: 8 } };
  const m = M(g, 'waits');
  assert.deepEqual([m.n, m.v, m.se], [4, 12, 4], 'cards 16, waited 4, spread 8: n 4, se 4');
  assert.equal(M({ cards: 16, landed: 9, waits: 12, spread: { waits: 8 } }, 'waits').se, null, 'a drift with no waited count is not judged');
});
