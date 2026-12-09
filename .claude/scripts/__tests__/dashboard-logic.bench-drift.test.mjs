// SPDX-License-Identifier: Apache-2.0
// The drift watch's rules that use no page (parts/bench-versions.js, window.DASH_BENCH_RULES), called with plain data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const ctx = { window: { DASH_APP: { part() {} } } };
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
