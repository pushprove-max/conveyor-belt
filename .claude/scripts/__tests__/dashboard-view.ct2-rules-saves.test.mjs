// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination (index.html): a change saved from the Rules panel (panels/rules.js, run()):
// a standing choice or a Pick settings save whose answer comes after another project was picked, the Undo on the line
// that says a change was done (undoRun, undoOf; kept from a late answer of another project, say), its arming in a
// collapsed panel, a two-click button of All open issues left armed in a collapsed panel, and the View in Lanes link of
// Needs you (panels/needs.js rulesLink).
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, full, settle, act, rulesP, panel, issuesP, advance, cases, record, bcard } from './dashboard-view.helpers.mjs';
import { v2, two, showAt, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const OK = { ok: true, status: 200, text: () => Promise.resolve('sent to main') };
const note = (w) => w.document.querySelector('#panel-rules-body > .rules-note');
const undo = (w) => note(w).querySelector('[data-act="undo"]');
// Two projects on the host (two()), sample and widgetshop, each with the Rules part set(r) gives sample.
function twoRules(set) {
  const d = two(), r = d.panels.rules.data;
  set(r);
  r.repos = ['sample', 'widgetshop'];
  r.others = { widgetshop: { ...JSON.parse(JSON.stringify(r)), repo: 'widgetshop', repos: undefined, others: undefined } };
  return d;
}
// The page at Rules, group, of sample, with the part d; the host answers each action when the test calls the answer it gives.
function waiting(group, d) {
  let answer;
  const w = v2({ query: `?tab=rules&group=${group}&repo=sample` });
  w.reply = new Promise((r) => { answer = r; });
  deliver(w, d);
  return [w, () => answer(OK)];
}
// Picks widgetshop, then the host answers, then sample is picked again with the snapshot read before the answer.
async function answeredAway(w, answer) {
  showAt(w, 'widgetshop'); await settle();
  answer(); await settle(); await settle();
  showAt(w, 'sample'); await settle();
}

// Bug it catches: a standing choice whose answer came after another project was picked was kept only for the project
// on screen (repo === S.d.repo), so sample, picked again with a snapshot read before the change, showed Off.
test('Rules: a standing choice answered after a project switch shows on its own project', async () => {
  const [w, answer] = waiting('automation', twoRules((r) => { r.standing = []; }));
  const row = () => rulesP(w).querySelector('[data-rule="standing-asked-fix"]');
  act(row(), 'standing-asked-fix-on').click(); await settle();
  await answeredAway(w, answer);
  assert.deepEqual(w.posts.map((p) => p.body), [{ action: 'standing', args: ['asked-fix', 'on'], repo: 'sample' }]);
  assert.equal(row().querySelector('[aria-pressed="true"]').textContent, 'On', 'sample shows the standing kind as before the save');
});

// Bug it catches: one busy flag for the whole Rules panel file, whatever the project: while a change was out for
// sample, the same choice in widgetshop was refused with Wait (its buttons off), though it is another project's rule.
test('Rules: a change out for one project does not hold a change in another', async () => {
  const [w] = waiting('automation', twoRules((r) => { r.standing = []; }));
  const row = () => rulesP(w).querySelector('[data-rule="standing-asked-fix"]');
  act(row(), 'standing-asked-fix-on').click(); await settle();
  showAt(w, 'widgetshop'); await settle();
  act(row(), 'standing-asked-fix-on').click(); await settle();
  assert.deepEqual(w.posts.map((p) => p.body.repo), ['sample', 'widgetshop']);
});

// Bug it catches: a Pick settings save answered after another project was picked was not kept for its project, so
// sample showed the list from before the save, and the draft stayed unsaved (Save on) though the host saved it.
test('Rules: a Pick settings save answered after a project switch shows on its own project, with nothing to save', async () => {
  const [w, answer] = waiting('models', twoRules((r) => {
    r.control.rules = { ...(r.control.rules || {}), pick: 'on' };
    r.packPick = { lists: { reviewer: { 'gpt-6.1-sol': {}, 'gpt-6-astra': {} } }, efforts: {} };
  }));
  const row = () => rulesP(w).querySelector('[data-rule="pick"]');
  act(row(), 'pick-remove-reviewer-gpt-6-astra').click();
  act(row(), 'pick-save').click(); await settle();
  await answeredAway(w, answer);
  assert.deepEqual(w.posts.map((p) => p.body), [{ action: 'pick-models', args: ['reviewer', 'gpt-6.1-sol'], repo: 'sample' }]);
  assert.deepEqual(Array.from(row().querySelectorAll('[data-act^="pick-remove-reviewer-"]'), (b) => b.dataset.act), ['pick-remove-reviewer-gpt-6.1-sol']);
  assert.equal(act(row(), 'pick-save').disabled, true, 'the saved list shows as a draft not saved yet');
});

// Bug it catches: the Undo on the line "Done." sent the old value with no Undo of its own, so the value it undid
// could not be put back from that line (the Undo of Last change here could).
test('Rules: the Undo on the Done line leaves an Undo that puts the chosen value back', async () => {
  const d = full(), c = d.panels.rules.data.control;
  c.rules = { ...(c.rules || {}), healsdays: 45 };
  const w = v2({ query: '?tab=rules&group=automation' }); deliver(w, d);
  const undo = () => w.document.querySelector('#panel-rules-body > .rules-note [data-act="undo"]');
  act(rulesP(w), 'healsdays-14').click(); await settle(); await settle();
  undo().click(); await settle(); await settle();
  assert.ok(undo(), `no Undo on the line after the Undo: ${w.document.querySelector('#panel-rules-body > .rules-note').textContent}`);
  undo().click(); await settle(); await settle();
  assert.deepEqual(w.posts.map((p) => p.body.args), [['healsdays=14'], ['healsdays=45'], ['healsdays=14']]);
});

// Bug it catches: a Retry armed in All open issues, then the panel collapsed: the arming's end drew no collapsed
// panel, so Retry kept data-armed, and the page's reload (busy()) waited on a confirmation that had ended.
test('All open issues: an armed Retry in a collapsed panel leaves no data-armed once its arming ends', () => {
  const d = full(), r = d.panels.rules.data;
  r.open.issues = [{ repo: 'sample', issue: 13, title: 'Broken build', priority: 'P2', labels: [], created: '2026-11-01T00:00:00Z' }];
  r.blocked = [{ issue: 13 }];
  const w = v2({ query: '?tab=overview' }); deliver(w, d);
  shown(w, 'rules-issues');
  issuesP(w).querySelector('[data-issue="13"] [data-act="pick"]').click();
  act(issuesP(w), 'bulk-retry').click();
  assert.equal(w.document.querySelectorAll('[data-armed]').length, 1, 'Retry is not armed by its first click');
  panel(w, 'rules-issues').querySelector('.tool.collapse').click();
  advance(w, 5000);  // ARM_MS (panels/rules.js): the arming ends
  assert.deepEqual(Array.from(w.document.querySelectorAll('[data-armed]'), (b) => b.dataset.act), [], 'a control keeps data-armed after its arming ended');
});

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

// Self-heals entry h5e3f485c4a98. Bug it catches: clicking Rules Undo of Order first while a Board pin change is
// Sending showed "Wait: the build machine did not answer the last change yet.", and when the Board answered,
// rules.js hear() redrew Rules without clearing the Wait message.
test('Rules: Wait shown while a Board pin change is Sending clears once the Board answers', async () => {
  const d = full(), r = d.panels.rules.data;
  r.open.issues = [{ repo: 'sample', issue: 20, title: 'Next up', priority: 'P2', labels: [], created: '2026-11-01T00:00:00Z' }];
  r.queue = [{ repo: 'sample', card: null, issue: 20, title: 'Next up', priority: 'P2' }];
  const w = v2({ query: '?tab=overview&view=board' });
  deliver(w, d);
  shown(w, 'rules-issues');
  issuesP(w).querySelector('[data-issue="20"] [data-act="pick"]').click();
  w.reply = record({ order: [20] });
  act(issuesP(w), 'bulk-order').click(); await settle(); await settle();
  const issuesNote = () => w.document.querySelector('#panel-rules-issues-body > .rules-note');
  assert.ok(issuesNote().querySelector('[data-act="undo"]'), 'Order first Done line has Undo');
  let answerBoard;
  w.reply = { ok: true, status: 200, text: () => new Promise((res) => { answerBoard = () => res(JSON.stringify({ ...d.panels.board.data.control, held: [76, 20] })); }) };
  act(bcard(w, 20), 'hold').click(); await settle();
  issuesNote().querySelector('[data-act="undo"]').click(); await settle();
  assert.match(issuesNote().textContent, /^Wait:/, 'Rules shows Wait while Board change is out');
  answerBoard(); await settle(); await settle();
  assert.doesNotMatch(issuesNote().textContent, /^Wait:/, 'Wait message must clear once the Board answers');
  assert.ok(issuesNote().querySelector('[data-act="undo"]'), 'Undo button stays usable after Wait clears');
});
