// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination on its page in jsdom: Model Prices at Rules › Model Prices, the built-in prices
// and the pack's prices, added models and aliases, each changed in its tile or line through `conveyor.sh prices` (POST
// control); and the model's display name on the belt and in Metrics. Its layout (redesign B):
// dashboard-view.ct2-prices.test.mjs. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs
// (index.html's page).
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { deliver, next, settle, full, act, panel, pricesP, cases, T0, clone } from './dashboard-view.helpers.mjs';
import { v2, shown, showAt } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// v2's page at Rules › Model Prices, the view of the rules-prices panel.
const page = () => v2({ query: '?tab=rules&view=prices' });
// The project <repo> shown, by the scope pill: v2 has no old Board's project select.
const pickProject = showAt;
const type = (el, v) => { el.value = v; el.dispatchEvent(new el.ownerDocument.defaultView.Event('input')); };
const pick = (el, v) => { el.value = v; el.dispatchEvent(new el.ownerDocument.defaultView.Event('change')); };
const prices = pricesP;
// The line of the Model prices panel: what a change there did.
const said = (w) => panel(w, 'rules-prices').querySelector('.rules-note');
// A model's tile (the first seat on it) or line, as drawn now; openOf presses a closed line open, so its actions show.
const rowOf = (w, m) => Array.from(prices(w).querySelectorAll('.rules-price')).find((r) => r.dataset.model === m);
const openOf = (w, m) => { const b = rowOf(w, m).querySelector(':scope > [data-act="price-line"][aria-expanded="false"]'); if (b) b.click(); return rowOf(w, m); };
const tileOf = (w, seat) => prices(w).querySelector(`.rules-price-seat[data-seat="${seat}"]`);
const alsoRan = (w) => prices(w).querySelector('.rules-price-sub + .rules-price-lines');
const fold = (w) => prices(w).querySelector('details.rules-price-rest');
const chips = (r) => Array.from(r.querySelectorAll('.chip'), (x) => x.textContent);
// A tile's or line's input / output price, where it is from (its chip), the marks of an open line, its fast mode line.
const inOut = (r) => (r.querySelector('.rules-price-lineprice') || { textContent: Array.from(r.querySelectorAll('.rules-price-big'), (x) => x.textContent).join(' / ') }).textContent;
const fromOf = (r) => r.querySelector('.rules-price-seathead .chip, .rules-price-linebtn .chip').textContent;
const marksOf = (r) => chips(r.querySelector('.rules-price-linemore'));
const fastLine = (r) => r.querySelector('.rules-price-fastline > span').textContent;
// Reset to built-in of model m: in Change this price, opened in its tile or line.
const resetOf = (w, m) => { act(openOf(w, m), 'price-edit').click(); return act(rowOf(w, m), 'price-reset'); };
const posted = (w) => w.posts.splice(0).map((p) => p.args || p.body.args);
const row = (model, input, output, cacheRead) => ({ model, input, output, cacheRead, cacheWrite: input * 1.25 });
const PRICES = {
  builtIn: [row('claude-opus-5-5', 4, 20, 0.2), row('claude-opus-4-8', 5, 25, 0.5), row('claude-sonnet-5-5', 2, 10, 0.1), row('claude-sonnet-4-6', 3, 15, 0.3),
    row('claude-haiku-5-5', 0.1, 0.5, 0.01), row('claude-opus-5-5:fast', 8, 40, 0.4), row('claude-sonnet-5-5:fast', 4, 20, 0.2), row('gpt-6.1-sol', 2, 10, 0.1), row('gpt-6-astra', 10, 50, 1)],
  overrides: { 'claude-opus-5-5': { input: 1, output: 5, cacheRead: 0.1 }, 'claude-sonnet-5-5': { aliases: ['proxy/sonnet'] } },
  names: { 'claude-opus-5-5': 'Opus 5.5', 'claude-opus-4-8': 'Opus 4.8', 'claude-sonnet-5-5': 'Sonnet 5.5', 'claude-sonnet-4-6': 'Sonnet 4.6', 'claude-haiku-5-5': 'Haiku 5.5',
    'gpt-6.1-sol': 'GPT-6.1 Sol', 'gpt-6-astra': 'GPT-6 Astra' },
  // The ID seen with no price: behind a proxy path, so known() does not read its dot as a dash (claude-sonnet-4.6 is claude-sonnet-4-6).
  seen: [{ model: 'proxy/claude-sonnet-4.6', sessions: 3, routes: ['proxy'], as: null }, { model: 'proxy/sonnet', sessions: 2, routes: [], as: 'claude-sonnet-5-5' },
    { model: 'opencode:prov/m-2', sessions: 1, routes: [], as: null }],
};
// The Rules tab with these prices; the Tests step runs Haiku 5.5 (the builder and judge Opus 5.5, the reviewer Sol).
function open(over = {}) {
  const w = page();
  const d = full();
  d.panels.rules.data.prices = Object.assign(JSON.parse(JSON.stringify(PRICES)), over);
  d.panels.rules.data.control.tests = { cli: 'claude', model: 'claude-haiku-5-5', effort: 'low' };
  deliver(w, d);
  return w;
}

// Bug: one flat list of every model, old and current mixed, nothing marking the ones this project uses, and a fast
// mode as a row of its own. A seat's model is its tile; one the steps' sessions (through an alias) ran is a line under
// Also ran, with its marks, the others folded by family, newest first; a fast mode is its model's fast line.
// Bug: the Tests step's model (Haiku 5.5, which no step ran) was listed under Also ran as soon as it was set: it is
// in the fold, with its mark.
test('Rules: Model prices shows the models in use with their marks, the others folded by family, and a fast mode as its model\'s line', () => {
  const w = open();
  assert.deepEqual(Array.from(prices(w).querySelectorAll('.rules-price-seat'), (t) => t.dataset.model), ['claude-opus-5-5', 'gpt-6.1-sol', 'claude-opus-5-5']);
  assert.deepEqual(Array.from(alsoRan(w).children, (x) => x.dataset.model), ['claude-sonnet-5-5', 'opencode:prov/m-2', 'proxy/claude-sonnet-4.6']);
  assert.deepEqual([marksOf(openOf(w, 'claude-sonnet-5-5')), marksOf(openOf(w, 'claude-haiku-5-5'))], [['2 sessions in 30 days'], ['Tests']]);
  // The Tests step's model, which no step ran, is in the fold (claude-haiku-5-5).
  assert.deepEqual(Array.from(fold(w).querySelectorAll('.rules-price-line'), (x) => x.dataset.model).filter((m) => !m.startsWith('opencode:')),
    ['claude-fable-5-2', 'claude-opus-4-8', 'claude-sonnet-4-6', 'claude-haiku-5-5', 'gpt-6-astra'], 'one offered with no price first, then by family');
  // The name, its ID and other IDs in the open line; the price in force and where it is from.
  const sonnet = rowOf(w, 'claude-sonnet-5-5');
  assert.equal(sonnet.querySelector('.rules-price-linename').textContent, 'Sonnet 5.5');
  assert.deepEqual([sonnet.querySelector('.rules-price-linemore code').textContent, sonnet.querySelector('.rules-price-linemore .board-from').textContent], ['claude-sonnet-5-5', 'also: proxy/sonnet']);
  assert.deepEqual([inOut(sonnet), fromOf(sonnet)], ['$2 / $10', 'Built-in']);
  // Opus 5.5 is priced from the pack: its fast mode, which the pack does not price, is twice that price (the engine's).
  const opus = tileOf(w, 'builder');
  assert.deepEqual([inOut(opus), fromOf(opus)], ['$1 / $5', 'Set here']);
  assert.equal(fastLine(opus), ':fast $2 in · $10 out · cache read $0.2 · cache write $2.5 · twice your price');
  assert.ok(!rowOf(w, 'claude-opus-5-5:fast'), 'a fast mode is no tile or line of its own');
  assert.ok(resetOf(w, 'claude-opus-5-5').textContent.startsWith('Reset to built-in ($4 / $20 / $0.2 / $5)'));
});

// Bug: Change filled a form at the bottom, far from the row, with no "$" or "/ M tokens" and nothing saying the price was saved.
// Change this price opens in the model's line, with $ and "per 1M"; Save sends each change (a refusal says why and
// keeps what was typed); the saved line then says it is set here, by its new name.
test('Rules: a model line edits in place; Save sends its price, name and other IDs and the line says it is set here', async () => {
  const w = open();
  act(openOf(w, 'claude-sonnet-5-5'), 'price-edit').click();
  const ed = rowOf(w, 'claude-sonnet-5-5');
  assert.ok(ed.querySelector('.rules-price-editform'));
  assert.deepEqual(['input', 'output', 'cacheRead', 'cacheWrite'].map((k) => act(ed, `price-${k}`).value), ['2', '10', '0.1', '']);
  assert.match(act(ed, 'price-input').closest('label').textContent, /^Input\$per 1M$/);
  type(act(ed, 'price-input'), '-1');
  w.reply = { ok: false, status: 409, text: () => Promise.resolve('conveyor: prices set: the input price is dollars per million tokens, a number of 0 or more (such as 3 or 0.25), not "-1"; nothing changed') };
  act(ed, 'price-save').click();
  await settle();
  assert.deepEqual(posted(w), [['set', 'claude-sonnet-5-5', '-1', '10', '0.1']]);
  assert.match(said(w).textContent, /^Not done: .*the input price is dollars per million tokens/);
  assert.equal(act(rowOf(w, 'claude-sonnet-5-5'), 'price-input').value, '-1', 'refused: the value typed stays, in the row');
  w.reply = null;
  const row2 = rowOf(w, 'claude-sonnet-5-5');
  type(act(row2, 'price-input'), '2.5');
  type(act(row2, 'price-name'), 'Sonnet (proxy)');
  type(act(row2, 'price-alias-new'), 'other/sonnet');
  act(row2, 'price-alias-add').click();
  act(rowOf(w, 'claude-sonnet-5-5'), 'price-save').click();
  await settle(); await settle(); await settle();
  assert.deepEqual(posted(w), [['set', 'claude-sonnet-5-5', '2.5', '10', '0.1'], ['name', 'claude-sonnet-5-5', 'Sonnet (proxy)'], ['alias', 'claude-sonnet-5-5', 'add', 'other/sonnet']]);
  const saved = rowOf(w, 'claude-sonnet-5-5');
  assert.deepEqual([saved.querySelector('.rules-price-linename').textContent, saved.querySelector('.rules-price-linemore .board-from').textContent, inOut(saved), fromOf(saved)],
    ['Sonnet (proxy)', 'also: proxy/sonnet, other/sonnet', '$2.5 / $10', 'Set here']);
  assert.ok(resetOf(w, 'claude-sonnet-5-5'), 'a saved price offers Reset to built-in');
});

// Bug: a changed price could not be put back to the built-in one. Reset to built-in sends the clear, the row is built
// in again at once, and its Undo puts the price back, only while the pack holds no entry of it (from null: the clear
// left none), so a price saved since is not overwritten.
test('Rules: Reset to built-in removes the override, and its Undo puts it back', async () => {
  const w = open();
  resetOf(w, 'claude-opus-5-5').click();
  await settle();
  assert.deepEqual(posted(w), [['clear', 'claude-opus-5-5']]);
  assert.deepEqual([inOut(rowOf(w, 'claude-opus-5-5')), fromOf(rowOf(w, 'claude-opus-5-5'))], ['$4 / $20', 'Built-in']);
  act(said(w), 'undo').click();
  await settle();
  assert.deepEqual(posted(w), [['set', 'claude-opus-5-5', '1', '5', '0.1', 'from', 'null']]);
});

// Bug (F2): Undo of Remove :fast price sent the `prices set` it captured with no check of the stored price, so a fast
// price saved since in another tab was overwritten. The Undo carries the entry its Remove left (`from null`), which the
// host compares under the pack's lock (dashboard-server-prices.test.sh runs that refusal); refused, the line says why.
test('Rules: Undo of Remove :fast price is sent only for the entry Remove left, and a refusal says why', async () => {
  const w = open({ overrides: { 'claude-opus-5-5': { input: 1, output: 5, cacheRead: 0.1 }, 'claude-opus-5-5:fast': { input: 9, output: 40, cacheRead: 0.4 } } });
  const line = () => tileOf(w, 'builder').querySelector('.rules-price-fastline');
  act(line(), 'price-fast-edit').click();
  act(line(), 'price-fast-remove').click();
  await settle();
  assert.deepEqual(posted(w), [['clear', 'claude-opus-5-5:fast']]);
  const why = 'conveyor: prices: the entry of claude-opus-5-5:fast changed after the change this Undo puts back, so that save is kept; nothing changed';
  w.reply = { ok: false, status: 409, text: () => Promise.resolve(why) };
  act(said(w), 'undo').click();
  await settle();
  assert.deepEqual(posted(w), [['set', 'claude-opus-5-5:fast', '9', '40', '0.4', 'from', 'null']], 'the Undo names the entry it expects');
  assert.match(said(w).textContent, /^Not done: .*changed after the change this Undo puts back, so that save is kept/);
});

// Issue 1034: the pack is not an input of the snapshot, so the snapshot kept from before a save is served for a while
// after it. Bug: the next frame of that old snapshot put the old price back. The saved price stays until a snapshot
// read at or after the host's answer, which then shows what it holds.
test('Rules: a price saved stays through frames read before the save, and a frame read after shows the snapshot', async () => {
  const frame = (readAt) => { const d = full(); Object.assign(d.panels.rules.data, { prices: JSON.parse(JSON.stringify(PRICES)), readAt: new Date(readAt).toISOString() }); return d; };
  const w = page();
  deliver(w, frame(T0 - 20000));
  w.reply = { ok: true, status: 200, headers: { get: (k) => (k === 'X-Answered-At' ? String(T0 / 1000) : null) }, text: () => Promise.resolve('conveyor: prices: cleared') };
  resetOf(w, 'claude-opus-5-5').click();
  await settle();
  assert.equal(fromOf(rowOf(w, 'claude-opus-5-5')), 'Built-in');
  next(w, frame(T0 - 10000));
  assert.equal(fromOf(rowOf(w, 'claude-opus-5-5')), 'Built-in', 'a frame of the snapshot read before the save keeps the saved price');
  next(w, frame(T0 + 1000));
  assert.equal(inOut(rowOf(w, 'claude-opus-5-5')), '$1 / $5', 'a snapshot read after the save shows what it holds');
});

// Issue 1384 (R6): the saved price was kept in one slot, set only when its answer came while its project was on screen.
// Bug: a price saved in sample, answered after widgetshop was picked, was dropped, and sample picked again with its
// old snapshot showed the old price. The saved price is kept for its project whichever project is on screen.
test('Rules: a price saved in one project, answered after another is picked, shows when the first is picked again', async () => {
  const frame = (readAt) => {
    const d = full(), r = d.panels.rules.data, at = new Date(readAt).toISOString();
    d.panels.machine.data.repos = ['sample', 'widgetshop'];
    Object.assign(r, { prices: clone(PRICES), readAt: at, repos: ['sample', 'widgetshop'] });
    r.others = { widgetshop: { ...clone(r), repo: 'widgetshop', queue: [], readAt: at } };
    return d;
  };
  const w = page();
  deliver(w, frame(T0 - 20000));
  pickProject(w, 'sample');
  let answer;
  w.reply = new Promise((r) => { answer = r; });
  resetOf(w, 'claude-opus-5-5').click();
  await settle();
  pickProject(w, 'widgetshop');
  answer({ ok: true, status: 200, headers: { get: (k) => (k === 'X-Answered-At' ? String(T0 / 1000) : null) }, text: () => Promise.resolve('conveyor: prices: cleared') });
  await settle(); await settle();
  assert.equal(fromOf(rowOf(w, 'claude-opus-5-5')), 'Set here', 'widgetshop does not show sample\'s change');
  next(w, frame(T0 - 10000));
  pickProject(w, 'sample');
  assert.equal(fromOf(rowOf(w, 'claude-opus-5-5')), 'Built-in', 'sample, from a snapshot read before the answer, shows the saved price');
});

// Bug: a fast mode's price could not be changed or reset: Edit and Reset acted only on the model's own ID. Edit :fast
// starts at the price shown (twice the pack's price here) and saves it under <model>:fast; that row then has its own
// Reset :fast, which clears only the fast price.
test('Rules: a fast mode price edits in its row and resets to built-in on its own', async () => {
  const w = open();
  act(rowOf(w, 'claude-opus-5-5'), 'price-fast-edit').click();
  const ed = rowOf(w, 'claude-opus-5-5');
  assert.deepEqual(['input', 'output', 'cacheRead'].map((k) => act(ed, `price-${k}`).value), ['2', '10', '0.2']);
  type(act(ed, 'price-input'), '3');
  act(ed, 'price-save').click();
  await settle();
  assert.deepEqual(posted(w), [['set', 'claude-opus-5-5:fast', '3', '10', '0.2']]);
  const r = rowOf(w, 'claude-opus-5-5');
  assert.match(fastLine(r), /^:fast \$3 in · \$10 out .* set here$/);
  // Bug: Reset :fast promised the built-in $8 input, but with Opus 5.5 at your $1 the cleared fast mode costs twice
  // that, $2: the button names the price clearing gives.
  assert.equal(act(r, 'price-fast-reset').textContent, 'Reset :fast to twice your price ($2 / $10 / $0.2 / $2.5)');
  act(r, 'price-fast-reset').click();
  await settle();
  assert.deepEqual(posted(w), [['clear', 'claude-opus-5-5:fast']]);
});

// Bug: Edit :fast on a fast mode the pack does not price started its cache write blank, so a Save of another price sent
// no cache write and the engine took 1.25 × input (2.5), not the twice-your-price 14 the row showed.
test('Rules: Edit :fast of a model with your cache write keeps twice that cache write when only another price changes', async () => {
  const w = open({ overrides: { 'claude-opus-5-5': { input: 1, output: 5, cacheRead: 0.1, cacheWrite: 7 } } });
  act(rowOf(w, 'claude-opus-5-5'), 'price-fast-edit').click();
  const ed = rowOf(w, 'claude-opus-5-5');
  assert.equal(act(ed, 'price-cacheWrite').value, '14');
  type(act(ed, 'price-output'), '6');
  act(ed, 'price-save').click();
  await settle();
  assert.deepEqual(posted(w), [['set', 'claude-opus-5-5:fast', '2', '6', '0.2', '14']]);
});

// Bug: an inherited cache write that equals 1.25 × the inherited input started blank, so a Save of a new input sent no
// cache write and the engine charged 1.25 × the new input (3.75), not the inherited 2.5.
test('Rules: Edit :fast keeps an inherited cache write that equals 1.25 × the inherited input', async () => {
  const w = open({ overrides: { 'claude-opus-5-5': { input: 1, output: 5, cacheRead: 0.1, cacheWrite: 1.25 } } });
  act(rowOf(w, 'claude-opus-5-5'), 'price-fast-edit').click();
  const ed = rowOf(w, 'claude-opus-5-5');
  type(act(ed, 'price-input'), '3');
  act(ed, 'price-save').click();
  await settle();
  assert.deepEqual(posted(w), [['set', 'claude-opus-5-5:fast', '3', '10', '0.2', '2.5']]);
});

// Bug: Save of Edit :fast with nothing changed compared the inherited cache write (14) with the built-in default and
// sent a :fast override the user never asked for.
test('Rules: Edit :fast saved with nothing changed sends nothing', async () => {
  const w = open({ overrides: { 'claude-opus-5-5': { input: 4, output: 20, cacheRead: 0.2, cacheWrite: 7 } } });
  act(rowOf(w, 'claude-opus-5-5'), 'price-fast-edit').click();
  act(rowOf(w, 'claude-opus-5-5'), 'price-save').click();
  await settle();
  assert.deepEqual(posted(w), []);
});

// Edit of a priced Sonnet 5.5 (4 / 10 / 0.1) where the Save sends the input price typed (3 unless given) and the host
// refuses the display name (too long): the price is saved, the edit stays open with the name typed. The host then
// answers every send.
async function partialSave(input = '3') {
  const w = open({ overrides: { 'claude-sonnet-5-5': { input: 4, output: 10, cacheRead: 0.1 } } });
  act(openOf(w, 'claude-sonnet-5-5'), 'price-edit').click();
  const ed = rowOf(w, 'claude-sonnet-5-5');
  type(act(ed, 'price-input'), input);
  type(act(ed, 'price-name'), 'S'.repeat(61));
  const refusal = { ok: false, status: 409, text: () => Promise.resolve('conveyor: prices name: the name is up to 60 characters; nothing changed') };
  // The second send of the Save is the name: the host takes the first and refuses it.
  Object.defineProperty(w, 'reply', { configurable: true, get: () => (w.posts.length > 1 ? refusal : null) });
  act(ed, 'price-save').click();
  await settle(); await settle();
  assert.deepEqual(posted(w), [['set', 'claude-sonnet-5-5', input, '10', '0.1'], ['name', 'claude-sonnet-5-5', 'S'.repeat(61)]]);
  assert.match(said(w).textContent, /^Not done: .*up to 60 characters/);
  Object.defineProperty(w, 'reply', { configurable: true, writable: true, value: null });
  return w;
}

// Bug: Save sent the price again on a retry after the host refused the name, so the Undo of the retry carried a set of the
// price the first Save had saved (3), and undoing the name put 3 back as if it were the old price.
test('Rules: Edit retried after a refused display name sends the name alone, and its Undo puts back the name alone', async () => {
  const w = await partialSave();
  type(act(rowOf(w, 'claude-sonnet-5-5'), 'price-name'), 'Sonnet (proxy)');
  act(rowOf(w, 'claude-sonnet-5-5'), 'price-save').click();
  await settle(); await settle();
  assert.deepEqual(posted(w), [['name', 'claude-sonnet-5-5', 'Sonnet (proxy)']], 'the price saved by the first Save is not sent again');
  act(said(w), 'undo').click();
  await settle();
  assert.deepEqual(posted(w), [['name', 'claude-sonnet-5-5', 'from', JSON.stringify({ input: 3, output: 10, cacheRead: 0.1, name: 'Sonnet (proxy)' })]],
    'Undo puts back the name alone, guarded by the entry the name left');
});

// Bug: Save compared the typed price as text, so after a Save saved 3.0 (the pack then reads 3) and the host refused
// the name, the retry sent 3.0 again, and its Undo set 3 back over a later `prices set`.
test('Rules: Edit retried after a refused display name does not send a price typed with a trailing zero again', async () => {
  const w = await partialSave('3.0');
  type(act(rowOf(w, 'claude-sonnet-5-5'), 'price-name'), 'Sonnet (proxy)');
  act(rowOf(w, 'claude-sonnet-5-5'), 'price-save').click();
  await settle(); await settle();
  assert.deepEqual(posted(w), [['name', 'claude-sonnet-5-5', 'Sonnet (proxy)']], 'the input price 3.0, saved as 3, is not sent again');
});

// Bug: Save compared the price with the one the Edit opened at, so after a Save saved 3 and the host refused the name,
// typing the opened price (4) back and saving sent no price and left 3 in the pack.
test('Rules: Edit retried after a refused display name sends the opened price again when it is typed back', async () => {
  const w = await partialSave();
  const ed = rowOf(w, 'claude-sonnet-5-5');
  type(act(ed, 'price-input'), '4');
  type(act(ed, 'price-name'), 'Sonnet (proxy)');
  act(ed, 'price-save').click();
  await settle(); await settle();
  assert.deepEqual(posted(w), [['set', 'claude-sonnet-5-5', '4', '10', '0.1'], ['name', 'claude-sonnet-5-5', 'Sonnet (proxy)']]);
});

// The snapshot after a partial Save, where `prices set` elsewhere made Sonnet 5.5 5 / 10 / 0.1: it replaces the saved 3.
const priceAt5 = () => { const d = full(); d.panels.rules.data.prices = Object.assign(clone(PRICES), { overrides: { 'claude-sonnet-5-5': { input: 5, output: 10, cacheRead: 0.1 } } }); return d; };

// Bug: Save knew the price its first Save saved (3) only while the pack showed it, so once a snapshot showed 5 from
// elsewhere, a retry that fixed only the name sent 3 back over 5.
test('Rules: Edit retried after a refused name and a price changed elsewhere sends the name alone', async () => {
  const w = await partialSave();
  next(w, priceAt5());
  type(act(rowOf(w, 'claude-sonnet-5-5'), 'price-name'), 'Sonnet (proxy)');
  act(rowOf(w, 'claude-sonnet-5-5'), 'price-save').click();
  await settle(); await settle();
  assert.deepEqual(posted(w), [['name', 'claude-sonnet-5-5', 'Sonnet (proxy)']], 'the saved 3 is not sent over the 5 set elsewhere');
});

// Bug: the same retry with 4 typed (the price the Edit opened at) sent no price, as 4 was the opened price, and left 5.
test('Rules: Edit retried after a refused name and a price changed elsewhere sends the opened price typed back', async () => {
  const w = await partialSave();
  next(w, priceAt5());
  const ed = rowOf(w, 'claude-sonnet-5-5');
  type(act(ed, 'price-input'), '4');
  type(act(ed, 'price-name'), 'Sonnet (proxy)');
  act(ed, 'price-save').click();
  await settle(); await settle();
  assert.deepEqual(posted(w), [['set', 'claude-sonnet-5-5', '4', '10', '0.1'], ['name', 'claude-sonnet-5-5', 'Sonnet (proxy)']]);
});

// Bug: Save learned that its price was saved from the prices kept after the whole run, so when a snapshot with 5 set
// elsewhere came between the set's answer and the name's, the saved name kept 5, the refused alias left the opened 4 as
// the saved price, and a retry with the alias taken out sent 3 back over 5.
test('Rules: Edit retried after a snapshot came between its saved price and a refused alias does not send the price again', async () => {
  const w = open({ overrides: { 'claude-sonnet-5-5': { input: 4, output: 10, cacheRead: 0.1 } } });
  act(openOf(w, 'claude-sonnet-5-5'), 'price-edit').click();
  const ed = rowOf(w, 'claude-sonnet-5-5');
  type(act(ed, 'price-input'), '3');
  type(act(ed, 'price-name'), 'Sonnet (proxy)');
  type(act(ed, 'price-alias-new'), 'other/sonnet');
  act(ed, 'price-alias-add').click();
  const refusal = { ok: false, status: 409, text: () => Promise.resolve('conveyor: prices alias: other/sonnet is already claude-opus-5-5; nothing changed') };
  // The second send (the name) comes after a snapshot with Sonnet 5.5 at 5 set elsewhere; the host refuses the third.
  Object.defineProperty(w, 'reply', { configurable: true, get: () => {
    if (w.posts.length === 2) next(w, priceAt5());
    return w.posts.length > 2 ? refusal : null;
  } });
  act(rowOf(w, 'claude-sonnet-5-5'), 'price-save').click();
  await settle(); await settle(); await settle();
  assert.deepEqual(posted(w), [['set', 'claude-sonnet-5-5', '3', '10', '0.1'], ['name', 'claude-sonnet-5-5', 'Sonnet (proxy)'], ['alias', 'claude-sonnet-5-5', 'add', 'other/sonnet']]);
  Object.defineProperty(w, 'reply', { configurable: true, writable: true, value: null });
  act(rowOf(w, 'claude-sonnet-5-5'), 'price-alias-drop').click();
  act(rowOf(w, 'claude-sonnet-5-5'), 'price-save').click();
  await settle(); await settle();
  assert.deepEqual(posted(w), [], 'the 3 the first Save saved is not sent over the 5 set elsewhere');
});

// Bug: Save read the prices of the project on screen after its run to learn whether the host saved the price, so with
// another project (Sonnet 5.5 at 7 / 10 / 0.1) picked while it was sending, it did not learn that sample saved 3, and
// a retry in sample that fixed only the name, after a snapshot showed 5 set elsewhere, sent 3 back over 5.
test('Rules: Edit retried after another project was picked while it saved sends the name alone', async () => {
  const frame = (sonnet) => {
    const d = full(), r = d.panels.rules.data, at = (o) => Object.assign(clone(PRICES), { overrides: { 'claude-sonnet-5-5': { input: o, output: 10, cacheRead: 0.1 } } });
    d.panels.machine.data.repos = ['sample', 'widgetshop'];
    Object.assign(r, { prices: at(sonnet), repos: ['sample', 'widgetshop'] });
    r.others = { widgetshop: { ...clone(r), repo: 'widgetshop', queue: [], prices: at(7) } };
    return d;
  };
  const w = page();
  deliver(w, frame(4));
  pickProject(w, 'sample');
  act(openOf(w, 'claude-sonnet-5-5'), 'price-edit').click();
  type(act(rowOf(w, 'claude-sonnet-5-5'), 'price-input'), '3');
  type(act(rowOf(w, 'claude-sonnet-5-5'), 'price-name'), 'S'.repeat(61));
  let answer;
  const held = new Promise((r) => { answer = r; });
  const refusal = { ok: false, status: 409, text: () => Promise.resolve('conveyor: prices name: the name is up to 60 characters; nothing changed') };
  // The set's answer is held until widgetshop is picked; the host then takes it and refuses the name.
  Object.defineProperty(w, 'reply', { configurable: true, get: () => (w.posts.length > 1 ? refusal : held) });
  act(rowOf(w, 'claude-sonnet-5-5'), 'price-save').click();
  await settle();
  pickProject(w, 'widgetshop');
  answer({ ok: true, status: 200, text: () => Promise.resolve('conveyor: prices: set') });
  await settle(); await settle(); await settle();
  assert.deepEqual(posted(w), [['set', 'claude-sonnet-5-5', '3', '10', '0.1'], ['name', 'claude-sonnet-5-5', 'S'.repeat(61)]]);
  Object.defineProperty(w, 'reply', { configurable: true, writable: true, value: null });
  pickProject(w, 'sample');
  next(w, frame(5));
  type(act(rowOf(w, 'claude-sonnet-5-5'), 'price-name'), 'Sonnet (proxy)');
  act(rowOf(w, 'claude-sonnet-5-5'), 'price-save').click();
  await settle(); await settle();
  assert.deepEqual(posted(w), [['name', 'claude-sonnet-5-5', 'Sonnet (proxy)']], 'the 3 sample saved is not sent over the 5 set elsewhere');
});

// Bug: a first Save of 3.00, which the pack holds as 3, was not known as saved (the texts differ), so typing the opened
// 4 back on the retry sent no price and left 3.
test('Rules: Edit retried after saving 3.00 and a refused name sends the opened price typed back', async () => {
  const w = await partialSave('3.00');
  const ed = rowOf(w, 'claude-sonnet-5-5');
  type(act(ed, 'price-input'), '4');
  type(act(ed, 'price-name'), 'Sonnet (proxy)');
  act(ed, 'price-save').click();
  await settle(); await settle();
  assert.deepEqual(posted(w), [['set', 'claude-sonnet-5-5', '4', '10', '0.1'], ['name', 'claude-sonnet-5-5', 'Sonnet (proxy)']]);
});

// Bug: Save compared the typed price with the pack's price now, so a name changed in an Edit opened at 3 / 10 / 0.1,
// saved after `prices set` made it 4 / 10 / 0.1 elsewhere, sent the old 3 back over the new price.
test('Rules: Edit saved with the price left as opened does not overwrite a price changed while it was open', async () => {
  const at = (input) => { const d = full(); d.panels.rules.data.prices = Object.assign(clone(PRICES), { overrides: { 'claude-sonnet-5-5': { input, output: 10, cacheRead: 0.1 } } }); return d; };
  const w = page();
  deliver(w, at(3));
  act(openOf(w, 'claude-sonnet-5-5'), 'price-edit').click();
  next(w, at(4));
  const ed = rowOf(w, 'claude-sonnet-5-5');
  assert.equal(act(ed, 'price-input').value, '3', 'the field keeps the price the Edit opened at');
  type(act(ed, 'price-name'), 'Sonnet (proxy)');
  act(ed, 'price-save').click();
  await settle(); await settle();
  assert.deepEqual(posted(w), [['name', 'claude-sonnet-5-5', 'Sonnet (proxy)']], 'only the name is sent, not the opened price 3 over the new 4');
});

// Bug: no way to price a model the table does not know. Add model takes its ID, name, provider and prices ("Same price
// as" copies a known model's), refuses an ID that is priced already, and the model shows in the fold, marked added.
test('Rules: Add model sends the ID, name, provider and prices, and the model shows as added', async () => {
  const w = open();
  act(prices(w), 'price-add').click();
  const f = () => prices(w).querySelector('.rules-price-addform');
  type(act(f(), 'price-add-model'), 'claude-opus-5-5');
  type(act(f(), 'price-add-name'), 'Mine');
  pick(act(f(), 'price-add-same'), 'claude-sonnet-5-5');
  assert.deepEqual(['input', 'output', 'cacheRead', 'cacheWrite'].map((k) => act(f(), `price-add-${k}`).value), ['2', '10', '0.1', '']);
  act(f(), 'price-add-save').click();
  await settle();
  assert.deepEqual(posted(w), []);
  assert.match(said(w).textContent, /claude-opus-5-5 is priced already/);
  type(act(f(), 'price-add-model'), 'my-model');
  pick(act(f(), 'price-add-provider'), 'other');
  type(act(f(), 'price-add-cacheWrite'), '3');
  act(f(), 'price-add-save').click();
  await settle();
  assert.deepEqual(posted(w), [['add', 'my-model', 'other', 'Mine', '2', '10', '0.1', '3']]);
  assert.ok(!f(), 'saved: the form closes');
  const added = openOf(w, 'my-model');
  assert.ok(fold(w).contains(added));
  assert.deepEqual([marksOf(added), inOut(added), fromOf(added)], [['added'], '$2 / $10', 'Set here']);
  act(added, 'price-remove').click();
  await settle();
  assert.deepEqual(posted(w), [['remove', 'my-model']]);
});

// Bug: a session through a proxy whose model ID differs is priced at nothing, with no way to say which model it is.
// Each such ID is a line under Also ran with No price, its count and route; This is… (the likely model picked first)
// adds it as an alias, and Add as new model opens Add model with its ID.
test('Rules: an ID seen but not priced is listed, and This is… adds it as an alias of the likely model', async () => {
  const w = open();
  const line = openOf(w, 'proxy/claude-sonnet-4.6');
  assert.ok(alsoRan(w).contains(line) && line.classList.contains('rules-unpriced'));
  assert.deepEqual([fromOf(line), marksOf(line), line.querySelector('.rules-price-linemore .board-from').textContent], ['No price', ['3 sessions in 30 days'], 'through the API proxy']);
  assert.equal(prices(w).querySelectorAll('.rules-unpriced').length, 1, 'an ID an alias prices, or OpenCode reports, is not listed');
  assert.equal(act(line, 'price-this-model').value, 'claude-sonnet-4-6');
  act(line, 'price-new').click();
  assert.equal(act(prices(w).querySelector('.rules-price-addform'), 'price-add-model').value, 'proxy/claude-sonnet-4.6');
  act(rowOf(w, 'proxy/claude-sonnet-4.6'), 'price-this').click();
  await settle();
  assert.deepEqual(posted(w), [['alias', 'claude-sonnet-4-6', 'add', 'proxy/claude-sonnet-4.6']]);
  assert.ok(!prices(w).querySelector('.rules-unpriced'), 'priced now: the ID is no longer listed');
  assert.match(openOf(w, 'claude-sonnet-4-6').querySelector('.rules-price-linemore .board-from').textContent, /also: proxy\/claude-sonnet-4\.6$/);
});

// Bug (#1074): a model only the research lane's sessions ran (lane: an embedding model, an older chat model) was
// listed as seen but not priced, though the belt never runs it. It is not listed; one the belt offers too stays a No
// price line of the fold, as no card ran it.
test('Rules: a model only the research lane ran is not listed as having no price', () => {
  const w = page();
  const d = full();
  d.panels.rules.data.prices = JSON.parse(JSON.stringify(PRICES));
  d.panels.rules.data.prices.seen.push({ model: 'text-embed-9', sessions: 4, routes: [], as: null, lane: true },
    { model: 'gpt-6.3-sol', sessions: 1, routes: [], as: null, lane: true });
  d.panels.rules.data.modelSettings.reviewer.allowed.codex.push('gpt-6.3-sol');
  deliver(w, d);
  assert.deepEqual(Array.from(prices(w).querySelectorAll('.rules-unpriced'), (x) => x.dataset.model), ['proxy/claude-sonnet-4.6']);
  const offered = Array.from(prices(w).querySelectorAll('.rules-noprice'), (x) => x.dataset.model);
  assert.ok(offered.includes('gpt-6.3-sol') && !offered.includes('text-embed-9'), offered.join(', '));
});

// Bug: a model the Board offers a role (the models.allowed in force), or one a role runs, with no price row showed
// nowhere: its cost was missing with nothing to say so. Each is named as having no price: a seat's in its tile, one
// offered in the fold; a priced one, an alias of one, an OpenCode one and one already seen in steps are not.
// Nor is a Codex family name (sol): it is no model ID, and Codex runs a priced model for it.
// Bug: a model only the host's Codex cache lists (gpt-6.1-terra here) was named too, though the pack sets its own
// list, so the loop, which files an issue for each named model, filed one for models the project never used.
test('Rules: a model offered or in force with no price is named as having no price', async () => {
  const w = page();
  const d = full();
  d.panels.rules.data.prices = JSON.parse(JSON.stringify(PRICES));
  d.panels.rules.data.modelSettings.reviewer.model = 'gpt-6.3-sol';
  d.panels.rules.data.modelSettings.reviewer.allowed.codex.push('sol', 'proxy/sonnet', 'proxy/claude-sonnet-4.6');
  d.panels.rules.data.modelSettings.reviewer.clis.codex.models.push('gpt-6.3-sol');
  deliver(w, d);
  assert.deepEqual(Array.from(prices(w).querySelectorAll('.rules-noprice'), (x) => [x.dataset.model, fromOf(x), fold(w).contains(x)]), [['claude-fable-5-2', 'No price', true]]);
  assert.deepEqual([tileOf(w, 'reviewer').dataset.model, fromOf(tileOf(w, 'reviewer'))], ['gpt-6.3-sol', 'No price']);
  act(tileOf(w, 'reviewer'), 'price-new').click();
  assert.equal(act(prices(w).querySelector('.rules-price-addform'), 'price-add-model').value, 'gpt-6.3-sol');
});

// Bug (#1461 A-R5): with the reviewer on the Codex family name sol, the engine resolves it to a model with no price
// (gpt-6.10-sol, noprice()), and Needs you counts it and links here, but the no-price list dropped sol as a
// one-word name and listed nothing else, as no models.allowed list names gpt-6.10-sol and no step ran it yet.
test('Rules: a model Needs you counts as having no price, which no list offers, is listed as a No price line', () => {
  const w = page();
  const d = full();
  d.panels.rules.data.prices = { ...JSON.parse(JSON.stringify(PRICES)), seen: [], missing: ['gpt-6.10-sol'] };
  d.panels.rules.data.modelSettings.reviewer.model = 'sol';
  d.panels.rules.data.modelSettings.reviewer.allowed.codex = ['sol'];
  deliver(w, d);
  const offered = Array.from(prices(w).querySelectorAll('.rules-noprice'), (x) => x.dataset.model);
  assert.ok(offered.includes('gpt-6.10-sol') && !offered.includes('sol'), offered.join(', '));
});

// Bug: seven of the Codex models Codex reports (gpt-6-sol, gpt-6-luna, gpt-6.1-terra, the gpt-5.6 ones and the
// gpt-daybreak-blue-latest alias) were offered with no price, and a step on one had no cost. With the real built-in
// table and aliases (dashboard_limit.py card_costs, mapped as snapshot.sh maps them) and no pack prices, none is named.
test('Rules: every model Codex reports is priced by the built-in table or a built-in alias', () => {
  const lim = fileURLToPath(new URL('../dashboard_limit.py', import.meta.url));
  const part = JSON.parse(execFileSync('python3', ['-c', `import sys, json; sys.path.insert(0, ${JSON.stringify(dirname(lim))}); import dashboard_limit as d
print(json.dumps(d.card_costs({"cards": []})))`], { encoding: 'utf8' }));
  const codex = ['gpt-6.2-sol', 'gpt-6.2-astra', 'gpt-6.1-terra', 'gpt-6.1-sol', 'gpt-6-astra', 'gpt-6-sol', 'gpt-6-luna', 'gpt-5.6-sol', 'gpt-5.6-terra',
    'gpt-5.6-luna', 'gpt-daybreak-blue-latest'];
  const w = page();
  const d = full();
  d.panels.rules.data.prices = { builtIn: Object.entries(part.table).map(([model, r]) => ({ model, input: r[0], output: r[1], cacheRead: r[2], cacheWrite: r[3] ?? r[0] * 1.25 })),
    aliases: part.aliases, overrides: {}, names: part.names, seen: [] };
  const rv = d.panels.rules.data.modelSettings.reviewer;
  rv.clis = { ...rv.clis, codex: { ...rv.clis.codex, models: codex.slice() } };
  rv.allowed.codex = codex.slice();
  deliver(w, d);
  assert.equal(prices(w).querySelector('.rules-noprice'), null,
    Array.from(prices(w).querySelectorAll('.rules-noprice'), (x) => x.dataset.model).join(', '));
  // Bug: an ID with an alias was never No price, so the check above passed even when a built-in alias meant a model
  // with no rate. The real alias pointed at an ID absent from the table is a No price line, as known() gives it none.
  assert.ok(part.aliases['gpt-daybreak-blue-latest'], JSON.stringify(part.aliases));
  d.panels.rules.data.prices.aliases = { ...part.aliases, 'gpt-daybreak-blue-latest': 'gpt-absent-from-table' };
  next(w, d);
  assert.deepEqual(Array.from(prices(w).querySelectorAll('.rules-noprice'), (x) => x.dataset.model), ['gpt-daybreak-blue-latest']);
});

// Bug: a model ID that is an alias, or a model the pack renames, shown as the raw ID elsewhere on the Board. A running
// card on an alias shows the display name of the model it means; Metrics' cost by model shows the name the pack gives.
test('Board: a card running on an alias ID, and the cost by model, show the model\'s display name', () => {
  const w = v2({ query: '?tab=overview&view=active' });
  const d = full();
  d.panels.rules.data.prices = { builtIn: PRICES.builtIn, overrides: { 'gpt-6.1-sol': { aliases: ['gpt-x'] }, 'claude-sonnet-5-5': { name: 'Sonnet (proxy)' } },
    names: PRICES.names, seen: [] };
  deliver(w, d);
  const meta = Array.from(shown(w, 'belt').querySelectorAll('.live-cost'), (x) => x.parentNode.textContent);
  assert.ok(meta.some((t) => t.includes('GPT-6.1 Sol')), meta.join(' | '));
  assert.ok(!meta.some((t) => t.includes('gpt-x')), meta.join(' | '));
  const models = shown(w, 'metrics').querySelector('[data-chart="models"]').textContent;
  assert.ok(models.includes('Sonnet (proxy)') && !models.includes('claude-sonnet-5-5'), models);
});

// Bug: a finished step on an alias is recorded as the model it means (pricedAs), and Metrics showed that model's raw ID
// when the pack gives aliases but no name: proxy/sonnet's cost read claude-sonnet-5-5, not Sonnet 5.5.
test('Board: the cost by model shows the display name of a model the pack gives aliases but no name', () => {
  const w = v2({ query: '?tab=overview&view=metrics' });
  const d = full();
  d.panels.rules.data.prices = { builtIn: PRICES.builtIn, overrides: { 'claude-sonnet-5-5': { aliases: ['proxy/sonnet'] } }, names: PRICES.names, seen: [] };
  deliver(w, d);
  const models = panel(w, 'metrics').querySelector('[data-chart="models"]').textContent;
  assert.ok(models.includes('Sonnet 5.5') && !models.includes('claude-sonnet-5-5'), models);
});

// Bug: an OpenCode model could only keep OpenCode's cost. Each OpenCode model says where its price is from; Set my
// price sends a price of its own; one not in use and not priced is folded.
test('Rules: an OpenCode model keeps OpenCode\'s cost until Set my price sends one', async () => {
  const w = open();
  const m2 = openOf(w, 'opencode:prov/m-2');
  assert.deepEqual([alsoRan(w).contains(m2), fold(w).contains(rowOf(w, 'opencode:openrouter/vendor/m-1'))], [true, true]);
  assert.equal(fromOf(m2), 'As OpenCode reports');
  act(m2, 'price-oc-set').click();
  const ed = rowOf(w, 'opencode:prov/m-2');
  assert.ok(!act(ed, 'price-name'), 'its own price only: no name or other IDs');
  ['input', 'output', 'cacheRead'].forEach((k) => type(act(ed, `price-${k}`), '0'));
  act(ed, 'price-save').click();
  await settle();
  assert.deepEqual(posted(w), [['set', 'opencode:prov/m-2', '0', '0', '0']]);
  assert.equal(fromOf(rowOf(w, 'opencode:prov/m-2')), 'Set here');
  assert.ok(act(rowOf(w, 'opencode:prov/m-2'), 'price-oc-back'));
});

// Bug: a model added with provider OpenCode was drawn as a bare OpenCode ID, its display name lost and no Edit or
// Remove. It is a model's line: its name, the added mark, Change this price and Remove.
test('Rules: an added OpenCode model shows its name, and has Edit and Remove', async () => {
  const w = open({ overrides: { 'opencode:p/m': { provider: 'opencode', name: 'My model', input: 1, output: 2, cacheRead: 0.1 } } });
  const r = openOf(w, 'opencode:p/m');
  assert.ok(fold(w).contains(r));
  assert.deepEqual([r.querySelector('.rules-price-linename').textContent, marksOf(r)], ['My model', ['added']]);
  assert.ok(act(r, 'price-edit'));
  act(r, 'price-remove').click();
  await settle();
  assert.deepEqual(posted(w), [['remove', 'opencode:p/m']]);
});

// Bug: the research lane's model had no in-use mark: only the builder, reviewer, judge and Tests were read.
// Bug: it was listed under Also ran in the last 30 days before any step ran it: it is in the fold, with its mark.
test('Rules: the research lane model has its mark, in the fold while no card\'s step ran it', () => {
  const w = open({ research: 'claude-sonnet-4-6' });
  const r = openOf(w, 'claude-sonnet-4-6');
  assert.ok(fold(w).contains(r) && !alsoRan(w).contains(r), 'in the fold, not under Also ran');
  assert.deepEqual(marksOf(r), ['research lane']);
});

// Bug (R112): the pack's alias gpt-daybreak-blue-latest for gpt-6.1-sol, which dashboard_limit.py use_prices prices
// as gpt-6.1-sol, still read as the built-in alias's gpt-5.6-sol here, so the reviewer's mark went on that row. The
// reviewer's tile shows gpt-6.1-sol; gpt-5.6-sol is not in use, in the fold.
test('Rules: a pack alias with the ID of a built-in alias marks the pack\'s model in use', () => {
  const w = page();
  const d = full();
  d.panels.rules.data.prices = { ...JSON.parse(JSON.stringify(PRICES)), aliases: { 'gpt-daybreak-blue-latest': 'gpt-5.6-sol' } };
  d.panels.rules.data.prices.builtIn.push(row('gpt-5.6-sol', 4, 20, 0.4));
  d.panels.rules.data.prices.overrides['gpt-6.1-sol'] = { aliases: ['gpt-daybreak-blue-latest'] };
  d.panels.rules.data.modelSettings.reviewer.model = 'gpt-daybreak-blue-latest';
  deliver(w, d);
  assert.deepEqual([tileOf(w, 'reviewer').dataset.model, fold(w).contains(rowOf(w, 'gpt-5.6-sol'))], ['gpt-6.1-sol', true]);
});

// Bug: a pack alias to a fast mode (gpt-daybreak-blue-latest to gpt-6.1-sol:fast, which prices.sh accepts) put the
// reviewer's mark on gpt-6.1-sol:fast, which has no row of its own (the fast mode is its model's second line), so no
// row showed the mark. The mark is on the model's row.
// Bug: the reviewer's tile then showed gpt-6.1-sol at its standard price ($2 in, $10 out) and Change this price
// opened that price, though the seat runs the fast mode: the tile is the fast mode's, at its price (the built-in
// fast line when there is one, else twice the model's), and Change this price opens and saves that price.
test('Rules: a seat on an alias to a fast mode shows the fast mode\'s price in its tile, and its mark on the model\'s row', async () => {
  const w = page();
  const d = full();
  d.panels.rules.data.prices = JSON.parse(JSON.stringify(PRICES));
  d.panels.rules.data.prices.overrides['gpt-6.1-sol:fast'] = { aliases: ['gpt-daybreak-blue-latest'] };
  d.panels.rules.data.modelSettings.reviewer.model = 'gpt-daybreak-blue-latest';
  deliver(w, d);
  const t = tileOf(w, 'reviewer');
  assert.deepEqual([t.dataset.model, inOut(t), fromOf(t), t.querySelector('.rules-price-seatname').textContent], ['gpt-6.1-sol:fast', '$4 / $20', 'Built-in', 'GPT-6.1 Sol (fast mode)']);
  assert.deepEqual(marksOf(openOf(w, 'gpt-6.1-sol')), ['reviewer'], 'the model of the fast mode has the mark');
  assert.equal(act(t, 'price-remove'), null, 'a fast mode with no price of its own has nothing to remove');
  act(t, 'price-edit').click();
  assert.deepEqual(['input', 'output', 'cacheRead'].map((k) => act(tileOf(w, 'reviewer'), `price-${k}`).value), ['4', '20', '0.2']);
  type(act(tileOf(w, 'reviewer'), 'price-input'), '5');
  act(tileOf(w, 'reviewer'), 'price-save').click();
  await settle(); await settle();
  assert.deepEqual(posted(w), [['set', 'gpt-6.1-sol:fast', '5', '20', '0.2']]);
});

// Bug: a fast mode the pack prices for a model with no price of its own (gpt-daybreak-blue-latest:fast) had no row, as
// only a model's row shows its fast mode, so the Tests step on its alias was marked on no row.
// Bug: the sessions the steps ran on that alias (priced as gpt-daybreak-blue-latest:fast) lost the :fast and were
// counted on gpt-daybreak-blue-latest, which has no row, so the fast mode's row showed no session count.
test('Rules: a fast mode whose model has no price is a row of its own, with its role\'s mark and sessions', () => {
  const w = page();
  const d = full();
  d.panels.rules.data.prices = JSON.parse(JSON.stringify(PRICES));
  d.panels.rules.data.prices.overrides['gpt-daybreak-blue-latest:fast'] = { input: 4, output: 20, cacheRead: 0.2, aliases: ['gpt-daybreak-blue-latest'] };
  d.panels.rules.data.prices.seen.push({ model: 'gpt-daybreak-blue-latest', sessions: 2, routes: [], as: 'gpt-daybreak-blue-latest:fast' });
  d.panels.rules.data.control.tests = { cli: 'codex', model: 'gpt-daybreak-blue-latest', effort: 'low' };
  deliver(w, d);
  const r = openOf(w, 'gpt-daybreak-blue-latest:fast');
  assert.ok(alsoRan(w).contains(r), 'the fast mode has a line, in use');
  assert.deepEqual(marksOf(r).filter((x) => x !== 'added'), ['Tests', '2 sessions in 30 days']);
});

// A fast mode's own rate, as `prices set` and `prices alias` made it: no provider and no display name. Removed from
// its row, with the line that says so (and its Undo) shown.
const FAST = 'gpt-daybreak-blue-latest:fast';
async function removedFast() {
  const w = open({ overrides: { ...PRICES.overrides, [FAST]: { input: 4, output: 20, cacheRead: 0.2, aliases: ['gpt-daybreak-blue-latest'] } } });
  act(openOf(w, FAST), 'price-remove').click();
  await settle();
  assert.deepEqual(posted(w), [['remove', FAST]]);
  return w;
}
// Bug: Undo of Remove of such a rate sent `prices add`, which wrote a name and a provider the entry never had, so a
// later `prices clear` left it a model; a fix that sent a name with no name before (the ID) would invent one. Undo puts
// back the entry's own fields, set and aliases, after the add and remove that check the ID is free (next case).
test('Rules: Undo of Remove of a fast mode\'s own rate puts back its rate and aliases, with no provider or name', async () => {
  const w = await removedFast();
  act(said(w), 'undo').click();
  await settle();
  assert.deepEqual(posted(w), [['add', FAST, 'other', FAST, '0', '0', '0'], ['remove', FAST], ['set', FAST, '4', '20', '0.2'],
    ['alias', FAST, 'add', 'gpt-daybreak-blue-latest']], 'Undo of remove of an entry with no provider and no name');
});
// Bug: Undo sent `prices set` straight away, so a price set for the ID after Remove, or the ID taken as another
// model's alias, was written over. The host refuses the first add then (conveyor/tests/prices.test.sh t_pricesmodels),
// and Undo sends nothing more.
test('Rules: Undo of Remove of a fast mode\'s own rate stops when the host refuses the ID as taken', async () => {
  const w = await removedFast();
  w.reply = { ok: false, status: 409, text: () => Promise.resolve(`conveyor: prices add: the pack has ${FAST} already; nothing changed`) };
  act(said(w), 'undo').click();
  await settle();
  assert.deepEqual(posted(w), [['add', FAST, 'other', FAST, '0', '0', '0']], 'Undo refused at its check: no set over the newer price');
  assert.match(said(w).textContent, /^Not done: .*already/);
});
