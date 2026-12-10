// SPDX-License-Identifier: Apache-2.0
// The Board's model names of parts/app-text.js (modelName) as the live snapshot gives them: the shown project's
// Rules part alone, with every project's names beside it (modelNames, dashboard_server_base.py model_names). Also the
// first sentence of a text as written (firstRaw), a finding card's claim, and which place has Reviewed lines
// (findingParts), drawn with a plain-data h.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const el = (tag, cls, text) => ({ tag, cls, text, kids: [], dataset: {}, append(...x) { this.kids.push(...x); } });
const app = { bind: (f) => f(), h: el, tagged: (s, lead, text) => text(s) };
const ctx = { window: { DASH_APP: { core: (fn) => Object.assign(app, fn(app)) }, sessionStorage: { getItem: () => null, setItem() {} } } };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/app-text.js', import.meta.url), 'utf8'), ctx);

// Bug it catches: the live snapshot holds the shown project's prices alone (others empty), so a Belt card of another
// project took the shown project's name; the snapshot's modelNames gives the card's own.
test('modelName: a card of a project the snapshot left out takes its name from modelNames', () => {
  const a = { overrides: { m1: { name: 'Alpha' } } };
  app.last = { panels: { rules: { data: { repo: 'a', prices: a, others: {}, modelNames: { a, b: { overrides: { m1: { name: 'Beta' } }, names: null } } } } } };
  assert.deepEqual([app.modelName('m1', 'b'), app.modelName('m1', 'a'), app.modelName('m1', 'c')], ['Beta', 'Alpha', 'Alpha']);
});

// Bug it catches: namesKey (the feed's redraw key for a renamed model, parts/app-feed.js) keyed only on the prices and
// others, so a snapshot that renamed project b's model in modelNames alone kept the key, and an unchanged Belt card of
// b kept the old name.
test('namesKey: a model renamed in modelNames alone changes the key', () => {
  const snap = (name) => ({ panels: { rules: { data: { repo: 'a', prices: null, others: {}, modelNames: { b: { overrides: { m1: { name } }, names: null } } } } } });
  app.last = snap('Beta');
  const before = app.namesKey();
  app.last = snap('Beta');
  assert.equal(app.namesKey(), before, 'a snapshot with the same names changed the key');
  app.last = snap('Gamma');
  assert.notEqual(app.namesKey(), before);
});

// Bug it catches: a finding card's claim ended at a stop mark (and its closing quotes) before a space even inside a
// code span, so `echo done. ok` or `printf "%s." x` split the claim in the span, and each half drew a stray backtick.
test('firstRaw: a stop mark inside a code span does not end the first sentence', () => {
  const first = app.findingText.firstRaw;
  assert.deepEqual([first('It runs `echo done. ok` twice. Then more.'), first('It runs `printf "%s." x` twice. Then more.')],
    ['It runs `echo done. ok` twice. ', 'It runs `printf "%s." x` twice. ']);
});

// Bug it catches: a finding that names a file alone got a "Reviewed lines" toggle under Where, which always said the
// review kept no lines: the review keeps its lines under file:line places only.
test('findingParts: only a place with a line gets the Reviewed lines toggle', () => {
  const asked = [], lines = (place) => { asked.push(place); return el('details', 'finding-lines'); };
  for (const at of ['conveyor/lib/card.sh', 'lib/a.sh:12']) app.findingText.findingParts({ at, sentence: 'The claim.', proof: '', mark: {}, lines }, '', new Set());
  assert.deepEqual(asked, ['lib/a.sh:12'], `places asked for their lines: ${JSON.stringify(asked)}`);
});
