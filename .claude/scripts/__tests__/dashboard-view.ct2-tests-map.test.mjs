// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests › Test Map & Suite Speed (index.html): the Test map part (#178): the map's state at the top of
// the view, Build the test map with its tool and the last whole-suite run's time, a bar while the build runs, Stop, and
// the result in place; and that no view of the Tests destination has a Benchmarks line or control (#1344). Shared
// setup: dashboard-view.helpers.mjs (TA.snap()) and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, act, cases, T0, TA } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { snap, tp, reply } = TA;
const S = T0 / 1000;
const page = () => v2({ query: '?tab=tests&view=map' });
// A snapshot whose Test map part is <m>.
const withMap = (m) => { const d = snap(); d.panels.tests.data.testMap = m; return d; };
const part = (w) => tp(w).querySelector('.tests-map');
const stateOf = (w) => part(w).querySelector('.tests-map-state').textContent;
const MADE = { state: 'made', sources: 12, tests: 5, age: 3, made: '2026-11-15T10:00:00Z', seconds: 200, tool: 'V8 coverage', toolWhy: null, suiteSec: 180, build: null };

// Bug it guards: a user could not see whether the map was made, how old it was, off, or why it failed, nor why no build
// was offered. Each state shows in words; off and a project with no coverage tool offer no Build.
test('v2 Test map: the part shows made, not made yet, off, failed and no tool, at the top of the view', () => {
  const w = page();
  deliver(w, withMap(MADE));
  assert.equal(tp(w).querySelector('.tests').firstElementChild, part(w), 'the part is the first of the view');
  assert.match(stateOf(w), /^Made 12 source files and 5 test files mapped · 3 commits behind main · made .+, in 3:20\.$/);
  next(w, withMap({ ...MADE, state: 'none' }));
  assert.match(stateOf(w), /^Not made yet A card's tests are found by name/);
  assert.ok(act(part(w), 'map-build'), 'a map not made yet can be built');
  next(w, withMap({ state: 'off', tool: null, toolWhy: null, suiteSec: null, build: null }));
  assert.match(stateOf(w), /^Off The pack's test\.map is "off".*remove test\.map from the pack/);
  assert.equal(act(part(w), 'map-build'), null, 'no Build while the map is off');
  next(w, withMap({ ...MADE, state: 'failed', why: 'the run with V8 coverage failed after 9s: test/a.test.js failed under coverage' }));
  assert.match(stateOf(w), /^Failed the run with V8 coverage failed after 9s: test\/a\.test\.js failed under coverage$/);
  next(w, withMap({ ...MADE, state: 'none', tool: null, toolWhy: 'coverage.py (the coverage command) is not installed' }));
  assert.equal(act(part(w), 'map-build'), null, 'no Build with no coverage tool');
  assert.match(part(w).textContent, /No test map can be made: coverage\.py \(the coverage command\) is not installed\./);
});

// Bug it guards (issue 2641): a map the project keeps itself (own, from mapboard()) said "Made — 12 source files ..."
// and then "No test map can be made: ... Conveyor does not make it", two lines that say opposite things.
test('v2 Test map: a map the project keeps itself is named Project-maintained and is not said to be impossible', () => {
  const w = page();
  const why = "the pack's test.map names a map the project keeps itself (test/map.json): Conveyor does not make it";
  deliver(w, withMap({ state: 'made', sources: 12, tests: 5, made: null, seconds: null, updated: null, notMapped: [], tool: null, toolWhy: why, own: true, suiteSec: null, build: null }));
  assert.equal(stateOf(w), 'Project-maintained map 12 source files and 5 test files mapped.');
  assert.doesNotMatch(part(w).textContent, /No test map can be made/, `the part: ${part(w).textContent}`);
  assert.match(part(w).textContent, /The pack's test\.map names a map the project keeps itself \(test\/map\.json\): Conveyor does not make it\./);
  assert.equal(act(part(w), 'map-build'), null, 'no Build of a map the project keeps');
});

// Bug it guards (#327): a map made with a test file it could not map (it failed under coverage, or runs only under
// another runner) showed as fully made, with no word of which file was left out or why. The state line counts them;
// a folded list names each with its reason and says the map does not use them; a map with none shows no list.
test('v2 Test map: the files not mapped are counted and listed, folded, with why', () => {
  const w = page();
  const why = "it imports claude-code/testing, so it runs only under Claude Code's mod test runner";
  deliver(w, withMap({ ...MADE, notMapped: [{ file: 'test/mod.test.tsx', why }] }));
  assert.match(stateOf(w), /^Made 12 source files and 5 test files mapped, 1 test file not mapped · /);
  const fold = part(w).querySelector('details.tests-map-not');
  assert.ok(fold && !fold.open, 'the list is folded');
  assert.equal(fold.querySelector('summary').textContent, "Test files not mapped: 1. The map does not use them to pick a card's tests.");
  assert.deepEqual(Array.from(fold.querySelectorAll('li'), (li) => li.textContent), [`test/mod.test.tsx: ${why}`]);
  next(w, withMap({ ...MADE, notMapped: [] }));
  assert.equal(part(w).querySelector('details.tests-map-not'), null, 'no file left out, no list');
});

// Bug it guards: the owner could not build the map from the Board, nor see it go or stop it. Before the click the button
// names the tool and the last whole-suite run's time; the click sends testmap build; the part shows it starting,
// waiting for a slot, then a bar of the test files done, with Stop (testmap stop); at the end the result, in place.
test('v2 Test map: Build the test map sends the build, shows a bar of the files done with Stop, then the result', async () => {
  const w = page();
  deliver(w, withMap(MADE));
  assert.match(part(w).textContent, /Runs the whole suite once with V8 coverage\. The last whole-suite run took 3:00: it takes about that long, or more\./);
  w.reply = reply('conveyor: the test map is being built with V8 coverage');
  act(part(w), 'map-build').click();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'testmap', args: ['build'], repo: 'sample' }]);
  await settle();
  assert.match(stateOf(w), /Starting: sent to the build machine/, 'answered, it shows starting until a snapshot names the build');
  assert.equal(act(part(w), 'map-build'), null, 'no second Build meanwhile');
  const run = { pid: 7, start: S - 30, end: null, state: 'waiting', reason: null, tool: 'V8 coverage' };
  next(w, withMap({ ...MADE, build: run }));
  assert.match(stateOf(w), /Waiting for a test slot/);
  next(w, withMap({ state: 'running', done: 1, of: 3, started: S - 20, tool: 'V8 coverage', toolWhy: null, suiteSec: 180, build: { ...run, state: 'running' } }));
  const bar = part(w).querySelector('progress');
  assert.deepEqual([bar.value, bar.max, bar.getAttribute('aria-label')], [1, 3, 'Test map: 1 of 3 test files']);
  assert.match(stateOf(w), /Being made: 1 of 3 test files run, 0:20 so far\./);
  w.reply = reply('conveyor: the build of the test map is stopped');
  act(part(w), 'map-stop').click();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body.args), [['stop']]);
  await settle();
  next(w, withMap({ ...MADE, seconds: 25, build: { start: S - 30, end: S - 5, state: 'made', reason: null, tool: 'V8 coverage' } }));
  assert.equal(part(w).querySelector('progress'), null, 'ended: no bar');
  assert.match(part(w).querySelector('.tests-map-result').textContent, /^Last build: MadeTook0:25Ended/, 'its chip, then the measures Took and Ended');
  assert.ok(act(part(w), 'map-build'), 'Build is offered again');
});

// Bug it guards: a map behind main could only be built whole, a run of the whole suite. Update the test map comes
// before Build and sends testmap update; a map at main's head offers no Update. An update with no test file to run
// again writes the map with no build record: the Starting line ends at the next snapshot's map, and the result says
// Last update with how many files ran again; a record of an update says Last update too.
test('v2 Test map: Update the test map on a map behind main sends the update, and its result says Last update', async () => {
  const w = page();
  deliver(w, withMap(MADE));
  const acts = () => Array.from(part(w).querySelectorAll('.tests-act-row [data-act]'), (b) => b.dataset.act);
  assert.deepEqual(acts(), ['map-update', 'map-build'], 'Update comes before Build');
  assert.equal(act(part(w), 'map-update').textContent, 'Update the test map');
  assert.match(part(w).textContent, /Runs again only the test files that changed or cover a changed file\./);
  w.reply = reply('conveyor: updated the test map test-map.json with V8 coverage: ran 0 test files again, in 1s');
  act(part(w), 'map-update').click();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'testmap', args: ['update'], repo: 'sample' }]);
  await settle();
  assert.match(stateOf(w), /Starting/);
  next(w, withMap({ ...MADE, age: 0, made: '2026-11-16T10:00:00Z', updated: { at: '2026-11-16T10:00:00Z', seconds: 1, ran: 0 } }));
  assert.match(stateOf(w), /^Made .* · up to date with main/, 'a map made since ends Starting');
  assert.match(part(w).querySelector('.tests-map-result').textContent, /^Last update: MadeRan again0 test filesTook0:01Ended/);
  assert.deepEqual(acts(), ['map-build'], 'a map at main\'s head offers no Update');
  next(w, withMap({ ...MADE, updated: { at: new Date((S - 6) * 1000).toISOString(), seconds: 20, ran: 2 }, build: { start: S - 30, end: S - 5, state: 'made', reason: null, tool: 'V8 coverage', kind: 'update' } }));
  assert.match(part(w).querySelector('.tests-map-result').textContent, /^Last update: MadeRan again2 test filesTook0:25Ended/);
  next(w, withMap({ ...MADE, build: { pid: 7, start: S - 30, end: null, state: 'running', reason: null, tool: 'V8 coverage', kind: 'update' } }));
  assert.deepEqual(acts(), ['map-stop'], 'while an update runs, both buttons give way to Stop');
});

// Bug it guards: a failed run that kept the map (the part gives its age) offered only Build, though an update can
// bring the kept map to main; and an older update hid a newer build that a restart failed with no end.
test('v2 Test map: a failed run with the map kept behind main offers Update, and a newer record with no end wins over an older update', () => {
  const w = page();
  deliver(w, withMap({ ...MADE, state: 'failed', why: 'test/a.test.js failed under coverage', age: 2 }));
  assert.ok(act(part(w), 'map-update'), 'a kept map behind main can be updated after a failed run');
  next(w, withMap({ ...MADE, state: 'failed', why: 'there is no map', age: undefined }));
  assert.equal(act(part(w), 'map-update'), null, 'a failed run with no map kept offers no Update');
  const up = { at: new Date((S - 100) * 1000).toISOString(), seconds: 5, ran: 1 };
  next(w, withMap({ ...MADE, updated: up, build: { start: S - 30, end: null, state: 'failed', reason: 'its run stopped before it ended', tool: 'V8 coverage', kind: 'build' } }));
  assert.match(part(w).querySelector('.tests-map-result').textContent, /^Last build: Failed.*its run stopped before it ended$/);
});

// Bug it guards: a member's Build was refused with nothing said. The server's refusal shows in the part.
test('v2 Test map: a refused Build says why in the part', async () => {
  const w = page();
  deliver(w, withMap(MADE));
  w.reply = { ok: false, status: 403, text: () => Promise.resolve('only an admin builds the test map') };
  act(part(w), 'map-build').click();
  await settle();
  assert.equal(part(w).querySelector('[role="alert"]').textContent, 'Not started: only an admin builds the test map');
  assert.ok(act(part(w), 'map-build'), 'Build is still offered');
});

// Bug it guards (#1344): the Benchmarks live in a destination of their own, so no view of the Tests panel may keep the
// old "Benchmarks moved to their own tab" line or its Open Benchmarks button. Each view draws only its own parts, so
// each is checked.
test('v2 Benchmarks: no view of the Tests panel has a "moved" line, a to-bench button or a Benchmarks control', async () => {
  const w = v2({ query: '?tab=tests&view=explorer' });
  deliver(w, snap());
  for (const view of ['explorer', 'patterns', 'map', 'history']) {
    $(w, `#sub-${view}`).click();
    await settle();
    const p = tp(w);
    assert.equal(p.querySelector('.tests-bench-moved'), null, `${view}: no "moved" line`);
    assert.equal(p.querySelector('[data-act="to-bench"]'), null, `${view}: no Open Benchmarks button`);
    assert.equal(p.querySelector('[data-act^="bench-"]'), null, `${view}: no Benchmarks control is left on the Tests panel`);
    assert.ok(!p.textContent.includes('Benchmarks moved'), `${view}: no "Benchmarks moved" text`);
  }
});

// Bug it guards (#2687): the notes beside Run scan, Plan suite speedup and Build the test map ended with "Admins only.",
// which only repeated the server's own refusal on the page. Each note now ends at the sentence before it, the Test map
// note in both its forms: with a last whole-suite run and with none recorded. On v2 Run scan is in Commit Patterns,
// and Plan suite speedup and Build the test map in Test Map & Suite Speed.
test('v2 Tests: the Commit patterns, suite plan and Test map notes end without "Admins only."', async () => {
  const w = v2({ query: '?tab=tests&view=patterns' });
  deliver(w, withMap(MADE));
  const notes = () => Array.from(tp(w).querySelectorAll('.board-from'), (n) => n.textContent);
  // The old case read the whole Tests tab; on v2 that is each view of the Tests panel, so each view is opened and read.
  const noAdminsOnly = async (state) => {
    for (const view of ['explorer', 'patterns', 'map', 'history']) {
      $(w, `#sub-${view}`).click();
      await settle();
      assert.ok(!tp(w).textContent.includes('Admins only'), `${view}: no text of the Tests panel says "Admins only" ${state}`);
    }
  };
  const scan = 'A session reads the commits, finds the bugs that come back and proposes cards to stop them. It changes nothing.';
  assert.ok(notes().includes(scan), `the note is drawn whole, with no sentence after it: ${scan}\nnotes: ${JSON.stringify(notes())}`);
  assert.ok(!tp(w).textContent.includes('Admins only'), 'no text of Commit Patterns says "Admins only"');
  $(w, '#sub-map').click();
  await settle();
  for (const note of [
    'A session on the Tests model reads the suite and plans settings and cards. It changes nothing.',
    'Runs the whole suite once with V8 coverage. The last whole-suite run took 3:00: it takes about that long, or more.',
  ]) assert.ok(notes().includes(note), `the note is drawn whole, with no sentence after it: ${note}\nnotes: ${JSON.stringify(notes())}`);
  await noAdminsOnly('with a run recorded');
  $(w, '#sub-map').click();
  await settle();
  // Before the first whole-suite run mapboard() sends suiteSec: null, and the Build note takes its other form: it too
  // ends without "Admins only.".
  next(w, withMap({ ...MADE, suiteSec: null }));
  const before = Array.from(part(w).querySelectorAll('.board-from'), (n) => n.textContent);
  const none = 'Runs the whole suite once with V8 coverage. No whole-suite run is recorded: it takes about as long as the whole suite, or more.';
  assert.ok(before.includes(none), `the note with no whole-suite run recorded is drawn whole: ${none}\nnotes: ${JSON.stringify(before)}`);
  await noAdminsOnly('with no run recorded');
});
