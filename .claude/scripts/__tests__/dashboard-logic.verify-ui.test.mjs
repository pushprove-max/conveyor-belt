// SPDX-License-Identifier: Apache-2.0
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const parts = {};
const file = new URL('../../dashboard/parts/verify-ui.js', import.meta.url);
vm.runInNewContext(readFileSync(file, 'utf8'), {
  window: { DASH_APP: { part: (name, make) => { parts[name] = make; } } },
});
const { selectionCounts, radarBars } = parts['verify-ui']();

test('hidden selections count toward Clear without making all visible rows look selected', () => {
  const selected = new Set(['a', 'hidden']);
  assert.deepEqual({ ...selectionCounts(['a', 'b', 'a'], selected) }, { visible: 2, picked: 1, selected: 2 });
  assert.deepEqual({ ...selectionCounts([], selected) }, { visible: 0, picked: 0, selected: 2 });
});

test('radar ranks by count without reordering the source or breaking ties and scales to the largest hit', () => {
  const rows = Object.freeze([{ label: 'a', count: 2 }, { label: 'b', count: 5 }, { label: 'c', count: 2 }]);
  assert.deepEqual(Array.from(radarBars(rows), ({ label, count, max }) => [label, count / max]),
    [['b', 1], ['a', 0.4], ['c', 0.4]]);
});

test('empty radar has no bars and zero hits never divide by zero', () => {
  assert.equal(radarBars([]).length, 0);
  const [bar] = radarBars([{ label: 'a', count: 0 }]);
  assert.equal(bar.count / bar.max, 0);
});
