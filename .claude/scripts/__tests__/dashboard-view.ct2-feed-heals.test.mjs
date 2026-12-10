// SPDX-License-Identifier: Apache-2.0
// The live feed's draws (parts/app-feed.js) on Control Tower v2's page: a panel is drawn again only when what it
// shows changed, a read error keeps what a panel read last, and a typed draft holds a newer copy of the page.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { $, panel, expand, full, clone, cases, seen, newCopy, settle, frames } from './dashboard-view.helpers.mjs';
import { live } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// The page with the feed open and its first snapshot drawn; es sends the test's events.
function fed(o = {}, first = full()) {
  const w = live(o, first);
  frames(w);
  return { w, es: w.sources[0] };
}
const renders = (w, id) => Number(panel(w, id).dataset.renders || 0);
const failedPart = { error: 'read failed: boom', data: null };
const panelEvent = (id, part) => ({ id, part, updatedAt: full().updatedAt });

// Bug it catches: the reload guard trimmed every field, so a new password of 8 spaces (one the server takes) was never
// marked typed, and a newer copy of the page reloaded it away.
test('a password field of only spaces holds the reload to a newer copy of the page', async () => {
  const { w } = fed();
  await settle();  // the snapshot's GET part reads end: a request in flight holds the reload too (busy())
  const pw = w.document.createElement('input');
  pw.type = 'password'; pw.setAttribute('aria-label', 'New password');
  w.document.body.append(pw);
  pw.value = '        ';
  pw.dispatchEvent(new w.Event('input', { bubbles: true }));
  newCopy(w);
  assert.equal(w.navigations, 0, 'input "8 spaces" in a password field, then a new copy: the page does not reload');
  assert.equal($(w, '#new-view').hidden, false, 'the head says a new version waits');
});

// Bug it catches: busy() counted each [data-armed], so an armed Undo left in a collapsed panel (the Rules note's, which
// its fold keeps: panels/rules.js) held a newer copy of the page for a button that no click can reach.
test('an armed button in a collapsed panel does not hold the reload to a newer copy of the page', async () => {
  const { w } = fed();
  await settle();  // the snapshot's GET part reads end: a request in flight holds the reload too (busy())
  const p = panel(w, 'belt'), b = w.document.createElement('button');
  b.dataset.armed = 'undo:[]';
  p.querySelector('.panel-body').append(b);
  p.querySelector('.tool.collapse').click();
  assert.equal(p.dataset.collapsed, 'true', 'the panel is collapsed');
  newCopy(w);
  assert.equal(w.navigations, 1, 'an armed button only in a collapsed panel, then a new copy: the page reloads');
});

// Bug it catches: a panel kept through a read error returned before retitle(), so a new Time left its rows' tooltips
// in the old clock form.
test('a panel kept through a read error takes a new Time into its time tooltips', () => {
  const { w, es } = fed();
  const times = () => Array.from(panel(w, 'belt').querySelectorAll('time[data-since]'));
  assert.ok(times().length > 0, 'Belt draws a time with a tooltip');
  es.emit('panel', panelEvent('belt', failedPart));
  frames(w);
  assert.ok(panel(w, 'belt').querySelector('.panel-note'), 'Belt keeps its rows under a note');
  const before = times().map((t) => t.dataset.form);
  $(w, '#customize-open').click();
  $(w, '#customize input[name="choice-time"][value="24-hour"]').click();
  assert.equal(w.document.getElementById('clock').textContent, '12:00:00', 'the page is in 24-hour Time');
  const after = times().map((t) => t.dataset.form);
  assert.ok(after.every((f, i) => f !== before[i]), `Time 12-hour -> 24-hour: each kept tooltip is in the new form (${before} -> ${after})`);
});

// Bug it catches: only a panel in state ready kept its view through a read error, so an empty panel (Self-heals' sort
// line over empty lists) lost what it showed until the next good read.
test('an empty panel keeps what it shows through a read error, under a note', () => {
  const d = full(), id = 'landed';
  d.panels.landed.data.cards = [];
  const { w, es } = fed({}, d);
  expand(w, id);
  assert.equal(panel(w, id).dataset.state, 'empty', 'Landed with no card is in state empty');
  const shown = panel(w, id).querySelector('.panel-body').textContent;
  es.emit('panel', panelEvent(id, failedPart));
  frames(w);
  assert.equal(panel(w, id).dataset.state, 'empty', `${id} after a read error: it stays in state empty`);
  assert.ok(panel(w, id).querySelector('.panel-note'), `${id} after a read error: a note says it shows what it read last`);
  assert.ok(panel(w, id).querySelector('.panel-body').textContent.includes(shown), `${id} after a read error: what it showed stays`);
});

// Bug it catches: each snapshot and each return of the page wrote aria-busy="false" again, a style pass for nothing.
test('a snapshot equal to the last, or the page shown again, writes no aria-busy', () => {
  const { w, es } = fed();
  const grid = w.document.getElementById('grid'), own = grid.setAttribute.bind(grid), wrote = [];
  grid.setAttribute = (k, v) => { wrote.push(k); own(k, v); };
  es.emit('snapshot', full());
  frames(w);
  seen(w, false); seen(w, true);
  frames(w);
  assert.equal(grid.getAttribute('aria-busy'), 'false');
  assert.deepEqual(wrote.filter((k) => k === 'aria-busy'), [], 'the same snapshot again, then hidden and shown: aria-busy is not written');
});

// Bug it catches: opening a collapsed panel that holds a read error cleared its fault before its new state was set,
// so Health drew once without its restart row and once more to put it back.
test('opening a collapsed panel with a read error draws Health no more times', () => {
  const { w, es } = fed();
  assert.equal(panel(w, 'landed').dataset.collapsed, 'true', 'Landed starts collapsed on Overview');
  es.emit('panel', panelEvent('landed', failedPart));
  frames(w);
  const h0 = renders(w, 'health');
  expand(w, 'landed');
  frames(w);
  assert.equal(panel(w, 'landed').dataset.state, 'error');
  assert.equal(renders(w, 'health'), h0, 'Landed opened with the same error: Health is not drawn again');
});

// Bug it catches: the draw key held the count of snapshots, so the feed reconnected to the same server (same run, same
// revs) drew every panel again, and a focused Restart in a panel's error note lost its focus. A server started again
// (another run) counts its revs from 1, so its equal revs still draw the panels.
test('a reconnect to the same server run draws no panel again; another run does', () => {
  const snap = (run) => { const d = full(); return { ...d, revs: Object.fromEntries(Object.keys(d.panels).map((k) => [k, 3])), revsRun: run }; };
  const { w, es } = fed({}, snap('run-a'));
  const b0 = renders(w, 'belt');
  es.emit('snapshot', snap('run-a'));
  frames(w);
  assert.equal(renders(w, 'belt'), b0, 'snapshot of run-a again, revs 3: Belt is not drawn again');
  es.emit('snapshot', snap('run-b'));
  frames(w);
  assert.equal(renders(w, 'belt'), b0 + 1, 'snapshot of run-b, revs 3: Belt is drawn again');
});

// Bug it catches: a feed that closed drew Health again from the same failed read (feedChanged), which put in a new
// Restart button, so the one the keyboard was on lost its focus before the same server's snapshot came.
test('a lost feed leaves Health\'s Restart in its read error, with its focus', () => {
  const { w, es } = fed();
  es.emit('panel', panelEvent('health', failedPart));
  frames(w);
  const restart = panel(w, 'health').querySelector('[data-act="restart"]');
  assert.ok(restart, `Health with a failed read shows Restart: ${panel(w, 'health').textContent.slice(0, 300)}`);
  restart.focus();
  const h0 = renders(w, 'health');
  es.readyState = 0; es.emit('error');
  frames(w);
  assert.equal(renders(w, 'health'), h0, 'feed error, Health part failed: Health is not drawn again');
  assert.equal(w.document.activeElement, restart, 'feed error, Health part failed: the focused Restart keeps the focus');
});

// Bug it catches: a Rules part that renamed a model drew only the panels drawn from Rules, so Belt kept the old name.
test('a Rules event that renames a model draws Belt with the new name', () => {
  const { w, es } = fed();
  const belt = () => panel(w, 'belt').textContent;
  assert.ok(belt().includes('gpt-x'), 'Belt names the model gpt-x');
  const rules = clone(full().panels.rules);
  rules.data.prices = { ...(rules.data.prices || {}), overrides: { 'gpt-x': { name: 'Renamed GPT' } }, names: {} };
  es.emit('panel', panelEvent('rules', rules));
  frames(w);
  assert.ok(belt().includes('Renamed GPT'), 'a Rules event names gpt-x "Renamed GPT": Belt shows the new name');
});
