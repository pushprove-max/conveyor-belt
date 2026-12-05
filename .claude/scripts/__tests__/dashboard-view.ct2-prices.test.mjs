// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules › Model Prices on its page (index.html), in jsdom: the panel as redesign B draws it (#1886;
// parts/rules-prices.js): the head line and its chip, one tile a seat, Also ran in the last 30 days, and the other
// models folded with Find a model. Each change is a `prices` action of POST control. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { deliver, next, settle, full, act, pricesP as prices, cases, clone, css } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const type = (el, v) => { el.value = v; el.dispatchEvent(new el.ownerDocument.defaultView.Event('input')); };
const posted = (w) => w.posts.splice(0).map((p) => p.args || p.body.args);
const row = (model, input, output, cacheRead, cacheWrite = input * 1.25) => ({ model, input, output, cacheRead, cacheWrite });
const chips = (el) => Array.from(el.querySelectorAll('.chip'), (x) => x.textContent);
const tiles = (w) => Array.from(prices(w).querySelectorAll('.rules-price-seat'));
const tileOf = (w, seat) => prices(w).querySelector(`.rules-price-seat[data-seat="${seat}"]`);
// A tile as read: [seat, model ID, input, output, the cache line].
const tileRead = (t) => [t.querySelector('.board-label').textContent, t.dataset.model, ...Array.from(t.querySelectorAll('.rules-price-big'), (x) => x.textContent),
  t.querySelector('.rules-price-cache').textContent];
const also = (w) => prices(w).querySelector('.rules-price-sub + .rules-price-lines');
const fold = (w) => prices(w).querySelector('details.rules-price-rest');
const linesIn = (el) => (el ? Array.from(el.querySelectorAll('.rules-price-line'), (x) => x.dataset.model) : []);
const PRICES = {
  builtIn: [row('claude-opus-5-5', 4, 20, 0.2, 5), row('claude-opus-5-5:fast', 8, 40, 0.4), row('claude-sonnet-5-5', 2, 10, 0.1), row('claude-sonnet-5-5:fast', 4, 20, 0.2),
    row('claude-haiku-5-5', 0.1, 0.5, 0.01), row('claude-fable-5-2', 6, 30, 0.6), row('gpt-6.1-sol', 2, 10, 0.1), row('gpt-6-astra', 10, 50, 1)],
  overrides: {}, aliases: {},
  names: { 'claude-opus-5-5': 'Opus 5.5', 'claude-sonnet-5-5': 'Sonnet 5.5', 'claude-haiku-5-5': 'Haiku 5.5', 'claude-fable-5-2': 'Fable 5.2', 'gpt-6.1-sol': 'GPT-6.1 Sol', 'gpt-6-astra': 'GPT-6 Astra' },
  seen: [{ model: 'claude-haiku-5-5', sessions: 3, routes: [], as: 'claude-haiku-5-5' }],
  missing: [],
};
// The Rules tab: the builder and judge on Opus 5.5, the reviewer on GPT-6.1 Sol (the helpers' model settings); the
// steps ran Haiku 5.5, which no seat has. change(r) changes the Rules part before it is delivered.
function data(over = {}, change = () => {}) {
  const d = full(), r = d.panels.rules.data;
  r.prices = Object.assign(clone(PRICES), over);
  r.modelSettings.judge.model = 'claude-opus-5-5';
  change(r);
  return d;
}
// v2's page at Rules › Model Prices, the view of the panel.
function open(over, change) { const w = v2({ query: '?tab=rules&view=prices' }); deliver(w, data(over, change)); return w; }

// Bug: the panel was one table of every model, 1,296px high for 5 models in use, with nothing to say which seat runs
// which. One tile a seat: two seats on one model show that model in both, each with its input and output price.
test('v2 Model prices B: three tiles, one a seat, each with its model and that model\'s input and output price', () => {
  const w = open();
  assert.deepEqual(tiles(w).map(tileRead), [
    ['Builder', 'claude-opus-5-5', '$4', '$20', 'cache read $0.2 · cache write $5'],
    ['Reviewer', 'gpt-6.1-sol', '$2', '$10', 'cache read $0.1 · cache write $2.5'],
    ['Judge', 'claude-opus-5-5', '$4', '$20', 'cache read $0.2 · cache write $5']]);
  assert.equal(tileOf(w, 'builder').querySelector('.rules-price-seatname').textContent, 'Opus 5.5');
  assert.equal(tileOf(w, 'builder').querySelector('code.rules-price-id').textContent, 'claude-opus-5-5', 'the ID is a code span');
  assert.ok(!prices(w).querySelector('table, pre'), 'no table and no raw text block');
});

// Bug: nothing said whether a price was the built-in one or one set in the pack, and so whether a reset was possible.
test('v2 Model prices B: a price in overrides shows Set here and has Reset to built-in; one without shows Built-in and has none', () => {
  const w = open({ overrides: { 'claude-opus-5-5': { input: 1, output: 5, cacheRead: 0.1 } } });
  assert.deepEqual([chips(tileOf(w, 'builder')), chips(tileOf(w, 'reviewer'))], [['Set here'], ['Built-in']]);
  act(tileOf(w, 'builder'), 'price-edit').click();
  assert.match(act(tileOf(w, 'builder'), 'price-reset').textContent, /^Reset to built-in/);
  act(tileOf(w, 'builder'), 'price-cancel').click();
  act(tileOf(w, 'reviewer'), 'price-edit').click();
  assert.equal(act(tileOf(w, 'reviewer'), 'price-reset'), null, 'a built-in price has nothing to reset');
});

// Bug: a model the steps ran showed in the same long table as every model never used. One the steps ran that no seat
// has is one line under Also ran; one in neither is in the closed fold alone.
test('v2 Model prices B: a model the steps ran that no seat has is one line under Also ran; a model in neither is only in the closed fold', () => {
  const w = open();
  assert.equal(prices(w).querySelector('.rules-price-sub').textContent, 'Also ran in the last 30 days');
  assert.deepEqual(linesIn(also(w)), ['claude-haiku-5-5']);
  const line = also(w).querySelector('.rules-price-linebtn');
  assert.deepEqual([line.querySelector('.rules-price-linename').textContent, line.querySelector('.rules-price-lineprice').textContent, chips(line)],
    ['Haiku 5.5', '$0.1 / $0.5', ['Built-in']]);
  assert.equal(fold(w).open, false);
  // Three built-in ones and the build machine's two OpenCode models.
  assert.equal(fold(w).querySelector('summary').textContent, '5 other models, not in use');
  assert.deepEqual(linesIn(fold(w)).filter((m) => !m.startsWith('opencode:')), ['claude-fable-5-2', 'claude-sonnet-5-5', 'gpt-6-astra']);
  const where = (m) => Array.from(prices(w).querySelectorAll(`[data-model="${m}"]`), (x) => (fold(w).contains(x) ? 'fold' : 'out'));
  assert.deepEqual([where('gpt-6-astra'), where('claude-haiku-5-5')], [['fold'], ['out']]);
  // A press opens the line, with its ID and its sessions.
  line.click();
  const opened = also(w).querySelector('.rules-price-line');
  assert.deepEqual([opened.querySelector('code').textContent, chips(opened.querySelector('.rules-price-linemore'))], ['claude-haiku-5-5', ['3 sessions in 30 days']]);
});

// Bug: Change sent nothing from the tile it was opened in, or the other tile on the same model kept the old price.
test('v2 Model prices B: Change this price, a new input price and Save send prices set once, and both tiles of the model show it', async () => {
  const w = open();
  act(tileOf(w, 'builder'), 'price-edit').click();
  assert.equal(act(tileOf(w, 'judge'), 'price-input'), null, 'the price opens in the tile it was changed from');
  assert.match(act(tileOf(w, 'builder'), 'price-input').closest('label').textContent, /^Input\$per 1M$/);
  type(act(tileOf(w, 'builder'), 'price-input'), '6');
  act(tileOf(w, 'builder'), 'price-save').click();
  await settle(); await settle();
  assert.deepEqual(posted(w), [['set', 'claude-opus-5-5', '6', '20', '0.2']]);
  assert.deepEqual([tileRead(tileOf(w, 'builder')).slice(2, 4), tileRead(tileOf(w, 'judge')).slice(2, 4), chips(tileOf(w, 'judge'))], [['$6', '$20'], ['$6', '$20'], ['Set here']]);
});

// Bug: a model in use with no price had its cost missing with nothing on the panel to say so. The head chip counts it;
// its tile says No price with — for each figure; a seat with no model says so.
test('v2 Model prices B: a model in use with no price makes the head chip count it, and its tile reads No price', () => {
  const w = open();
  const head = () => chips(prices(w).querySelector('.rules-price-head'));
  assert.deepEqual(head(), ['Each model in use has a price']);
  next(w, data({}, (r) => { r.modelSettings.reviewer.model = 'gpt-6.3-sol'; r.modelSettings.judge.model = null; }));
  assert.deepEqual(head(), ['1 model in use with no price']);
  assert.deepEqual([chips(tileOf(w, 'reviewer')).slice(0, 1), tileRead(tileOf(w, 'reviewer')).slice(2)], [['No price'], ['—', '—', 'cache read — · cache write —']]);
  assert.ok(act(tileOf(w, 'reviewer'), 'price-this-model') && act(tileOf(w, 'reviewer'), 'price-new'), 'This is… and Add as new model in its tile');
  assert.equal(tileOf(w, 'judge').querySelector('.board-from').textContent, 'no model set');
});

// Bug: every model the table knows was drawn at once. The open fold draws the first 8; Find a model draws the ones
// that match (up to 40), by name. With no step run in 30 days there is no Also ran list.
test('v2 Model prices B: with 43 built-in models the open fold draws 8 lines, and Find with a model\'s name draws that model', () => {
  const many = Array.from({ length: 40 }, (_, i) => row(`claude-test-${i + 1}-0`, 1, 2, 0.1));
  const w = open({ builtIn: [row('claude-opus-5-5', 4, 20, 0.2), row('gpt-6.1-sol', 2, 10, 0.1), row('claude-haiku-5-5', 0.1, 0.5, 0.01), ...many],
    names: { 'claude-test-17-0': 'Test Seventeen' }, seen: [] }, (r) => { r.modelSettings = Object.fromEntries(Object.entries(r.modelSettings).map(([k, s]) => [k, { ...s, allowed: {}, clis: {} }])); });
  assert.equal(prices(w).querySelector('.rules-price-sub'), null, 'no step ran: no Also ran list');
  fold(w).open = true;
  assert.equal(linesIn(fold(w)).length, 8);
  assert.equal(fold(w).querySelector('summary').textContent, '41 other models, not in use');
  type(act(fold(w), 'price-search'), 'test seventeen');
  assert.deepEqual(linesIn(fold(w)), ['claude-test-17-0']);
  // 41 match (the 40 test models and Haiku 5.5): only 40 are drawn. Bug it catches: the cap of 40 gone.
  type(act(fold(w), 'price-search'), 'claude');
  assert.deepEqual([linesIn(fold(w)).length, fold(w).querySelector('p.board-from').textContent], [40, 'The first 40 of 41 that match show.'], 'up to 40 that match');
  type(act(fold(w), 'price-search'), 'no-such-model');
  assert.deepEqual([linesIn(fold(w)), fold(w).querySelector('p.board-from').textContent], [[], 'No model matches.']);
});

// Bug: the fast mode's own price had nowhere to change it once the table went.
test('v2 Model prices B: a model with a fast mode has Edit :fast in its open line', () => {
  const w = open();
  const line = () => Array.from(fold(w).querySelectorAll('.rules-price-line')).find((x) => x.dataset.model === 'claude-sonnet-5-5');
  assert.equal(act(line(), 'price-fast-edit'), null, 'a closed line shows its name and prices alone');
  act(line(), 'price-line').click();
  assert.match(line().querySelector('.rules-price-fastline').textContent, /^:fast \$4 in · \$20 out/);
  act(line(), 'price-fast-edit').click();
  assert.deepEqual(['input', 'output', 'cacheRead'].map((k) => act(line(), `price-${k}`).value), ['4', '20', '0.2']);
});

// Bug: Remove of an added model the steps ran, on no seat, took its line off Also ran and left the head chip green,
// as the snapshot still names the model it was priced as: the line stays, with No price, and the head chip counts it.
test('v2 Model prices B: a model the steps ran, removed here, stays under Also ran with No price and the head chip counts it', async () => {
  const w = open({ overrides: { 'acme-x-1': { provider: 'other', name: 'Acme X', input: 1, output: 2, cacheRead: 0.1 } },
    seen: [{ model: 'acme-x-1', sessions: 2, routes: [], as: 'acme-x-1' }] });
  const line = () => also(w).querySelector('[data-model="acme-x-1"]');
  assert.deepEqual(chips(line().querySelector('.rules-price-linebtn')), ['Set here']);
  act(line(), 'price-line').click();
  act(line(), 'price-remove').click();
  await settle(); await settle();
  assert.deepEqual(posted(w), [['remove', 'acme-x-1']]);
  assert.ok(line(), 'still under Also ran');
  assert.deepEqual([chips(line().querySelector('.rules-price-linebtn')), chips(prices(w).querySelector('.rules-price-head'))], [['No price'], ['1 model in use with no price']]);
});

// Bug (E6): a seat on a fast mode (the reviewer on an alias priced as gpt-6.1-sol:fast) hid the model's standard use
// too, so a card's standard-rate run of gpt-6.1-sol went into the fold, though the tile shows only the fast price.
// The seat's own fast-mode run stays on its tile, with no line.
test('v2 Model prices B: a seat on a fast mode keeps its model\'s standard run under Also ran, and its own run off it', () => {
  const alias = 'gpt-daybreak-blue-latest';
  const w = open({ overrides: { 'gpt-6.1-sol:fast': { input: 4, output: 20, cacheRead: 0.2, aliases: [alias] } },
    seen: [{ model: 'gpt-6.1-sol', sessions: 2, routes: [], as: 'gpt-6.1-sol' }, { model: alias, sessions: 1, routes: [], as: 'gpt-6.1-sol:fast' }] },
  (r) => { r.modelSettings.reviewer.model = alias; });
  assert.equal(tileOf(w, 'reviewer').dataset.model, 'gpt-6.1-sol:fast');
  assert.deepEqual([linesIn(also(w)), linesIn(fold(w)).includes('gpt-6.1-sol')], [['gpt-6.1-sol'], false]);
  // The seat's own fast run alone: a seated() that let it through would show it as gpt-6.1-sol under Also ran, which
  // the standard run above hides, as both are one row.
  next(w, data({ overrides: { 'gpt-6.1-sol:fast': { input: 4, output: 20, cacheRead: 0.2, aliases: [alias] } },
    seen: [{ model: alias, sessions: 1, routes: [], as: 'gpt-6.1-sol:fast' }] }, (r) => { r.modelSettings.reviewer.model = alias; }));
  assert.deepEqual([tileOf(w, 'reviewer').dataset.model, linesIn(also(w))], ['gpt-6.1-sol:fast', []]);
});

// Bug (F1): a run recorded as opus[1m], an alias of claude-opus-5-5, showed under Also ran at claude-opus-5's price,
// as the Board cut [1m] before it looked up the alias and so took the opus alias; known() looks up opus[1m] first.
test('v2 Model prices B: a run on an alias with [1m] in it is priced at that alias\'s model, not at the alias with no [1m]', () => {
  const w = open({ builtIn: [...PRICES.builtIn, row('claude-opus-5', 5, 25, 0.5)], aliases: { 'opus[1m]': 'claude-opus-5-5', opus: 'claude-opus-5' },
    seen: [{ model: 'opus[1m]', sessions: 2, routes: [], as: 'claude-opus-5-5' }] },
  (r) => { r.modelSettings.builder.model = 'claude-sonnet-5-5'; r.modelSettings.judge.model = 'claude-sonnet-5-5'; });
  assert.deepEqual([linesIn(also(w)), also(w).querySelector('.rules-price-lineprice').textContent], [['claude-opus-5-5'], '$4 / $20']);
});

// Bug: opus[1m] an alias of an added model whose rates were cleared (`prices clear`) showed under Also ran with No
// price, as the Board took the first form that is a model; known() skips a model with no rate and prices the run
// at the model opus names.
test('v2 Model prices B: a run on an alias of a model with its rates cleared is priced at the next form with a rate', () => {
  const w = open({ builtIn: [...PRICES.builtIn, row('claude-opus-5', 5, 25, 0.5)], aliases: { opus: 'claude-opus-5' },
    overrides: { 'acme-x-1': { provider: 'other', name: 'Acme X', aliases: ['opus[1m]'] } },
    seen: [{ model: 'opus[1m]', sessions: 2, routes: [], as: 'claude-opus-5' }] },
  (r) => { r.modelSettings.builder.model = 'claude-sonnet-5-5'; r.modelSettings.judge.model = 'claude-sonnet-5-5'; });
  assert.deepEqual([linesIn(also(w)), also(w).querySelector('.rules-price-lineprice').textContent], [['claude-opus-5'], '$5 / $25']);
});

// Bug: a seat set to claude-opus-5.5 read No price, though known() prices it as claude-opus-5-5 (each dot between two
// digits of a claude- ID as a dash).
test('v2 Model prices B: a seat on a claude- ID with a dot in its version is priced as the dashed ID', () => {
  const w = open({}, (r) => { r.modelSettings.builder.model = 'claude-opus-5.5'; });
  assert.deepEqual(tileRead(tileOf(w, 'builder')).slice(1, 4), ['claude-opus-5-5', '$4', '$20'], `the builder tile: ${tileOf(w, 'builder').textContent}`);
  assert.deepEqual(chips(prices(w).querySelector('.rules-price-head')), ['Each model in use has a price']);
});

// Bug (E7): Remove of a price an alias was given (gpt-daybreak-blue-latest as its :fast entry) kept the snapshot's
// stale target, so the steps' run on the alias read No price and the head chip counted it, though the alias falls back
// to its built-in model's price.
test('v2 Model prices B: removing a price an alias was given prices the alias\'s run at its built-in model at once', async () => {
  const alias = 'gpt-daybreak-blue-latest', fast = `${alias}:fast`;
  const w = open({ aliases: { [alias]: 'gpt-6-astra' }, overrides: { [fast]: { input: 4, output: 20, cacheRead: 0.2, aliases: [alias] } },
    seen: [{ model: alias, sessions: 2, routes: [], as: fast }] });
  assert.deepEqual(linesIn(also(w)), [fast]);
  act(also(w).querySelector(`[data-model="${fast}"]`), 'price-line').click();
  act(also(w).querySelector(`[data-model="${fast}"]`), 'price-remove').click();
  await settle(); await settle();
  assert.deepEqual(posted(w), [['remove', fast]]);
  assert.deepEqual([linesIn(also(w)), chips(also(w).querySelector('.rules-price-linebtn')), chips(prices(w).querySelector('.rules-price-head'))],
    [['gpt-6-astra'], ['Built-in'], ['Each model in use has a price']]);
});

// jsdom applies no media query, so the phone rule is read from ct-shell.css, which index.html loads. Bug it catches: at 600px
// two 220px tiles fit side by side, as the phone rule kept the auto-fit columns.
test('v2 Model prices B: on a phone the seat tiles are one column', () => {
  const phone = Array.from(css.matchAll(/@media \(max-width: 700px\) \{([^@]*?)\n\}/g), (m) => m[1]).find((b) => b.includes('.rules-price-search'));
  assert.match(phone || '', /\.rules-price-seats \{ grid-template-columns: 1fr; \}/);
});
