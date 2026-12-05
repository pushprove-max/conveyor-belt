// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests destination (index.html), its actions (#521, #73): on File Explorer, an opened row's buttons and
// its More menu, Judge this test and its box, the text as it comes, Stop and Copy; on Edits, Removed & Actions, the
// result kept in Recent actions; on Test Settings & Auto-file, the Tests model. The rest (no Tests model, the issue
// preview, Auto-file) is in dashboard-view.ct2-tests-autofile.test.mjs; the bar of the files selected is in
// dashboard-view.ct2-tests-select.test.mjs. Shared setup: dashboard-view.helpers.mjs (TESTS: three files; TA: the snapshot
// with the actions) and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, later, act, cases, iso, key, STORE, T0, TA } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { MERGE, X, ID1, ID2, rec, snap, tp, rowOf, opened, open, type, pick, said, model, resultRow, reply } = TA;
// v2's page at a Tests view: explorer (the rows), history (Recent actions) or settings (the Tests model). o: more of
// boot()'s options.
const page = (view = 'explorer', o = {}) => v2({ query: `?tab=tests&view=${view}`, ...o });
// The Tests view sub, picked on the ribbon as a user picks it.
const view = (w, sub) => $(w, `#subribbon [data-sub="${sub}"]`).click();

// Bug it guards (issue 73): a row crowded with ten marked buttons, four of them "File an issue" kinds the owner had to
// choose between. An opened row has Judge, Optimize and Run, and More with its six items; no mark, no legend, and no
// File an issue kind. The menu works with the keyboard: arrows move between its items, Escape closes it. No test file
// has a CPU budget (#349): no action raises or sets one.
test('v2 Tests actions: an opened row has Judge, Optimize, Run and More with its six items, and no File an issue kind', () => {
  const w = page();
  deliver(w, snap({ acts: [rec({ state: 'done', end: iso(Date.now()), verdict: 'keep' })] }));
  const more = open(w, MERGE), words = (els) => Array.from(els, (b) => b.textContent);
  // Issue 189 adds Fix the waiting, as this file waits (2.5 times its CPU on the clock).
  assert.deepEqual(words(more.querySelectorAll('.tests-act-row > button, .tests-act-row > .tests-more-menu > button')), ['Judge', 'Optimize', 'Fix the waiting', 'Run', 'More']);
  assert.equal(act(more, 'more').getAttribute('aria-expanded'), 'false');
  assert.equal(more.querySelector('[role="menu"]'), null, 'the menu is closed');
  act(more, 'more').click();
  const menu = opened(w, MERGE).querySelector('[role="menu"]');
  assert.deepEqual(words(menu.querySelectorAll('[role="menuitem"]')),
    ['Explain the slowdown', 'Mutation check', 'Split it', 'Keep a case off', 'Close its issue as done', 'Mark as slow on purpose']);
  assert.equal(w.document.activeElement, act(menu, 'explain'), 'opened, the focus is on its first item');
  key(w, w.document.activeElement, 'ArrowDown');
  assert.equal(w.document.activeElement, act(menu, 'mutate'));
  key(w, w.document.activeElement, 'ArrowUp');
  key(w, w.document.activeElement, 'ArrowUp');
  assert.equal(w.document.activeElement, act(menu, 'menu-mark'), 'up from the first item: the last');
  key(w, w.document.activeElement, 'Escape');
  assert.equal(opened(w, MERGE).querySelector('[role="menu"]'), null, 'Escape closes it');
  assert.equal(w.document.activeElement, act(opened(w, MERGE), 'more'), 'and the focus is back on More');
  const all = tp(w).textContent;
  for (const gone of ['File an issue: speed up', 'split the file', 'merge with a second file', 'delete the test']) assert.ok(!all.includes(gone), gone);
  assert.equal(tp(w).querySelector('[data-mark], .tests-mark, .tests-legend'), null, 'no "now" or "issue" mark, no legend');
});

// Bug it guards (#652): the page is drawn whole at each snapshot; a row's name or an action button drawn anew between
// its press and its release lost the click (the browser gives it to the element pressed, then gone), so the row did not
// open or the action did not start. Pressed, the button stays through a snapshot, which is drawn after the click.
test('v2 Tests actions: a snapshot that comes while a row\'s name or an action is pressed keeps the button, and the click works', async () => {
  const w = page();
  deliver(w, snap());
  w.reply = reply(ID1);
  // Each snapshot carries a new count of test steps, which the page's figures show.
  const stepped = (n) => { const d = snap(); d.panels.tests.data.tests.totals.steps.count = n; return d; };
  const press = (b, n) => {
    const renders = tp(w).dataset.renders;
    b.dispatchEvent(new w.MouseEvent('pointerdown', { bubbles: true }));
    next(w, stepped(n));
    assert.notEqual(tp(w).dataset.renders, renders, 'the snapshot came while it was pressed');
    assert.ok(b.isConnected, 'the button pressed is still on the page');
    b.dispatchEvent(new w.MouseEvent('pointerup', { bubbles: true }));
    b.click();
  };
  press(act(rowOf(w, MERGE), 'open'), 20);
  assert.ok(opened(w, MERGE), 'the row opened');
  press(act(opened(w, MERGE), 'judge'), 21);
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'testaction', args: ['judge', MERGE], repo: 'sample' } }]);
  // The snapshot held is drawn after the release; then each draws at once again.
  later(w);
  assert.match(tp(w).textContent, /Slot wait, 21 test steps in 7 days/);
  const row = rowOf(w, MERGE);
  next(w, stepped(22));
  assert.match(tp(w).textContent, /Slot wait, 22 test steps in 7 days/);
  assert.ok(rowOf(w, MERGE) === row && opened(w, MERGE), 'drawn in place (#1938): the row is the node it was, still open');
});

// Bug it guards: Judge that sent nothing, or another file, or a row that showed nothing until the next snapshot.
test('v2 Tests actions: Judge this test posts the engine action with the file; the row then shows the bar and the box', async () => {
  const w = page();
  deliver(w, snap());
  w.reply = reply(ID1);
  act(open(w, MERGE), 'judge').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'testaction', args: ['judge', MERGE], repo: 'sample' } }]);
  const more = opened(w, MERGE), box = more.querySelector('.tests-box');
  assert.ok(box && box.querySelector('progress.tests-progress'), 'the bar shows');
  assert.equal(box.querySelector('progress').max, 900, 'against the time limit');
  assert.match(box.textContent, /Judge this test.*0:00 of the 15:00 time limit/);
  assert.match(box.querySelector('.tests-out').textContent, /Its text shows here as it comes/);
  assert.match(said(w), /Started: Judge this test, conveyor\/tests\/merge\.test\.sh/);
});

// Bug it catches: the connection dropped after the 200 came, while its text was read, and the row's box said the
// action was refused, though the build machine had started it.
test('v2 Tests actions: a row action whose 200 loses its text on the way shows it running, not refused', async () => {
  const w = page();
  deliver(w, snap());
  w.reply = { ok: true, status: 200, text: () => Promise.reject(new TypeError('network error')) };
  act(open(w, MERGE), 'judge').click();
  await settle();
  const box = opened(w, MERGE).querySelector('.tests-box');
  assert.equal(box.querySelector('.tests-refused'), null, 'the box marks no refusal after a 200');
  assert.ok(box.querySelector('progress.tests-progress'), 'the box shows it running');
  assert.match(said(w), /Started: Judge this test, conveyor\/tests\/merge\.test\.sh/);
});

// Bug it guards (#770): the explain facts gave times in the build machine's zone and the Time kept in one project's
// Board folder, not those of the Board that asked. Explain sends this browser's zone and its 24-hour Time setting.
test('v2 Tests actions: Explain the slowdown sends the browser\'s time zone and the Time set in Preferences', async () => {
  const w = page('explorer', { store: { [STORE]: JSON.stringify({ time: '24-hour' }) } });
  deliver(w, snap());
  w.reply = reply(ID1);
  act(open(w, MERGE), 'more').click();
  act(opened(w, MERGE), 'explain').click();
  await settle();
  // The page sends its Time to POST /time too, on opening with one that is not the default.
  assert.deepEqual(w.posts.splice(0).filter((p) => p.url === 'control').map((p) => p.body.args), [['explain', '--time', 'America/New_York', '24-hour', MERGE]]);
});

// Bug it guards (#571): Run this file showed the session time limit (testActionTimeout, 15:00) in its box and in
// Recent actions; a run is cut at the test run's limit (testTimeout), which its record carries, else none shows.
test('v2 Tests actions: a running Run this file shows its own record\'s limit, never the session limit', () => {
  const w = page();
  const run = { action: 'run', cli: undefined, model: undefined, effort: undefined };
  deliver(w, snap({ acts: [rec({ ...run, limit: 3600 })] }));
  assert.match(open(w, MERGE).querySelector('.tests-box').textContent, /Run this file.*of the 60:00 time limit/);
  assert.equal(opened(w, MERGE).querySelector('progress').max, 3600);
  view(w, 'history');
  assert.match(resultRow(w, ID1).textContent, /engine command, no sessionRuns\d+:\d\d of 60:00/);
  // The record with no limit comes while the row is open on File Explorer, and the row is read with no view change
  // (opened() does not open it): a live update must take the limit off a row already open.
  view(w, 'explorer');
  assert.match(open(w, MERGE).querySelector('.tests-box').textContent, /of the 60:00 time limit/);
  next(w, snap({ acts: [rec({ ...run, limit: null })], at: T0 + 60000 }));
  assert.doesNotMatch(opened(w, MERGE).querySelector('.tests-box').textContent, /time limit/);
  assert.match(opened(w, MERGE).querySelector('.tests-box').textContent, /\d+:\d\d used/);
  view(w, 'history');
  assert.doesNotMatch(resultRow(w, ID1).textContent, /15:00/);
});

// Bug it guards: text that showed only at the end, or a long text whose start was lost when the snapshot sent only
// its end (textCut).
test('v2 Tests actions: new text in the snapshot shows in the box and the text before it stays', () => {
  const w = page();
  deliver(w, snap({ acts: [rec({ text: 'line one\nline two\n' })] }));
  assert.equal(open(w, MERGE).querySelector('.tests-out').textContent, 'line one\nline two\n');
  next(w, snap({ acts: [rec({ text: 'line two\nline three\n', textCut: true })], at: T0 + 60000 }));
  assert.equal(opened(w, MERGE).querySelector('.tests-out').textContent, 'line one\nline two\nline three\n');
});

// Bug it guards: a Stop that stopped every action, or one of another file; a Copy that copied nothing.
test('v2 Tests actions: Stop posts the stop of that action alone; Copy puts the box text on the clipboard', async () => {
  const w = page();
  const copied = [];
  Object.defineProperty(w.navigator, 'clipboard', { value: { writeText: (t) => { copied.push(t); return Promise.resolve(); } } });
  deliver(w, snap({ acts: [rec(), rec({ id: ID2, file: X, action: 'explain', text: 'other text' })] }));
  const box = open(w, MERGE).querySelector('.tests-box');
  assert.equal(box.dataset.id, ID1);
  act(box, 'stop').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'testaction', args: ['stop', ID1], repo: 'sample' } }]);
  act(opened(w, MERGE).querySelector('.tests-box'), 'copy').click();
  await settle();
  assert.deepEqual(copied, ['first words\n']);
  assert.equal(said(w), 'Copied.');
});

// Bug it guards: a suite plan's Stop in Recent actions sent testaction stop, which a member may send and which the
// engine now refuses for a plan; it sends the admin-only suite-plan stop. Likewise a pattern scan's Stop sent
// testaction stop, by which a member stopped an admin's scan; it sends the admin-only pattern-scan stop.
test('v2 Tests actions: Stop of a suite plan or pattern scan in Recent actions posts its admin-only stop', async () => {
  const w = page('history');
  deliver(w, snap({ acts: [rec({ action: 'suite-plan', file: null }), rec({ id: ID2, action: 'pattern-scan', file: null })] }));
  act(resultRow(w, ID1), 'stop').click();
  await settle();
  act(resultRow(w, ID2), 'stop').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'suite-plan', args: ['stop', ID1], repo: 'sample' } },
    { url: 'control', body: { action: 'pattern-scan', args: ['stop', ID2], repo: 'sample' } }]);
});

// Bug it guards: a result shown with no time, CLI, model or effort, a verdict lost, or a result gone at the next render.
test('v2 Tests actions: an ended judge shows its result with time, CLI, model, effort and verdict chip, and stays in Recent actions', () => {
  const w = page();
  const end = Date.now(), done = rec({ state: 'done', start: iso(end - 125000), end: iso(end), verdict: 'split', text: 'Split it.\nVERDICT: split\n' });
  deliver(w, snap({ acts: [done] }));
  const box = open(w, MERGE).querySelector('.tests-box');
  assert.match(box.querySelector('.tests-result').textContent, /^Done in 2:05 · .+ · claude · claude-sonnet-5-5 · medium$/);
  assert.equal(box.querySelector('.chip-warn').textContent, 'split', 'the verdict word as a chip');
  assert.equal(box.querySelector('progress'), null, 'no bar once it ended');
  view(w, 'history');
  for (const at of [T0 + 60000, T0 + 120000]) {
    next(w, snap({ acts: [done], at }));
    const r = resultRow(w, ID1);
    assert.ok(r, 'kept in Recent actions');
    assert.match(r.textContent, /Judge this test.*merge\.test\.sh.*Done in 2:05 · .+ · claude · claude-sonnet-5-5 · medium.*split.*Copy/);
  }
});

// Bug it guards: a model typed under Other… that was never sent, or a Cancel that kept the pick.
test('v2 Tests actions: the Tests model: Other… shows a text field and Save posts CLI, the typed model and effort; Cancel puts back the one in force', async () => {
  const w = page('settings');
  deliver(w, snap());
  // Cancel: the one in force again, nothing sent.
  pick(act(model(w), 'tmodel-cli'), 'codex');
  assert.ok(!act(model(w), 'tmodel-cancel').hidden && act(model(w), 'tmodel-cli').value === 'codex');
  act(model(w), 'tmodel-cancel').click();
  assert.deepEqual([act(model(w), 'tmodel-cli').value, act(model(w), 'tmodel-model').value, act(model(w), 'tmodel-effort').value], ['claude', 'claude-sonnet-5-5', 'medium']);
  assert.ok(act(model(w), 'tmodel-save').hidden);
  pick(act(model(w), 'tmodel-model'), '*other');
  const other = act(model(w), 'tmodel-model-other');
  assert.ok(other, 'Other… shows a text field');
  type(other, 'claude-new-model');
  assert.ok(!act(model(w), 'tmodel-save').hidden && model(w).textContent.includes('Unsaved'));
  // #1088: In force shows only while the selects differ from it, saying what is saved.
  // Its label, then CLI, Model and Effort as measures (#2957): each [label, value].
  const inForce = () => model(w).querySelector('.tests-in-force');
  const saidOf = () => [inForce().querySelector('.board-label').textContent,
    ...Array.from(inForce().querySelectorAll('.fact-measure'), (m) => `${m.querySelector('.fact-label').textContent} ${m.querySelector('.fact-value').textContent}`)];
  assert.ok(!inForce().hidden, 'unsaved: In force shows');
  assert.deepEqual(saidOf(), ['In force', 'CLI claude', 'Model claude-sonnet-5-5', 'Effort medium'], 'unsaved: In force shows the saved one');
  assert.deepEqual(w.posts, [], 'a pick sends nothing');
  act(model(w), 'tmodel-save').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'tests', args: ['claude', 'claude-new-model', 'medium'], repo: 'sample' } }]);
  assert.deepEqual(saidOf(), ['In force', 'CLI claude', 'Model claude-new-model', 'Effort medium']);
  assert.ok(inForce().hidden, 'saved: In force would repeat the selects, so it is hidden');
  assert.ok(act(model(w), 'tmodel-save').hidden, 'saved: no longer Unsaved');
});

// The Tests model's snapshot with no Tests model in force, Claude Code's own models as given, and the pack allowing two.
function packSnap(models) {
  const d = snap({ model: null }), t = d.panels.tests.data;
  t.clis.claude.models = models;
  t.testActions.allowed = { claude: ['claude-opus-5-5', 'claude-sonnet-5-5'], opencode: [], codex: [] };
  return d;
}
const choices = (w) => Array.from(act(model(w), 'tmodel-model').options).map((o) => o.textContent);

// Bug it guards (#594): Claude Code lists no models on the host (models null), and the Tests model offered none, only a
// typed name; it offers the pack's models for that CLI, as the Rules tab does, and a pick saves as a typed name does.
test('v2 Tests actions: the Tests model offers the pack\'s models for a CLI that lists none, and saves the one picked', async () => {
  const w = page('settings');
  deliver(w, packSnap(null));
  pick(act(model(w), 'tmodel-cli'), 'claude');
  assert.deepEqual(choices(w), ['Pick a model', 'claude-opus-5-5', 'claude-sonnet-5-5', 'Other…']);
  assert.equal(act(model(w), 'tmodel-model-other'), null, 'no typed name until Other… is picked');
  pick(act(model(w), 'tmodel-model'), 'claude-sonnet-5-5');
  pick(act(model(w), 'tmodel-effort'), 'medium');
  act(model(w), 'tmodel-save').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'tests', args: ['claude', 'claude-sonnet-5-5', 'medium'], repo: 'sample' } }]);
});

// Bug it guards (#794): a CLI that lists models of its own hid the pack's, so a model added to the pack's models.allowed
// was never offered. The CLI's models come first, then the pack's it does not list, each once.
test('v2 Tests actions: the Tests model offers a CLI\'s own models with the pack\'s added, each once', () => {
  const w = page('settings');
  deliver(w, packSnap(['claude-opus-5-5', 'm1']));
  pick(act(model(w), 'tmodel-cli'), 'claude');
  assert.deepEqual(choices(w), ['Pick a model', 'claude-opus-5-5', 'm1', 'claude-sonnet-5-5', 'Other…']);
});

// Bug it guards: a runner's flaky case that showed no Put back on its case file's row, as the row's file is not the
// name the entry holds; or one that showed on another file's row. The snapshot's files name the files it counts for.
test('v2 Tests actions: Put back shows a runner-named flaky case on its case file alone, and closes its flaky issue', async () => {
  const w = page();
  deliver(w, snap());
  assert.equal(act(open(w, X), 'flaky-back'), null, 'not on a file the case does not count for');
  const b = act(open(w, MERGE), 'flaky-back');
  assert.match(b.textContent, /^Put back a flaky case: mergeclean$/);
  b.click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'test-close', repo: 'sample',
    args: ['490', 'Put back from the Board\'s Tests page: the case "mergeclean" runs on card test steps again.'] } }]);
});

// Bug it guards: a case whose only entries were cards' sightings on main (no open issue) read "Kept off as flaky", with
// Put back turned off, though card test steps still run it. The snapshot marks it off: false, and its row says nothing.
test('v2 Tests actions: a flaky case the snapshot does not mark off shows no Kept off line', () => {
  const w = page(), d = snap();
  d.panels.tests.data.flaky[0].off = false;
  deliver(w, d);
  const facts = Array.from(open(w, MERGE).querySelectorAll('.tests-flaky'), (p) => p.textContent);
  assert.ok(!facts.some((t) => t.startsWith('Kept off')), `with flaky ${JSON.stringify(d.panels.tests.data.flaky)}, the row of ${MERGE}: ${facts}`);
  assert.equal(act(open(w, MERGE), 'flaky-back'), null, 'no Put back for a case that is not kept off');
});

// Bug it guards: a case kept off again (Keep a case off) after Put back closed its flaky issue lost its Kept off line;
// shown, its Put back would close the closed issue again and leave it off. The line shows, with Put back turned off.
test('v2 Tests actions: a case kept off with its flaky issue closed shows Kept off with Put back turned off', () => {
  const w = page(), d = snap();
  d.panels.tests.data.flaky[0].closed = true;
  deliver(w, d);
  const facts = Array.from(open(w, MERGE).querySelectorAll('.tests-flaky'), (p) => p.textContent);
  assert.ok(facts.some((t) => t.startsWith('Kept off as flaky: mergeclean')), `with flaky ${JSON.stringify(d.panels.tests.data.flaky)}, the row of ${MERGE}: ${facts}`);
  const b = act(open(w, MERGE), 'flaky-back');
  assert.equal(b.disabled, true, `with flaky ${JSON.stringify(d.panels.tests.data.flaky)}, Put back is not turned off`);
  assert.match(b.title, /^Its flaky issue #490 is closed/);
});

// Bug it guards (#1079): a file recorded flaky twice within the flaky days read as flaky for the first time, so a
// second fix was filed as if new. Its row names the issue of its earlier fix (flakyAgain); a file with none says nothing.
test('v2 Tests actions: a file flaky again names the issue of its earlier fix', () => {
  const w = page(), d = snap();
  d.panels.tests.data.tests.files.find((f) => f.file === MERGE).flakyAgain = 77;
  deliver(w, d);
  const facts = (file) => Array.from(open(w, file).querySelectorAll('.tests-flaky'), (p) => p.textContent);
  assert.ok(facts(MERGE).includes('Flaky again since its fix #77'), `the row of ${MERGE}: ${facts(MERGE)}`);
  assert.ok(!facts(X).some((t) => t.startsWith('Flaky again')), `the row of ${X}: ${facts(X)}`);
});

// Bug it guards (issue 214): Keep off on an engine case file recorded the runner, conveyor/conveyor.test.sh, though a
// card's run runs and names each case file as a test file of its own (.conveyor/test-changed.sh): the flaky list named
// the runner. Each file, an engine case file too, keeps its own name.
for (const [file, entry] of [[MERGE, `${MERGE}: mergeclean`], [X, `${X}: mergeclean`]]) {
  test(`v2 Tests actions: Keep a case off of ${file} records ${entry}`, async () => {
    const w = page();
    deliver(w, snap());
    act(open(w, file), 'more').click();
    act(opened(w, file), 'flaky-off').click();
    type(act(opened(w, file), 'keep-case'), 'mergeclean');
    type(act(opened(w, file), 'keep-why'), 'fails one run in ten');
    act(opened(w, file), 'keep-confirm').click();
    await settle();
    assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'flaky-off', args: [entry, 'fails one run in ten'], repo: 'sample' } }]);
  });
}
