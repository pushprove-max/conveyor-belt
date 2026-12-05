// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules › Model Prices in jsdom: an alias whose model has no rate (a pack model with only its
// provider left, as `conveyor.sh prices clear` leaves one) is a No price line. A pack alias's line has one action,
// Not <model>, which is one `conveyor.sh prices` step. A pack alias with the ID of a built-in model is left out, as
// use_prices leaves it out. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, settle, full, act, panel, pricesP as prices, cases } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const ALIAS = 'gpt-daybreak-blue-latest';
const row = (model, input, output, cacheRead) => ({ model, input, output, cacheRead, cacheWrite: input * 1.25 });
const posted = (w) => w.posts.splice(0).map((p) => p.args || p.body.args);
const said = (w) => panel(w, 'rules-prices').querySelector('.rules-note');
const noPrice = (w) => Array.from(prices(w).querySelectorAll('.rules-noprice'), (x) => x.dataset.model);
const lineOf = (w, m) => {
  const r = () => Array.from(prices(w).querySelectorAll('.rules-price')).find((x) => x.dataset.model === m);
  const b = r().querySelector(':scope > [data-act="price-line"][aria-expanded="false"]');
  if (b) b.click();
  return r();
};

// Rules › Model Prices, with the reviewer offered the alias: gpt-local was added, given the alias, then cleared, so the
// pack keeps its provider, name and alias but no rate. It also has gpt-6.1-sol, a built-in model, as an alias. seen:
// the prices snapshot's seen IDs (none by default); reviewer: the reviewer's model, when given; overrides: the pack's
// prices in place of that one; more: built-in rows added to the two.
function open(seen = [], reviewer = null, overrides = { 'gpt-local': { provider: 'openai', name: 'Local', aliases: [ALIAS, 'gpt-6.1-sol'] } }, more = []) {
  const w = v2({ query: '?tab=rules&view=prices' });
  const d = full();
  d.panels.rules.data.prices = { builtIn: [row('gpt-6.1-sol', 2, 10, 0.1), row('gpt-6-astra', 10, 50, 1), ...more], overrides, names: {}, seen };
  d.panels.rules.data.modelSettings.reviewer.allowed.codex.push(ALIAS);
  if (reviewer) d.panels.rules.data.modelSettings.reviewer.model = reviewer;
  deliver(w, d);
  return w;
}

// Bug: isModel() took a pack model with only a provider as priced, so an offered alias of it was no No price line,
// though known() gives it no price and Needs you counts it.
test('Rules: an offered alias of a pack model with a provider and no rate is a No price line', () => {
  // The fixture's table has no Claude row, so the seats' Claude models are No price lines too: only the alias is checked.
  const offered = noPrice(open());
  assert.ok(offered.includes(ALIAS), offered.join(', '));
});

// Bug: an alias of a fast mode whose rates were cleared (gpt-local:fast keeps its provider) was taken as priced at twice
// its model's rate, as gpt-local has one, so Model Prices listed it under no heading; known() finds no price row for
// gpt-local:fast (use_prices makes none for a fast mode of a pack-priced model), so Needs you counts it.
test('Rules: an offered alias of a fast mode with no rate of its own is a No price line, though its model has one', () => {
  const offered = noPrice(open([], null, { 'gpt-local': { provider: 'openai', name: 'Local', input: 1, output: 2, cacheRead: 0.1 },
    'gpt-local:fast': { provider: 'openai', aliases: [ALIAS] } }));
  assert.ok(offered.includes(ALIAS), offered.join(', '));
});

// Bug (E1): with your price of gpt-6-astra and none of its fast mode, an offered alias of gpt-6-astra:fast was taken as
// priced at the built-in gpt-6-astra:fast row, so Model Prices hid it; use_prices drops that row, so known() finds
// none and Needs you counts the alias.
test('Rules: an offered alias of a built-in fast mode whose model you price is a No price line', () => {
  const offered = noPrice(open([], null, { 'gpt-6-astra': { input: 12, output: 60, cacheRead: 1.2 }, 'gpt-6-astra:fast': { aliases: [ALIAS] } },
    [row('gpt-6-astra:fast', 20, 100, 2)]));
  assert.ok(offered.includes(ALIAS), offered.join(', '));
});

// Bug: a pack alias with the ID of a built-in model (gpt-6.1-sol on gpt-local) was followed to gpt-local, so the
// reviewer's priced model showed as No price; use_prices leaves that alias out.
test('Rules: a built-in model that a pack alias names keeps its own price', () => {
  const offered = noPrice(open());
  assert.ok(!offered.includes('gpt-6.1-sol'), offered.join(', '));
});

// Bug: This is… and Add as new model on a pack alias were refused by `conveyor.sh prices`, and sending an alias
// remove before them left the pack half changed on a refusal, with an Undo that removed an alias never moved. The line
// has one action, one step: Not Local takes the alias off gpt-local, its Undo puts it back, and the line then offers
// This is….
test('Rules: a pack alias with no price offers Not <model> alone, one step that its Undo puts back', async () => {
  const w = open();
  const line = lineOf(w, ALIAS);
  assert.deepEqual(['price-this', 'price-new'].map((a) => act(line, a)), [null, null], 'no action that the host refuses');
  act(line, 'price-unalias').click();
  await settle();
  assert.deepEqual(posted(w), [['alias', 'gpt-local', 'remove', ALIAS]]);
  assert.ok(act(lineOf(w, ALIAS), 'price-this'), 'off gpt-local: This is… can give it a model');
  act(said(w), 'undo').click();
  await settle();
  // The Undo is one step, guarded by gpt-local's entry as Not Local left it (priceUndo), so a save made since is kept.
  const left = { provider: 'openai', name: 'Local', aliases: ['gpt-6.1-sol'] };
  assert.deepEqual(posted(w), [['alias', 'gpt-local', 'add', ALIAS, 'from', JSON.stringify(left)]]);
});

// Bug: once a review ran the alias (it is in the snapshot's seen), priceUse() left it out of Seen but not priced as an
// alias and priceOffered() left it out of No price as run, so no line offered Not Local after gpt-local's rates went.
// Bug (E2): the alias's sessions were also counted on gpt-local, so Also ran had a gpt-local line too, with the same
// sessions, and the head counted one unpriced model twice.
test('Rules: an alias a review ran, whose model has no rate now, is one line that offers Not <model>', async () => {
  const w = open([{ model: ALIAS, sessions: 2, routes: [], as: 'gpt-local' }]);
  const also = prices(w).querySelector('.rules-price-sub').nextElementSibling;
  const lines = Array.from(also.querySelectorAll(':scope > .rules-price'), (x) => x.dataset.model);
  assert.ok(!lines.includes('gpt-local'), `no second line for the alias's model: ${lines.join(', ')}`);
  const line = lineOf(w, ALIAS);
  assert.match(line.textContent, /2 sessions in 30 days/);
  act(line, 'price-unalias').click();
  await settle();
  assert.deepEqual(posted(w), [['alias', 'gpt-local', 'remove', ALIAS]]);
});

// Bug (E1): a seat on the alias was shown as gpt-local, a model, with model actions, and the alias's line was left
// out as seated, so no place offered Not Local.
test('Rules: a seat on an alias whose model has no rate shows the alias, with Not <model>', async () => {
  const w = open([{ model: ALIAS, sessions: 2, routes: [], as: 'gpt-local' }], ALIAS);
  const t = prices(w).querySelector('.rules-price-seat[data-seat="reviewer"]');
  assert.equal(t.dataset.model, ALIAS);
  act(t, 'price-unalias').click();
  await settle();
  assert.deepEqual(posted(w), [['alias', 'gpt-local', 'remove', ALIAS]]);
});
