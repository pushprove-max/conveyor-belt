// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests › File Explorer (index.html): the layout and the selection (issue 73): the checkboxes, the bar
// of the files selected with Judge, Optimize and Run on all of them in one POST, the answer for each file and the files
// left out with why; the figures that filter; and the column hints. Optimize's preview is the modal in the overlay slot
// (its own behaviour is in dashboard-view.ct2-tests.test.mjs). The Test settings panel is in
// dashboard-view.ct2-tests-limits.test.mjs. Shared setup: dashboard-view.helpers.mjs (TA.snap(): the three files of
// TESTS, with the Tests model and the actions) and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, act, cases, clone, css, iso, T0, TA } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { MERGE, X, ID1, rec, snap, tp, rowOf, type, reply } = TA;
const E2E = 'conveyor/tests/e2e.test.sh', BIG = 'conveyor/tests/big.test.sh';
// Four files: MERGE and BIG wait more than they work (2.5 times their CPU on the clock), E2E slow on purpose, X fast.
// X is the runner (wholeOnly) when `runner` is set.
function four({ model, runner = false } = {}) {
  const d = snap(model === undefined ? {} : { model }), files = d.panels.tests.data.tests.files;
  files.push({ ...clone(files[1]), file: BIG, cpu: 20, issue: null, flaky: 0, slower: false, failedSteps: 0 });
  if (runner) Object.assign(files.find((f) => f.file === X), { wholeOnly: true });
  return d;
}
const page = () => v2({ query: '?tab=tests&view=explorer' });
const show = (o) => { const w = page(); deliver(w, four(o)); return w; };
const names = (w) => Array.from(tp(w).querySelectorAll('.tests-row'), (r) => r.dataset.file);
const checked = (w) => Array.from(tp(w).querySelectorAll('.tests-row')).filter((r) => act(r, 'select').checked).map((r) => r.dataset.file);
const pick = (w, f) => act(rowOf(w, f), 'select').click();
const filter = (w, k) => tp(w).querySelector(`[data-act="filter"][data-filter="${k}"]`).click();
const bar = (w) => tp(w).querySelector('.tests-selbar');
const answers = (w) => Array.from(bar(w).querySelectorAll('.tests-selbar-answers li'), (l) => l.textContent);
const results = (list) => ({ ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ results: list })) });
// Optimize's preview: the modal in the overlay slot, and the preview in it.
const modal = (w) => $(w, '#overlay-bg > .tests-optimize-modal');
const preview = (w) => modal(w).querySelector('.tests-selbar-preview');

// Bug it guards (D1): the header checkbox that selected every file, the hidden ones too, or a bar that miscounted.
test('Tests select: with the Waits filter, the header checkbox selects only the rows that wait, and the bar says their count', () => {
  const w = show();
  assert.equal(bar(w), null, 'no bar with no file selected');
  filter(w, 'waits');
  assert.deepEqual(names(w), [MERGE, BIG]);
  act(tp(w), 'select-all').click();
  filter(w, 'all');
  assert.deepEqual(names(w).length, 4);
  assert.deepEqual(checked(w), [MERGE, BIG], 'the rows that wait alone');
  assert.equal(tp(w).querySelector('.tests-selected').textContent, '2 selected', 'the header says it');
  assert.equal(bar(w).querySelector('.tests-selbar-count').textContent, '2 selected');
  assert.equal(bar(w).querySelector('.tests-selbar-count').closest('[aria-live]').getAttribute('aria-live'), 'polite', 'the bar is announced');
  assert.equal(act(tp(w), 'select-all').indeterminate, true, 'some of the rows shown are selected');
  act(bar(w), 'bulk-clear').click();
  assert.deepEqual([checked(w), bar(w)], [[], null], 'Clear: none selected, no bar');
});

// Bug it guards (D2): one POST a file (Judge on 20 files, 20 asks), an answer for the selection as a whole that hid the
// file refused, or a started judge its row did not show; (#100) a bar that said nothing while the POST waited, then
// only "taken" and an id: never that the judge ran, nor its verdict and text.
test('Tests select: Judge in the bar posts one testaction with the files selected; the bar shows each file from sent to its verdict', async () => {
  const w = show();
  pick(w, X); pick(w, MERGE);
  let go;
  w.reply = new Promise((r) => { go = r; });
  act(bar(w), 'bulk-judge').click();
  assert.deepEqual(answers(w), ['Judge this test: sent to the build machine, waiting for its answer.'], 'at the click');
  go(results([{ file: MERGE, id: ID1 }, { file: X, refused: `conveyor: testaction: ${X} is not a test file of main` }]));
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'testaction', args: ['judge', MERGE, X], repo: 'sample' } }]);
  assert.deepEqual(answers(w), [`${MERGE}: Judge this test: Running: 0:00 of the 15:00 time limit`, `${X}: Judge this test, refused: conveyor: testaction: ${X} is not a test file of main`]);
  const done = rec({ state: 'done', start: iso(T0 - 65000), end: iso(T0), verdict: 'split', text: 'Split **it**.\nVERDICT: split\n' }), d = four();
  d.panels.tests.data.testActions.actions = [done];
  next(w, d);
  const line = bar(w).querySelector('.tests-selbar-answers li');
  assert.match(line.textContent, /^conveyor\/tests\/merge\.test\.sh: Judge this test: Done in 1:05 · .+ · claude · claude-sonnet-5-5 · medium/);
  assert.equal(line.querySelector('.chip-warn').textContent, 'split', 'its verdict');
  assert.equal(line.querySelector('details .tests-md strong').textContent, 'it', 'its text, formatted, to open');
  act(rowOf(w, MERGE), 'open').click();
  assert.equal(tp(w).querySelector('.tests-open .tests-box').dataset.id, ID1, 'its row shows the judge it started');
});

// Bug it guards (#1859): a list action whose request got no answer (the browser gave up while the build machine ran
// the files) marked every file refused, though the build machine had done them all, so the owner pressed it again.
test('Tests select: a list action with no answer marks no file refused and says once to check each row', async () => {
  const w = show();
  pick(w, X); pick(w, MERGE);
  let drop;
  w.reply = new Promise((_, no) => { drop = no; });
  act(bar(w), 'bulk-run').click();
  drop(new TypeError('Failed to fetch'));
  await settle();
  assert.equal(w.posts.splice(0).length, 1, 'one POST of the list');
  const lost = "No answer came back. The build machine may have done some of them: check each file's row before you press it again.";
  assert.deepEqual(answers(w), [lost], 'the bar has the one line, no line a file');
  assert.equal(bar(w).querySelector('.tests-refused'), null, 'no file is marked refused');
  assert.equal(tp(w).querySelector('.tests-note').textContent, lost, 'the page says the same, not "Not done"');
});

// Bug it guards: the answer's headers came but the connection dropped during its body, so r.text() rejected; that
// rejection skipped the code that clears S.busy, and the page stayed on Sending and refused every later action.
test('Tests select: a list action whose answer breaks off during the body frees the page and says to check each row', async () => {
  const w = show();
  pick(w, X); pick(w, MERGE);
  w.reply = { ok: true, status: 200, headers: { get: () => null }, text: () => Promise.reject(new TypeError('network error')) };
  act(bar(w), 'bulk-run').click();
  await settle();
  assert.equal(w.posts.splice(0).length, 1, 'one POST of the list');
  const lost = "No answer came back. The build machine may have done some of them: check each file's row before you press it again.";
  assert.equal(tp(w).querySelector('.tests-note').textContent, lost, 'the page says no answer came, not Sending');
  w.reply = results([{ file: X, ok: true, text: 'queued' }, { file: MERGE, ok: true, text: 'queued' }]);
  act(bar(w), 'bulk-run').click();
  await settle();
  assert.equal(w.posts.length, 1, 'the next action is sent, not refused as busy');
});

// Bug it guards: a judge asked for with no Tests model, which the engine refuses for each file; Run needs none; (#100)
// a disabled Judge whose click did nothing: a click says why for each file in the bar, and sends nothing.
test('Tests select: with no Tests model, Judge in the bar says why on a click and sends nothing; Run posts one testaction run', async () => {
  const w = show({ model: null });
  pick(w, MERGE); pick(w, BIG);
  assert.match(bar(w).textContent, /Judge: Set the Tests model first\./);
  act(bar(w), 'bulk-judge').click();
  assert.deepEqual(answers(w), [`${MERGE}: left out of Judge this test: Set the Tests model first.`, `${BIG}: left out of Judge this test: Set the Tests model first.`, 'No file to act on.']);
  assert.deepEqual(w.posts, []);
  w.reply = reply(ID1);
  act(bar(w), 'bulk-run').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body.args), [['run', MERGE, BIG]]);
});

// Bug it guards: a list of 21 files sent, which the server refuses whole (TEST_FILES_MAX), with no word of why.
test('Tests select: more than 20 files selected sends nothing and says to select fewer', async () => {
  const w = page(), d = four(), files = d.panels.tests.data.tests.files;
  for (let i = files.length; i < 21; i += 1) files.push({ ...clone(files[2]), file: `lib/t${i}.test.sh` });
  deliver(w, d);
  act(tp(w), 'select-all').click();
  act(bar(w), 'bulk-run').click();
  act(bar(w), 'bulk-optimize').click();
  await settle();
  assert.deepEqual(w.posts, []);
  assert.equal(modal(w), null, 'no preview of 21 issues');
  assert.match(bar(w).textContent, /At most 20 files at a time: 21 are selected\. Select fewer\./);
});

// Bug it guards (D2): issues filed with no look at them, a Cancel that filed, an Optimize issue for the runner (which
// no change can make faster), or an edit lost before the filing.
test('Tests select: Optimize previews one issue a file and leaves the runner out with why; "File N issues" posts one test-issue', async () => {
  const w = show({ runner: true });
  pick(w, MERGE); pick(w, X); pick(w, BIG);
  act(bar(w), 'bulk-optimize').click();
  const items = () => Array.from(preview(w).querySelectorAll('[data-file]'));
  assert.deepEqual(items().map((i) => [i.dataset.file, act(i, 'many-title').value]),
    [[MERGE, `Optimize the test file ${MERGE}`], [BIG, `Optimize the test file ${BIG}`]]);
  assert.match(preview(w).textContent, new RegExp(`Left out: ${X.replace(/[.]/g, '\\.')}: It runs other test files`));
  assert.equal(act(modal(w), 'bulk-file').textContent, 'File 2 issues');
  act(modal(w), 'bulk-cancel').click();
  assert.deepEqual([w.posts, modal(w).hidden], [[], true], 'Cancel files nothing');
  act(bar(w), 'bulk-optimize').click();
  type(act(items()[1], 'many-body'), 'Split it in two.');
  const first = act(items()[0], 'many-body').value;
  let go;
  w.reply = new Promise((r) => { go = r; });
  act(modal(w), 'bulk-file').click();
  assert.equal(answers(w)[0], 'Optimize: sent to the build machine, waiting for its answer.', '#100: the bar says it is sent at the click');
  go(results([{ file: MERGE, id: 'https://github.com/example/sample/issues/601' }, { file: BIG, id: 'https://github.com/example/sample/issues/602' }]));
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'test-issue', repo: 'sample',
    args: [MERGE, `Optimize the test file ${MERGE}`, first.trim(), BIG, `Optimize the test file ${BIG}`, 'Split it in two.'] } }]);
  assert.deepEqual(answers(w), [`${MERGE}: Optimize, taken: https://github.com/example/sample/issues/601`, `${BIG}: Optimize, taken: https://github.com/example/sample/issues/602`,
    `${X}: left out of Optimize: It runs other test files, and each of them is timed on its own.`]);
});

// Bug it guards (#104): "File N issues" with a title cleared said why only in the note at the page foot; the preview of
// the files selected, by the button clicked, showed nothing.
test('Tests select: "File N issues" with a title cleared posts nothing and the preview says which file needs a title', async () => {
  const w = show();
  pick(w, MERGE);
  act(bar(w), 'bulk-optimize').click();
  type(act(preview(w).querySelector('[data-file]'), 'many-title'), '');
  act(modal(w), 'bulk-file').click();
  await settle();
  assert.deepEqual(w.posts, []);
  assert.deepEqual(Array.from(modal(w).querySelectorAll('.tests-refused'), (l) => l.textContent), [`Type a title of one line and a text for the issue about ${MERGE} first.`]);
  assert.ok(!modal(w).hidden && preview(w), 'the preview stays open to fix it');
});

// Bug it guards: the Optimize title field a refresh keeps (it has the focus) lost its input handler, so a title typed
// after the refresh was not the one "File N issues" posted.
test('Tests select: an Optimize title typed after a refresh kept its field is the title "File 1 issue" posts', async () => {
  const w = page(), d = four();
  deliver(w, d);
  pick(w, MERGE);
  act(bar(w), 'bulk-optimize').click();
  const title = () => act(preview(w).querySelector('[data-file]'), 'many-title'), el = title();
  el.focus();
  const d2 = clone(d);
  d2.panels.tests.data.tests.files.forEach((f) => { f.cpu += 1; });
  next(w, d2);
  assert.equal(title(), el, 'the focused title field is the node it was after a refresh of the CPU figures');
  type(el, 'Merge the setup of the merge cases');
  const body = act(preview(w).querySelector('[data-file]'), 'many-body').value;
  act(modal(w), 'bulk-file').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'test-issue', repo: 'sample', args: [MERGE, 'Merge the setup of the merge cases', body.trim()] } }]);
});

// Bug it guards: a figure that counted the files of a status, with no way to see which ones. No figure counts files
// over a CPU budget, which no test file has (#349).
test('Tests select: a figure that counts files is a button that shows them alone, as its chip does', () => {
  const w = show();
  const fig = (k) => tp(w).querySelector(`[data-figure="${k}"]`);
  assert.equal(fig('files').querySelector('.rules-what').textContent, 'Timed files');
  assert.equal(fig('files').tagName, 'DIV', 'all the files: no filter to set');
  assert.equal(fig('over'), null, 'no figure of files over budget');
  fig('slower').click();
  assert.deepEqual(names(w), [MERGE]);
  assert.deepEqual([fig('slower').getAttribute('aria-pressed'), tp(w).querySelector('[data-filter="slower"]').getAttribute('aria-pressed')], ['true', 'true']);
  fig('waits').click();
  assert.deepEqual(names(w), [MERGE, BIG], 'both last ran 2.5 times their CPU time');
  assert.equal(tp(w).querySelector('[data-filter="waits"]').getAttribute('aria-pressed'), 'true');
});

// Bug it guards: a column named "Clock / CPU" that the owner could not read without asking. Each heading has a hint,
// read with it (aria-describedby).
test('Tests select: each column heading has a hint, tied to its button', () => {
  const w = show();
  const hint = (k) => { const b = act(tp(w), `sort-${k}`); return w.document.getElementById(b.getAttribute('aria-describedby')); };
  for (const k of ['file', 'cpu', 'median', 'change', 'runs', 'clock', 'count', 'took', 'caught', 'status']) assert.ok(hint(k) && hint(k).textContent.length > 10, k);
  assert.equal(hint('clock').textContent, 'Wall time divided by CPU time. Above 2× the file waits more than it works.');
  // jsdom lays nothing out, so the stylesheet is read: the hint shows on hover and on keyboard focus of its heading.
  assert.match(css, /\.tests-table th:hover \.tests-hint, \.tests-table th:focus-within \.tests-hint \{ display: block; \}/);
});
