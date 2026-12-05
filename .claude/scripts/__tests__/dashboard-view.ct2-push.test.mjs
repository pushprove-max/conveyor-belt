// SPDX-License-Identifier: Apache-2.0
// Pushing on Control Tower v2's page (index.html), in jsdom: the Rules view's push rule ("Push when a card lands"); Live
// Floor's Push & Checks (board-push), what landed and is not pushed with Push landed, and the full test suite with Run
// full test suite and Push anyway; a push that failed its check on Needs you; and Telemetry's Health Status rows that
// push. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, later, full, act, rulesP, ruled, panel, pushP, record, $, T0, iso, cases, factText, countTiles, STORE, OVERVIEW_IDS, OVERVIEW_SIZES, OVERVIEW_CLOSED } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const rules = () => v2({ query: '?tab=rules&view=rules' });
const control = () => v2({ query: '?tab=overview&view=push' });
const HEALTH = '?tab=overview&view=health';
const health = () => v2({ query: HEALTH });
const A = 'a'.repeat(40);
const RED = { time: '2026-11-14T08:00:00Z', id: '0123456789ab', kind: 'run', push: true, sha: A, state: 'failed', exit: 1, pushed: null, cases: [
  { case: 'code.test: breaks', line: 'FAIL [breaks]: off', runs: ['failed', 'failed', 'failed'], verdict: 'fix', why: null, issue: 101, reused: false },
  { case: 'flaky.test: flips', line: 'FAIL [flips]: at random', runs: ['passed'], verdict: 'flaky', why: 'failed in the full test suite, passed its one rerun', issue: null, reused: false },
  { case: 'net.test: fetch', line: 'FAIL [fetch]: refused', runs: ['failed', 'failed', 'failed'], verdict: 'declined', why: 'outside the code: the machine or the network: ECONNREFUSED', issue: null, reused: false },
] };
// The Rules part with the push rule as given; the Board part with the landed cards origin lacks and the full test's state.
function data({ push = true, unpushed = [{ card: 'c1-7', issue: 7, since: '2026-11-14T07:00:00Z' }, { card: 'c2-8', issue: 8, since: '2026-11-14T07:30:00Z' }],
  fullTest = { command: true, why: null, running: null, last: null } } = {}) {
  const d = full(), r = d.panels.rules.data;
  r.control = { ...r.control, rules: { ...r.control.rules, ...(push === 'none' ? {} : { push }) } }; // none: a record from before the rule
  Object.assign(d.panels.board.data, { unpushed, fullTest });
  return d;
}
const row = (w, k) => ruled(w).querySelector(`[data-rule="${k}"]`);
// Push & Checks' Push landed and Full test suite, each with what it acts on, in their own panel.
const part = (w, k) => pushP(w).querySelector(`[data-push="${k}"]`);
const sent = async (w, fn) => { fn(); await settle(); return w.posts.splice(0).map((p) => p.body); };

// Bugs this guards: the rule could not be set from the Board, or an engine that does not know it was sent it.
test('v2 Rules: Push when a card lands, on by default, is turned off and on from its row', async () => {
  const w = rules();
  deliver(w, data());
  assert.deepEqual(['push-on', 'push-off'].map((a) => act(rulesP(w), a).getAttribute('aria-pressed')), ['true', 'false'], 'on: Conveyor pushes each card when it lands');
  assert.match(row(w, 'push').textContent, /Conveyor pushes each card when it lands/);
  assert.equal(row(w, 'push').querySelector('.rules-off'), null, 'on: nothing says what Off means');
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'push-on').click()), [], 'the choice in force sends nothing');
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'push-off').click()), [{ action: 'rules', args: ['push=off'], repo: 'sample' }]);
  next(w, data({ push: false }));
  assert.deepEqual(['push-on', 'push-off'].map((a) => act(rulesP(w), a).getAttribute('aria-pressed')), ['false', 'true']);
  // Bug (UX38): the words under the name described the Off state while Off was set, so name and words said opposite
  // things. They describe the switch by its name whatever is set; what Off means shows beside it, only while Off.
  // #1621: the words also name the exception, as Batch pushes after combined tests holds the cards for one push.
  assert.equal(row(w, 'push').querySelector('.rules-what').textContent,
    'Conveyor pushes each card when it lands, or the cards together after their combined test run when Batch pushes after combined tests is On');
  assert.equal(row(w, 'push').querySelector('.rules-off').textContent, 'off: land only: cards land on main, and Push landed on the Overview tab pushes them');
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'push-on').click()), [{ action: 'rules', args: ['push=on'], repo: 'sample' }]);
  // A record with no rules.push is an engine that does not know the rule: neither choice is sent.
  const old = rules();
  deliver(old, data({ push: 'none' }));
  assert.ok(act(rulesP(old), 'push-on').disabled && act(rulesP(old), 'push-off').disabled, 'an older engine is sent neither');
  assert.match(row(old, 'push').textContent, /needs a newer Conveyor/);
});

// Bugs this guards: the owner could not see what landed and is not pushed, nor push it from the Board behind a test
// run; and (UX38) Push landed and Run full test suite sat among the Rules switches, in their style, as if they were
// settings saved on touch: they are in Push & Checks, and the Rules view has neither.
test('v2 Push & Checks: the landed cards not pushed are counted and named, and Push landed asks for the run that pushes them', async () => {
  const w = control();
  deliver(w, data({ push: false }));
  assert.match(part(w, 'landed').textContent, /2 landed, not pushed/);
  assert.deepEqual(Array.from(part(w, 'landed').querySelectorAll('.board-push-item'), (x) => x.textContent), ['#7', '#8']);
  assert.equal(act(pushP(w), 'push-landed').disabled, false);
  assert.equal(part(w, 'landed').querySelector('.board-push-why'), null, 'a button that can work gives no reason');
  // A full run costs time (issue 407): each button acts on a second click, the first saying what it does.
  assert.deepEqual(await sent(w, () => act(pushP(w), 'push-landed').click()), [], 'the first click only asks');
  assert.equal(act(pushP(w), 'push-landed').textContent, 'Click again to run the full suite, then push');
  assert.deepEqual(await sent(w, () => act(pushP(w), 'push-landed').click()), [{ action: 'full-test', args: ['push'], repo: 'sample' }]);
  // Nothing landed to push: Push landed is off, and says why.
  next(w, data({ unpushed: [] }));
  assert.match(part(w, 'landed').textContent, /0 landed, not pushed/);
  assert.equal(act(pushP(w), 'push-landed').disabled, true);
  assert.equal(part(w, 'landed').querySelector('.board-push-why').textContent, 'Cannot work now: nothing that landed waits for a push.');
  // Run full test suite runs it and pushes nothing.
  assert.deepEqual(await sent(w, () => act(pushP(w), 'full-test').click()), [], 'the first click only asks');
  assert.deepEqual(await sent(w, () => act(pushP(w), 'full-test').click()), [{ action: 'full-test', args: [], repo: 'sample' }]);
  // The Rules view has neither action, nor their rows.
  const r = rules();
  deliver(r, data());
  for (const a of ['push-landed', 'full-test', 'push-anyway']) assert.equal(act(rulesP(r), a), null, `the Rules view has no ${a}`);
  assert.equal(ruled(r).querySelector('[data-rule="landed"], [data-rule="full-test"]'), null);
});

// Bugs this guards (issue 25): with the push rule off, the only way to push what landed was Push landed, behind a whole
// suite run; Push now, beside it, pushes with no run, on a second click, and is off with its reason when it cannot work.
test('v2 Push & Checks: Push now sits beside Push landed, sends push-now on a second click, and needs no full test suite', async () => {
  const w = control();
  deliver(w, data({ push: false }));
  const btns = Array.from(part(w, 'landed').querySelectorAll('button'), (b) => b.dataset.act);
  assert.equal(btns.indexOf('push-now'), btns.indexOf('push-landed') + 1, `Push now is next to Push landed: ${btns}`);
  assert.equal(act(pushP(w), 'push-now').disabled, false);
  assert.equal(act(pushP(w), 'push-now').dataset.guard, 'final', 'a push cannot be undone');
  assert.deepEqual(await sent(w, () => act(pushP(w), 'push-now').click()), [], 'the first click only asks');
  assert.equal(act(pushP(w), 'push-now').textContent, 'Click again to push now, with no full suite run');
  assert.deepEqual(await sent(w, () => act(pushP(w), 'push-now').click()), [{ action: 'push-now', args: [], repo: 'sample' }]);
  // No test.full: Push landed is off, Push now still works (it runs no suite).
  next(w, data({ fullTest: { command: false, why: 'the pack names no full test suite (test.full)', running: null, last: null } }));
  assert.ok(act(pushP(w), 'push-landed').disabled && !act(pushP(w), 'push-now').disabled, 'Push now needs no full test suite');
  // A full run under way, or nothing to push: off, with the reason (the host refuses both too).
  next(w, data({ fullTest: { command: true, why: null, running: { since: '2026-11-14T08:00:00Z', sha: A, how: 'push' }, last: null } }));
  assert.equal(act(pushP(w), 'push-now').disabled, true);
  assert.match(part(w, 'landed').querySelector('.board-push-why').textContent, /a full test run is under way/);
  next(w, data({ unpushed: [] }));
  assert.equal(act(pushP(w), 'push-now').disabled, true);
  assert.equal(part(w, 'landed').querySelector('.board-push-why').textContent, 'Cannot work now: nothing that landed waits for a push.');
});

// Bugs this guards: with Batch pushes after combined tests On, the help line under a button that cannot work said
// Conveyor pushes each card by itself, from the snapshot (E3: the page drew a fixed note) and after Batch pushes was
// turned On in Rules before the next snapshot had it (E2: the note read the snapshot, not the confirmed record).
test('v2 Push & Checks: the help line under a disabled button says the cards push together while Batch pushes is On', async () => {
  const EACH = 'With the rule Auto-push landed cards On (Rules page), Conveyor pushes each card by itself.';
  const BATCH = 'With the rules Auto-push landed cards and Batch pushes after combined tests On (Rules page), Conveyor pushes the cards together after their combined test run has passed.';
  const help = (w) => part(w, 'landed').querySelector('.board-push-why + .help-line').textContent;
  // Nothing waits for a push, so both push buttons are off with their reason.
  const batch = (on) => { const d = data({ unpushed: [] }); [d.panels.board.data, d.panels.rules.data].forEach((p) => { p.control = { ...p.control, rules: { ...p.control.rules, pushbatch: on } }; }); return d; };
  const w = control();
  deliver(w, batch(false));
  assert.equal(help(w), EACH, 'Batch pushes Off');
  next(w, batch(true));
  assert.equal(help(w), BATCH, 'Batch pushes On in the snapshot');
  next(w, batch(false));
  // Batch pushes turned On in Rules: the host answers with the record that has it, and no snapshot has it yet.
  const was = batch(false).panels.rules.data.control;
  w.reply = record({ ...was, rules: { ...was.rules, pushbatch: true } });
  $(w, '#nav-rules').click();
  $(w, '#sub-rules').click();
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'pushbatch-on').click()), [{ action: 'rules', args: ['pushbatch=on'], repo: 'sample' }]);
  $(w, '#nav-live').click();
  $(w, '#sub-push').click();
  assert.equal(help(w), BATCH, 'Batch pushes On in the confirmed record, the snapshot still Off');
});

// Bugs this guards (issue 1078): for the whole pre-push hook the Board showed nothing of the push, so a slow push could
// not be told from a stuck one; a push whose process was gone, a failed push and a Push now that left main ahead of the
// remote looked the same. Under the Push buttons: the hook running with its commit, process, elapsed time and newest
// line; a stale push with its log; a failure with its failed test and log; main still ahead.
test('v2 Push & Checks: the push in progress shows its hook, time and newest line; a stale or failed push and main still ahead say so', () => {
  const w = control(), log = '/s/pushlogs/1.log', state = () => part(w, 'landed').querySelector('.board-push-state');
  const with_ = (o) => { const d = data(); Object.assign(d.panels.board.data, o); return d; };
  deliver(w, with_({ pushing: { pid: 42, since: '2026-11-14T08:00:00Z', sha: A, log, sec: 9, line: '3/9 passed', stale: false }, pushLast: null }));
  assert.equal(state().dataset.state, 'running');
  assert.match(state().textContent, new RegExp(`^Pre-push hook running on ${A.slice(0, 12)} since .+ · pid 42 · .+3/9 passedLog: ${log}$`));
  assert.ok(state().querySelector('time.since'), 'the elapsed time keeps counting');
  // Review of issue 1078: the Board said the hook ran while the tests before the push ran and after the remote held the commit.
  // It said so too while the push waited for its test slot, and after git push ended.
  for (const [stage, what] of [['tests', 'Tests before the push running'], ['ready', 'Getting the push ready \\(worktree, dependencies, test slot\\)'],
    ['push', 'Push running with no pre-push hook'], ['ended', 'git push ended, finishing the push'], ['pushed', 'Pushed, waiting for GitHub']]) {
    next(w, with_({ pushing: { pid: 42, since: '2026-11-14T08:00:00Z', sha: A, stage, log, sec: 9, line: '', stale: false }, pushLast: null }));
    assert.match(state().textContent, new RegExp(`^${what} on ${A.slice(0, 12)} since `), stage);
  }
  // Issue 1279: a push whose hook wrote nothing showed only its stage, so the owner could not see which cards it
  // carried nor how long the whole push had run (the stage's time starts again at each stage).
  next(w, with_({ pushing: { pid: 42, since: '2026-11-14T08:01:30Z', started: '2026-11-14T08:00:00Z', sha: A, stage: 'push', log, sec: 9, line: null, stale: false,
    cards: [{ card: 'c7-7', issue: 7 }, { card: 'c-red', issue: 0 }] }, pushLast: null }));
  assert.match(state().textContent, /Cards in this push: #7, c-red · Push started .+ · .+Log: /, 'a push with no hook output names its cards and its start');
  // Both keep counting, the stage's from since and the whole push's from started: a timer on the wrong one shows the other's time.
  assert.deepEqual([...state().querySelectorAll('time.since')].map((t) => t.dataset.since), ['2026-11-14T08:01:30Z', '2026-11-14T08:00:00Z'],
    'the stage counts from since and the whole push from started');
  next(w, with_({ pushing: { pid: 42, since: '2026-11-14T08:00:00Z', sha: A, log, sec: 9, line: '3/9 passed', stale: true }, pushLast: null }));
  assert.equal(state().textContent, `The push on ${A.slice(0, 12)} is stale: its process (pid 42) is gone and the push did not end.Log: ${log}`);
  next(w, with_({ pushing: null, pushLast: { time: '2026-11-14T08:00:00Z', by: 'now', started: true, sha: A, ok: false, ahead: 1, check: 'fast-checks', log } }));
  assert.equal(state().dataset.state, 'failed');
  assert.match(state().textContent, new RegExp(`^Push now on ${A.slice(0, 12)} failed: fast-checks failed\\. .+ agoLog: ${log}Main is still 1 commit ahead of the remote\\.$`));
  next(w, with_({ pushing: null, pushLast: { time: '2026-11-14T08:00:00Z', by: 'now', started: false, why: 'the push lock could not be taken', sha: null, ok: false, ahead: 2 } }));
  assert.match(state().textContent, /^Push now started no push: the push lock could not be taken\. .+ agoMain is still 2 commits ahead of the remote\.$/);
});

// Bugs this guards: a project with no full test suite was offered both buttons, and a second press during a run started
// another (the host refuses it too; its refusal is shown); (UX38) the reason sat under both buttons while neither
// looked off: each button is disabled, and says why beside it in a sentence.
test('v2 Push & Checks: no test.full, or a run under way, turns both buttons off with the reason', async () => {
  const w = control();
  deliver(w, data({ fullTest: { command: false, why: 'the pack names no full test suite (test.full)', running: null, last: null } }));
  assert.ok(act(pushP(w), 'push-landed').disabled && act(pushP(w), 'full-test').disabled, 'both are off');
  // In the Board's words, never the setting's file key (issue 415).
  for (const k of ['landed', 'full-test']) assert.equal(part(w, k).querySelector('.board-push-why').textContent, 'Cannot work now: this project has no full test suite set up for Conveyor.');
  next(w, data({ fullTest: { command: true, why: null, running: { since: '2026-11-14T08:00:00Z', sha: A, how: 'push' }, last: null } }));
  assert.ok(act(pushP(w), 'push-landed').disabled && act(pushP(w), 'full-test').disabled, 'one run at a time');
  assert.match(part(w, 'full-test').textContent, new RegExp(`running on ${A.slice(0, 12)}, to push it if green`));
  assert.match(part(w, 'landed').textContent, /a full test run is under way/);
  // A press the host refuses (a run another page started) shows the host's words.
  next(w, data());
  w.reply = { ok: false, status: 409, text: () => Promise.resolve('conveyor: a full test run is already running (push, since 2026-11-14T08:00:00Z); this one is not started') };
  act(pushP(w), 'full-test').click(); act(pushP(w), 'full-test').click(); await settle();
  assert.match(pushP(w).querySelector('.board-note').textContent, /^Not done: conveyor: a full test run is already running/);
});

// Bugs this guards: a red run did not say what failed and what was done with each case; Push anyway pushed with no
// confirm, or one that did not name the failed cases, or was sent without the id of the red run the confirm named (the
// host then pushed over whichever red run was last, one with cases the owner was not shown). Issue 407: it asked in a
// browser dialog, unlike every other guard on the page; now its second click's words name the cases.
test('v2 Push & Checks: a red run lists each failed case and its outcome, and Push anyway asks first, naming them', async () => {
  const w = control();
  deliver(w, data({ push: false, fullTest: { command: true, why: null, running: null, last: RED } }));
  const box = part(w, 'full-test').querySelector('.board-push-last');
  assert.equal(box.dataset.state, 'failed');
  assert.match(box.textContent, new RegExp(`Failed on ${A.slice(0, 12)}: 3 cases failed, and Conveyor pushed nothing\\. When main is green, press Push landed again\\.`));
  assert.deepEqual(Array.from(box.querySelectorAll('.board-push-case'), (x) => [x.dataset.verdict, x.textContent]), [
    ['fix', 'code.test: breaksfix card #101'],
    ['flaky', 'flaky.test: flipsflaky: passed its one rerun'],
    ['declined', 'net.test: fetchdeclined: outside the code: the machine or the network: ECONNREFUSED'],
  ]);
  w.confirm = () => { throw new Error('no browser dialog'); };
  assert.equal(act(pushP(w), 'push-anyway').dataset.guard, 'final', 'a push cannot be undone');
  assert.deepEqual(await sent(w, () => act(pushP(w), 'push-anyway').click()), [], 'the first click sends nothing');
  assert.equal(act(pushP(w), 'push-anyway').textContent, 'Click again: push 2 landed cards over a red suite, with no new run. These cases failed: code.test: breaks, flaky.test: flips, net.test: fetch.');
  assert.deepEqual(await sent(w, () => act(pushP(w), 'push-anyway').click()), [{ action: 'full-test', args: ['anyway', '0123456789ab'], repo: 'sample' }]);
  // A red run line with no id to name offers no Push anyway (the host would refuse it).
  next(w, data({ fullTest: { command: true, why: null, running: null, last: { ...RED, id: undefined } } }));
  assert.equal(act(pushP(w), 'push-anyway'), null);
  // Nothing landed to push, or a green run: no Push anyway.
  next(w, data({ unpushed: [], fullTest: { command: true, why: null, running: null, last: RED } }));
  assert.equal(act(pushP(w), 'push-anyway'), null);
  next(w, data({ fullTest: { command: true, why: null, running: null, last: { ...RED, state: 'passed', exit: 0, cases: [], pushed: { ok: true, reason: null } } } }));
  assert.equal(act(pushP(w), 'push-anyway'), null);
  assert.match(part(w, 'full-test').textContent, new RegExp(`Passed on ${A.slice(0, 12)}; pushed ${A.slice(0, 12)}`));
  // Bug (#1435): Push landed's red run whose every failed case passed its one rerun (state flaky) pushed, but read as one that
  // did not run. It says the cases were flaky and that it pushed, and offers no Push anyway.
  next(w, data({ fullTest: { command: true, why: null, running: null, last: { ...RED, state: 'flaky', cases: [RED.cases[1]], pushed: { ok: true, reason: null } } } }));
  assert.equal(act(pushP(w), 'push-anyway'), null);
  assert.match(part(w, 'full-test').textContent, new RegExp(`Flaky on ${A.slice(0, 12)}: 1 case failed in the run and passed their one rerun; pushed ${A.slice(0, 12)}`));
  // The push over a red suite is shown as the owner's.
  next(w, data({ fullTest: { command: true, why: null, running: null, last: { ...RED, kind: 'anyway', by: 'Board user owner', pushed: { ok: true, reason: null } } } }));
  assert.match(part(w, 'full-test').textContent, new RegExp(`Board user owner pushed over a red suite: pushed ${A.slice(0, 12)}`));
});

// Bug this guards (#2524): a red run's cases that filed no issue (not confirmed as code bugs) showed as "not judged",
// and the result did not say how many failures were not confirmed.
test('v2 Push & Checks: a red run says how many failures were not confirmed as code bugs, and each one why', () => {
  const w = control();
  const old = { case: 'old.test: old', line: 'FAIL [old]: off', runs: ['failed', 'failed', 'failed'], verdict: 'unconfirmed', why: 'it was already failing before the landed commits: it fails alone at origin\'s `0c8fefb87e91` too', issue: null, reused: false };
  const red = { ...RED, cases: [...RED.cases, old], unconfirmed: [RED.cases[2], old].map(({ case: c, line, why }) => ({ case: c, line, why })) };
  deliver(w, data({ fullTest: { command: true, why: null, running: null, last: red } }));
  const box = part(w, 'full-test').querySelector('.board-push-last');
  assert.equal(factText(box.querySelector('[data-figure="unconfirmed"]')), '2 failures not confirmed as code bugs: no issue filed');
  // Bug it catches too (#2955): the count drawn as words in the sentence, not as an amber count tile.
  assert.equal(box.querySelector('[data-figure="unconfirmed"] > .fact-count').className, 'fact-count fact-warn');
  const li = box.querySelector('.board-push-case[data-verdict="unconfirmed"]');
  assert.equal(li.textContent, 'old.test: oldnot confirmed as a code bug, no issue filed: it was already failing before the landed commits: it fails alone at origin\'s 0c8fefb87e91 too');
  assert.equal(li.querySelector('code').textContent, '0c8fefb87e91', 'its why is drawn by the shared text part: a code span, not backticks');
  // A line from before the field, or with none unconfirmed, says nothing of them.
  next(w, data({ fullTest: { command: true, why: null, running: null, last: RED } }));
  assert.equal(part(w, 'full-test').querySelector('[data-figure="unconfirmed"]'), null);
});

// Bug this guards (#2875): a red run's failed cases showed all open, one long line each, on every page load, and pushed
// the rest of the panel far down; and a fold the reader opened that a refresh closed again.
test('v2 Push & Checks: a red run\'s failed cases are one closed fold that counts them, and it stays open across a refresh once opened', () => {
  const w = control();
  const old = { case: 'old.test: old', verdict: 'unconfirmed', why: 'it fails at origin too' };
  const red = { ...RED, cases: [...RED.cases, old], unconfirmed: [old] };
  deliver(w, data({ fullTest: { command: true, why: null, running: null, last: red } }));
  const box = () => part(w, 'full-test').querySelector('.board-push-last');
  const fold = () => box().querySelector(':scope > details.board-push-fold');
  assert.equal(fold().open, false, 'closed on first draw');
  assert.deepEqual(countTiles(fold().querySelector(':scope > summary')), ['4 failed cases', '1 confirmed as a code bug', '1 flaky', '1 declined', '1 not confirmed as a code bug']);
  assert.equal(fold().querySelectorAll('.board-push-case').length, 4, 'every case is in the fold');
  assert.equal(box().querySelectorAll('.board-push-case').length, 4, 'and none outside it');
  for (const [what, el] of [['the run line', box().querySelector('.board-push-head')],
    ['the not confirmed note', box().querySelector('[data-figure="unconfirmed"]')], ['Push anyway', act(pushP(w), 'push-anyway')]]) {
    assert.ok(el, `${what} is drawn`);
    assert.equal(el.closest('details'), null, `${what} stays outside the fold`);
  }
  const det = fold();
  det.open = true;
  det.dispatchEvent(new w.Event('toggle'));
  next(w, data({ fullTest: { command: true, why: null, running: null, last: { ...red, cases: [...red.cases, { case: 'new.test: new', verdict: 'fix', issue: 102 }] } } }));
  assert.deepEqual(countTiles(fold().querySelector(':scope > summary')), ['5 failed cases', '2 confirmed as code bugs', '1 flaky', '1 declined', '1 not confirmed as a code bug'], 'the refresh drew the new case');
  assert.equal(fold().open, true, 'the fold the reader opened is still open after the refresh');
});

// Bug this guards (#2529): a full run that waited for card test runs read as a slow suite: its result did not say how
// long it waited (its line's yieldSec).
test('v2 Push & Checks: a run that waited for card test runs says for how long; one that did not, or a line with no yieldSec, says nothing', () => {
  const w = control();
  const green = { ...RED, state: 'passed', exit: 0, cases: [], pushed: { ok: true, reason: null } };
  const note = () => part(w, 'full-test').querySelector('[data-figure="yield"]');
  deliver(w, data({ fullTest: { command: true, why: null, running: null, last: { ...green, yieldSec: 150 } } }));
  assert.equal(note().textContent, 'Waited 2 min for card test runs to get a test slot');
  for (const yieldSec of [0, null, undefined, 'x', -5]) {
    next(w, data({ fullTest: { command: true, why: null, running: null, last: { ...green, yieldSec } } }));
    assert.equal(note(), null, `yieldSec ${String(yieldSec)} showed a wait`);
  }
});

// Bug this guards (#44): a Push landed or Run full test suite that reused an earlier whole-suite run read as a whole
// suite run, so the owner could not tell that no test ran, or that only some files reran.
test('v2 Push & Checks: a run that reused an earlier run says "Reused the green run of" its time and commit, or how many files reran', () => {
  const w = control();
  const green = { ...RED, state: 'passed', exit: 0, cases: [], pushed: { ok: true, reason: null } };
  deliver(w, data({ fullTest: { command: true, why: null, running: null, last: { ...green, reused: { sha: A, time: '2026-11-14T07:40:00Z', ran: [], kept: 3 } } } }));
  const scope = () => part(w, 'full-test').querySelector('[data-figure="suite-scope"]');
  assert.match(scope().textContent, new RegExp(`^Reused the green run of \\d.* on ${A.slice(0, 12)}$`));
  next(w, data({ fullTest: { command: true, why: null, running: null, last: { ...green, reused: { sha: 'b'.repeat(40), time: '2026-11-14T07:40:00Z', ran: ['t/f1.test.sh'], kept: 2 } } } }));
  assert.equal(scope().textContent, 'Reran 1 file, reused 2 passed files from bbbbbbbbbbbb');
  next(w, data({ fullTest: { command: true, why: null, running: null, last: { ...green, reused: null } } }));
  assert.equal(scope(), null, 'a whole suite run names no reuse');
});

// Bug this guards (#2690): the newest full test run showed no time, so a run that ended with no result 18 days ago
// kept its error chip and "Did not run on" every day, as if it were a current error. Now each newest-run line says its
// age; an error run over 24 hours old is a muted line with no chip; a recent error and a red run of any age keep theirs.
test('v2 Push & Checks: an old full test run with no result is a muted line with its age; a recent one and a red run keep their chip', () => {
  const w = control(), MIN = 60000, H = 60 * MIN, DAY = 24 * H;
  const lost = { time: iso(T0 - 18 * DAY), id: '0123456789ab', kind: 'run', push: false, sha: A, state: 'error', exit: null, pushed: null, cases: [],
    reason: 'the run ended without a result: its process is gone, and it left its running marker' };
  const box = () => part(w, 'full-test').querySelector('.board-push-last');
  // The project's snapshot time (its readAt) is the page's clock (T0) unless a case moves it; the page's time is 2 min
  // later, as the live feed can date it, so a cutoff read at the page's time shows apart from one read at readAt.
  const ft = (last, read = T0) => {
    const d = data({ fullTest: { command: true, why: null, running: null, last } });
    d.panels.board.data.readAt = iso(read);
    return { ...d, updatedAt: iso(read + 2 * MIN) };
  };
  deliver(w, ft(lost));
  assert.equal(box().querySelector('.chip'), null, `an error run 18 days old (time ${lost.time}) shows no chip: ${box().outerHTML}`);
  assert.equal(box().querySelector('.board-from').textContent, `The last full test, 18 days ago, ended without a result: ${lost.reason}`,
    `an error run 18 days old (time ${lost.time}) is a muted line with its age`);
  const recent = { ...lost, time: iso(T0 - 2 * H) };
  next(w, ft(recent));
  assert.equal(box().querySelector('.chip').textContent, 'error', `an error run 2 hours old (time ${recent.time}) keeps its chip`);
  assert.match(box().querySelector('.board-push-head').textContent, /^Did not run on aaaaaaaaaaaa: the run ended without a result.* 2 h 00 min ago$/,
    `an error run 2 hours old (time ${recent.time}) says its age`);
  // A record with no time has no age to judge: it keeps its chip, and its line says no "time not read".
  next(w, ft({ ...lost, time: null }));
  assert.equal(box().querySelector('.chip').textContent, 'error', 'an error run with time null keeps its chip');
  assert.equal(box().querySelector('.board-push-head').textContent, `Did not run on aaaaaaaaaaaa: ${lost.reason}`, `an error run with time null shows no age: ${box().outerHTML}`);
  const red = { ...RED, time: iso(T0 - 18 * DAY) };
  next(w, ft(red));
  assert.equal(box().querySelector('.chip').textContent, 'failed', `a red run 18 days old (time ${red.time}) keeps its chip: only a run with no result goes muted`);
  assert.match(box().querySelector('.board-push-head').textContent, / 18 d 0 h ago$/, `a red run 18 days old (time ${red.time}) says its age`);
  // Every newest-run line says its age, a passed and a flaky one too.
  for (const state of ['passed', 'flaky']) {
    const run = { ...RED, state, cases: state === 'flaky' ? [RED.cases[1]] : [], pushed: { ok: true, reason: null }, time: iso(T0 - 3 * H) };
    next(w, ft(run));
    assert.match(box().querySelector('.board-push-head').textContent, / 3 h 00 min ago$/, `a ${state} run 3 hours old (time ${run.time}) says its age`);
  }
  // Bug: the cutoff read the page's time, 2 min after the project's snapshot, so a run 23 h 59 min old at that
  // snapshot lost its chip 2 min early.
  const edge = { ...lost, time: iso(T0 - DAY + MIN) };
  next(w, ft(edge));
  assert.equal(box().querySelector('.chip').textContent, 'error', `an error run 23 h 59 min before the project's readAt (time ${edge.time}) keeps its chip`);
  // Bug: a snapshot that changed only its readAt drew nothing, so the chip stayed past the cutoff, and a muted line
  // kept its first day count.
  next(w, ft(edge, T0 + 2 * MIN));
  assert.equal(box().querySelector('.chip'), null, `an error run (time ${edge.time}) read 24 h 01 min after it, with only readAt changed, loses its chip`);
  assert.match(box().querySelector('.board-from').textContent, /^The last full test, 1 day ago, ended without a result: /, `an error run (time ${edge.time}) 1 day old is muted`);
  next(w, ft(edge, T0 + DAY + 2 * MIN));
  assert.match(box().querySelector('.board-from').textContent, /^The last full test, 2 days ago, /, `an error run (time ${edge.time}) read a day later, with only readAt changed, counts 2 days`);
});

// Needs you as v2's Action Dock shows it, on a page with Needs you alone.
const needsPage = (d) => { const w = v2({ list: ['needs'] }); deliver(w, d); return w; };

// Bugs this guards: a push that failed its check reached the owner only after a retry failed too, and Needs you then
// said the loop pushes again by itself, which it does not until a fix lands on main. It is listed at its first failure
// (the snapshot's push item with check) with the check's name, its failing lines, and what moves it on.
test('v2 Needs you: a push that failed its check names the check, shows its failing lines and says a fix on main moves it on', () => {
  const d = full();
  d.panels.needs.data.cards.blocked.push({ repo: 'sample', card: 'c9-15', issue: 15, title: 'Pay page', since: '2026-11-14T08:00:00Z', push: true, check: 'typecheck-web',
    reason: 'push blocked: typecheck-web failed after #15; a retry fails the same way, so the push waits for a fix to land on main; not pushed: #15',
    tail: "exit 1 (124 is the 600s timeout): web/pay.ts(3,7): error TS2322: Type 'string' is not assignable to type 'number'.\npush-checks: FAILED typecheck-web\nerror: failed to push some refs to 'origin'" });
  const w = needsPage(d);
  const item = shown(w, 'needs').querySelector('li[data-key="blocked:c9-15"]');
  // Issue 407: it leads with one plain sentence; the reason as recorded is shown whole, with no tap (no hover on a phone).
  assert.equal(item.querySelector('.why-said').textContent, 'Push refused: the check typecheck-web failed');
  assert.equal(item.querySelector('.why-block details'), null, 'the whole reason is shown, not folded');
  assert.match(item.querySelector('.why-block .why-full').textContent, /^push blocked: typecheck-web failed after #15; a retry fails the same way/);
  assert.deepEqual(Array.from(item.querySelectorAll('.output-fails li'), (x) => x.textContent), [
    "exit 1 (124 is the 600s timeout): web/pay.ts(3,7): error TS2322: Type 'string' is not assignable to type 'number'.", 'push-checks: FAILED typecheck-web', "error: failed to push some refs to 'origin'"]);
  // Review finding E13: with Auto-push landed cards off the loop does not push after the fix (owed(), conveyor/lib/push.sh),
  // and the row does not read the rule, so the hint names both cases, not an automatic push alone.
  assert.equal(item.querySelector('.hint').textContent, 'Land a fix for typecheck-web on main. It does not retry until main moves. Then Conveyor pushes again by itself if Auto-push landed cards is on. If it is off, use Push now.');
  assert.equal(item.querySelector('button[data-act="retry"]'), null, 'its card has landed: nothing to retry');
});

// Bug this guards: with the push's fix card landed (fix.state landed: the engine lists it while Auto-push landed cards
// is off or Conveyor is stopped), Needs you still told the owner to land a fix that is on main, beside a Last push row
// that says the fix landed.
test('v2 Needs you: a push that failed its check, with its fix card landed, sends the owner to Push now, not to land a fix', () => {
  const d = full();
  d.panels.needs.data.cards.blocked.push({ repo: 'sample', card: 'c9-15', issue: 15, title: 'Pay page', since: '2026-11-14T08:00:00Z', push: true, check: 'typecheck-web',
    fix: { card: 'c9-0', state: 'landed', needsYou: true },
    reason: 'push blocked: typecheck-web failed after #15. Its fix card c9-0 landed, and the rule Push when a card lands is off: push main with Push now. Not pushed: #15' });
  const w = needsPage(d);
  const hint = shown(w, 'needs').querySelector('li[data-key="blocked:c9-15"] .hint');
  // Board facts as parts: the check is code with the chip "on main", the fix card a card chip with the chip "landed".
  assert.deepEqual(Array.from(hint.querySelectorAll('.fact-row > *'), (x) => [x.localName, x.className, x.textContent]), [
    ['span', 'fact-label', 'The fix for'], ['code', 'why-code fact-test', 'typecheck-web'], ['span', 'chip chip-ok', 'on main'],
    ['span', 'fact-label', 'Fix card'], ['span', 'fact-id fact-card', 'c9-0'], ['span', 'chip chip-ok', 'landed']], hint.outerHTML);
  assert.equal(hint.lastChild.textContent, ' Conveyor does not push it by itself while Auto-push landed cards is off or Conveyor is stopped. Use Push now.');
});

// Health with the Board checkout 3 commits ahead of origin/main, on one machine: its own project (the steered record,
// belt) has a card landing to push, and the Board shows another project (sample).
function ahead({ unpushed = [{ card: 'c4-9', issue: 9, since: '2026-11-14T07:00:00Z' }] } = {}) {
  const d = data(), hd = d.panels.health.data;
  hd.host = { ...hd.host, local: true };
  hd.records = [{ ...hd.records[0], steered: false }, { ...hd.records[0], repo: 'belt', steered: true, unpushed, fullTest: { command: true, why: null, running: null, last: null } }];
  hd.update = { checkedAt: '2026-11-14T08:00:00Z', head: 'bbbbbbbbbbbb', error: 'main has 3 commit(s) that origin/main does not; it is left as it is', ahead: 3, moved: null };
  return d;
}
const codeRow = (w) => panel(w, 'health').querySelector('dt[data-check="Dashboard code"]').nextElementSibling;

// Bug this guards (#2014): with main ahead of origin/main, Health's Dashboard code row said so only as the raw error,
// with no count a person reads at once and no way to push from there. With ahead it says the count in words, and has
// Push landed and Push now as Push & Checks has them: each posts only on a second click, and forgets the first one
// after a while. Also caught: they pushed the project the Board shows, not the checkout's own (belt); a first click on
// Push & Checks' Push now armed Health's copy, so one Health click pushed; a refusal showed in another panel, not in
// Health; and with no card landing to push (a commit made by hand, which push-now refuses) the row still offered them.
test('v2 Health: Dashboard code row with main 3 commits ahead says so, and Push landed and Push now post on a second click', async () => {
  const w = health();
  const d = ahead();
  deliver(w, d);
  const row = () => codeRow(w);
  assert.match(row().textContent, /main has 3 commits that origin\/main does not\. The Board updates itself after they are pushed\./);
  assert.ok(!row().textContent.includes('commit(s)'), 'the count replaces the raw error');
  assert.deepEqual(await sent(w, () => act(row(), 'push-landed').click()), [], 'the first click of Push landed only asks');
  assert.equal(act(row(), 'push-landed').textContent, 'Click again to run the full suite, then push', 'the row shows the second click it waits for');
  assert.deepEqual(await sent(w, () => act(row(), 'push-landed').click()), [{ action: 'full-test', args: ['push'], repo: 'belt' }], 'it pushes the checkout\'s project, not the one the Board shows');
  assert.equal(act(row(), 'push-landed').textContent, 'Push landed', 'once sent, it no longer asks for a second click');
  assert.match(row().textContent, /Done\. The Board shows it in about a minute\./, 'the answer shows in Health');
  // Push & Checks is another view: shown() opens it as a user does, then Health's view again.
  const board = shown(w, 'board-push').querySelector('[data-push="landed"]');
  assert.deepEqual(await sent(w, () => act(board, 'push-now').click()), [], 'Push & Checks\' Push now only asks');
  shown(w, 'health');
  assert.deepEqual(await sent(w, () => act(row(), 'push-now').click()), [], 'Health\'s Push now is not armed by Push & Checks\' first click');
  later(w);
  assert.equal(act(row(), 'push-now').textContent, 'Push now', 'the first click is forgotten after a while');
  assert.deepEqual(await sent(w, () => act(row(), 'push-now').click()), [], 'so the next click is a first one again');
  w.reply = { ok: false, status: 409, text: () => Promise.resolve('a release run is under way') };
  assert.deepEqual(await sent(w, () => act(row(), 'push-now').click()), [{ action: 'push-now', args: [], repo: 'belt' }]);
  assert.match(row().textContent, /Not done: .*release run is under way/, 'the refusal shows in Health');
  d.panels.health.data.records[1].unpushed = [];
  next(w, d);
  assert.match(row().textContent, /main has 3 commits/);
  assert.deepEqual(['push-landed', 'push-now'].map((a) => act(row(), a)), [null, null], 'no push button with no card landing to push');
  assert.match(panel(w, 'health').textContent, /Push main to origin\/main by hand/);
  d.panels.health.data.update = { ...d.panels.health.data.update, error: 'a merge is in progress in the checkout; it is left as it is', ahead: null };
  d.panels.health.data.records[1].unpushed = [{ card: 'c4-9', issue: 9, since: '2026-11-14T07:00:00Z' }];
  next(w, d);
  assert.match(row().textContent, /a merge is in progress in the checkout; it is left as it is/);
  assert.deepEqual(['push-landed', 'push-now'].map((a) => act(row(), a)), [null, null], 'no push button for a reason a push does not fix');
});

// Bug this guards: Health drew the buttons only once a Board panel had been drawn, so with Pause and stop, Held and
// queued issues and Push and tests folded the row named buttons it did not show. Folded, not only out of view: v2
// hides a panel of another view (data-ct-off) but still draws it, so out of view alone would not catch the bug.
test('v2 Health: the Dashboard code row has its push buttons with each Board panel folded, and they post', async () => {
  const layout = { order: OVERVIEW_IDS, sizes: OVERVIEW_SIZES, lengths: {}, collapsed: OVERVIEW_CLOSED.concat('board-loop', 'board', 'board-push'), hidden: [] };
  const w = v2({ query: HEALTH, store: { [STORE]: JSON.stringify({ tabs: { overview: layout } }) } });
  deliver(w, ahead());
  assert.equal(pushP(w).querySelector('[data-push]'), null, 'Push and tests is folded, so not drawn');
  assert.deepEqual(await sent(w, () => act(codeRow(w), 'push-now').click()), []);
  assert.deepEqual(await sent(w, () => act(codeRow(w), 'push-now').click()), [{ action: 'push-now', args: [], repo: 'belt' }]);
});

// Bug this guards: Health drew the buttons only for one project shown, not under All projects.
test('v2 Health: the Dashboard code row has its push buttons under All projects', async () => {
  const w = health();
  const d = ahead();
  d.panels.machine.data.repos = ['sample', 'belt'];
  deliver(w, d);
  assert.deepEqual(await sent(w, () => act(codeRow(w), 'push-landed').click()), []);
  assert.deepEqual(await sent(w, () => act(codeRow(w), 'push-landed').click()), [{ action: 'full-test', args: ['push'], repo: 'belt' }]);
});

// Bug this guards: with Show at another project (?project=sample), the filter cut Health's records to that project's,
// so the Board checkout's own (steered) record was gone: the row kept the count but lost both buttons, and told the
// owner to push main by hand while a landing waited. Push landed is checked too: Push now alone passed with Push landed
// lost at that Show.
test('v2 Health: the Dashboard code row has its push buttons with Show at another project, and they push the checkout\'s own', async () => {
  const w = v2({ query: `${HEALTH}&project=sample` });
  const d = ahead();
  d.panels.machine.data.repos = ['sample', 'belt'];
  deliver(w, d);
  assert.match(codeRow(w).textContent, /main has 3 commits that origin\/main does not\./);
  assert.doesNotMatch(panel(w, 'health').textContent, /Push main to origin\/main by hand/);
  assert.deepEqual(await sent(w, () => act(codeRow(w), 'push-landed').click()), []);
  assert.deepEqual(await sent(w, () => act(codeRow(w), 'push-landed').click()), [{ action: 'full-test', args: ['push'], repo: 'belt' }]);
  assert.deepEqual(await sent(w, () => act(codeRow(w), 'push-now').click()), []);
  assert.deepEqual(await sent(w, () => act(codeRow(w), 'push-now').click()), [{ action: 'push-now', args: [], repo: 'belt' }]);
});

// Bug this guards (#2014): Health's Last push row said that landed cards wait for a push, and sent the owner to Push
// landed on another panel. Each project's row now has Push landed and Push now for that project, each posting on a
// second click. Also caught: one click armed every Health copy (another project's row, the Dashboard code row), so a
// click on another row pushed; and the answer showed in the wrong row.
test('v2 Health: the Last push row of each project has Push landed and Push now, armed apart from every other row', async () => {
  const w = health();
  const d = ahead(), recs = d.panels.health.data.records;
  Object.assign(recs[0], { unpushed: [{ card: 'c1-7', issue: 7, since: '2026-11-14T07:00:00Z' }], fullTest: { command: true, why: null, running: null, last: null } });
  deliver(w, d);
  const last = (repo) => panel(w, 'health').querySelector(`dt[data-check="Last push (${repo})"]`).nextElementSibling;
  assert.match(last('sample').querySelector('.check-next').textContent, /If Auto-push landed cards is off, click Push landed or Push now, then click again\.$/);
  assert.deepEqual(await sent(w, () => act(last('sample'), 'push-landed').click()), [], 'the first click only asks');
  assert.equal(act(last('sample'), 'push-landed').textContent, 'Click again to run the full suite, then push');
  assert.deepEqual([act(last('belt'), 'push-landed'), act(codeRow(w), 'push-landed')].map((b) => b.textContent), ['Push landed', 'Push landed'], 'no other row is armed');
  assert.deepEqual(await sent(w, () => act(last('sample'), 'push-landed').click()), [{ action: 'full-test', args: ['push'], repo: 'sample' }]);
  assert.match(last('sample').textContent, /Done\. The Board shows it in about a minute\./, 'the answer shows in the row clicked');
  assert.ok(!/Done\./.test(codeRow(w).textContent) && !/Done\./.test(last('belt').textContent), 'and in no other row');
  assert.deepEqual(await sent(w, () => act(last('belt'), 'push-now').click()), []);
  assert.deepEqual(await sent(w, () => act(last('belt'), 'push-now').click()), [{ action: 'push-now', args: [], repo: 'belt' }]);
});

// Health with one project shown (as Show at one project gives it): its Last push row is "Last push", with no project
// in its name, and repo has a card landing to push.
function oneShown(repo, fullTest = { command: true, why: null, running: null, last: null }) {
  const d = ahead(), hd = d.panels.health.data;
  hd.records = [{ ...hd.records[1], repo, steered: false, fullTest }];
  return d;
}
const lastRow = (w) => panel(w, 'health').querySelector('dt[data-check="Last push"]').nextElementSibling;

// Bug this guards: with Show at one project, each project's row is "Last push", so the draw for another project kept
// the first one's armed Push now (ctx.patch keeps an armed button as it is), and the next click pushed the first one.
test('v2 Health: a Last push Push now armed for one project is not kept when Show turns to another', async () => {
  const w = health();
  deliver(w, oneShown('sample'));
  assert.deepEqual(await sent(w, () => act(lastRow(w), 'push-now').click()), [], 'the first click only asks');
  next(w, oneShown('belt'));
  assert.equal(act(lastRow(w), 'push-now').textContent, 'Push now', "the other project's button is not armed");
  assert.deepEqual(await sent(w, () => act(lastRow(w), 'push-now').click()), [], 'its first click only asks');
  assert.deepEqual(await sent(w, () => act(lastRow(w), 'push-now').click()), [{ action: 'push-now', args: [], repo: 'belt' }]);
});

// Bug this guards: the Last push row's Next step said to click Push landed or Push now while the buttons it named
// were greyed: a full run under way greys both, and with no full suite set up only Push now works.
for (const [kind, fullTest, said] of [
  ['a full run under way', { command: true, why: null, running: { sha: 'c'.repeat(40) }, last: null }, /If Auto-push landed cards is off, use Push landed or Push now when the row no longer says why they cannot work\.$/],
  ['no full suite set up', { command: false, why: 'test.full', running: null, last: null }, /If Auto-push landed cards is off, click Push now, then click again\.$/],
]) {
  test(`v2 Health: with ${kind}, the Last push Next step names only the push buttons that can work`, () => {
    const w = health();
    deliver(w, oneShown('sample', fullTest));
    assert.match(lastRow(w).querySelector('.check-next').textContent, said);
  });
}

// Bug this guards: a failing push whose fix card is not on main yet said "If it is off, use Push now." with no Push now
// in the row; and once the fix card landed with Auto-push landed cards off (conveyor/tests/pushblockfix.test.sh), the row
// dropped both buttons and said Conveyor pushes it next, though with the rule off it waits for Push now.
for (const state of ['build', 'landed']) {
  test(`v2 Health: a failing push whose fix card is at ${state} has the push buttons in its row`, async () => {
    const w = health();
    const d = oneShown('sample');
    Object.assign(d.panels.health.data.records[0], { pushFailingSince: '2026-11-14T07:50:00Z', pushError: { reason: 'exit 1', kind: 'check', check: 'typecheck-web', fix: { card: 'c9-0', state, needsYou: false } } });
    deliver(w, d);
    assert.match(lastRow(w).querySelector('.check-next').textContent, /If it is off, click Push landed or Push now, then click again\.$/);
    assert.deepEqual(await sent(w, () => act(lastRow(w), 'push-now').click()), []);
    assert.deepEqual(await sent(w, () => act(lastRow(w), 'push-now').click()), [{ action: 'push-now', args: [], repo: 'sample' }]);
  });
}

// Bug this guards: with Auto-push landed cards off, the engine marks the landed fix card needsYou true (pushError.fix in
// conveyor/lib/views.sh), and the row told the owner the push waits until a fix lands, though it is on main already.
test('v2 Health: a failing push whose fix card landed with Auto-push landed cards off says it landed, not that a fix must land', () => {
  const w = health();
  const d = oneShown('sample');
  Object.assign(d.panels.health.data.records[0], { pushFailingSince: '2026-11-14T07:50:00Z', pushError: { reason: 'exit 1', kind: 'check', check: 'typecheck-web', fix: { card: 'c9-0', state: 'landed', needsYou: true } } });
  deliver(w, d);
  const said = lastRow(w).querySelector('.check-next').textContent;
  assert.doesNotMatch(said, /waits until a fix lands/);
  assert.match(said, /fix card c9-0 landed\..*If it is off, click Push landed or Push now, then click again\.$/);
});

// Bug this guards (review finding E1): with Conveyor stopped (loop false), the engine marks the landed fix needsYou
// true and no loop pushes it (owed() runs only in the loop, conveyor/lib/push.sh), yet the row said Conveyor pushes it
// next if Auto-push landed cards is on.
test('v2 Health: a failing push whose fix card landed while Conveyor is stopped sends the owner to the push buttons', () => {
  const w = health();
  const d = oneShown('sample');
  Object.assign(d.panels.health.data.records[0], { loop: false, state: 'stopped', pushFailingSince: '2026-11-14T07:50:00Z', pushError: { reason: 'exit 1', kind: 'check', check: 'typecheck-web', fix: { card: 'c9-0', state: 'landed', needsYou: true } } });
  deliver(w, d);
  const said = lastRow(w).querySelector('.check-next').textContent;
  assert.doesNotMatch(said, /Conveyor pushes it next/, `loop false, fix landed: ${said}`);
  assert.equal(said, "Next: Conveyor's fix card c9-0 landed. Conveyor is not running, so it does not push it. To push it, click Push landed or Push now, then click again.");
});
