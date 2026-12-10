// SPDX-License-Identifier: Apache-2.0
// The Board's model names of parts/app-text.js (modelName) as the live snapshot gives them: the shown project's
// Rules part alone, with every project's names beside it (modelNames, dashboard_server_base.py model_names). Also the
// first sentence of a text as written (firstRaw), a finding card's claim.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const app = { bind: (f) => f() };
const ctx = { window: { DASH_APP: { core: (fn) => Object.assign(app, fn(app)) }, sessionStorage: { getItem: () => null, setItem() {} } } };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/app-text.js', import.meta.url), 'utf8'), ctx);

// Bug it catches: the live snapshot holds the shown project's prices alone (others empty), so a Belt card of another
// project took the shown project's name; the snapshot's modelNames gives the card's own.
test('modelName: a card of a project the snapshot left out takes its name from modelNames', () => {
  const a = { overrides: { m1: { name: 'Alpha' } } };
  app.last = { panels: { rules: { data: { repo: 'a', prices: a, others: {}, modelNames: { a, b: { overrides: { m1: { name: 'Beta' } }, names: null } } } } } };
  assert.deepEqual([app.modelName('m1', 'b'), app.modelName('m1', 'a'), app.modelName('m1', 'c')], ['Beta', 'Alpha', 'Alpha']);
});

// Bug it catches: a finding card's claim ended at a stop mark (and its closing quotes) before a space even inside a
// code span, so `echo done. ok` or `printf "%s." x` split the claim in the span, and each half drew a stray backtick.
test('firstRaw: a stop mark inside a code span does not end the first sentence', () => {
  const first = app.findingText.firstRaw;
  assert.deepEqual([first('It runs `echo done. ok` twice. Then more.'), first('It runs `printf "%s." x` twice. Then more.')],
    ['It runs `echo done. ok` twice. ', 'It runs `printf "%s." x` twice. ']);
});
