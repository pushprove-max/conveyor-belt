// SPDX-License-Identifier: Apache-2.0
// The Rules tab keeps its nodes through a draw (#1937, parts/rules-place.js), so a kept control must act on what is
// shown now, not on the draw it was first made in, and the panel's own line stays put. The identity of each panel's
// rows is checked in dashboard-inplace.test.mjs. Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, deliver, next, full, act, panel, pricesP, clone, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const price = (model, input, output) => ({ model, input, output, cacheRead: input / 10, cacheWrite: input * 1.25 });
const PRICES = { builtIn: [price('claude-opus-5-5', 4, 20), price('claude-sonnet-5-5', 2, 10), price('gpt-6.1-sol', 2, 10)], overrides: {},
  names: { 'claude-opus-5-5': 'Opus 5.5', 'claude-sonnet-5-5': 'Sonnet 5.5', 'gpt-6.1-sol': 'GPT-6.1 Sol' }, seen: [{ model: 'claude-sonnet-5-5', sessions: 2, routes: [], as: null }] };
const lineOf = (w) => pricesP(w).querySelector('.rules-prices > ul.rules-price-lines > li[data-model="claude-sonnet-5-5"]');
const press = (w) => act(lineOf(w), 'price-line');

// Bug it catches: a model line's button, kept when Change this price opened under it (its markup the same, open),
// still read that no edit was open: a press closed the line in name only, as the open edit held it open.
test('Model prices: a kept line button closes the line and the edit opened since it was drawn', () => {
  const w = boot({ tab: 'rules' });
  const d = full();
  d.panels.rules.data.prices = clone(PRICES);
  deliver(w, d);
  press(w).click();
  const b = press(w);
  assert.equal(b.getAttribute('aria-expanded'), 'true', 'the line is open');
  act(lineOf(w), 'price-edit').click();
  assert.ok(lineOf(w).querySelector('.rules-price-editform'), 'Change this price shows its form');
  assert.equal(press(w), b, 'the line button is the node it was');
  b.click();
  assert.equal(press(w).getAttribute('aria-expanded'), 'false', 'a press closes the line');
  assert.equal(lineOf(w).querySelector('.rules-price-editform'), null, 'and its edit');
});

const type = (w, f, v) => { f.value = v; f.dispatchEvent(new w.Event('input')); };
const preset = (id, name) => ({ id, name, from: null, version: 1, what: `${name} for the night.`, builtin: false, set: { cap: 1 } });

// Bug it catches: Find, kept through a refresh that added a preset, searched the presets of the draw it was made in:
// the new preset was never found.
test('Presets: Find kept through a refresh finds a preset the refresh added', () => {
  const w = boot({ tab: 'rules' });
  const d = full();
  d.panels.rules.data.presets = { file: 'presets.json', unread: null, presets: [preset('a', 'Early'), preset('b', 'Late')], skipped: [], here: null };
  deliver(w, d);
  const pp = panel(w, 'rules-presets'), find = act(pp, 'preset-find');
  const e = clone(d);
  e.panels.rules.data.presets.presets.push(preset('c', 'Quiet hours'));
  next(w, e);
  assert.equal(act(pp, 'preset-find'), find, 'Find is the node it was');
  type(w, find, 'quiet');
  assert.deepEqual(Array.from(pp.querySelectorAll('tr.pre-prow'), (r) => r.dataset.preset), ['c'], 'Find "quiet" shows the preset the refresh added');
  assert.equal(pp.querySelector('.pre-count').textContent, '1 of 3');
});

// Bug it catches: the open issues' search, drawn anew when a refresh brought a new label to filter by, swapped a copy
// of the list that was never on the page: typing in it filtered nothing.
test('All open issues: the search filters the list on the page after a refresh drew its tools anew', () => {
  const w = boot();
  const d = full(), issue = (n, title, labels) => ({ repo: 'sample', issue: n, title, priority: 'P1', labels, created: '2026-11-01T00:00:00Z' });
  d.panels.rules.data.open.issues = [issue(76, 'Split the stack', ['P1']), issue(77, 'Fix the login', ['P1'])];
  deliver(w, d);
  const ip = panel(w, 'rules-issues');
  ip.querySelector('.tool.collapse').click();  // All open issues starts closed on Overview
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
  const w = boot({ tab: 'rules' });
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
  assert.match(body.querySelector('.pre-prow .pre-sum').textContent, /all day/, 'the refresh is drawn');
  const touched = moves.takeRecords().flatMap((m) => [...m.removedNodes, ...m.addedNodes]);
  assert.ok(!touched.includes(note), 'the line is neither taken out nor put back');
  assert.equal(body.querySelector('.rules-note'), note, 'the line is the node it was');
});
