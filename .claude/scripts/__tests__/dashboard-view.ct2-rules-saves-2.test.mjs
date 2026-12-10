// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination (index.html), more of dashboard-view.ct2-rules-saves.test.mjs: the Undo on the
// line that says a change was done (panels/rules.js undoRun, undoOf; kept from a late answer of another project, say),
// its arming in a collapsed panel, the Card Spine
// picker on Tests parts alone (take), and the View in Lanes link of Needs you (panels/needs.js rulesLink).
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, full, settle, act, rulesP, panel, advance, cases } from './dashboard-view.helpers.mjs';
import { v2, live, two, showAt } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const note = (w) => w.document.querySelector('#panel-rules-body > .rules-note');
const undo = (w) => note(w).querySelector('[data-act="undo"]');

// Bug it catches: the Undo of an Undo read a rule that keeps a word (off, shadow or on) as on or off, so Off to Shadow,
// then Undo twice on the Done line, sent split=on: real splits the user never chose.
test('Rules: the second Undo on the Done line puts Shadow back, not On', async () => {
  const d = full(), c = d.panels.rules.data.control;
  c.rules = { ...(c.rules || {}), split: 'off' };
  const w = v2({ query: '?tab=rules&group=queue' }); deliver(w, d);
  act(rulesP(w), 'split-shadow').click(); await settle(); await settle();
  undo(w).click(); await settle(); await settle();
  undo(w).click(); await settle(); await settle();
  assert.deepEqual(w.posts.map((p) => p.body.args), [['split=shadow'], ['split=off'], ['split=shadow']]);
});

// Bug it catches: an Undo sent its value without reading the stored value again, so Self-heals expiry 45 to 14 days,
// Undo on the Done line (back to 45), 60 days saved in another tab, then the new Undo sent healsdays=14 over the 60.
test('Rules: an Undo sends nothing over a newer save from another tab', async () => {
  const d = full(), c = d.panels.rules.data.control;
  c.rules = { ...(c.rules || {}), healsdays: 45 };
  const w = v2({ query: '?tab=rules&group=queue' }); deliver(w, d);
  // The host's record: a save answers with it as saved (`control <action> && control`), a read with it as it is.
  let days = 45;
  w.reply = { ok: true, status: 200, text: () => {
    const b = w.posts.at(-1).body;
    if (b.action === 'rules') days = Number(b.args[0].split('=')[1]);
    return Promise.resolve(JSON.stringify({ ...c, rules: { ...c.rules, healsdays: days } }));
  } };
  const sent = () => w.posts.filter((p) => p.body.action === 'rules').map((p) => p.body.args);
  act(rulesP(w), 'healsdays-14').click(); await settle(); await settle();
  undo(w).click(); await settle(); await settle(); await settle();
  assert.deepEqual(sent(), [['healsdays=14'], ['healsdays=45']], 'an Undo with no save since must still send its value');
  days = 60;  // saved in another tab
  undo(w).click(); await settle(); await settle(); await settle();
  assert.deepEqual(sent(), [['healsdays=14'], ['healsdays=45']], 'the Undo wrote over the 60 days saved in another tab');
  assert.equal(note(w).textContent, 'Not undone: another save changed this rule since (now Self-heals expiry days 60). Undo would overwrite that save.');
  assert.equal(undo(w), null, 'the refused Undo is still offered');
});

// Bug it catches: collapsing Rules took the mark off an armed Undo on its note before its arming ended, so the end of
// the arming (disarmOld) found no mark and left the label "Undo: skip N" on a button that needs a first click again.
test('Rules: an Undo armed on the note, then Rules collapsed, says Undo again once its arming ends', async () => {
  const d = full(), r = d.panels.rules.data;
  r.control.rules = { ...(r.control.rules || {}), P2: false };
  r.queue = [{ repo: 'sample', card: null, issue: 20, title: 'Next up', priority: 'P2' }];
  const w = v2({ query: '?tab=rules&group=queue' }); deliver(w, d);
  act(rulesP(w), 'rule-P2').click(); await settle(); await settle();
  undo(w).click();
  assert.notEqual(undo(w).textContent, 'Undo', 'the Undo is not armed by its first click: this case proves nothing');
  panel(w, 'rules').querySelector('.tool.collapse').click();
  advance(w, 5000);  // ARM_MS (panels/rules.js): the arming ends
  assert.equal(undo(w).textContent, 'Undo', 'the Undo keeps the label of an arming that ended');
  assert.equal(undo(w).dataset.armed, undefined, 'the Undo keeps data-armed after its arming ended');
  assert.deepEqual(w.posts.map((p) => p.body.args), [['P2=on']]);
});

// Bug it catches (F2): an Undo of Order first a page before the update saved holds by number alone, ['hold', ['1']].
// After a reload, Last change here (lastRead) still offered it as Undo, and its click held #1 again, undoing a Queue
// another tab made since. The page reads it from localStorage on load, so only a page boot shows what it offers.
test('Rules: a reload keeps an older Undo of Order first with a plain hold, and offers no Undo for it', async () => {
  const old = { what: 'pinned first 1 issue', at: '2026-12-01T00:00:00.000Z', repo: 'sample',
    undo: [['hold', ['1']], ['order-back', ['[]', '["1"]']]] };
  const w = v2({ query: '?tab=rules&group=queue', store: { 'conveyor-board-rules-last': JSON.stringify({ sample: old }) } });
  deliver(w, full()); await settle();
  const last = panel(w, 'rules').querySelector('.rules-last');
  assert.match(last.textContent, /Last change here: pinned first 1 issue/, 'the line does not show the saved change: this case proves nothing');
  assert.equal(last.querySelector('[data-act="undo"]'), null, 'Last change here offers the plain hold as Undo');
});

// Bug it catches: after a Rules part that changed only its readAt, S.idle kept the Card Spine of that part, so a second
// Tests part alone that brought a file back to its time before drew nothing, and the open picker kept the first one's.
test('Card Spine picker: a second Tests part alone that brings back the time before shows it', () => {
  const X = '.claude/scripts/__tests__/x.test.mjs', MERGE = 'conveyor/tests/merge.test.sh';
  const data = () => { const d = full(); d.panels.tests.data.tests.spine = { files: [{ file: MERGE, sec: 8.4 }], total: 8.4, runs: true }; return d; };
  const w = live({ query: '?tab=rules&group=testing' }, data());
  act(rulesP(w).querySelector('.rules-row[data-rule="spine"]'), 'spine-open').click();
  const es = w.sources[0], at = full().updatedAt;
  const time = () => rulesP(w).querySelector(`[data-act^="spine-file:"][value="${X}"]`).closest('label').querySelector('.rules-spine-time').textContent;
  const before = time();
  // Two Rules parts that change only readAt: the second is the one that draws nothing (S.idle).
  for (const s of [1, 2]) {
    const rules = data().panels.rules;
    rules.data.readAt = new Date(w.clock + s * 1000).toISOString();
    es.emit('panel', { id: 'rules', part: rules, updatedAt: at });
  }
  const tests = data();
  tests.panels.tests.data.tests.files.find((f) => f.file === X).runs = [{ sec: 7 }, { sec: 9 }, { sec: 20 }];
  es.emit('panel', { id: 'tests', part: tests.panels.tests, updatedAt: at });
  assert.notEqual(time(), before, 'the first Tests part changed no time: this case proves nothing');
  es.emit('panel', { id: 'tests', part: data().panels.tests, updatedAt: at });
  assert.equal(time(), before, 'the picker keeps the time of the first Tests part');
});

// Bug it catches: View in Lanes put ?rule=lanes in the Overview entry it left (a replaceState before the jump), so
// after Back a click on the Rules tab copied it into its new entry and opened Lanes, not the group chosen last.
test('Needs you: View in Lanes puts ?rule= in the Rules entry alone, never in the entry it leaves', () => {
  const d = full();
  d.panels.needs.data.unserved = [{ repo: 'sample', kind: 'build', count: 2 }];
  const w = v2({ query: '?tab=overview' }); deliver(w, d);
  // left: the address of each entry a push leaves, as it is when the push comes (nothing writes it after).
  const left = [], push = w.history.pushState.bind(w.history);
  w.history.pushState = (s, t, url) => { left.push(w.location.href); return push(s, t, url); };
  panel(w, 'needs').querySelector('a[data-act="lanes-see"]').click();
  // The Rules panel reads ?rule= once and takes it off its entry (rules-rows.js): the view says Lanes opened.
  const now = new URL(w.location.href).searchParams;
  assert.deepEqual([now.get('tab'), now.get('view')], ['rules', 'lanes'], `the jump did not open Lanes: ${w.location.href}`);
  assert.ok(left.length > 0, 'the jump pushed no entry');
  assert.deepEqual(left.map((u) => new URL(u).searchParams.get('rule')).filter((r) => r !== null), [], `an entry left holds ?rule=: ${left}`);
});

// Bug it catches: a refusal for sample that came after widgetshop was picked replaced widgetshop's Done line, and so
// its Undo: the line on screen was kept from a late Done alone, not from a late refusal or failure.
test('Rules: a late refusal for another project keeps the Undo of the project on screen', async () => {
  const d = two(), r = d.panels.rules.data;
  r.standing = []; r.repos = ['sample', 'widgetshop'];
  r.others = { widgetshop: { ...JSON.parse(JSON.stringify(r)), repo: 'widgetshop', repos: undefined, others: undefined } };
  const w = v2({ query: '?tab=rules&group=automation&repo=sample' });
  let refuse;
  w.reply = { ok: false, status: 409, text: () => new Promise((ok) => { refuse = () => ok('the rules changed since'); }) };
  deliver(w, d);
  const on = () => act(rulesP(w).querySelector('[data-rule="standing-asked-fix"]'), 'standing-asked-fix-on');
  const undoAt = () => w.document.querySelector('.rules-note [data-act="undo"]');
  on().click(); await settle();
  showAt(w, 'widgetshop'); await settle();
  w.reply = { ok: true, status: 200, text: () => Promise.resolve('sent to main') };
  on().click(); await settle(); await settle();
  assert.ok(undoAt(), 'widgetshop\'s Done has its Undo');
  refuse(); await settle(); await settle();
  assert.deepEqual(w.posts.map((p) => p.body.repo), ['sample', 'widgetshop']);
  assert.ok(undoAt(), 'sample\'s late refusal left widgetshop\'s Undo');
});
