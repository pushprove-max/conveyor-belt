// SPDX-License-Identifier: Apache-2.0
// Belt 3D's empty rule (panels/belt3d.js isEmpty), run on plain part data: the panel is loaded with a stand-in
// DASH_APP that keeps what it registers and the Board's own split rule (parts/app-split.js), so no page is needed.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const read = (p) => readFileSync(new URL(`../../dashboard/${p}`, import.meta.url), 'utf8');
const panels = {};
const sandbox = {};
vm.runInNewContext(read('parts/app-split.js'), sandbox);
sandbox.window = { DASH_APP: { panel: (p) => { panels[p.id] = p; }, splitUmbrella: sandbox.DASH_SPLIT.splitUmbrella } };
vm.runInNewContext(read('panels/belt3d.js'), sandbox);
const { isEmpty } = panels.belt3d;
const floor = (landed) => ({ belt: [], needs: [], landed, queue: { next: [], waiting: [], held: [] } });

// Bug it catches: with no belt, Needs you or queue card, the closed umbrella of a split issue (in landed, which the
// floor does not draw) made the panel draw an empty floor in place of "The floor is empty".
test('isEmpty: a split umbrella alone leaves the floor empty, a landed card does not', () => {
  const umbrella = { repo: 'r', card: 'c1', issue: 5, step: 'closed', split: { result: 'split' } };
  assert.equal(isEmpty(floor([umbrella])), true);
  assert.equal(isEmpty(floor([umbrella, { repo: 'r', card: 'c2', issue: 6, step: 'pushed', split: null }])), false);
});

// Bug it catches: splitNotBuilt ignored the collector's sliced boolean on Board rows, or broke /units raw snapshot
// rows that do not carry sliced.
test('splitNotBuilt: uses collector sliced when present and falls back to split.filed / split.cards for raw snapshots', () => {
  const { splitNotBuilt } = sandbox.DASH_SPLIT;
  assert.equal(splitNotBuilt({ step: 'closed', split: { result: 'split' }, sliced: true }), true);
  assert.equal(splitNotBuilt({ step: 'closed', split: { result: 'split', filed: [9] }, sliced: false }), false);
  assert.equal(splitNotBuilt({ step: 'landed', split: { result: 'split', filed: [9] }, sliced: true }), false);
  assert.equal(splitNotBuilt({ step: 'closed', split: { result: 'split', filed: [9] } }), true);
  assert.equal(splitNotBuilt({ step: 'closed', split: { result: 'split', cards: ['c2'] } }), true);
  assert.equal(splitNotBuilt({ step: 'closed', split: { result: 'split', filed: [], cards: [] } }), false);
});
