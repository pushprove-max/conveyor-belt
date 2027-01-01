// SPDX-License-Identifier: Apache-2.0
// The rules of the Rules tab's Model prices, data alone (priceFacts(), addRefusal() and addSave(), parts/rules-prices.js):
// which IDs are in use, seen with no price or offered with no price, how many sessions each row counts, and when Add
// model refuses an ID; and the presets list shown after a save or a delete (presetsAfter(), presetsShown()). panels/rules.js is run in a bare context, with no page: it gives the part its own shared
// helpers (MODEL, ROLES, num, list, its state S), as on the Board, but say and run, which here record what they get.
// The Setup box's copy of Pick settings and of a standing kind (parts/rules-setup.js) is run with the same helpers.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

let api = null, part = null, S = null, setupPart = null, setup = null, seatMenusPart = null;
const said = [], sent = [];
// What rules.js calls at its load that is not under test (the other parts, the page): any call or field gives the same.
const any = new Proxy(function () {}, { get: (t, k) => (k === Symbol.toPrimitive ? () => '' : any), apply: () => any, construct: () => any });
const DASH_APP = new Proxy({}, {
  get: (t, k) => (k === 'part' ? (name, fn) => {
    if (name === 'rules-prices') part = fn;
    if (name === 'rules-setup') setupPart = fn;
    if (name === 'seat-menus') seatMenusPart = fn;
  }
    : k === 'use' ? (name, shared) => {
      // The real seat-menus part (parts/board-seats.js, no state) supplies HEALS when rules.js loads.
      if (name === 'seat-menus') return seatMenusPart();
      // The Setup box's copy (parts/rules-setup.js), with the models each seat allows as its pickModels: every model.
      if (name === 'rules-setup') setup = setupPart({ ...shared, pickModels: (k, ms) => Object.keys(ms).map((id) => ({ id, efforts: [] })) });
      if (name !== 'rules-prices') return {};
      S = shared.S;
      api = part({ ...shared, say: (w) => said.push(w), run: (...a) => sent.push(a) });
      return api;
    } : any),
});
const load = (f) => vm.runInNewContext(readFileSync(new URL(f, import.meta.url), 'utf8'), { window: { DASH_APP } });
load('../../dashboard/parts/board-seats.js');
load('../../dashboard/parts/rules-prices.js');
load('../../dashboard/parts/rules-setup.js');
load('../../dashboard/panels/rules.js');

const rate = (input) => ({ input, output: input * 5, cacheRead: input / 10 });
const PRICES = {
  builtIn: [{ model: 'claude-opus-5-5', ...rate(4) }], aliases: {}, names: { 'claude-opus-5-5': 'Opus 5.5' },
  seen: [{ model: 'gpt-daybreak-blue-latest', sessions: 3 }, { model: 'claude-opus-5-5-20260101', sessions: 2, as: 'claude-opus-5-5' }],
};
// A pack model with its rates cleared (only its provider left) that keeps an alias: the alias has no price.
const CLEARED = { 'gpt-local': { provider: 'other', name: 'Local', aliases: ['gpt-daybreak-blue-latest'] } };
const MS = { builder: { model: 'claude-opus-5-5', models: { codex: ['gpt-new-x', 'sol'] } } };
const draft = (model) => ({ model, name: 'Blue', provider: 'openai', input: '1', output: '2', cacheRead: '0.1', cacheWrite: '' });

// The table must price both kinds of tokens and never show an unknown rate as free.
test('Example card cost uses the output price and leaves missing prices unknown', () => {
  assert.equal(api.exampleCost(rate(4)), 0.6);
  assert.equal(api.exampleCost({ input: 4 }), null);
  assert.equal(api.exampleCost(null), null);
});

// Bug it catches: Save model in Add model sent a save for an unpriced ID that a pack model (gpt-local) has as an
// alias; the host (`conveyor.sh prices add`) refuses it as an alias of gpt-local, so the save failed with nothing
// changed. The refusal names Edit, which each pack model's line has (a priced alias has no line of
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
  assert.deepEqual(said, ['gpt-daybreak-blue-latest is another ID of Local: first take it off Other IDs in Edit on Local.',
    'gpt-priced-alt is another ID of Priced: first take it off Other IDs in Edit on Priced.',
    'claude-opus-5-5 is priced already: use Edit on it.']);
  assert.equal(sent.length, 0, 'no refused save is sent');
  api.addSave(P, draft('gpt-brand-new'));
  // Copied as plain data: the steps are arrays of the other context, so deepEqual would compare prototypes.
  assert.deepEqual(JSON.parse(JSON.stringify(sent.map((a) => a[0].map((s) => s[1])))), [[['add', 'gpt-brand-new', 'openai', 'Blue', '1', '2', '0.1']]], 'an ID no model and no alias has is sent');
  S.d = null;
});

// Bug it catches: Add model told the user to take an alias of a fast mode (gpt-local:fast, with gpt-local priced) off
// Other IDs, but that fast mode's only editor (Edit :fast) has rates alone and no Other IDs; it names the command.
test('addSave: an alias of a fast mode with no row of its own is refused with the command that removes it', () => {
  S.d = { modelSettings: MS, control: {} };
  const over = { 'gpt-local': { provider: 'other', name: 'Local', ...rate(1) }, 'gpt-local:fast': { ...rate(2), aliases: ['gpt-local-alt'] } };
  const P = api.priceFacts(PRICES, over, MS, {});
  said.length = 0; sent.length = 0;
  api.addSave(P, draft('gpt-local-alt'));
  assert.deepEqual(said, ['gpt-local-alt is another ID of gpt-local:fast: first take it off with conveyor.sh prices alias gpt-local:fast remove gpt-local-alt.']);
  assert.equal(sent.length, 0, 'no refused save is sent');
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

// Bug it catches: Model prices showed the pack of the project in the header as the one list, so a price set in another
// project was not there, and nothing said which project's pack sets a price. The list is the machine's; a project's own
// pack wins for that project alone, and each pack that sets a model is named with it.
test('priceFacts: the machine\'s list shows in each project, a pack wins in its own, and each pack is named', () => {
  const packs = { 'o/b': { 'gpt-m': rate(7), 'gpt-own': { provider: 'other', ...rate(2), aliases: ['own-alt'] } } };
  const machine = { 'gpt-m': { provider: 'other', ...rate(3) } };
  const facts = (repo) => api.priceFacts({ ...PRICES, repo }, machine, MS, {}, packs);
  const at = (P, id) => { const x = api.seatPrice(P, id); return [x.r && x.r.input, x.from]; };
  assert.deepEqual([at(facts('o/a'), 'gpt-m'), at(facts('o/b'), 'gpt-m')], [[3, 'mine'], [7, 'pack']]);
  assert.deepEqual(at(facts('o/b'), 'gpt-m:fast'), [14, 'pack'], 'a fast mode costs twice the pack\'s price, as the engine prices it');
  assert.deepEqual([at(facts('o/b'), 'own-alt'), at(facts('o/a'), 'own-alt')], [[2, 'pack'], [null, 'none']]);
  assert.deepEqual(Array.from(api.packsOf(facts('o/a'), 'gpt-m'), (x) => [x[0], x[1]]), [['o/b', 'gpt-m']]);
});

// Bug it catches: an ID the machine's list and the project's pack both name as an alias showed the machine's model and
// price on the seat's tile and in the Planner, where a step of it costs the pack's.
test('priceFacts: the pack\'s alias wins over the machine\'s in its own project', () => {
  const machine = { 'm-neon': { provider: 'other', ...rate(3), aliases: ['my-alias'] } };
  const packs = { 'o/b': { 'm-carbon': { provider: 'other', ...rate(7), aliases: ['my-alias'] } } };
  const facts = (repo) => api.priceFacts({ ...PRICES, seen: [{ model: 'my-alias', sessions: 2 }], repo }, machine, { builder: { model: 'my-alias' } }, {}, packs);
  const shown = (P) => [P.seats.builder, api.seatPrice(P, P.priceAs('my-alias')).r.input, [...P.ranAt][0]];
  assert.deepEqual(shown(facts('o/b')), ['m-carbon', 7, 'm-carbon']);
  assert.deepEqual(shown(facts('o/a')), ['m-neon', 3, 'm-neon']);
});

// Bug it catches: a pack that lists a built-in model's ID as an alias of another model showed that model's $7 on the
// seat's tile and in Start plan, where the engine drops the alias and charges the built-in $3.
test('priceFacts: a pack\'s alias does not re-price a built-in model', () => {
  const p = { ...PRICES, builtIn: [{ model: 'gemini-4-neon', ...rate(3) }, { model: 'gemini-4-carbon', ...rate(2) }], seen: [{ model: 'gemini-4-neon', sessions: 2 }], repo: 'o/b' };
  const P = api.priceFacts(p, {}, { builder: { model: 'gemini-4-neon' } }, {}, { 'o/b': { 'gemini-4-carbon': { ...rate(7), aliases: ['gemini-4-neon'] } } });
  const at = (id) => { const x = api.seatPrice(P, P.priceAs(id)); return [x.r.input, x.from]; };
  assert.deepEqual([at('gemini-4-neon'), at('gemini-4-neon-high'), at('gemini-4-carbon')], [[3, 'built'], [3, 'built'], [7, 'pack']]);
  assert.deepEqual([P.seats.builder, [...P.ranAt][0]], ['gemini-4-neon', 'gemini-4-neon']);
  assert.equal(P.packRow('gemini-4-neon'), null);
});

// Bug it catches: with the machine's own $9 for that built-in model, Start plan and the seat's tile showed $9 (its fast
// mode $18), where the engine drops the machine's row with the alias and charges the built-in $3. Other projects keep $9.
test('priceFacts: a pack\'s alias of a built-in model takes the machine\'s price of it away in that project alone', () => {
  const builtIn = [{ model: 'gemini-4-neon', ...rate(3) }, { model: 'gemini-4-carbon', ...rate(2) }];
  const packs = { 'o/b': { 'gemini-4-carbon': { ...rate(7), aliases: ['gemini-4-neon'] } } };
  const at = (repo, id) => { const P = api.priceFacts({ ...PRICES, builtIn, repo }, { 'gemini-4-neon': rate(9) }, {}, {}, packs), x = api.seatPrice(P, P.priceAs(id)); return [x.r.input, x.from]; };
  assert.deepEqual([at('o/b', 'gemini-4-neon'), at('o/b', 'gemini-4-neon:fast')], [[3, 'built'], [6, 'built']]);
  assert.deepEqual([at('o/a', 'gemini-4-neon'), at('o/a', 'gemini-4-neon:fast')], [[9, 'mine'], [18, 'mine']]);
});

// Bug it catches: the built-in model of an ignored alias had the pack's "Set in" chip, and a "Use the machine's price"
// that took the other model's entry out of the pack.
test('packsOf: a pack\'s alias of a built-in model, or of one it names itself, sets nothing of that model', () => {
  const packs = { 'o/b': { 'gemini-4-carbon': { ...rate(7), aliases: ['gemini-4-neon', 'm-own', 'm-alt'] }, 'm-own': rate(1) } };
  const P = api.priceFacts({ ...PRICES, builtIn: [{ model: 'gemini-4-neon', ...rate(3) }, { model: 'gemini-4-carbon', ...rate(2) }], repo: 'o/b' }, {}, {}, {}, packs);
  const of = (id) => Array.from(api.packsOf(P, id), (x) => x[1]);
  assert.deepEqual(['gemini-4-neon', 'm-own', 'm-alt', 'gemini-4-carbon'].map(of), [[], ['m-own'], ['gemini-4-carbon'], ['gemini-4-carbon']]);
});

// Bug it catches: Use the machine's price went to the project in the header, not to the one whose pack sets the price,
// or a saved price showed only in the project it was saved from until the next snapshot.
test('useMachine and savePrices: the change goes to the pack\'s project, and what it left shows in every project', () => {
  const e = { ...rate(7) }, view = (repo) => ({ repo, prices: { overrides: {}, machine: {}, packs: { 'o/b': { 'gpt-m': e } } } });
  S.d = view('o/a'); sent.length = 0;
  api.useMachine('o/b', 'gpt-m', e);
  const plain = (x) => JSON.parse(JSON.stringify(x));
  const [steps, , , undo, to] = plain(sent[0]);
  assert.deepEqual([steps, undo, to], [[['prices', ['machine', 'gpt-m', 'from', JSON.stringify(e)]]], [['prices', ['pack', 'gpt-m', JSON.stringify(e)]]], 'o/b']);
  api.savePrices('o/b', S.d, 100, steps[0][1], 200);
  assert.deepEqual(plain(api.packsShown(view('o/c'), 150)), { 'o/b': {} });
  api.savePrices('o/a', S.d, 100, ['set', 'gpt-m', '1', '2', '3'], 210);
  assert.deepEqual(plain(api.pricesShown(view('o/c'), 150)), { 'gpt-m': { input: 1, output: 2, cacheRead: 3 } });
  api.savePrices('o/b', S.d, 150, undo[0][1], 220);
  assert.deepEqual([plain(api.packsShown(view('o/a'), 150)), plain(api.pricesShown(view('o/a'), 150))], [{ 'o/b': { 'gpt-m': e } }, { 'gpt-m': { input: 1, output: 2, cacheRead: 3 } }]);
  assert.deepEqual(plain(api.pricesShown(view('o/a'), 300)), {}, 'a snapshot read after the answer wins');
  S.priceSaved.clear(); S.d = null;
});

// Bug it catches: the Setup box draws Pick settings (and a Foreman acts without asking kind) from a snapshot with the
// lists copied from another project, but a list saved here on the Rules tab, before a snapshot read after the save,
// still showed in place of the copy: the row showed the saved lists while Next sent the copied ones.
test('pickShown, standingShown: a copied snapshot shows its copied value while a save made here still shows', () => {
  const saved = { builder: { 'claude-opus-5-5': {} } }, copied = { builder: { 'gpt-6.1-sol': {} } };
  S.d = { repo: 'o/r', packPick: { lists: {} }, standing: [], modelSettings: { 'gpt-6.1-sol': {} } };
  S.read = 100;
  S.pickSaved.set('o/r', { repo: 'o/r', for: S.d.packPick, at: 200, over: saved });
  S.standingSaved.set('o/r', { repo: 'o/r', for: S.d.standing, at: 200, over: ['a'] });
  assert.deepEqual(api.pickShown(), saved, 'the Rules tab shows the save until a snapshot read after it');
  // Two copies in turn, as the Setup box makes them (onbDraw): the second keeps the first's copied field.
  const kind = setup.onbCopySnap('standing-b', { standing: ['b'] }, {}, S.d);
  const pick = setup.onbCopyPick([null, [], {}], { packPick: { lists: copied } }, kind[3]);
  assert.equal(JSON.stringify(pick[1]), '[["pick-models",["builder","gpt-6.1-sol"]]]', 'Next sends the copied list');
  assert.equal(JSON.stringify(api.pickShown(pick[3])), JSON.stringify(copied), 'the copied snapshot shows the saved lists');
  assert.deepEqual(Array.from(api.standingShown(pick[3])), ['a', 'b'], 'a later copy shows the save in place of an earlier copied field');
  S.pickSaved.clear(); S.standingSaved.clear(); S.d = null; S.read = null;
});

// Bug it catches: a preset saved or deleted here left the snapshot's list as it was, so the Presets count (the views
// bar's badge and the panel's) and the list kept the old presets until the next snapshot. The host's answer to a save
// (the preset saved) and a delete's id now make the list shown until a snapshot read after the answer.
test('presetsAfter, presetsShown: a preset saved or deleted shows in the list and its count at once', () => {
  const p = (id, version = 1) => ({ id, name: id, version, set: {} });
  const book = { presets: [{ ...p('lean'), builtin: true }, p('mine')], here: null };
  const ids = (b) => b.presets.map((x) => `${x.id}@${x.version}`).join(' ');
  assert.equal(ids(api.presetsAfter(book, ['save', 'Fast', '--set', '{}'], JSON.stringify(p('fast')))), 'lean@1 mine@1 fast@1', 'a new preset joins the list');
  assert.equal(ids(api.presetsAfter(book, ['save', 'mine', '--id', 'mine', '--version', '1'], JSON.stringify(p('mine', 2)))), 'lean@1 mine@2', 'a new version takes its place');
  assert.equal(ids(api.presetsAfter(book, ['delete', 'mine'], 'deleted')), 'lean@1', 'a delete takes it out');
  assert.deepEqual([api.presetsAfter(book, ['save', 'x'], 'not json'), api.presetsAfter(book, ['apply', 'mine'], ''), api.presetsAfter({}, ['delete', 'mine'], '')],
    [null, null, null], 'an answer that is no preset, a change of no list, or no list: nothing to show in its place');
  S.d = { repo: 'o/r', presets: book };
  S.read = 100;
  S.presetsSaved.set('o/r', { repo: 'o/r', for: book, at: 200, over: api.presetsAfter(book, ['delete', 'mine'], '') });
  assert.equal(ids(api.presetsShown()), 'lean@1', 'shown until a snapshot read after the answer');
  S.read = 300;
  assert.equal(ids(api.presetsShown()), 'lean@1 mine@1', 'a snapshot read after it shows its own list');
  S.presetsSaved.clear(); S.d = null; S.read = null;
});

// Bug it catches: onbSlug() kept its own GHES hostname regex without the 253-character host limit and with a looser
// owner/repo pattern than app-text.js's ownerRepo(), so https://ghe.example.com/o/my%20r gave a slug while repoOf()
// and fileUrl() returned null.
test('onbSlug: shares ownerRepo() from S.ctx.text so GHES slug parsing agrees with links', () => {
  const el = (tag, cls, text) => ({ tag, cls, text, kids: [], dataset: {}, append(...x) { this.kids.push(...x); } });
  const textApp = { h: el, bind: (f) => f(), findingText: {}, num: (v) => typeof v === 'number' && Number.isFinite(v), tagged: (s, lead, text) => text(s) };
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/app-text.js', import.meta.url), 'utf8'),
    { window: { DASH_APP: { core: (fn) => Object.assign(textApp, fn(textApp)) }, sessionStorage: { getItem: () => null, setItem() {} } } });
  const wasCtx = S.ctx, wasD = S.d;
  const overlong = `https://${`${'a'.repeat(63)}.`.repeat(4)}com/o/r`;
  try {
    S.ctx = { text: textApp.findingText };
    S.d = { repo: 'fallback', repoUrl: 'https://ghe.example.com/o/r' };
    assert.equal(setup.onbSlug(), 'o/r');
    S.d = { repo: 'fallback', repoUrl: 'https://ghe.example.com/o/my%20r' };
    assert.equal(setup.onbSlug(), 'fallback');
    assert.equal(textApp.findingText.ownerRepo(S.d.repoUrl), null);
    assert.equal(textApp.repoOf({ repoUrl: S.d.repoUrl }), null);
    assert.equal(textApp.findingText.fileUrl(S.d.repoUrl, 'lib/a.sh'), null);
    S.d = { repo: 'fallback', repoUrl: overlong };
    assert.equal(setup.onbSlug(), 'fallback');
  } finally { S.ctx = wasCtx; S.d = wasD; }
});
