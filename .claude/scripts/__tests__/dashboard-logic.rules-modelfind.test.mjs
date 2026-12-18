// SPDX-License-Identifier: Apache-2.0
// The rules of a seat's model find field, data alone (findsModel() and modelHits(), parts/rules-modelfind.js): when a
// model list is a find field, and which models it lists for a text. The part file is run in a bare context that gives
// it only DASH_APP.part, so no page is built.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

let api = null;
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/rules-modelfind.js', import.meta.url), 'utf8'),
  { window: { DASH_APP: { part: (name, fn) => { api = fn({}); } } } });
// Its objects come from the other context: copied as plain data, so deepEqual compares values, not prototypes.
const hits = (...a) => JSON.parse(JSON.stringify(api.modelHits(...a)));
const models = (n) => Array.from({ length: n }, (_, i) => `p/m-${i}`);

// Bug it catches: a list of 23 (Antigravity) or 50 models drawn as a find field (the menu holds up to 50), or one of 51 as a menu.
test('findsModel: a find field over 50 models, a menu for 50', () => {
  assert.equal(api.findsModel(models(23)), false);
  assert.equal(api.findsModel(models(50)), false);
  assert.equal(api.findsModel(models(51)), true);
});

// Bug it catches: Enter picks another model than the one typed in full (the first row is not the exact name), a
// list that matches case, or a model typed in full said to be not listed.
test('modelHits: the exact name first, case ignored, 12 rows at most, the count of the rest, and a text not listed', () => {
  const listed = ['p/m-10', 'p/M-1', 'p/m-11', 'p/m-1'];
  assert.deepEqual(hits(listed, 'p/m-1'), { rows: ['p/m-1', 'p/m-10', 'p/M-1', 'p/m-11'], more: 0, unlisted: false });
  assert.deepEqual(hits(models(30), 'm-1'), { rows: ['p/m-1', ...models(20).slice(10, 20)], more: 0, unlisted: true }, 'any part of the name');
  assert.deepEqual(hits(models(30), 'M-'), { rows: models(12), more: 18, unlisted: true });
  assert.deepEqual(hits(models(30), ''), { rows: models(12), more: 18, unlisted: false }, 'an empty text is no model typed');
});
