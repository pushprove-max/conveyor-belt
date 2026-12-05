// SPDX-License-Identifier: Apache-2.0
// The rule "Merge PR" in Control Tower v2's Rules view (the control record's prMerge, else the pack's push.prMerge)
// and the Merge of the open pull request of Land as pr (health's landingPr, #248) in Push & Checks, on v2's page
// (index.html). Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { deliver, next, settle, full, act, T0, cases } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// The Rules part with the record's prMerge as given (none: a record from an engine before the rule) and the pack's;
// the Board part with the open pull request as given.
function data({ prMerge = null, pack = 'button', pr = null } = {}) {
  const d = full(), r = d.panels.rules.data;
  const c = { ...r.control };
  delete c.prMerge;
  r.control = prMerge === 'none' ? c : { ...c, prMerge };
  r.packPrMerge = pack;
  d.panels.board.data.landingPr = pr;
  return d;
}
// v2's Rules view, and its Push & Checks view (the push panel, board-push), each with the data d.
const rulesPage = (d) => { const w = v2({ query: '?tab=rules&view=rules' }); deliver(w, d); return w; };
const pushPage = (d) => { const w = v2({ query: '?tab=overview&view=push' }); deliver(w, d); return w; };
// Each panel as a user sees it (shown() throws when the view hides it): the Rules panel, its rule list, the push panel.
const rulesP = (w) => shown(w, 'rules'), ruled = (w) => rulesP(w).querySelector('.rules-side'), pushP = (w) => shown(w, 'board-push');
const PR = { number: 12, url: 'https://github.com/o/r/pull/12', cards: 3, merge: null };
const part = (w) => pushP(w).querySelector('[data-push="merge"]');
const pressed = (w) => ['pr-merge-button', 'pr-merge-release', 'pr-merge-idle'].map((a) => act(rulesP(w), a).getAttribute('aria-pressed'));
const sent = async (w, fn) => { fn(); await settle(); return w.posts.splice(0).map((p) => p.body); };

// Bugs this guards: the owner could not see or set Merge PR from the Board; a record that leaves it to the pack showed
// Button for a pack that merges when idle; a change sent nothing, or the wrong value; an older engine was sent it.
test('v2 Rules: Merge PR shows the pack\'s value while the record sets none, and is set from its row', async () => {
  const w = rulesPage(data({ pack: 'idle' }));
  assert.deepEqual(pressed(w), ['false', 'false', 'true'], 'the pack\'s idle is in force');
  // Who merges is the measure Merged over the choice in force (it was the sentence "merged when Conveyor is idle").
  const merged = ruled(w).querySelector('[data-rule="pr-merge"] .fact-measure');
  assert.deepEqual([merged.querySelector('.fact-label').textContent, merged.querySelector('.fact-value').textContent], ['Merged', 'when Conveyor is idle']);
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'pr-merge-idle').click()), [], 'the choice in force sends nothing');
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'pr-merge-release').click()), [{ action: 'pr-merge', args: ['release'], repo: 'sample' }]);
  next(w, data({ prMerge: 'release', pack: 'idle' }));
  assert.deepEqual(pressed(w), ['false', 'true', 'false'], 'the record wins over the pack');
  const old = rulesPage(data({ prMerge: 'none' }));
  assert.ok(['pr-merge-button', 'pr-merge-release', 'pr-merge-idle'].every((a) => act(rulesP(old), a).disabled), 'an older engine is sent none');
});

// Bugs this guards (D1): the Merge button did not show while a pull request is open, without its card count and link,
// merged on one click (a merge cannot be undone), or sent nothing; it showed with no pull request open. Bug (#2011,
// review): Merge sent no number, so the host merged whatever pull request was open then, not the #12 the confirm showed.
// Bug (#2024): Merge sent no time zone, so a merge GitHub's limit refused gave its reset time in the host's zone, not
// the browser's (the helpers set TZ to America/New_York).
test('v2 Push & Checks: Merge shows the open pull request with its cards and link, and merges on a second click', async () => {
  const w = pushPage(data({ pr: PR }));
  // The words of the mockup's Landing PR line: its label, PR #12 and its landed cards.
  assert.match(part(w).textContent, /^Landing PRPR #12\(3 landed cards\)/);
  assert.equal(part(w).querySelector('a').getAttribute('href'), PR.url);
  assert.equal(act(pushP(w), 'merge-pr').dataset.guard, 'final');
  assert.deepEqual(await sent(w, () => act(pushP(w), 'merge-pr').click()), [], 'the first click only asks');
  assert.match(act(pushP(w), 'merge-pr').textContent, /Click again to merge pull request #12/);
  assert.deepEqual(await sent(w, () => act(pushP(w), 'merge-pr').click()), [{ action: 'merge-pr', args: ['12', '--time', 'America/New_York'], repo: 'sample' }]);
  next(w, data());
  assert.equal(part(w), null, 'no pull request open: no Merge');
});

// Bug this guards (#2011, review E1): the first click for #12 armed Merge under one key for every pull request, so
// when a refresh replaced #12 with #13, the next click merged #13 with no click that asked for #13.
test('v2 Push & Checks: a first click on Merge for #12 does not arm Merge for #13 after a refresh', async () => {
  const w = pushPage(data({ pr: PR }));
  assert.deepEqual(await sent(w, () => act(pushP(w), 'merge-pr').click()), [], 'the first click for #12 only asks');
  next(w, data({ pr: { ...PR, number: 13 } }));
  assert.match(part(w).textContent, /#13/);
  assert.deepEqual(await sent(w, () => act(pushP(w), 'merge-pr').click()), [], 'the first click for #13 only asks');
  assert.match(act(pushP(w), 'merge-pr').textContent, /Click again to merge pull request #13/);
  assert.deepEqual(await sent(w, () => act(pushP(w), 'merge-pr').click()), [{ action: 'merge-pr', args: ['13', '--time', 'America/New_York'], repo: 'sample' }]);
});

// The host's answer to Merge: GitHub took it (200), had at `at` (X-Answered-At, whole seconds; null: no time).
const merged = (at = T0) => ({ ok: true, status: 200, text: () => Promise.resolve('merged pull request #12'),
  headers: { get: (k) => (k.toLowerCase() === 'x-answered-at' && at !== null ? String(Math.ceil(at / 1000)) : null) } });
const merge = async (w) => { await sent(w, () => act(pushP(w), 'merge-pr').click()); return sent(w, () => act(pushP(w), 'merge-pr').click()); };

// Bug this guards (#1932): after a Merge GitHub took, the pull request and its Merge button stayed until the next
// collect, and the owner clicked Merge again and again; a snapshot dated after the merge that still read it open
// (begun before it) brought it back.
test('v2 Push & Checks: a merged pull request leaves at the answer, and a snapshot that still lists it does not bring it back', async () => {
  const w = pushPage(data({ pr: PR }));
  w.reply = merged();
  assert.deepEqual(await merge(w), [{ action: 'merge-pr', args: ['12', '--time', 'America/New_York'], repo: 'sample' }]);
  assert.equal(part(w), null, 'after the answer, with no new snapshot: no #12 and no Merge');
  next(w, { ...data({ pr: PR }), updatedAt: new Date(T0 - 5000).toISOString() });
  assert.equal(part(w), null, 'a snapshot begun before the answer still lists #12: it stays off');
  next(w, { ...data({ pr: PR }), updatedAt: new Date(T0 + 5000).toISOString() });
  assert.equal(part(w), null, 'a snapshot dated after the answer that still lists #12: it stays off');
  assert.equal(act(pushP(w), 'merge-pr'), null, 'no Merge to click a second time');
  next(w, { ...data({ pr: { ...PR, number: 13 } }), updatedAt: new Date(T0 + 10000).toISOString() });
  assert.match(part(w).textContent, /#13/, 'the next pull request shows with its Merge');
  next(w, { ...data({ pr: PR }), updatedAt: new Date(T0 + 15000).toISOString() });
  assert.match(part(w).textContent, /#12/, 'once a later snapshot had #12 gone, one that lists it again is believed');
  assert.equal(w.posts.length, 0, 'no second merge-pr was sent');
});

// Bug this guards (#1998): after an ok Merge the row of the merged pull request came back while the data still named
// it, and each later click got "no pull request ... is open"; the line said "Done" in place of the reply (such as
// "pull request #12 is already merged"). An ok reply means merged: only data naming another number brings a row back.
test('v2 Push & Checks: an ok Merge hides its pull request while the data still names it, and shows the reply', async () => {
  const w = pushPage(data({ pr: PR }));
  w.reply = { ...merged(null), text: () => Promise.resolve('pull request #12 is already merged (2026-11-30T11:49:56Z, by the Merge button)\n') };
  await merge(w);
  assert.equal(pushP(w).querySelector('.board-note').textContent, 'pull request #12 is already merged (2026-11-30T11:49:56Z, by the Merge button)');
  next(w, { ...data({ pr: PR }), updatedAt: new Date(T0 + 5000).toISOString() });
  assert.equal(part(w), null, 'a snapshot that lists #12 does not bring it back');
  w.clock += 180000;
  next(w, { ...data({ pr: PR }), updatedAt: new Date(T0 + 180000).toISOString() });
  assert.equal(part(w), null, 'nor one that lists #12 after the control hold');
  next(w, { ...data({ pr: { ...PR, number: 13 } }), updatedAt: new Date(T0 + 185000).toISOString() });
  assert.match(part(w).textContent, /#13/, 'data naming another number shows its row');
});

// Bug this guards (#1932 D2): a second click while the merge was out sent a second merge-pr.
test('v2 Push & Checks: a click on Merge while the merge is out sends nothing', async () => {
  const w = pushPage(data({ pr: PR }));
  let answer;
  w.reply = { ok: true, status: 200, text: () => new Promise((r) => { answer = r; }), headers: { get: () => String(Math.ceil(T0 / 1000)) } };
  await sent(w, () => act(pushP(w), 'merge-pr').click());
  assert.equal((await sent(w, () => act(pushP(w), 'merge-pr').click())).length, 1, 'the second click sends the merge');
  const b = act(pushP(w), 'merge-pr');
  assert.equal(b.disabled, true, 'Merge is off while the merge is out');
  b.disabled = false;
  assert.deepEqual(await sent(w, () => { b.click(); b.click(); }), [], 'clicks while it is out send nothing');
  answer('merged pull request #12');
  await settle(); await settle();
  assert.equal(part(w), null, 'once answered, the pull request is gone');
});

// Bug this guards (#1932): a Merge GitHub refused took the pull request off the page, so the owner could not try again.
test('v2 Push & Checks: a refused Merge keeps the pull request and its button', async () => {
  const w = pushPage(data({ pr: PR }));
  w.reply = { ok: false, status: 409, text: () => Promise.resolve('Pull request is not mergeable') };
  await merge(w);
  assert.equal(act(pushP(w), 'merge-pr').disabled, false, 'Merge stays, to try again');
});

// Bug this guards (D4): a merge GitHub refused left the owner with no reason why the pull request is still open.
test('v2 Push & Checks: a refused merge shows GitHub\'s reason beside Merge', () => {
  const w = pushPage(data({ pr: { ...PR, merge: { time: '2026-11-18T12:00:00Z', by: 'button', sha: 'a'.repeat(40), result: 'refused', reason: 'Pull request is not mergeable: required checks failed' } } }));
  assert.match(part(w).textContent, /GitHub refused the last merge: Pull request is not mergeable: required checks failed/);
  assert.equal(act(pushP(w), 'merge-pr').disabled, false, 'the owner can try again');
});
