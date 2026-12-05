// SPDX-License-Identifier: Apache-2.0
// Rules › Model Prices as data, with no page: priceRowOf (parts/rules-prices.js), the price row known() in
// dashboard_limit_pricing.py finds for a model once use_prices put the pack's prices over the built-in table. Model
// Prices lists an offered alias with no such row under No price, as Needs you counts it. What the page draws with it:
// dashboard-view.ct2-rules-unrated.test.mjs.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { test } from 'node:test';

const SRC = fs.readFileSync(new URL('../../dashboard/parts/rules-prices.js', import.meta.url), 'utf8');
// The part as panels/rules.js asks for it, given the num it uses (rules.js's, not exported: the same one-line form here).
const { priceRowOf } = (() => {
  let make = null;
  new Function('window', SRC)({ DASH_APP: { part: (name, f) => { make = f; } } });
  return make({ num: (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null) });
})();
const r = (input, output, cacheRead) => ({ input, output, cacheRead });
const built = new Map([['claude-opus-5-5', r(4, 20, 0.2)], ['claude-opus-5-5:fast', r(8, 40, 0.4)]]);

// Bug it catches: the built-in claude-opus-5-5:fast row was taken as the fast mode's price while the pack prices
// claude-opus-5-5, though use_prices drops that row, so known() finds none and Needs you counts an alias of it.
test('priceRowOf: a built-in fast mode of a model the pack prices has no row', () => {
  assert.equal(priceRowOf({ 'claude-opus-5-5': r(5, 25, 0.5) }, built, 'claude-opus-5-5:fast'), null);
});

// The rows use_prices keeps: the pack's own fast price, the built-in fast row when the pack does not price its model
// (none, or an entry with its rates cleared), and the base model's own row.
test('priceRowOf: the pack\'s fast price, an unpriced base and the base model keep their rows', () => {
  const mine = r(9, 40, 0.4);
  assert.equal(priceRowOf({ 'claude-opus-5-5': r(5, 25, 0.5), 'claude-opus-5-5:fast': mine }, built, 'claude-opus-5-5:fast'), mine);
  assert.equal(priceRowOf({}, built, 'claude-opus-5-5:fast'), built.get('claude-opus-5-5:fast'));
  assert.equal(priceRowOf({ 'claude-opus-5-5': { provider: 'claude' } }, built, 'claude-opus-5-5:fast'), built.get('claude-opus-5-5:fast'));
  assert.deepEqual(priceRowOf({ 'claude-opus-5-5': r(5, 25, 0.5) }, built, 'claude-opus-5-5'), r(5, 25, 0.5));
});

// Odd data: a pack fast entry with no rates, of a model the pack prices and not built in, has no row; a model in
// neither has none.
test('priceRowOf: a fast entry with no rates and an unknown model have no row', () => {
  assert.equal(priceRowOf({ 'gpt-local': r(1, 2, 0.1), 'gpt-local:fast': { provider: 'openai' } }, built, 'gpt-local:fast'), null);
  assert.equal(priceRowOf({}, built, 'gpt-none'), null);
});
