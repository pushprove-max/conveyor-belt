// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination (index.html): a change saved from the Rules panel (panels/rules.js, run()):
// a standing choice or a Pick settings save whose answer comes after another project was picked, the Undo on the line
// that says a change was done, and a two-click button of All open issues left armed in a collapsed panel.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, full, settle, act, rulesP, panel, issuesP, advance, cases } from './dashboard-view.helpers.mjs';
import { v2, two, showAt, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const OK = { ok: true, status: 200, text: () => Promise.resolve('sent to main') };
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
