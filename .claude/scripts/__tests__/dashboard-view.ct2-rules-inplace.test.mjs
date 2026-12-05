// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination (and Queue › All Open Issues) on its page in jsdom: the Rules panels keep their
// rows through a draw (#1937, parts/rules-place.js) and put each control in as its new copy, so a control acts on what
// is shown now, not on the draw it was first made in; the focus and the caret go to the new copy, the field the user is
// in stays the node it is when drawn the same, and the panel's own line stays put. The identity of each panel's rows is
// checked in dashboard-inplace.test.mjs. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs
// (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, full, act, panel, pricesP, ruled, rulesP, settle, clone, cases } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// v2's page at Rules › <view>: rules (the rules' groups), lanes, presets or prices.
const page = (view) => v2({ query: `?tab=rules&view=${view}` });
// v2's page at Queue › All Open Issues, the view of the rules-issues panel.
const issuesPage = () => v2({ query: '?tab=overview&view=issues' });
const price = (model, input, output) => ({ model, input, output, cacheRead: input / 10, cacheWrite: input * 1.25 });
const PRICES = { builtIn: [price('claude-opus-5-5', 4, 20), price('claude-sonnet-5-5', 2, 10), price('gpt-6.1-sol', 2, 10)], overrides: {},
  names: { 'claude-opus-5-5': 'Opus 5.5', 'claude-sonnet-5-5': 'Sonnet 5.5', 'gpt-6.1-sol': 'GPT-6.1 Sol' }, seen: [{ model: 'claude-sonnet-5-5', sessions: 2, routes: [], as: null }] };
const lineOf = (w) => pricesP(w).querySelector('.rules-prices > ul.rules-price-lines > li[data-model="claude-sonnet-5-5"]');
const press = (w) => act(lineOf(w), 'price-line');

// Bug it catches: a model line's button, drawn the same when Change this price opened under it (open), still read
// that no edit was open: a press closed the line in name only, as the open edit held it open.
test('Model prices: the line button closes the line and the edit opened since it was drawn', () => {
  const w = page('prices');
  const d = full();
  d.panels.rules.data.prices = clone(PRICES);
  deliver(w, d);
  press(w).click();
  assert.equal(press(w).getAttribute('aria-expanded'), 'true', 'the line is open');
  act(lineOf(w), 'price-edit').click();
  assert.ok(lineOf(w).querySelector('.rules-price-editform'), 'Change this price shows its form');
  press(w).click();
  assert.equal(press(w).getAttribute('aria-expanded'), 'false', 'a press closes the line');
  assert.equal(lineOf(w).querySelector('.rules-price-editform'), null, 'and its edit');
});

const type = (w, f, v) => { f.value = v; f.dispatchEvent(new w.Event('input')); };
const preset = (id, name) => ({ id, name, from: null, version: 1, what: `${name} for the night.`, builtin: false, set: { cap: 1 } });

// Bug it catches: Find, kept through a refresh that added a preset, searched the presets of the draw it was made in:
// the new preset was never found. Bug it catches too: Find, put in as its new copy, lost the focus and the caret of
// the user typing in it.
test('Presets: Find, through a refresh, keeps the focus and caret and finds a preset the refresh added', () => {
  const w = page('presets');
  const d = full();
  d.panels.rules.data.presets = { file: 'presets.json', unread: null, presets: [preset('a', 'Early'), preset('b', 'Late')], skipped: [], here: null };
  deliver(w, d);
  const pp = panel(w, 'rules-presets');
  act(pp, 'preset-find').focus();
  type(w, act(pp, 'preset-find'), 'quie');
  act(pp, 'preset-find').setSelectionRange(1, 3);
  const e = clone(d);
  e.panels.rules.data.presets.presets.push(preset('c', 'Quiet hours'));
  next(w, e);
  const find = act(pp, 'preset-find');
  assert.equal(w.document.activeElement, find, 'Find has the focus after the refresh');
  assert.deepEqual([find.value, find.selectionStart, find.selectionEnd], ['quie', 1, 3], 'with the text typed and the caret where it was');
  type(w, find, 'quiet');
  assert.deepEqual(Array.from(pp.querySelectorAll('.pre-card'), (r) => r.dataset.preset), ['c'], 'Find "quiet" shows the preset the refresh added');
  assert.equal(pp.querySelector('.pre-count').textContent, '1 of 3');
});

// Bug it catches: the open issues' search, drawn anew when a refresh brought a new label to filter by, swapped a copy
// of the list that was never on the page: typing in it filtered nothing.
test('All open issues: the search filters the list on the page after a refresh drew its tools anew', () => {
  const w = issuesPage();
  const d = full(), issue = (n, title, labels) => ({ repo: 'sample', issue: n, title, priority: 'P1', labels, created: '2026-11-01T00:00:00Z' });
  d.panels.rules.data.open.issues = [issue(76, 'Split the stack', ['P1']), issue(77, 'Fix the login', ['P1'])];
  deliver(w, d);
  const ip = panel(w, 'rules-issues');
  assert.equal(ip.dataset.collapsed, 'false', 'All Open Issues is open at its own view');
  const tools = ip.querySelector('.rules-held-tools');
  const e = clone(d);
  e.panels.rules.data.open.issues[1].labels = ['P1', 'area:auth'];
  next(w, e);
  assert.notEqual(ip.querySelector('.rules-held-tools'), tools, 'the new label drew the tools anew');
  const q = act(ip, 'iq');
  q.focus();
  type(w, q, 'login');
  assert.deepEqual(Array.from(ip.querySelectorAll('.rules-issues li[data-issue]'), (r) => r.dataset.issue), ['77'], 'the search "login" leaves #77 on the page');
  assert.equal(w.document.activeElement, act(ip, 'iq'), 'the search keeps the focus');
});

// Bug it catches: the Presets draw moved the panel's line (what an action did, with its Undo) out of the page and back
// into its new list at each refresh, so a screen reader read it again and a press on its Undo could be lost.
test('Presets: a refresh leaves the panel\'s line where it is', () => {
  const w = page('presets');
  const d = full();
  d.panels.rules.data.presets = { file: 'presets.json', unread: null, presets: [{ id: 'solo', name: 'Solo', from: null, version: 1, what: 'One card at a time.', builtin: true, set: { cap: 1 } }], skipped: [], here: null };
  deliver(w, d);
  const body = panel(w, 'rules-presets').querySelector('.panel-body'), note = body.querySelector('.rules-note');
  assert.ok(note.parentElement.matches('.pre-listbox'), 'the line is above the list');
  const moves = new w.MutationObserver(() => {});
  moves.observe(body, { childList: true, subtree: true });
  const e = clone(d);
  e.panels.rules.data.presets.presets[0].what = 'One card at a time, all day.';
  next(w, e);
  assert.match(body.querySelector('.pre-card .pre-sum').textContent, /all day/, 'the refresh is drawn');
  const touched = moves.takeRecords().flatMap((m) => [...m.removedNodes, ...m.addedNodes]);
  assert.ok(!touched.includes(note), 'the line is neither taken out nor put back');
  assert.equal(body.querySelector('.rules-note'), note, 'the line is the node it was');
});

// A price saved from another Board tab, as the host's record gives it: the line's own entry, its source Set here.
const saved = (d, model, input) => { d.panels.rules.data.prices.overrides[model] = { input, output: 5, cacheRead: input / 10, cacheWrite: input * 1.25 }; };

// Bug it catches: the fold of the other models counted as one control, so a new price of one model in it drew the
// fold and every line in it anew at each refresh.
test('Model prices: an open fold of the other models keeps its node and each line through a new price', () => {
  const w = page('prices');
  const d = full();
  d.panels.rules.data.prices = clone(PRICES);
  d.panels.rules.data.prices.builtIn.push(price('claude-haiku-5-5', 1, 5), price('gpt-6-astra', 1, 4));
  deliver(w, d);
  const fold = pricesP(w).querySelector('details.rules-price-rest');
  fold.open = true;
  fold.dispatchEvent(new w.Event('toggle'));
  const lines = () => Array.from(fold.querySelectorAll('ul.rules-price-lines > li'));
  const was = lines(), haiku = () => fold.querySelector('li[data-model="claude-haiku-5-5"]');
  assert.ok(was.length >= 2 && haiku(), `the fold shows the other models: ${was.map((l) => l.dataset.model)}`);
  const before = haiku().textContent;
  const e = clone(d);
  saved(e, 'claude-haiku-5-5', 1.5);
  next(w, e);
  assert.equal(pricesP(w).querySelector('details.rules-price-rest'), fold, 'the fold is the node it was');
  assert.ok(fold.open, 'the fold stays open');
  // Node by node: deepEqual of two arrays of jsdom nodes holds for any two nodes (their state is in private fields).
  assert.equal(lines().length, was.length, 'as many lines in the fold');
  lines().forEach((l, i) => assert.equal(l, was[i], `the line of ${l.dataset.model} in the fold is the node it was`));
  assert.notEqual(haiku().textContent, before, 'the new price is drawn');
  assert.match(haiku().textContent, /Set here/, `with its new source: ${haiku().textContent}`);
});

// Bug it catches: Find a model filled its list itself, off the panel's draw: a refresh with a new price kept the rows
// it had found (with no key) beside the rows of the draw, so a model showed twice, and Find typed again drew the
// prices of the draw it was made in.
test('Model prices: Find a model, through a refresh with a new price, shows each model once at its new price', () => {
  const w = page('prices');
  const d = full();
  d.panels.rules.data.prices = clone(PRICES);
  d.panels.rules.data.prices.builtIn.push(price('claude-haiku-5-5', 1, 5), price('gpt-6-astra', 1, 4));
  deliver(w, d);
  const fold = () => pricesP(w).querySelector('details.rules-price-rest'), find = () => act(fold(), 'price-search');
  const shown = () => Array.from(fold().querySelectorAll('ul.rules-price-lines > li'), (l) => l.dataset.model);
  fold().open = true;
  fold().dispatchEvent(new w.Event('toggle'));
  type(w, find(), 'a');
  const found = shown();
  assert.ok(found.includes('claude-haiku-5-5') && found.includes('gpt-6-astra'), `Find "a" shows both models: ${found}`);
  const e = clone(d);
  saved(e, 'gpt-6-astra', 3);
  next(w, e);
  assert.deepEqual(shown(), found, 'each model found shows once, as before the refresh');
  const astra = () => fold().querySelector('li[data-model="gpt-6-astra"] .rules-price-lineprice').textContent;
  assert.match(astra(), /^\$3/, `the new price of gpt-6-astra is drawn: ${astra()}`);
  type(w, find(), 'as');
  assert.deepEqual(shown(), ['gpt-6-astra'], 'Find "as" shows gpt-6-astra');
  assert.match(astra(), /^\$3/, `Find typed again keeps the new price: ${astra()}`);
});

// The Rules part at 3 cards at once with lanes, its queue's kinds and a ready Tests page card (as in
// dashboard-view.ct2-rules-lanes.test.mjs); the host answers each change with the record of the part given last (answer).
function lanesData(lanes) {
  const d = full(), r = d.panels.rules.data;
  r.control = { ...r.control, cap: 3, lanes };
  r.queue = r.queue.map((x) => ({ ...x, cardKind: x.issue === 20 ? 'followup' : 'issue' }));
  r.cards = [{ card: 'c20261101T000000-sample-0', title: 'Split the test file f.test.sh', kind: 'Tests page', cardKind: 'test', held: false, rule: null, waitsFor: [], pins: ['c20261101T000000-sample-0'] }];
  return d;
}
const answer = (w, d) => { const rec = JSON.stringify(d.panels.rules.data.control); w.reply = { ok: true, status: 200, text: () => Promise.resolve(rec) }; };
const sent = async (w, fn) => { fn(); await settle(); await settle(); return w.posts.splice(0).map((p) => p.body); };
const lanesRow = (w) => ruled(w).querySelector('[data-rule="lanes"]');

// Bug it catches: the Lanes rule's controls were one control, so a queue change that moved one lane's forecast drew
// every lane anew.
test('Lanes: a queue change that moves one lane\'s forecast keeps each lane', () => {
  const w = page('lanes'), d = lanesData([[], [], ['test']]);
  deliver(w, d);
  const lanes = () => Array.from(lanesRow(w).querySelectorAll('.lanes-lane')), was = lanes(), now = () => lanes()[2].querySelector('.lanes-now').textContent;
  assert.equal(was.length, 3, 'a lane for each card at once');
  const before = now();
  const e = clone(d);
  e.panels.rules.data.cards = [];
  next(w, e);
  assert.notEqual(now(), before, `Card 3's forecast changed: ${now()}`);
  // Node by node: deepEqual of two arrays of jsdom nodes holds for any two nodes (their state is in private fields).
  assert.equal(lanes().length, was.length, 'as many lanes');
  lanes().forEach((l, i) => assert.equal(l, was[i], `lane ${i + 1} is the node it was`));
});

// Bug it catches: a lane kept through a refresh dropped with the lanes of its first draw: a kind dropped on Card 3
// after another tab gave it Main-red fixes sent Card 3 without it, and took Main-red fixes off.
test('Lanes: a kind dropped on a lane kept through a refresh keeps the lanes the refresh brought', async () => {
  const w = page('lanes'), d = lanesData([[], [], ['test']]), e = lanesData([[], [], ['test', 'red']]);
  answer(w, e);
  deliver(w, d);
  const third = act(lanesRow(w), 'lane-3');
  next(w, e);
  assert.equal(act(lanesRow(w), 'lane-3'), third, 'Card 3 is the lane it was');
  const drop = new w.Event('drop', { bubbles: true, cancelable: true });
  drop.dataTransfer = { getData: () => 'heal' };
  assert.deepEqual(await sent(w, () => third.dispatchEvent(drop)), [{ action: 'lanes', args: ['edit', JSON.stringify([null, null, ['test', 'red', 'heal']])], repo: 'sample' }],
    'the drop sends Card 3 as the refresh brought it, with Self-heals last');
});

// Bug it catches: a control drawn the same was kept through a refresh with new data, and its press read the snapshot
// it was first drawn from. Each case refreshes with new data, then presses the control shown.
test('Presets: Save its rules as a preset, after a refresh, saves the rules now', async () => {
  const w = page('presets'), d = full();
  d.panels.rules.data.control = { ...d.panels.rules.data.control, cap: 3, preset: null };
  d.panels.rules.data.presets = { file: 'presets.json', unread: null, presets: [preset('a', 'Early')], skipped: [], here: null };
  deliver(w, d);
  const pp = panel(w, 'rules-presets');
  const e = clone(d);
  e.panels.rules.data.control.cap = 5;
  next(w, e);
  act(pp, 'preset-save-rules').click();
  const args = (await sent(w, () => act(pp, 'preset-save').click())).map((p) => p.args).find(Boolean) || [];
  assert.equal(JSON.parse(args[args.indexOf('--set') + 1]).cap, 5, `the draft has the cap now: ${args}`);
});

test('Model prices: Change this price of a fast mode seat, after a refresh, opens the price now', () => {
  const w = page('prices'), d = full();
  d.panels.rules.data.prices = clone(PRICES);
  d.panels.rules.data.modelSettings.reviewer.model = 'gpt-6.1-sol:fast';
  deliver(w, d);
  const tile = () => pricesP(w).querySelector('.rules-price-seat[data-seat="reviewer"]');
  const e = clone(d);
  Object.assign(e.panels.rules.data.prices.builtIn.find((p) => p.model === 'gpt-6.1-sol'), price('gpt-6.1-sol', 3, 15));
  next(w, e);
  act(tile(), 'price-edit').click();
  assert.deepEqual(['input', 'output'].map((k) => act(tile(), `price-${k}`).value), ['6', '30'], 'twice the new price of gpt-6.1-sol');
});

test('Lanes: the Undo of a lower cap, its step pressed after a refresh, puts back the lanes now', async () => {
  const w = page('lanes'), d = lanesData([[], [], ['test']]), e = lanesData([[], [], ['test', 'red']]), cut = lanesData([[], []]);
  cut.panels.rules.data.control.cap = 2;
  answer(w, cut);  // as `control cap 2` answers: the lanes past the cap cut
  deliver(w, d);
  next(w, e);
  assert.deepEqual(await sent(w, () => act(ruled(w), 'cards at once-down').click()), [{ action: 'cap', args: ['2'], repo: 'sample' }]);
  assert.deepEqual(await sent(w, () => act(rulesP(w).querySelector('.rules-note'), 'undo').click()),
    // Card 3 goes back as the refresh drew it, from the lanes the host answered the cap with (`lanes edit ... from`),
    // so a later change is not overwritten.
    [{ action: 'cap', args: ['3', 'keep'], repo: 'sample' }, { action: 'lanes', args: ['edit', JSON.stringify([null, null, ['test', 'red']]), 'from', JSON.stringify([[], []])], repo: 'sample' }], 'Undo puts back the lanes of the refresh');
});

test('All open issues: Select all shown, after a refresh with as many issues, selects the issues now', () => {
  const w = issuesPage();
  const d = full(), issue = (n, title) => ({ repo: 'sample', issue: n, title, priority: 'P1', labels: ['P1'], created: '2026-11-01T00:00:00Z' });
  d.panels.rules.data.open.issues = [issue(76, 'Split the stack'), issue(77, 'Fix the login')];
  deliver(w, d);
  const ip = panel(w, 'rules-issues');
  assert.equal(ip.dataset.collapsed, 'false', 'All Open Issues is open at its own view');
  // The user is on the box, so the refresh keeps it: with the handlers of its first draw, it selected #76 and #77.
  const all = act(ip, 'pick-all');
  all.focus();
  const e = clone(d);
  e.panels.rules.data.open.issues[1] = issue(78, 'Fix the logout');
  next(w, e);
  assert.equal(act(ip, 'pick-all'), all, 'Select all shown is the node it was');
  all.checked = true;
  all.dispatchEvent(new w.Event('change'));
  const checked = Array.from(ip.querySelectorAll('li[data-issue]'), (r) => [r.dataset.issue, r.querySelector('input[type="checkbox"]').checked]);
  assert.deepEqual(checked, [['76', true], ['78', true]], 'both issues shown are selected');
});

// Bug it catches: a refresh kept the Save buttons shown (drawn the same) but the name field's mark set those of the
// new draw, off the page: a name typed after it left Save off. The first refresh draws the editor with a new title
// ("no name"); the next ones draw it the same. The user is in the name field, which the refreshes keep, with the
// handlers of the last draw: kept with those of its first draw, it turned on the Save buttons of that draw.
test('Presets: a name typed after a refresh turns on the Save shown', () => {
  const w = page('presets'), d = full();
  d.panels.rules.data.control = { ...d.panels.rules.data.control, cap: 3, preset: null };
  d.panels.rules.data.presets = { file: 'presets.json', unread: null, presets: [preset('a', 'Early')], skipped: [], here: null };
  deliver(w, d);
  const pp = panel(w, 'rules-presets');
  act(pp, 'preset-new').click();
  const name = act(pp, 'preset-name');
  name.focus();
  type(w, name, '');
  assert.ok(act(pp, 'preset-save').disabled, 'Save is off with no name');
  [5, 6, 4].forEach((cap) => { const e = clone(d); e.panels.rules.data.control.cap = cap; next(w, e); });
  assert.equal(act(pp, 'preset-name'), name, 'the name field the user is in is the node it was');
  type(w, name, 'Night');
  assert.equal(act(pp, 'preset-save').disabled, false, 'Save is on once the preset has a name');
  assert.equal(pp.querySelector('.pre-savehint').textContent, '', 'the hint asks for nothing');
});

// Bug it catches: New preset pressed twice drew a second draft, but the name field kept on the page typed into the
// first: Save sent a preset with no name.
test('Presets: New preset pressed twice, then a name typed, saves the preset with that name', async () => {
  const w = page('presets'), d = full();
  d.panels.rules.data.presets = { file: 'presets.json', unread: null, presets: [preset('a', 'Early')], skipped: [], here: null };
  deliver(w, d);
  const pp = panel(w, 'rules-presets');
  act(pp, 'preset-new').click();
  act(pp, 'preset-new').click();
  type(w, act(pp, 'preset-name'), 'Night');
  const args = (await sent(w, () => act(pp, 'preset-save').click())).map((p) => p.args).find(Boolean) || [];
  assert.equal(args[1], 'Night', `Save sends the name typed: ${args}`);
});

// Bug it catches: This is…, kept through a refresh, read the model picked in its draw's list, off the page: it priced
// the ID as the model picked before the refresh, not the one picked on the page. The list the user is in is kept:
// This is… of the new draw read the value of that draw's copy of the list, not of the list kept.
test('Model prices: This is…, after a refresh, prices the ID as the model picked on the page', async () => {
  const w = page('prices'), d = full();
  d.panels.rules.data.prices = clone(PRICES);
  d.panels.rules.data.prices.seen.push({ model: 'mystery-9', sessions: 1, routes: [], as: null });
  deliver(w, d);
  const line = () => pricesP(w).querySelector('.rules-prices > ul.rules-price-lines > li[data-model="mystery-9"]');
  act(line(), 'price-line').click();
  const pick = (m) => { const s = act(line(), 'price-this-model'); s.value = m; s.dispatchEvent(new w.Event('change')); };
  pick('claude-opus-5-5');
  const list = act(line(), 'price-this-model');
  list.focus();
  const e = clone(d);
  e.panels.rules.data.prices.builtIn[0].input = 5;
  next(w, e);
  assert.equal(act(line(), 'price-this-model'), list, 'the list the user is in is the node it was');
  pick('claude-sonnet-5-5');
  const posts = await sent(w, () => act(line(), 'price-this').click());
  assert.deepEqual(posts.map((p) => p.args), [['alias', 'claude-sonnet-5-5', 'add', 'mystery-9']], `This is… sends the model picked: ${JSON.stringify(posts)}`);
});

// Bug it catches: Pick settings' Save, kept through a refresh, read the seats of its first draw, and an effort set
// after the refresh was in the new draw's seats: Save left it out.
test('Rules: Pick settings Save, after a refresh, sends an effort set since', async () => {
  const w = page('rules'), d = full(), r = d.panels.rules.data;
  r.control = { ...r.control, rules: { ...r.control.rules, pick: 'on' } };
  r.packPick = { lists: { builder: { 'claude-opus-5-5': { min: 'low', max: 'high' } } }, efforts: { claude: ['low', 'medium', 'high'] } };
  deliver(w, d);
  const e = clone(d);
  e.panels.rules.data.control.cap = 5;
  next(w, e);
  const min = act(ruled(w), 'pick-min-builder-claude-opus-5-5');
  min.value = 'medium';
  min.dispatchEvent(new w.Event('change'));
  assert.deepEqual(await sent(w, () => act(ruled(w), 'pick-save').click()),
    [{ action: 'pick-models', args: ['builder', 'claude-opus-5-5=medium-high'], repo: 'sample' }], 'Save sends the effort set after the refresh');
});

// Bug it catches: a group of the Rules index, pressed after a refresh, showed its rules in the draw's copy of the
// panel, off the page: the page went on showing the group before.
test('Rules: a group of the index, pressed after a refresh, shows its rules on the page', () => {
  const w = page('rules'), d = full();
  deliver(w, d);
  const e = clone(d);
  e.panels.rules.data.control.cap = 5;
  next(w, e);
  const sets = () => Array.from(ruled(w).querySelectorAll('.rules-set'));
  const other = sets().find((s) => s.hidden).dataset.set;
  act(ruled(w), `rules-set-${other}`).click();
  assert.deepEqual(sets().filter((s) => !s.hidden).map((s) => s.dataset.set), [other], `the group ${other} shows`);
});

// Bug it catches: a refresh with the states unchanged put the state filter in use in as its new copy, which closes its
// open list (jsdom has no list to open: the node kept is what keeps it open); a filter kept with the handlers of its
// first draw would act on that draw's snapshot.
test('All open issues: the state filter in use stays the node it is through a refresh, and filters by the state picked', () => {
  const w = issuesPage();
  const d = full(), issue = (n, title) => ({ repo: 'sample', issue: n, title, priority: 'P1', labels: ['P1'], created: '2026-11-01T00:00:00Z' });
  d.panels.rules.data.open.issues = [issue(76, 'Split the stack'), issue(77, 'Fix the login')];
  deliver(w, d);
  const ip = panel(w, 'rules-issues');
  assert.equal(ip.dataset.collapsed, 'false', 'All Open Issues is open at its own view');
  const s = act(ip, 'istate');
  s.focus();
  const e = clone(d);
  e.panels.rules.data.control.cap = 5;
  next(w, e);
  assert.equal(act(ip, 'istate'), s, 'the state filter is the node it was');
  assert.equal(w.document.activeElement, s, 'with the focus');
  assert.deepEqual(Array.from(ip.querySelectorAll('.rules-held-tools [data-act]'), (n) => n.dataset.act).slice(0, 3), ['iq', 'istate', 'iprio'], 'the tools beside it still show');
  s.value = 'blocked';
  s.dispatchEvent(new w.Event('change'));
  assert.equal(new URL(w.location.href).searchParams.get('istate'), 'blocked', 'the state picked filters the list');
  assert.equal(act(ip, 'istate').value, 'blocked', 'and shows in the filter');
});

// Bug it catches: Search rules, kept through a refresh with the user in it, filtered the rules of the draw's copy of
// the panel, off the page.
test('Rules: Search rules, in use through a refresh, filters the rules on the page', () => {
  const w = page('rules'), d = full();
  deliver(w, d);
  const find = act(rulesP(w), 'rules-find');
  find.focus();
  const e = clone(d);
  e.panels.rules.data.control.cap = 5;
  next(w, e);
  assert.equal(act(rulesP(w), 'rules-find'), find, 'Search rules is the node it was');
  type(w, find, 'lanes');
  const shown = Array.from(ruled(w).querySelectorAll('.rules-row'), (r) => r).filter((r) => !r.closest('[hidden]')).map((r) => r.dataset.rule);
  assert.ok(shown.includes('lanes') && shown.length < ruled(w).querySelectorAll('.rules-row').length, `only the rules that match show: ${shown}`);
});

// Bug it catches: a refresh drew a preset's pick button anew, and the focus of the user on it was lost.
test('Presets: the pick button with the focus keeps it through a refresh', () => {
  const w = page('presets'), d = full();
  d.panels.rules.data.presets = { file: 'presets.json', unread: null, presets: [preset('a', 'Early'), preset('b', 'Late')], skipped: [], here: null };
  deliver(w, d);
  const pp = panel(w, 'rules-presets');
  act(pp, 'preset-pick-b').focus();
  const e = clone(d);
  e.panels.rules.data.presets.presets[1].what = 'Late, all night.';
  next(w, e);
  assert.equal(w.document.activeElement, act(pp, 'preset-pick-b'), 'the pick button of Late has the focus');
});

// Bug it catches (#2537): a rule that acts only through another rule showed at full weight, apart from that rule,
// while that rule was off (the four Split large issues limits with Split Off, Findings the Judge always accepts with the
// Judge Off, and the others of nested()); and the limits' grid, a box of rows that NEST did not name, was put in as a new
// copy at each refresh, which drops the nodes and moves the focus out of a limit's row.
test('Rules: rules under an Off rule show nested and dimmed with a note, and a refresh that turns it On keeps their nodes and the focus', () => {
  const w = page('rules'), d = full(), r = d.panels.rules.data;
  r.packSplit = { doneWhen: { n: 4, from: 'default', default: 4 }, files: { n: 6, from: 'default', default: 6 }, areas: { n: 3, from: 'default', default: 3 },
    chars: { n: 3000, from: 'default', default: 3000 } };
  r.control = { ...r.control, judgeOn: false, landAs: 'main', suiteMode: 'serial', suiteAtOnce: 4,
    rules: { ...r.control.rules, split: 'off', testskip: true, teststep: 'on', teststeponly: false, pushbatch: false, pushbatchwhen: 3, pushbatchtests: 'linked' } };
  deliver(w, d);
  const KIDS = [['judge-always', 'judge'], ['pr-merge', 'land-as'], ['atonce', 'suite-mode'], ['teststep', 'testskip']];
  const row = (k) => ruled(w).querySelector(`.rules-row[data-rule="${k}"]`), grid = ruled(w).querySelector('.rules-split-grid');
  const rows = KIDS.map(([k]) => row(k)), limits = Array.from(grid.querySelectorAll('.rules-row'));
  assert.deepEqual(limits.map((x) => [x.dataset.rule, x.dataset.parent]), ['donewhen', 'files', 'areas', 'chars'].map((k) => [`split-${k}`, 'split']), 'the four limits are in one grid under Split');
  assert.equal(grid.previousElementSibling, row('split'), 'the grid comes right after the Split row');
  assert.deepEqual([grid.dataset.dim, grid.querySelector('.rules-dep-note').textContent], ['true', 'Split large issues is Off: these limits apply once it is Shadow or On.']);
  for (const [k, parent] of KIDS) {
    const x = row(k), note = x.querySelector('.rules-dep-note');
    assert.deepEqual([x.dataset.parent, x.dataset.dim, !!note && note.textContent.length > 0], [parent, 'true', true], `${k} under ${parent}, Off`);
  }
  const sub = row('pushbatch').querySelector('.rules-sub');
  assert.deepEqual([sub.dataset.dim, sub.querySelector('.rules-dep-note').textContent], ['true', 'Batch pushes after combined tests is Off: these choices apply once it is On.']);
  assert.equal(act(sub, 'pushbatchtests-all').disabled, false, 'a dimmed choice stays on');
  const limit = act(grid, 'split-files-10');
  assert.equal(limit.disabled, false, 'a dimmed limit stays on');
  act(ruled(w), 'rules-set-queue').click();  // jsdom gives no focus to a node in a hidden group
  limit.focus();
  assert.equal(w.document.activeElement, limit, 'the limit has the focus before the refresh');
  const e = clone(d);
  Object.assign(e.panels.rules.data.control, { judgeOn: true, landAs: 'pr', suiteMode: 'parallel' });
  Object.assign(e.panels.rules.data.control.rules, { split: 'on', testskip: false, pushbatch: true });
  next(w, e);
  assert.equal(ruled(w).querySelector('.rules-split-grid'), grid, 'the grid is the node it was');
  assert.deepEqual(Array.from(grid.querySelectorAll('.rules-row')), limits, 'each limit row is the node it was');
  assert.deepEqual([grid.dataset.dim, grid.querySelector('.rules-dep-note')], [undefined, null], 'Split On: not dimmed, no note');
  assert.equal(w.document.activeElement.dataset.act, 'split-files-10', 'the focus stays on the limit');
  assert.ok(grid.contains(w.document.activeElement), 'in the grid on the page');
  assert.deepEqual(KIDS.map(([k]) => row(k)), rows, 'each nested row is the node it was');
  for (const [k, parent] of KIDS) assert.deepEqual([row(k).dataset.parent, row(k).dataset.dim, row(k).querySelector('.rules-dep-note')], [parent, undefined, null], `${k}, ${parent} On`);
  assert.deepEqual([row('pushbatch').querySelector('.rules-sub').dataset.dim, row('pushbatch').querySelector('.rules-sub .rules-dep-note')], [undefined, null]);
});
