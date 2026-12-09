// SPDX-License-Identifier: Apache-2.0
// The Rules presets list as shown across the projects of one machine (presetsShown(), parts/rules-prices.js), data
// alone: the part is run in a bare context with its state S and list as its shared helpers.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

let factory = null;
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/rules-prices.js', import.meta.url), 'utf8'),
  { window: { DASH_APP: { part: (n, f) => { if (n === 'rules-prices') factory = f; } } } });
const S = { d: null, read: null, presetsSaved: new Map() };
const api = factory({ S, list: (v) => (Array.isArray(v) ? v : []) });

// Bug it catches: a preset save was kept for the project it was made in only, so another project on the same machine
// (all read one presets file), read before the host's answer, showed the deleted preset again in its list and badge.
test('presetsShown: a preset deleted in one project stays gone in another project of the machine', () => {
  const book = { presets: [{ id: 'lean', version: 1 }, { id: 'mine', version: 1 }], here: null };
  S.presetsSaved.set('o/r', { repo: 'o/r', for: book, at: 200, over: api.presetsAfter(book, ['delete', 'mine'], '') });
  const other = { repo: 'o/other', presets: book };
  assert.deepEqual([150, 300].map((read) => api.presetsShown(other, read).presets.map((x) => x.id).join(' ')), ['lean', 'lean mine'],
    'read before the answer: the delete shows; read after it: the snapshot shows');
});
