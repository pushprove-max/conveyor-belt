// SPDX-License-Identifier: Apache-2.0
// Rules › Model Prices as data, with no page: priceRowOf (parts/rules-prices.js), the price row known() in
// dashboard_limit_pricing.py finds for a model once use_prices put the pack's prices over the built-in table. Model
// Prices lists an offered alias with no such row under No price, as Needs you counts it. What the page draws with it:
// dashboard-view.ct2-rules-unrated.test.mjs. Also priceUndo, the Undo of a Save of prices, run on the pack as the
// host runs it.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { test } from 'node:test';
import { isDeepStrictEqual } from 'node:util';

const SRC = fs.readFileSync(new URL('../../dashboard/parts/rules-prices.js', import.meta.url), 'utf8');
// The part as panels/rules.js asks for it, given the num and list it uses (rules.js's, not exported: the same one-line
// forms here).
const { priceRowOf, priceUndo, applied } = (() => {
  let make = null;
  new Function('window', SRC)({ DASH_APP: { part: (name, f) => { make = f; } } });
  return make({ num: (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null), list: (v) => (Array.isArray(v) ? v : []) });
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

// The host as conveyor/commands/prices.sh makes each Undo step on the pack's prices o: a step ending `from <entry>` is
// refused unless the model's entry is that one (jq's ==: keys in any order, a list in its order). Returns the prices
// and the index of the step refused (-1: none).
const host = (o, steps) => {
  const stop = steps.findIndex(([, w]) => {
    const ok = w[w.length - 2] !== 'from' || isDeepStrictEqual(o[w[1]] === undefined ? null : o[w[1]], JSON.parse(w[w.length - 1]));
    if (ok) o = applied(o, w);
    return !ok;
  });
  return [o, stop];
};
const after = (o, changes) => changes.reduce(applied, o);

// Bug it catches: each guard was the entry as its change left it, so with no other save Undo of a price change and an
// alias removal in one Save put proxy/a back after proxy/b, then refused to put the price back.
test('priceUndo: a price and a removed alias saved together are both put back when no other tab saved', () => {
  const o = { 'claude-opus-5-5': { ...r(1, 5, 0.1), aliases: ['proxy/a', 'proxy/b'] } };
  const changes = [['set', 'claude-opus-5-5', '2', '6', '0.2'], ['alias', 'claude-opus-5-5', 'remove', 'proxy/a']];
  const undo = priceUndo(o, changes);
  assert.deepEqual(host(after(o, changes), undo), [{ 'claude-opus-5-5': { ...r(1, 5, 0.1), aliases: ['proxy/b', 'proxy/a'] } }, -1]);
  // A save in another tab after the change is still kept: the first step is refused and nothing is put back.
  const other = { 'claude-opus-5-5': { ...r(7, 30, 0.3), aliases: ['proxy/b'] } };
  assert.deepEqual(host(other, undo), [other, 0]);
});

// Odd data: no change has no Undo; changes of two models (one added, one named, one removed) all come back in one Undo.
test('priceUndo: no change, and changes of two models, each put back', () => {
  assert.deepEqual(priceUndo({}, []), []);
  const o = { 'claude-opus-5-5': { ...r(1, 5, 0.1), name: 'Opus' }, 'gpt-x': { name: 'X', provider: 'openai', ...r(1, 2, 0.1) } };
  const changes = [['add', 'my-model', 'other', 'Mine', '1', '2', '0.1'], ['name', 'claude-opus-5-5'], ['remove', 'gpt-x'], ['clear', 'claude-opus-5-5']];
  assert.deepEqual(host(after(o, changes), priceUndo(o, changes)), [o, -1]);
});
