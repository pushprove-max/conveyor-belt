// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Release view: the Release panel's states that its run record alone does not show plainly, on
// index.html's page in jsdom: a release refused over a failed suite, a full test run that passed on main's head, a version
// already released, the mode question on a box, Run suite again (issue 1430), and Release without tests. The panel's
// other cases are in dashboard-view.ct2-release.test.mjs. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, full, panel, act, settle, later, cases, countTiles } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// Each case reads the Release panel alone, at Live Floor > Release, the view that shows it (and opens it).
const page = () => v2({ list: ['release'], query: '?tab=overview&view=release' });
const HEAD = 'b'.repeat(40);
// The plugin: docs/releases/1.0.0.md on main and no tag yet; `run` its suite records, `rule` the control record's suiteMachine.
function data(runs, plugin = {}, rule = null) {
  const d = full();
  d.panels.release.data.records = [{ repo: 'plugin', url: 'https://github.com/example/plugin', suiteMachine: rule, suites: runs,
    release: { tag: null, count: 2, next: '1.0.0', notes: true, written: ['1.0.0'], head: HEAD, releases: true, commits: [], ...plugin } }];
  return d;
}
const RUN = { kind: 'release', version: '1.0.0', step: 'release-prep', sha: HEAD, since: '2026-11-14T08:00:00Z', moved: false, reasons: [] };
const card = (w) => panel(w, 'release').querySelector('[data-project="plugin"]');
const stepOf = (w, name) => card(w).querySelector(`[data-step="${name}"]`);
const sent = async (w, fn) => { fn(); await settle(); await settle(); return w.posts.splice(0).map((p) => p.body); };

// Bug it guards: release-prep keeps its failed suite (mode, failed, cases) on a release it refuses; the panel counted
// that record neither passed nor failed, so step 2 said "Not run" and Release anyway was gone.
test('v2 Release: a release refused over a failed suite: step 2 shows Failed in parallel, and Release anyway stays', () => {
  const w = page();
  const red = { sha: HEAD, files: ['conveyor/conveyor.test.sh'], cases: ['capwaittests'] };
  deliver(w, data([{ ...RUN, step: 'release', ended: '2026-11-14T08:25:00Z', state: 'refused', mode: 'parallel', failed: 1, cases: ['capwaittests'], red,
    reasons: ['the suite of 1.0.0 failed on bbbbbbbbbbbb'] }]));
  const s2 = stepOf(w, 'full-suite');
  assert.equal(s2.dataset.state, 'failed');
  assert.match(s2.querySelector('.release-line').textContent, /^Failed on bbbbbbbbbbbb/);
  assert.equal(s2.querySelector('[data-figure="suite-mode"]').textContent, 'Ran its test files in parallel');
  assert.doesNotMatch(s2.textContent, /Not run/);
  assert.ok(act(card(w), 'release-anyway'), 'Release anyway goes over the failed suite the refused release kept');
});

// Bug it guards: a full test run that passed on main's head was ignored (only release records counted), so Release said
// it needs the suite though release-prep reuses that run and runs no test. Also: release-prep's earlier failed suite on
// an older commit still disabled Release ("the suite failed") after that full test run passed on the new main. And the
// older run's failed case was listed under the new passed run with no commit, as if that run had failed it.
test('v2 Release: a full test run passed on main\'s head after a failed release suite on an older commit: Release is enabled, with no mode question', async () => {
  const w = page();
  deliver(w, data([{ ...RUN, sha: 'a'.repeat(40), ended: '2026-11-14T06:00:00Z', state: 'failed', failed: 1, cases: ['capwaittests'],
    reasons: ['the suite failed: capwaittests'] },
    { kind: 'full test', version: null, step: 'run', sha: HEAD, since: null, ended: '2026-11-14T07:40:00Z', state: 'passed', failed: 0, cases: [], moved: false, reasons: [] }]));
  const rel = act(card(w), 'release');
  assert.equal(rel.disabled, false, rel.textContent);
  assert.equal(rel.textContent, 'Release 1.0.0');
  assert.equal(stepOf(w, 'full-suite').dataset.state, 'done');
  assert.equal(stepOf(w, 'full-suite').querySelector('[data-figure="suite-use"]').textContent, 'Uses the full test suite that passed on bbbbbbbbbbbb');
  const from = stepOf(w, 'full-suite').querySelector('[data-figure="reasons-from"]');
  assert.equal(from && from.textContent, 'From the release run on aaaaaaaaaaaa:', 'the older run\'s reasons name its commit');
  assert.equal(from.nextElementSibling.textContent, 'the suite failed: capwaittests');
  assert.deepEqual(await sent(w, () => { rel.click(); act(card(w), 'release').click(); }), [{ action: 'release-run', args: ['1.0.0'], repo: 'plugin' }]);
});

// Bug it guards: a version still typed after its release kept Release enabled (a released record counts as passed),
// though release-prep refuses a tag that exists.
test('v2 Release: after 1.5.1 is released with 1.5.1 still typed, Release is disabled and says it is released', () => {
  const w = page();
  deliver(w, data([], { tag: 'v1.5.0', next: '1.5.1', written: ['1.5.0', '1.5.1'] }));
  const field = card(w).querySelector('[data-field="version"]');
  field.value = '1.5.1'; field.dispatchEvent(new w.Event('input'));
  next(w, data([{ ...RUN, version: '1.5.1', step: 'release', ended: '2026-11-14T08:25:00Z', state: 'released' }], { tag: 'v1.5.1', next: '1.6.0', notes: false, written: ['1.5.0', '1.5.1'] }));
  assert.equal(card(w).querySelector('[data-field="version"]').value, '1.5.1', 'the typed version is kept');
  const rel = act(card(w), 'release');
  assert.deepEqual([rel.disabled, rel.textContent], [true, 'Release 1.5.1: v1.5.1 is already released']);
});

// Bug it guards: a release made with `release-run skip` (no suite ran, its record's skipped) counted as a green suite
// run: step 2 said "Passed" and "Ran the whole suite".
test('v2 Release: after 1.5.1 is released without the test suite, step 2 says the suite was not run, not Passed', () => {
  const w = page();
  deliver(w, data([], { tag: 'v1.5.0', next: '1.5.1', written: ['1.5.0', '1.5.1'] }));
  const field = card(w).querySelector('[data-field="version"]');
  field.value = '1.5.1'; field.dispatchEvent(new w.Event('input'));
  next(w, data([{ ...RUN, version: '1.5.1', step: 'release', ended: '2026-11-14T08:25:00Z', state: 'released', skipped: { by: 'owner', at: '2026-11-14T08:25:00Z' } }],
    { tag: 'v1.5.1', next: '1.6.0', notes: false, written: ['1.5.0', '1.5.1'] }));
  const s2 = stepOf(w, 'full-suite');
  assert.equal(s2.dataset.state, 'todo', s2.textContent);
  assert.match(s2.textContent, /Full suite.*Not run on main's head/, 'a release with no suite run shows the suite not run');
  assert.doesNotMatch(s2.textContent, /Passed|Ran the whole suite/);
});

// Bug it guards: the chip read "Suite not run" before it reached "Released", so a release made with `release-run skip`
// whose notes are on main said Suite not run while step 3 said the release is on GitHub.
test('v2 Release: 9.9.9 released without the test suite, its notes on main and no green run: the chip says Released', () => {
  const w = page();
  deliver(w, data([], { tag: 'v1.5.0', next: '1.6.0', written: ['1.5.0', '9.9.9'] }));
  const field = card(w).querySelector('[data-field="version"]');
  field.value = '9.9.9'; field.dispatchEvent(new w.Event('input'));
  next(w, data([{ ...RUN, version: '9.9.9', step: 'release', ended: '2026-11-14T08:25:00Z', state: 'released', skipped: { by: 'owner', at: '2026-11-14T08:25:00Z' } }],
    { tag: 'v9.9.9', next: '9.9.10', written: ['1.5.0', '9.9.9'] }));
  const chip = card(w).querySelector('[data-figure="status"]');
  assert.equal(chip.textContent, 'Released', `version 9.9.9, run {state: released, skipped}, notes on main, no green run: ${card(w).textContent}`);
});

// Bug it guards: after `release-run skip 9.9.9`, a full test run that passed on main's head drew step 2 from that run:
// done, "The full test suite passed" and "Uses the full test suite that passed on", for a release that ran no suite.
test('v2 Release: 9.9.9 released without the test suite, then a full test run is green on main: step 2 still says Not run', () => {
  const w = page();
  deliver(w, data([], { tag: 'v1.5.0', next: '1.6.0', written: ['1.5.0', '9.9.9'] }));
  const field = card(w).querySelector('[data-field="version"]');
  field.value = '9.9.9'; field.dispatchEvent(new w.Event('input'));
  next(w, data([{ ...RUN, version: '9.9.9', step: 'release', ended: '2026-11-14T08:25:00Z', state: 'released', skipped: { by: 'owner', at: '2026-11-14T08:25:00Z' } },
    { kind: 'full test', version: null, step: 'run', sha: HEAD, since: null, ended: '2026-11-14T09:40:00Z', state: 'passed', failed: 0, cases: [], moved: false, reasons: [] }],
  { tag: 'v9.9.9', next: '9.9.10', notes: false, written: ['1.5.0', '9.9.9'] }));
  const s2 = stepOf(w, 'full-suite');
  assert.equal(s2.dataset.state, 'todo', s2.textContent);
  assert.match(s2.textContent, /Full suite.*Not run on main's head/, 'a release with no suite run shows the suite not run');
  assert.equal(s2.querySelector('[data-figure="suite-use"]'), null, s2.textContent);
  assert.doesNotMatch(s2.textContent, /passed|Passed/);
});

// Bug it guards: the mode question said "load on the build machine" even with the rule's devbox chosen.
test('v2 Release: with the rule on a devbox, the mode lines name the devbox; with This machine chosen, the build machine', () => {
  const w = page();
  deliver(w, data([], {}, { kind: 'devbox', size: 'XL', tag: 'conveyor-suite-plugin', idleStop: '15m' }));
  act(card(w), 'release-prep').click(); act(card(w), 'release-prep').click();
  const line = (m) => act(card(w), `mode-${m}`).querySelector('.board-from').textContent;
  assert.equal(line('serial'), 'Slower, the least load on Namespace Devbox XL.');
  assert.equal(line('parallel'), 'Faster, more load on Namespace Devbox XL.');
  act(card(w), 'machine-local').click();
  assert.equal(line('parallel'), 'Faster, more load on the build machine. The belt is slower meanwhile.');
});

// Bug it guards: no case pressed Run suite again (a passed suite) to check that it asks the mode before it sends.
test('v2 Release: Run suite again after a passed suite asks the mode; nothing is sent until In parallel, which sends --parallel', async () => {
  const w = page();
  deliver(w, data([{ ...RUN, ended: '2026-11-14T08:15:00Z', state: 'passed', failed: 0, cases: [] }]));
  assert.equal(act(card(w), 'release-prep').textContent, 'Run suite again');
  assert.deepEqual(await sent(w, () => { act(card(w), 'release-prep').click(); act(card(w), 'release-prep').click(); }), [], 'two presses send nothing');
  assert.ok(card(w).querySelector('[data-figure="mode-ask"]'), 'the mode question shows');
  assert.deepEqual(await sent(w, () => act(card(w), 'mode-parallel').click()), [{ action: 'release-run', args: ['prep', '1.0.0', '--parallel'], repo: 'plugin' }]);
});

// Bug it guards (follow-up of #1461): while 1.0.0 waited on its notes card, Conveyor refused Draft notes for 1.1.0 and
// said to stop 1.0.0 first, but the panel read the wait only from a run of the typed version, so with 1.1.0 typed it
// hid Stop until the owner typed 1.0.0 again. Stop shows, names the waiting version, and sends the stop.
const WAITING = { ...RUN, sha: null, ended: '2026-11-14T08:15:00Z', state: 'waiting', notes: { card: 'c20261114T081500-plugin-0', then: 'prep', mode: null, machine: null } };
test('v2 Release: with 1.1.0 typed while 1.0.0 waits on its notes card, Stop shows in the notes step, names 1.0.0 and sends the stop', async () => {
  const w = page();
  deliver(w, data([WAITING], { notes: false, written: [] }));
  const field = card(w).querySelector('[data-field="version"]');
  field.value = '1.1.0'; field.dispatchEvent(new w.Event('input'));
  const s1 = stepOf(w, 'release-notes');
  assert.match(s1.querySelector('.release-line').textContent, /^1\.1\.0\.md in the state folder: missing/, 'the typed version is 1.1.0');
  assert.ok(s1.querySelector('[data-act="release-stop"]'), 'Stop shows with 1.1.0 typed');
  assert.equal(s1.querySelector('[data-figure="stop-other"]').textContent,
    'Release 1.0.0 waits on its notes card. Conveyor runs no other version until that wait ends. Stop ends it.');
  assert.deepEqual(await sent(w, () => { act(card(w), 'release-stop').click(); act(card(w), 'release-stop').click(); }), [{ action: 'release-run', args: ['stop', WAITING.since], repo: 'plugin' }]);
});

// Bug it guards (follow-up of #1461): a run whose notes card its fixes entry says is closed still waits, and Conveyor
// refuses another version while it does (that entry can be older than a retry of the card), but the panel hid Stop for
// it, so the owner could not end the wait from the Board. Stop shows beside the closed card, with no other-version line.
test('v2 Release: a run waiting on a notes card its fixes entry says is closed shows Stop in the notes step', () => {
  const w = page();
  const id = WAITING.notes.card;
  deliver(w, data([{ ...WAITING, fixes: [{ issue: null, card: id, ids: [id], state: 'closed' }] }], { notes: false, written: [] }));
  const s1 = stepOf(w, 'release-notes');
  assert.match(s1.querySelector('.release-line').textContent, /was closed before it landed/, 'the fixture is the closed-card state');
  assert.ok(s1.querySelector('[data-act="release-stop"]'), 'Stop shows beside the closed card');
  assert.equal(s1.querySelector('[data-figure="stop-other"]'), null, 'the run is of the typed version: no other-version line');
});

// Bug it guards: release-prep writes its open run (sha null) before it drafts the notes, and any open run counted as the
// suite running, so a version with notes typed then said "the suite is running" though no suite ran. The draft is
// still a run under way: Stop shows and no second run can start (a fix that ended "going" there hid Stop).
test('v2 Release: while release-prep of 1.6.0 only drafts its notes, Release of 1.5.1 does not say the suite is running, and Stop shows', () => {
  const w = page();
  deliver(w, data([{ ...RUN, version: '1.6.0', sha: null, ended: null, state: 'running', machine: null }], { next: '1.5.1', written: ['1.5.1'] }));
  const field = card(w).querySelector('[data-field="version"]');
  field.value = '1.5.1'; field.dispatchEvent(new w.Event('input'));
  assert.doesNotMatch(act(card(w), 'release').textContent, /the suite is running/);
  assert.doesNotMatch(card(w).textContent, /Suite running|The suite of release 1\.6\.0 runs/);
  assert.equal(stepOf(w, 'full-suite').dataset.state, 'todo', 'no suite runs while the notes are drafted');
  assert.equal(stepOf(w, 'full-suite').querySelector('[data-figure="stop-other"]').textContent, 'release-prep of 1.6.0 drafts the notes. Stop stops it.');
  assert.ok(act(card(w), 'release-stop'), 'Stop shows while the draft is under way');
  assert.equal(act(card(w), 'release-prep').disabled, true, 'Run suite is off while the draft is under way');
  const again = card(w).querySelector('[data-field="version"]');
  again.value = '1.6.0'; again.dispatchEvent(new w.Event('input'));
  assert.equal(act(card(w), 'release-prep').textContent, 'Draft notes');
  assert.equal(act(card(w), 'release-prep').disabled, true, 'Draft notes is off while a draft is under way');
  assert.ok(act(card(w), 'release-stop'), 'Stop shows for the version being drafted');
});

// Bug it guards: release opens its run (sha null when no suite passed before) ahead of its fetch, and a check that took
// any open run with no commit for a notes draft labelled that release "Drafting notes". Only release-prep drafts notes.
test('v2 Release: an open release with no commit yet shows Suite running, not Drafting notes', () => {
  const w = page();
  deliver(w, data([{ ...RUN, step: 'release', sha: null, ended: null, state: 'running', machine: null }]));
  assert.match(card(w).textContent, /Suite running/);
  assert.doesNotMatch(card(w).textContent, /Drafting notes|drafts the notes/);
  assert.equal(stepOf(w, 'full-suite').dataset.state, 'now');
});

// Bug it guards (review of the follow-up of #1461): with 1.1.0 typed while the suite of 1.0.0 ran, the suite step showed
// only Stop under the typed 1.1.0, so the owner could not see that Stop stops the run of 1.0.0. The step names 1.0.0, and
// Stop sends that version; with 1.0.0 typed, no such line shows.
test('v2 Release: with 1.1.0 typed while the suite of 1.0.0 runs, the suite step says Stop stops 1.0.0, and Stop sends 1.0.0', async () => {
  const w = page();
  deliver(w, data([{ ...RUN, ended: null, state: 'running' }]));
  assert.equal(stepOf(w, 'full-suite').querySelector('[data-figure="stop-other"]'), null, 'the run is of the typed version: no other-version line');
  const field = card(w).querySelector('[data-field="version"]');
  field.value = '1.1.0'; field.dispatchEvent(new w.Event('input'));
  const s2 = stepOf(w, 'full-suite');
  assert.equal(s2.querySelector('[data-figure="stop-other"]').textContent, 'The suite of release 1.0.0 runs. Stop stops it.');
  assert.deepEqual(await sent(w, () => { act(card(w), 'release-stop').click(); act(card(w), 'release-stop').click(); }), [{ action: 'release-run', args: ['stop', '1.0.0'], repo: 'plugin' }]);
});

// Bug it guards (issue 1708): release-prep makes the coverage map after the suite's result is written (coverage:
// "running" on the open run, lib/relcov.sh), and the panel said "Suite running" for all that time, so a failed suite
// was not seen until the map was made. The panel shows the result, says the map is made, and Stop still shows.
// Review of issue 1708: the run's end is written before the map (ended set, coverage still "running"), so the panel
// keeps it open (Stop shows, Release and Release anyway wait); while the map is made, step 2 drew the suite's progress
// bar, and the box's chips showed Run as the step now.
test('v2 Release: while the coverage map is made after a failed suite, the panel shows Suite failed, not Suite running, and Stop shows', () => {
  const w = page();
  const machine = { kind: 'ssh', name: 'box.example.com', target: 'tester@box.example.com', dir: '~/suite', lease: null, step: 'map', secs: { start: 1, setup: 0, checkout: 5, run: 600 }, reason: null };
  deliver(w, data([{ ...RUN, ended: '2026-11-14T08:25:00Z', state: 'failed', mode: 'parallel', failed: 2, cases: ['a', 'b'], files: { done: 2, of: 2, failed: ['t/a.test.sh'] },
    machine, coverage: 'running' }]));
  assert.match(card(w).textContent, /Suite failed/);
  assert.doesNotMatch(card(w).textContent, /Suite running|the suite is running/);
  const s2 = stepOf(w, 'full-suite');
  assert.equal(s2.dataset.state, 'failed');
  assert.match(s2.querySelector('.release-line').textContent, /^Failed on bbbbbbbbbbbb · makes the coverage map · /);
  assert.equal(s2.querySelector('[data-figure="progress"]'), null, 'no progress bar while the map is made');
  assert.deepEqual(countTiles(s2), ['2 files done', '1 failed']);
  assert.deepEqual(Array.from(s2.querySelectorAll('[data-list="machine-steps"] li'), (li) => [li.dataset.step, li.dataset.state]),
    [['start', 'done'], ['setup', 'done'], ['checkout', 'done'], ['run', 'done'], ['map', 'now'], ['results', 'todo'], ['done', 'todo']]);
  assert.equal(act(card(w), 'release').textContent, 'Release 1.0.0: the run of 1.0.0 makes the coverage map');
  assert.equal(act(card(w), 'release-anyway'), null, 'no Release anyway while the run holds the release lock');
  assert.ok(act(card(w), 'release-stop'), 'Stop shows while the map is made');
});

// Bug it guards (a slice of issue 1707): when the suite's status could not be posted, the end written before the map
// made the run's state refused, so the panel showed a suite that runs while the map was made. The record's suiteResult
// (relsuite() in release-prep.sh) is the suite's result: the panel shows it.
test('v2 Release: while the coverage map is made after a passed suite whose status was not posted, the panel shows Suite passed', () => {
  const w = page();
  deliver(w, data([{ ...RUN, ended: '2026-11-14T08:25:00Z', state: 'refused', suiteResult: 'passed', mode: 'parallel', failed: 0, cases: [], files: { done: 2, of: 2, failed: [] },
    coverage: 'running' }]));
  assert.match(card(w).textContent, /Suite passed/);
  assert.doesNotMatch(card(w).textContent, /Suite running|the suite is running/);
  const s2 = stepOf(w, 'full-suite');
  assert.equal(s2.dataset.state, 'now');
  assert.match(s2.querySelector('.release-line').textContent, /^Passed on bbbbbbbbbbbb · makes the coverage map · /);
  assert.ok(act(card(w), 'release-stop'), 'Stop shows while the map is made');
});

// Bug it guards: while the map is made, a run whose status post failed keeps its state passed and holds refused as
// endState (relend() in release-prep.sh). release-run reads endState, so it runs the suite again, but the panel read
// the state alone and said Release uses the suite that passed.
test('v2 Release: while the coverage map is made after a passed suite whose end is refused, step 2 does not say Release uses that suite', () => {
  const w = page();
  deliver(w, data([{ ...RUN, ended: '2026-11-14T08:25:00Z', state: 'passed', endState: 'refused', suiteResult: 'passed', mode: 'parallel', failed: 0, cases: [],
    files: { done: 2, of: 2, failed: [] }, coverage: 'running' }]));
  const s2 = stepOf(w, 'full-suite');
  assert.match(s2.querySelector('.release-line').textContent, /^Passed on bbbbbbbbbbbb · makes the coverage map · /, 'the suite\'s own result still shows');
  assert.doesNotMatch(s2.textContent, /Uses the suite that passed/, `endState refused: release-run runs the suite again (step 2: ${s2.textContent})`);
});

// Bug it guards: Release without tests released on one click (a release cannot be undone), a first click kept armed
// for good (a click minutes later released with no warning), the words named no version, or the button ignored the
// version typed and sent the box's first one (release.next, 1.0.0).
test('v2 Release: with no release record, Release without tests arms with the typed version, re-arms after 5 s, and a second click within 5 s sends skip', async () => {
  const w = page();
  deliver(w, data([], { written: ['1.0.0', '1.1.0'] }));
  const field = card(w).querySelector('[data-field="version"]');
  field.value = '1.1.0'; field.dispatchEvent(new w.Event('input'));
  const skip = () => act(card(w), 'release-skip');
  assert.equal(skip().textContent, 'Release without tests');
  assert.deepEqual(await sent(w, () => skip().click()), [], 'one click sends nothing');
  assert.equal(skip().textContent, 'Release 1.1.0 without tests: click again');
  assert.ok(w.timeouts.some((t) => t.ms === 5000), `the first click is forgotten after 5 s: ${JSON.stringify(w.timeouts.map((t) => t.ms))}`);
  later(w);
  assert.equal(skip().textContent, 'Release without tests', 'after 5 s the button is no longer armed');
  assert.deepEqual(await sent(w, () => skip().click()), [], 'a click after 5 s arms the button again, and sends nothing');
  assert.equal(skip().textContent, 'Release 1.1.0 without tests: click again');
  assert.deepEqual(await sent(w, () => skip().click()), [{ action: 'release-run', args: ['skip', '1.1.0'], repo: 'plugin' }]);
});

// Bug it guards: a button armed for the record's 1.0.0 was kept through a refresh that brought a record of 1.1.0
// (ctx.patch keeps an armed node of the same data-arm), so the next click sent skip 1.0.0, a version no click named.
test('v2 Release: armed for 1.0.0, then a record of 1.1.0 arrives: the next click arms for 1.1.0 and sends nothing, and the one after sends skip 1.1.0', async () => {
  const w = page();
  deliver(w, data([{ ...RUN, ended: null, state: 'running' }], { written: ['1.0.0', '1.1.0'] }));
  const skip = () => act(card(w), 'release-skip');
  assert.deepEqual(await sent(w, () => skip().click()), []);
  assert.equal(skip().textContent, 'Release 1.0.0 without tests: click again');
  next(w, data([{ ...RUN, version: '1.1.0', ended: null, state: 'running' }], { written: ['1.0.0', '1.1.0'] }));
  assert.equal(skip().textContent, 'Release without tests', 'the refresh to a record of 1.1.0 drops the arming for 1.0.0');
  assert.deepEqual(await sent(w, () => skip().click()), [], 'the first click after the refresh only arms');
  assert.equal(skip().textContent, 'Release 1.1.0 without tests: click again');
  assert.deepEqual(await sent(w, () => skip().click()), [{ action: 'release-run', args: ['skip', '1.1.0'], repo: 'plugin' }]);
});

// Bug it guards: the button sent the version in the field while a release record of another version was the one
// under way, so the run the panel shows was not the one released. The owner types 1.2.0, a third version, so a panel
// that prefers a version typed over the record's sends 1.2.0 and fails.
test('v2 Release: with a release record not released, Release without tests names and sends the record\'s version, not the one typed', async () => {
  const w = page();
  deliver(w, data([{ ...RUN, version: '1.1.0', ended: null, state: 'running' }], { written: ['1.0.0', '1.1.0', '1.2.0'] }));
  const field = card(w).querySelector('[data-field="version"]');
  field.value = '1.2.0'; field.dispatchEvent(new w.Event('input'));
  assert.equal(card(w).querySelector('[data-field="version"]').value, '1.2.0', 'the field holds the version typed');
  const skip = () => act(card(w), 'release-skip');
  assert.deepEqual(await sent(w, () => skip().click()), []);
  assert.equal(skip().textContent, 'Release 1.1.0 without tests: click again');
  assert.deepEqual(await sent(w, () => skip().click()), [{ action: 'release-run', args: ['skip', '1.1.0'], repo: 'plugin' }]);
});

// Bug it guards: the button stayed enabled while its request was under way ("Sending…") and while the release step
// of that version ran, so a second confirmed request reached release-run skip, whose releasestop() stopped the
// release the first request started.
test('v2 Release: Release without tests is disabled while its request is under way and while the release step runs', async () => {
  const w = page();
  deliver(w, data([{ ...RUN, ended: null, state: 'running' }]));
  let answer = () => {};
  w.replies = { control: { ok: true, status: 200, text: () => new Promise((r) => { answer = r; }) } };
  const skip = () => act(card(w), 'release-skip');
  assert.deepEqual(await sent(w, () => skip().click()), []);
  assert.deepEqual(await sent(w, () => skip().click()), [{ action: 'release-run', args: ['skip', '1.0.0'], repo: 'plugin' }]);
  assert.equal(skip().disabled, true, 'disabled while the build machine has not answered');
  answer('sent to main'); await settle(); await settle();
  assert.equal(skip().disabled, false, 'enabled again once the build machine answered');
  next(w, data([{ ...RUN, step: 'release', ended: null, state: 'running' }]));
  assert.equal(skip().disabled, true, 'disabled while the release step of 1.0.0 runs');
  assert.equal(skip().title, 'Release without tests waits for the release of 1.0.0 under way to end.');
});

// Bug it guards: a release made with no suite run read as any other release. Release without tests then acts on the
// next version in the box (1.1.0), never on the released record's 1.0.0 (issue 2133).
test('v2 Release: a released record with skipped: the head says released without the test suite, and Release without tests acts on the box\'s next version', () => {
  const w = page();
  deliver(w, data([{ ...RUN, step: 'release', ended: '2026-11-14T08:25:00Z', state: 'released', skipped: { by: 'owner', at: '2026-11-14T08:25:00Z' } }],
    { tag: 'v1.0.0', next: '1.1.0', written: ['1.0.0', '1.1.0'] }));
  assert.equal(card(w).querySelector('[data-field="version"]').value, '1.1.0', 'the box holds the next version');
  assert.equal(card(w).querySelector('[data-figure="skipped"]')?.textContent, 'released without the test suite');
  assert.equal(act(card(w), 'release-skip')?.dataset.arm, 'release-skip:plugin:1.1.0', 'Release without tests for the next version, not the released 1.0.0');
});

// Bug it guards (issue 2133): skipOf() took the version of a released record over the one typed and then hid the button,
// so after any finished release the panel never offered Release without tests for the next version. The /units pane gives no
// typed version, and for a released record it still offers nothing.
test('v2 Release: after 1.16.0 is released, Release without tests shows for 1.17.0 typed, not for 1.16.0 typed, and the /units pane offers none', () => {
  const w = page();
  const done = { ...RUN, version: '1.16.0', step: 'release', ended: '2026-11-30T23:52:46Z', state: 'released' };
  deliver(w, data([done], { tag: 'v1.16.0', next: '1.17.0', written: ['1.16.0', '1.17.0'] }));
  const type = (v) => { const f = card(w).querySelector('[data-field="version"]'); f.value = v; f.dispatchEvent(new w.Event('input')); };
  type('1.17.0');
  const skip = act(card(w), 'release-skip');
  assert.deepEqual([skip?.dataset.arm, skip?.disabled, skip?.textContent], ['release-skip:plugin:1.17.0', false, 'Release without tests'], 'typed 1.17.0');
  type('1.16.0');
  assert.equal(act(card(w), 'release-skip'), null, 'typed 1.16.0, tagged v1.16.0 already');
  // Review E1: an older version (v1.15.0 exists, and release() refuses a version not higher than the newest tag).
  type('1.15.0');
  assert.equal(act(card(w), 'release-skip'), null, 'typed 1.15.0, below the newest tag v1.16.0');
  const { skipOf } = w.DASH_RELEASE_SKIP;
  // Each part compared as a number, not as text: 1.16.10 is above v1.16.9, and 1.9.0 below v1.16.0.
  assert.equal(skipOf(done, '1.16.10', 'v1.16.9')?.version, '1.16.10', 'typed 1.16.10 with the newest tag v1.16.9');
  assert.equal(skipOf(done, '1.9.0', 'v1.16.0'), null, 'typed 1.9.0 with the newest tag v1.16.0');
  // A tag not read or of another form says nothing of the order: the typed version stays offered.
  assert.equal(skipOf(done, '1.17.0', 'release-1')?.version, '1.17.0', 'typed 1.17.0 with a tag of another form');
  // The /units pane's call: the record, no typed version, the record's tag (none on a suite record).
  assert.equal(skipOf(done, '', undefined), null, '/units pane with the released record of 1.16.0');
  assert.equal(skipOf(done, '1.16.0', ''), null, 'typed 1.16.0 with the tag not read: the record says it is released');
});
