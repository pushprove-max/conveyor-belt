// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests › File Explorer (index.html): the debug runs (parts/tests-debug.js). Debug on a case of a
// file's Failures or flaky list opens the "Debug a case" box, whose Start sends testaction debug; the Debug run box
// shows each debugger's report side by side, with its Evidence lines as the server compared them against main, and File
// this fix, Full report, Stop and Stop all. Shared setup: dashboard-view.helpers.mjs (TA.snap(): the three files of TESTS
// with the Tests model claude · claude-sonnet-5-5 · medium, the CLIs claude and codex, and the flaky case mergeclean
// kept off; fail(): one failed step) and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { css, deliver, next, settle, act, cases, iso, TA, fail, T0 } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { MERGE, rec, snap, tp, opened, open, pick, reply } = TA;
const page = () => v2({ query: '?tab=tests&view=explorer' });
const R = '0123456789ab', B = 'abcdef012345', OLD = 'fedcba987654', SHA = 'c'.repeat(40);
const REPORT = ['Cause: two cases share `merge.lock`', 'Evidence:', 'conveyor/lib/merge.sh:12 takes the lock', 'conveyor/tests/merge.test.sh:40 starts both',
  'Fault: test', 'Runs: before: 9 of 20 failed; after: 10 of 10 passed', 'Fix:', 'see the diff'].join('\n');
const DIFF = 'diff --git a/conveyor/tests/merge.test.sh b/conveyor/tests/merge.test.sh\n+\tlock=$(mktemp)\n';
const dbg = (o) => rec({ action: 'debug', case: 'mergeclean', round: R, commit: SHA, limit: 2700, state: 'done', end: iso(Date.now()), ...o });
// A round of two debuggers that ended (the second's report has no Evidence, Fault or Runs), and an earlier round.
const ROUND = [dbg({ id: R, asked: 1, effort: 'high', text: REPORT }), dbg({ id: B, asked: 2, cli: 'codex', model: 'gpt-6.1-sol', effort: 'high', text: 'Cause: a timing race\nFix:\nnone' }),
  dbg({ id: OLD, round: OLD, asked: 0, case: 'mergewait', start: iso(Date.now() - 86400000), text: REPORT })];
// What GET debug gives for the round R: main 2 commits past its commit, the first line of its evidence the same on main.
const DETAIL = { round: R, commit: SHA, main: 'd'.repeat(40), moved: 2, debuggers: [
  { id: R, text: REPORT, diff: DIFF, diffCut: false, evidence: [{ path: 'conveyor/lib/merge.sh', line: 12, at: 'same' }, { path: 'conveyor/tests/merge.test.sh', line: 40, at: 'changed' }] },
  { id: B, text: 'Cause: a timing race\nFix:\nnone', diff: null, diffCut: false, evidence: [] }] };
// The snapshot: merge.test.sh with a flaky failure of mergeclean, and the actions acts.
function snapOf(acts) {
  const d = snap({ acts });
  d.panels.tests.data.tests.files.find((x) => x.file === MERGE).failures = [fail(509, 1, 'flaky', ['mergeclean'])];
  return d;
}
// snapOf(acts) with GET debug answering detail for R; its row open.
async function show(acts = [], detail = DETAIL) {
  const d = snapOf(acts);
  const w = page();
  w.debugBody = (url) => (url === `debug?repo=sample&round=${R}` ? detail : { ...DETAIL, round: OLD, moved: 0 });
  deliver(w, d);
  open(w, MERGE);
  await settle();
  return w;
}
const words = (els) => Array.from(els, (x) => x.textContent);
const tones = (els) => Array.from(els, (x) => x.className);
const runBox = (w) => opened(w, MERGE).querySelector('.tests-debug-run');

// Bugs it guards: a failing or flaky case that could only be quarantined or filed, never debugged; a box with no
// Tests model in its first row, with a CLI that cannot write (or one not installed), more than 3 debuggers, or a Start
// that sent other values than the rows show, or a list of files in place of the case.
test('v2 Tests debug: Debug on a case line opens Debug a case under its list; Start sends testaction debug with the rows', async () => {
  const w = await show();
  const flakyLine = opened(w, MERGE).querySelector('.tests-flaky');
  act(flakyLine, 'debug-case').click();
  let ask = opened(w, MERGE).querySelector('.tests-debug-ask');
  assert.ok(ask && ask.previousElementSibling.classList.contains('tests-flaky'), 'Debug on a flaky case opens the box under the flaky list');
  const line = opened(w, MERGE).querySelector('.tests-fail-list .tests-fail');
  assert.equal(act(line, 'debug-case').dataset.case, 'mergeclean');
  act(line, 'debug-case').click();
  ask = opened(w, MERGE).querySelector('.tests-debug-ask');
  assert.ok(ask.parentElement.classList.contains('tests-failures'), 'Debug on a failure opens the box under the Failures list, and only there');
  assert.equal(opened(w, MERGE).querySelectorAll('.tests-debug-ask').length, 1);
  const rows = () => Array.from(opened(w, MERGE).querySelectorAll('.tests-debug-row'));
  const vals = (r) => ['debug-cli', 'debug-model', 'debug-effort'].map((a) => act(r, a).value);
  assert.deepEqual(rows().map(vals), [['claude', 'claude-sonnet-5-5', 'medium']], 'the first row is the Tests model');
  assert.deepEqual(words(act(rows()[0], 'debug-cli').options), ['claude', 'codex'], 'the CLIs installed that a debugger runs on');
  assert.deepEqual(words(act(rows()[0], 'debug-model').options), ['claude-sonnet-5-5', 'claude-opus-5-5']);
  assert.deepEqual(words(act(rows()[0], 'debug-effort').options), ['low', 'medium', 'high']);
  act(opened(w, MERGE), 'debug-add').click();
  act(opened(w, MERGE), 'debug-add').click();
  assert.equal(rows().length, 3);
  assert.equal(act(opened(w, MERGE), 'debug-add'), null, 'no 4th debugger');
  pick(act(rows()[1], 'debug-cli'), 'codex');
  assert.deepEqual(vals(rows()[1]), ['codex', 'gpt-6.1-sol', 'high'], 'a CLI picked takes its own first model and an effort it has');
  act(rows()[2], 'debug-remove').click();
  pick(act(rows()[0], 'debug-effort'), 'high');
  w.reply = reply(`${R}\n${B}`);
  act(opened(w, MERGE), 'debug-start').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'testaction', args: ['debug', MERGE, 'mergeclean', 'claude:claude-sonnet-5-5:high', 'codex:gpt-6.1-sol:high'], repo: 'sample' } }]);
  assert.equal(opened(w, MERGE).querySelector('.tests-debug-ask'), null, 'started, the box closes');
});

// Bug it guards: a Tests model the CLI does not list shown as the list's first model, while Start sent the one typed.
test('v2 Tests debug: a Tests model its CLI does not list shows typed in its row, and Start sends it', async () => {
  const d = snap({ model: { cli: 'claude', model: 'claude-own-1', effort: 'low' } });
  d.panels.tests.data.tests.files.find((x) => x.file === MERGE).failures = [fail(509, 1, 'flaky', ['mergeclean'])];
  const w = page();
  deliver(w, d);
  act(open(w, MERGE).querySelector('.tests-fail-list'), 'debug-case').click();
  const m = act(opened(w, MERGE).querySelector('.tests-debug-row'), 'debug-model');
  assert.deepEqual([m.tagName, m.value], ['INPUT', 'claude-own-1']);
  w.reply = reply(R);
  act(opened(w, MERGE), 'debug-start').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((x) => x.body.args), [['debug', MERGE, 'mergeclean', 'claude:claude-own-1:low']]);
});

// Bugs it guards: reports that cannot be told apart or compared; an Evidence line told as current though main changed
// it since the run (or the run's age not shown); a report missing a heading shown as if whole; a new colour or button
// kind of its own in place of the Board's chips and buttons; an earlier run that cannot be shown again.
test('v2 Tests debug: a finished round shows each report\'s chips, its Evidence lines against main, Main moved and the headings missing', async () => {
  const w = await show(ROUND);
  assert.deepEqual(w.debugAsks, [`debug?repo=sample&round=${R}`]);
  const run = runBox(w);
  assert.equal(run.dataset.round, R, 'the newest round shows');
  assert.equal(run.querySelector('.tests-debug-moved').textContent, 'Main moved 2 commits since this run');
  assert.ok(run.querySelector('.tests-debug-moved .chip').classList.contains('chip-warn'));
  const [one, two] = run.querySelectorAll('.tests-debug-col');
  const chips = one.querySelectorAll('.tests-box-head > .chip');
  assert.deepEqual(words(chips), ['claude · claude-sonnet-5-5 · high', 'Done', 'fault in the test', 'fix: 10 of 10 passed', 'before: 9 of 20 failed']);
  assert.deepEqual(tones(chips), ['chip chip-info', 'chip chip-ok', 'chip chip-warn', 'chip chip-ok', 'chip chip-quiet']);
  assert.equal(one.querySelector('.tests-md code').textContent, 'merge.lock', 'text in backticks is a code span');
  const ev = one.querySelectorAll('.tests-debug-ev');
  // Bug it guards too: an Evidence line shown as its path:line alone once compared, what it says of the line lost.
  assert.deepEqual(words(ev), ['matches main conveyor/lib/merge.sh:12 takes the lock', 'changed on main conveyor/tests/merge.test.sh:40 starts both']);
  assert.deepEqual(Array.from(ev, (x) => x.querySelector('.chip').className), ['chip chip-ok', 'chip chip-warn']);
  assert.equal(one.querySelector('.tests-debug-gap'), null, 'a whole report has no heading missing');
  assert.deepEqual(words(two.querySelectorAll('.tests-debug-gap')), ['the report has no Evidence', 'the report has no Fault', 'the report has no Runs']);
  assert.ok(Array.from(two.querySelectorAll('.tests-debug-gap .chip')).every((c) => c.classList.contains('chip-warn')));
  for (const c of run.querySelectorAll('.chip')) assert.match(c.className, /^chip chip-(ok|warn|bad|info|quiet)$/, c.textContent);
  for (const b of run.querySelectorAll('button')) assert.match(b.className, /^btn btn-(primary|quiet)$/, b.textContent);
  // Bug it guards: a round read once kept its compare after main moved, as nothing of the round changed.
  const later = { ...DETAIL, moved: 3, debuggers: [{ ...DETAIL.debuggers[0], evidence: DETAIL.debuggers[0].evidence.map((x) => ({ ...x, at: 'changed' })) }, DETAIL.debuggers[1]] };
  w.debugBody = (url) => (url === `debug?repo=sample&round=${R}` ? later : { ...DETAIL, round: OLD, moved: 0 });
  const timers = w.timeouts.splice(0);  // the read's draw a minute on among them, run below when its time comes
  next(w, snapOf([...ROUND, rec({ id: '0000000000ee', action: 'explain' })]));
  await settle();
  assert.equal(w.debugAsks.length, 1, 'a draw within a minute of the read asks again for nothing');
  // A minute on, with no new snapshot (nothing of the round changed): the read's timer draws, and the round is read again.
  w.clock += 60000;
  timers.forEach((t) => t.fn());
  await settle();
  assert.equal(runBox(w).querySelector('.tests-debug-moved').textContent, 'Main moved 3 commits since this run', `read a minute on: ${w.debugAsks}`);
  assert.deepEqual(Array.from(runBox(w).querySelectorAll('.tests-debug-col')[0].querySelectorAll('.tests-debug-ev .chip'), (x) => x.textContent), ['changed on main', 'changed on main']);
  assert.deepEqual(words(runBox(w).querySelectorAll('.tests-debug-round [data-act="debug-round"]')).map((t) => t.split(' · ')[0]), ['mergeclean', 'mergewait']);
  runBox(w).querySelectorAll('[data-act="debug-round"]')[1].click();
  await settle();
  assert.equal(runBox(w).dataset.round, OLD, 'an earlier run shows when picked');
  assert.deepEqual(w.debugAsks, [`debug?repo=sample&round=${R}`, `debug?repo=sample&round=${R}`, `debug?repo=sample&round=${OLD}`]);
  assert.equal(runBox(w).querySelector('.tests-debug-moved'), null, 'no band when main is at its commit');
});

// Bugs it guards: File this fix filed with another title, without the report's evidence or its diff, or with a tab
// the server refuses in a line of the body; Full report that did not show the whole report and its diff; the round
// Start began not the one shown when a newer round (started from another tab) is on record.
test('v2 Tests debug: File this fix, on the round Start began, sends test-issue "Fix <case> in <file>" with the report and its diff; Full report shows both', async () => {
  const w = await show();
  act(opened(w, MERGE).querySelector('.tests-fail-list .tests-fail'), 'debug-case').click();
  w.reply = reply(`${R}\n${B}`);
  act(opened(w, MERGE), 'debug-start').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((x) => x.body.args.slice(0, 3)), [['debug', MERGE, 'mergeclean']]);
  const NEW = '0a0a0a0a0a0a';
  next(w, snapOf([...ROUND, dbg({ id: NEW, round: NEW, asked: 3, case: 'mergewait', start: iso(Date.now() + 60000), text: REPORT })]));
  await settle();
  assert.equal(runBox(w).dataset.round, R, 'the round Start answered shows, not the newest on record');
  const one = runBox(w).querySelector('.tests-debug-col');
  act(one, 'debug-full').click();
  const col = runBox(w).querySelector('.tests-debug-col');
  assert.match(col.textContent, /see the diff/);
  assert.equal(col.querySelector('pre.tests-box-text').textContent, DIFF);
  w.reply = reply('https://github.com/o/r/issues/900');
  act(col, 'debug-file').click();
  await settle();
  const [p] = w.posts.splice(0);
  assert.deepEqual([p.body.action, p.body.args[0], p.body.args[1]], ['test-issue', MERGE, `Fix mergeclean in ${MERGE}`]);
  const body = p.body.args[2];
  for (const part of ['Cause:\ntwo cases share `merge.lock`', 'Evidence:\nconveyor/lib/merge.sh:12 takes the lock\nconveyor/tests/merge.test.sh:40 starts both',
    'Fault: test', 'Runs: before: 9 of 20 failed; after: 10 of 10 passed', '```diff\ndiff --git a/conveyor/tests/merge.test.sh b/conveyor/tests/merge.test.sh\n+    lock=$(mktemp)\n']) {
    assert.ok(body.includes(part), `the body has ${JSON.stringify(part)}: ${body}`);
  }
  assert.ok(body.length <= 2500 && !body.includes('\t'), 'a body the server takes');
  assert.equal(act(runBox(w).querySelector('.tests-debug-col'), 'debug-file').textContent, 'Filed', 'filed once');
});

// Bug it guards: on a phone, Full report put a long `diff --git` line in a <pre> with no overflow rule, so the line ran
// past its column and scrolled the whole Tests table (.tests-scroll) and not the report's box. jsdom lays nothing out,
// so this renders Full report with ct-shell.css and reads the diff's computed overflow-x: auto lets the grid item of
// .tests-box (one column of minmax(0, 1fr)) shrink to the box and scroll there.
test('v2 Tests debug: Full report puts a long diff line in a box of its own that scrolls sideways', async () => {
  const LONG = `diff --git a/${'conveyor/tests/'.repeat(20)}merge.test.sh b/${'conveyor/tests/'.repeat(20)}merge.test.sh\n+x\n`;
  const w = await show(ROUND, { ...DETAIL, debuggers: [{ ...DETAIL.debuggers[0], diff: LONG }, DETAIL.debuggers[1]] });
  const st = w.document.createElement('style'); st.textContent = css; w.document.head.append(st);
  act(runBox(w).querySelector('.tests-debug-col'), 'debug-full').click();
  const pre = [...runBox(w).querySelectorAll('.tests-debug-col pre')].find((x) => x.textContent === LONG);
  assert.ok(pre, 'Full report shows the long diff in a <pre>');
  assert.ok(pre.parentElement.classList.contains('tests-box'), 'the diff sits in its report\'s .tests-box');
  assert.equal(w.getComputedStyle(pre).overflowX, 'auto', 'the long diff line scrolls in its own box');
});

// Bug it catches: a 200 whose body was lost after its headers marked nothing filed, as only the yes callback set it,
// so File this fix stayed enabled and a second click filed a second GitHub issue.
test('v2 Tests debug: File this fix whose 200 answer loses its body shows Filed and sends no second test-issue', async () => {
  const w = await show([dbg({ id: R, asked: 1, text: REPORT })]);
  w.reply = { ok: true, status: 200, headers: { get: () => null }, text: () => Promise.reject(new TypeError('network error')) };
  act(runBox(w).querySelector('.tests-debug-col'), 'debug-file').click();
  await settle();
  assert.equal(w.posts.splice(0).length, 1, 'one test-issue POST');
  const b = act(runBox(w).querySelector('.tests-debug-col'), 'debug-file');
  assert.deepEqual([b.textContent, b.disabled], ['Filed', true], 'File this fix, answered 200 with its body lost: Filed and off');
  b.click();
  await settle();
  assert.equal(w.posts.length, 0, 'a click of the Filed button after the lost-body 200 sends nothing');
});

// Bug it guards: an Evidence part longer than the body (30 lines of 90 characters, in the debugger's 80 lines) took
// the whole body at its cut, so the issue had no Fault, no Runs and no diff.
test('v2 Tests debug: File this fix keeps Fault, Runs and the diff when the Evidence part is long', async () => {
  const text = ['Cause: two cases share `merge.lock`', 'Evidence:', ...Array.from({ length: 30 }, (_, i) => `conveyor/lib/merge.sh:${i + 10} ${'x'.repeat(65)}`),
    'Fault: test', 'Runs: before: 9 of 20 failed; after: 10 of 10 passed', 'Fix:'].join('\n');
  const w = await show([dbg({ id: R, asked: 1, text })], { ...DETAIL, debuggers: [{ ...DETAIL.debuggers[0], text, evidence: [] }] });
  w.reply = reply('https://github.com/o/r/issues/901');
  act(runBox(w).querySelector('.tests-debug-col'), 'debug-file').click();
  await settle();
  const body = w.posts.splice(0)[0].body.args[2];
  for (const part of ['Evidence:\nconveyor/lib/merge.sh:10 ', ' [cut here]', '\nFault: test\n', '\nRuns: before: 9 of 20 failed; after: 10 of 10 passed\n', '```diff\ndiff --git a/conveyor/tests/merge.test.sh']) {
    assert.ok(body.includes(part), `the body has ${JSON.stringify(part)}: ${body}`);
  }
  assert.ok(body.length <= 2500 && body.endsWith('\n```'), `a whole body the server takes: ${body.length}`);
});

// Bug it catches: each part was cut to its share of the body even when the whole report and diff fit, so 12 Evidence
// lines of 90 characters (over its share of 875) were cut in an issue with room for all of them.
test('v2 Tests debug: File this fix keeps every Evidence line when the whole report and diff fit', async () => {
  const lines = Array.from({ length: 12 }, (_, i) => `conveyor/lib/merge.sh:${i + 10} ${'x'.repeat(65)}`);
  const text = ['Cause: two cases share `merge.lock`', 'Evidence:', ...lines, 'Fault: test', 'Runs: before: 9 of 20 failed; after: 10 of 10 passed', 'Fix:'].join('\n');
  const w = await show([dbg({ id: R, asked: 1, text })], { ...DETAIL, debuggers: [{ ...DETAIL.debuggers[0], text, evidence: [] }] });
  w.reply = reply('https://github.com/o/r/issues/903');
  act(runBox(w).querySelector('.tests-debug-col'), 'debug-file').click();
  await settle();
  const body = w.posts.splice(0)[0].body.args[2];
  assert.ok(lines.join('\n').length > 875, 'the Evidence is longer than its share');
  assert.ok(body.includes(`Evidence:\n${lines.join('\n')}\n`) && !body.includes('[cut here]'), `every Evidence line, uncut: ${body}`);
  assert.ok(body.length <= 2500 && body.endsWith('\n```'), `a whole body the server takes: ${body.length}`);
});

// Bug it guards: the issue had no Done-when section, so gh_write refused it (issueform(), conveyor/lib/issueform.sh);
// one put after the report would be hidden by a fence that the cut of a long Evidence part leaves open (here ~~~).
test('v2 Tests debug: File this fix files a Done-when section issueform reads, though a cut Evidence part leaves a fence open', async () => {
  const text = ['Cause: two cases share `merge.lock`', 'Evidence:', '~~~', ...Array.from({ length: 30 }, (_, i) => `conveyor/lib/merge.sh:${i + 10} ${'x'.repeat(65)}`), '~~~',
    'Fault: test', 'Runs: before: 9 of 20 failed; after: 10 of 10 passed', 'Fix:'].join('\n');
  const w = await show([dbg({ id: R, asked: 1, text })], { ...DETAIL, debuggers: [{ ...DETAIL.debuggers[0], text, evidence: [] }] });
  w.reply = reply('https://github.com/o/r/issues/902');
  act(runBox(w).querySelector('.tests-debug-col'), 'debug-file').click();
  await settle();
  const body = w.posts.splice(0)[0].body.args[2];
  assert.ok(body.includes('Evidence:\n~~~\n') && body.includes(' [cut here]'), `the Evidence part is cut with its fence open: ${body}`);
  assert.match(body, /\n## Done when\n- The case mergeclean fails no more for the cause below, and a test forces that cause\.\n\n## The debug report\n/);
  const form = spawnSync('bash', ['-c', '. "$1" && issueform "$2"', '_', fileURLToPath(new URL('../../../conveyor/lib/issueform.sh', import.meta.url)), body], { encoding: 'utf8' });
  assert.equal(form.status, 0, `issueform refused the File this fix body: ${form.stdout}${form.stderr}\n${body}`);
});

// Bugs it guards: a running debugger with no Stop, or Stop all that stopped one only, or another round's debugger.
test('v2 Tests debug: Stop stops one debugger, Stop all each running or queued one of the round', async () => {
  const w = await show([dbg({ id: R, asked: 1, state: 'running', end: null }), dbg({ id: B, asked: 2, state: 'queued', end: null }), dbg({ id: OLD, round: OLD, asked: 0, state: 'running', end: null, start: iso(Date.now() - 86400000) })]);
  const run = runBox(w);
  assert.ok(run.querySelector('.tests-debug-col progress.tests-progress'), 'a running debugger has its bar');
  for (const b of run.querySelectorAll('button')) assert.match(b.className, /^btn btn-(primary|quiet)$/, b.textContent);
  // Bug it guards: a running debugger's text frozen at the server's first read, not the snapshot's newer text.
  assert.ok(!run.querySelector('.tests-debug-col').textContent.includes('two cases share'), 'while it runs, its text is the snapshot\'s');
  w.reply = reply('stopped');
  act(run, 'debug-stop-all').click();
  await settle();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((x) => x.body.args), [['stop', R], ['stop', B]]);
  act(runBox(w).querySelectorAll('.tests-debug-col')[1], 'debug-stop').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((x) => x.body.args), [['stop', B]]);
});

// Bugs it guards (#2043): a Start that did not say how many debuggers it starts, and a box that did not say the run's
// limits (the debuggers of one Start, the time each may run, the test-action places they take) in the approved words,
// or took them from the Board and not the engine's (the snapshot's testActions.debug). The Tests seat offers 2 claude
// models here: the first line still says three, the engine's limit.
test('v2 Tests debug: Start names the count of debuggers, and the box says the engine\'s limits word for word', async () => {
  const w = await show();
  act(opened(w, MERGE).querySelector('.tests-fail-list .tests-fail'), 'debug-case').click();
  const ask = () => opened(w, MERGE).querySelector('.tests-debug-ask');
  assert.equal(act(ask(), 'debug-start').textContent, 'Start 1 debugger');
  assert.deepEqual(words(ask().querySelectorAll('.tests-debug-note')), ['Three debuggers at most. The lists are the models and efforts the Tests seat offers.',
    '45 min at most each. They take the 3 test-action places, so a Judge or Run waits until they end.']);
  assert.equal(ask().querySelectorAll('.tests-debug-row')[0].nextElementSibling.className, 'board-from tests-debug-note', 'the lines come under the debugger rows');
  act(ask(), 'debug-add').click();
  act(ask(), 'debug-add').click();
  assert.equal(act(ask(), 'debug-start').textContent, 'Start 3 debuggers');
  // Bug it guards too: the button's spoken name (aria-label) left out the count its text shows.
  assert.equal(act(ask(), 'debug-start').getAttribute('aria-label'), 'Start 3 debuggers on mergeclean');
  // Other limits on record read as the engine gives them; a snapshot with none says none, and offers one debugger.
  const d = snapOf([]);
  d.panels.tests.data.testActions.debug = { max: 2, limit: 600, places: 4 };
  next(w, d);
  assert.deepEqual(words(ask().querySelectorAll('.tests-debug-note')), ['Two debuggers at most. The lists are the models and efforts the Tests seat offers.',
    '10 min at most each. They take the 4 test-action places, so a Judge or Run waits until they end.']);
  delete d.panels.tests.data.testActions.debug;
  next(w, d);
  assert.equal(ask().querySelectorAll('.tests-debug-note').length, 0, 'no limits on record: no line with a made-up number');
});

// Bugs it guards (#2043): no way to read the fix in place, or a toggle whose count of lines or files is not the diff's;
// no word on what File this fix files. (The approved chips of this report are checked in the finished-round case.)
test('v2 Tests debug: "▸ Show the fix (14 lines, 1 file)" opens the 14-line diff in place', async () => {
  const FIX = ['diff --git a/conveyor/tests/merge.test.sh b/conveyor/tests/merge.test.sh', '--- a/conveyor/tests/merge.test.sh', '+++ b/conveyor/tests/merge.test.sh', '@@ -1,9 +1,10 @@',
    ...Array.from({ length: 10 }, (_, i) => (i === 4 ? '+\tlock=$(mktemp)' : ` line ${i}`))].join('\n') + '\n';
  const TWO = `${FIX}diff --git a/conveyor/lib/merge.sh b/conveyor/lib/merge.sh\n+x\n`;
  const w = await show(ROUND, { ...DETAIL, debuggers: [{ ...DETAIL.debuggers[0], diff: FIX }, { ...DETAIL.debuggers[1], diff: TWO }] });
  const col = (i) => runBox(w).querySelectorAll('.tests-debug-col')[i];
  assert.equal(act(col(0), 'debug-fix').textContent, '▸ Show the fix (14 lines, 1 file)');
  assert.equal(act(col(1), 'debug-fix').textContent, '▸ Show the fix (16 lines, 2 files)', 'files for more than one');
  assert.equal(col(0).querySelector('pre.tests-debug-fix'), null, 'closed until clicked');
  act(col(0), 'debug-fix').click();
  const pre = col(0).querySelector('pre.tests-debug-fix');
  assert.equal(pre.textContent.split('\n').length, 14, `the 14-line diff opens in place: ${pre.textContent}`);
  assert.equal(pre.textContent, FIX.trimEnd());
  assert.equal(act(col(0), 'debug-fix').getAttribute('aria-expanded'), 'true');
  // Bug it guards too: the toggle's spoken name (aria-label) left out "Show the fix" and its counts.
  assert.equal(act(col(0), 'debug-fix').getAttribute('aria-label'), 'Show the fix (14 lines, 1 file) of claude · claude-sonnet-5-5');
  assert.equal(col(1).querySelector('pre.tests-debug-fix'), null, 'only the clicked one opens');
  act(col(0), 'debug-fix').click();
  assert.equal(col(0).querySelector('pre.tests-debug-fix'), null, 'a second click closes it');
  assert.equal(runBox(w).querySelector('.tests-debug-cols').nextElementSibling.textContent, 'File this fix files a held issue with the fix and its evidence.');
});

// Bug it guards (#2043): Show the fix offered for a diff of only blank lines (or none, null), with a count of lines
// that is no fix.
test('v2 Tests debug: no Show the fix for an empty or missing diff', async () => {
  const w = await show(ROUND, { ...DETAIL, debuggers: [{ ...DETAIL.debuggers[0], diff: '\n\n' }, DETAIL.debuggers[1]] });
  assert.deepEqual(Array.from(runBox(w).querySelectorAll('.tests-debug-col'), (c) => act(c, 'debug-fix')), [null, null]);
});

// Bugs it guards (#2043): a running debugger that showed only "31:12 of 45:00", with no word that it runs and no line
// saying its report comes when it ends; a bar not at its share of the limit, or past the end of it.
test('v2 Tests debug: a debugger 31:12 into its run shows "running 31:12 of 45:00", a bar at 69% and No report yet', async () => {
  const w = await show([dbg({ id: R, asked: 1, state: 'running', end: null, start: iso(T0 - 1872000), text: '' }),
    dbg({ id: B, asked: 2, state: 'running', end: null, start: iso(T0 - 3000000), text: '' })]);
  const [one, two] = runBox(w).querySelectorAll('.tests-debug-col');
  assert.equal(one.querySelector('.tests-box-btns .board-from').textContent, 'running 31:12 of 45:00');
  const bar = one.querySelector('progress.tests-progress');
  assert.equal(Math.round((bar.value / bar.max) * 100), 69);
  assert.equal(one.querySelector('.tests-debug-none').textContent, 'No report yet. The report shows here when the debugger ends.');
  const over = two.querySelector('progress.tests-progress');
  assert.equal(over.value / over.max, 1, 'a debugger past its 45 minutes has a full bar, no more');
  assert.equal(runBox(w).querySelector('.tests-debug-note'), null, 'no File this fix line while none is done');
});
