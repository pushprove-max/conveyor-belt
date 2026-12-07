// SPDX-License-Identifier: Apache-2.0
// The Self-heals selection bar's harm button label (parts/heals-cards.js upLabel), called with plain data. The drawn bar
// is in dashboard-view.ct2-heals-queue.test.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/parts/heals-cards.js', import.meta.url), 'utf8');
const parts = {};
vm.runInNewContext(src, { window: { DASH_APP: { part: (name, fn) => { parts[name] = fn; } } }, WeakMap });
const { upLabel } = parts['heals-cards']();

// Bug it catches: the bar keeps Move up to harm with only Real bug rows checked, says Queue harm cards for mixed rows,
// or miscounts (1 harm cards).
test('upLabel: Queue N harm cards for Real bugs only, Move up to harm for mixed kinds', () => {
  assert.equal(upLabel(['harm', 'harm']), 'Queue 2 harm cards');
  assert.equal(upLabel(['harm']), 'Queue 1 harm card');
  assert.equal(upLabel(['harm', 'cleanup']), 'Move up to harm');
  assert.equal(upLabel(['cleanup']), 'Move up to harm');
});
