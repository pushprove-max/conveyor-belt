// SPDX-License-Identifier: Apache-2.0
// The rules of the Rules tab's Model prices, data alone (priceFacts(), addRefusal() and addSave(), parts/rules-prices.js):
// which IDs are in use, seen with no price or offered with no price, how many sessions each row counts, and when Add
// model refuses an ID. panels/rules.js is run in a bare context, with no page: it gives the part its own shared
// helpers (MODEL, ROLES, num, list, its state S), as on the Board, but say and run, which here record what they get.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

let api = null, part = null, S = null;
const said = [], sent = [];
// What rules.js calls at its load that is not under test (the other parts, the page): any call or field gives the same.
const any = new Proxy(function () {}, { get: (t, k) => (k === Symbol.toPrimitive ? () => '' : any), apply: () => any, construct: () => any });
const DASH_APP = new Proxy({}, {
  get: (t, k) => (k === 'part' ? (name, fn) => { if (name === 'rules-prices') part = fn; }
    : k === 'use' ? (name, shared) => {
      if (name !== 'rules-prices') return {};
      S = shared.S;
      api = part({ ...shared, say: (w) => said.push(w), run: (...a) => sent.push(a) });
      return api;
    } : any),
});
const load = (f) => vm.runInNewContext(readFileSync(new URL(f, import.meta.url), 'utf8'), { window: { DASH_APP } });
load('../../dashboard/parts/rules-prices.js');
load('../../dashboard/panels/rules.js');

const rate = (input) => ({ input, output: input * 5, cacheRead: input / 10 });
const PRICES = {
  builtIn: [{ model: 'claude-opus-5-5', ...rate(4) }], aliases: {}, names: { 'claude-opus-5-5': 'Opus 5.5' },
  seen: [{ model: 'gpt-daybreak-blue-latest', sessions: 3 }, { model: 'claude-opus-5-5-20260101', sessions: 2, as: 'claude-opus-5-5' }],
};
// A pack model with its rates cleared (only its provider left) that keeps an alias: the alias has no price.
const CLEARED = { 'gpt-local': { provider: 'other', name: 'Local', aliases: ['gpt-daybreak-blue-latest'] } };
const MS = { builder: { model: 'claude-opus-5-5', allowed: { codex: ['gpt-new-x', 'sol'] } } };
const draft = (model) => ({ model, name: 'Blue', provider: 'openai', input: '1', output: '2', cacheRead: '0.1', cacheWrite: '' });

// Bug it catches: Save model in Add model sent a save for an unpriced ID that a pack model (gpt-local) has as an
// alias; the host (`conveyor.sh prices add`) refuses it as an alias of gpt-local, so the save failed with nothing
// changed. The refusal names Change this price, which each pack model's line has (a priced alias has no line of
// its own with Not <model>).
test('addSave: an ID another pack model has as an alias is refused, priced or not, with no save sent; a new ID is sent', () => {
  // The model settings and control record on screen, as rules.js holds them, for a priceFacts that reads them there.
  S.d = { modelSettings: MS, control: {} };
  const over = { ...CLEARED, 'gpt-priced': { provider: 'other', name: 'Priced', ...rate(1), aliases: ['gpt-priced-alt'] } };
  const P = api.priceFacts(PRICES, over, MS, {});
  said.length = 0; sent.length = 0;
  api.addSave(P, draft('gpt-daybreak-blue-latest'));
  api.addSave(P, draft('gpt-priced-alt'));
  api.addSave(P, draft('claude-opus-5-5'));
  assert.deepEqual(said, ['gpt-daybreak-blue-latest is another ID of Local: first take it off Other IDs in Change this price on Local.',
    'gpt-priced-alt is another ID of Priced: first take it off Other IDs in Change this price on Priced.',
    'claude-opus-5-5 is priced already: use Change this price on it.']);
  assert.equal(sent.length, 0, 'no refused save is sent');
  api.addSave(P, draft('gpt-brand-new'));
  // Copied as plain data: the steps are arrays of the other context, so deepEqual would compare prototypes.
  assert.deepEqual(JSON.parse(JSON.stringify(sent.map((a) => a[0].map((s) => s[1])))), [[['add', 'gpt-brand-new', 'openai', 'Blue', '1', '2', '0.1']]], 'an ID no model and no alias has is sent');
  S.d = null;
});

// Bug it catches: an alias whose model has no rate counted as priced (left out of Seen but not priced, its sessions put
// on gpt-local's row), a dated ID not counted on its model's row, or an offered model ID with no price, or a family
// name (sol), listed or not as No price.
test('priceFacts: an unrated alias is seen with no price and counted on itself; an offered ID with no model has no price', () => {
  const P = api.priceFacts(PRICES, CLEARED, MS, {});
  assert.deepEqual(P.unpriced.map((x) => x.model), ['gpt-daybreak-blue-latest']);
  assert.deepEqual(Object.fromEntries(P.sessions), { 'gpt-daybreak-blue-latest': 3, 'claude-opus-5-5': 2 });
  assert.equal(P.seats.builder, 'claude-opus-5-5');
  assert.deepEqual(Array.from(P.noPrice), ['gpt-new-x'], 'sol is a family name, not a model ID');
});

// Bug it catches: an alias two pack models name went to the later one by ID, unlike use_prices in dashboard_limit.py.
test('priceFacts: the first pack model by ID has an alias two of them name', () => {
  const over = { 'gpt-b': { provider: 'other', ...rate(2), aliases: ['gpt-x'] }, 'gpt-a': { provider: 'other', ...rate(1), aliases: ['gpt-x'] } };
  const P = api.priceFacts(PRICES, over, MS, {});
  assert.equal(P.aliasTo.get('gpt-x'), 'gpt-a');
  assert.equal(P.packOf('gpt-x'), 'gpt-a');
});
