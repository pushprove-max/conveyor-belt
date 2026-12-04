// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests destination (issue 2784) on its page, in jsdom: the Tests panels (panels/tests.js and its
// parts) as v2.html draws them, an opened row's tab ids through a refresh, and Bulk Optimize's preview as a modal in
// the overlay slot (parts/ct-overlays.js) in the middle of the page. index.html's preview, drawn in the bar of the files
// selected, is dashboard-view.tests-select.test.mjs's. Shared setup: dashboard-view.helpers.mjs (TA.snap(): the three
// files of TESTS, with the Tests model) and dashboard-view.ct2-helpers.mjs (v2.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, act, cases, clone, TA } from './dashboard-view.helpers.mjs';
import { v2, $, key } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { MERGE, X, snap, tp, sp, rowOf, open, type } = TA;
const NEW = 'conveyor/tests/new.test.sh';
// TA.snap()'s files, X the runner (whole suite only), and NEW a file with no timed run; the engine's hard box on.
function data() {
  const d = snap(), files = d.panels.tests.data.tests.files;
  d.panels.tests.data.tests.settings.box = { on: true };
  Object.assign(files.find((f) => f.file === X), { wholeOnly: true });
  files.push({ ...clone(files.find((f) => f.file === X)), file: NEW, wholeOnly: false, cpu: null, median: null, change: null, runs: [], lastRun: null, timedRuns: 0 });
  return d;
}
function show(query = '?tab=tests', d = data()) { const w = v2({ query }); deliver(w, d); return w; }
const pick = (w, f) => act(rowOf(w, f), 'select').click();
const modal = (w) => $(w, '#overlay-bg > .tests-optimize-modal');
const items = (w) => Array.from(modal(w).querySelectorAll('.tests-preview [data-file]'), (i) => i.dataset.file);
const names = (w) => Array.from(tp(w).querySelectorAll('.tests-row'), (r) => r.dataset.file);
const results = (list) => ({ ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ results: list })) });

// Bugs it catches: the Explorer on v2 with no phone Sort bar (All that match, the Sort select, Reverse); a Reverse that
// does not turn the order round; a sort that put a file with no timed run first when reversed.
test('v2 Tests: the Sort bar sorts, Reverse turns the timed files round, and an untimed file stays last both ways', () => {
  const w = show();
  const sel = act(tp(w), 'sort-pick');
  assert.ok(act(tp(w), 'select-pick') && act(tp(w), 'sort-flip'), 'All that match and Reverse are in the Sort bar');
  sel.value = 'cpu'; sel.dispatchEvent(new w.Event('change'));
  const high = names(w);
  assert.equal(high.at(-1), NEW, 'highest first: the untimed file is last');
  assert.ok(high.length >= 3, `two or more timed files to turn round: ${high}`);
  act(tp(w), 'sort-flip').click();
  assert.deepEqual(names(w), [...high.slice(0, -1).reverse(), NEW], 'lowest first: the timed files turned round, the untimed file still last');
});

// Bugs it catches: no Update the test map on v2's Explorer for a map behind main, or one that sends no testmap update;
// an opened row's Overview with other tiles than the six (Last 4 runs, Last Optimize among them), or tiles a refresh
// does not draw again with the new figures.
test('v2 Tests: Update the test map sends the update, and an opened row shows the six Overview tiles live', () => {
  const d = data();
  d.panels.tests.data.testMap = { state: 'made', sources: 12, tests: 5, age: 3, made: '2026-11-15T10:00:00Z', seconds: 200, tool: 'V8 coverage', toolWhy: null, suiteSec: 180, build: null };
  const w = show('?tab=tests', d);
  w.reply = TA.reply('conveyor: updated the test map');
  act(tp(w), 'map-update').click();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'testmap', args: ['update'], repo: 'sample' }]);
  const tiles = () => Array.from(open(w, MERGE).querySelectorAll('.tests-tiles > .tests-tile'));
  assert.deepEqual(tiles().map((t) => t.dataset.tile), ['cpu', 'runs', 'optimize', 'clock', 'caught', 'mutants']);
  assert.deepEqual(tiles().slice(1, 3).map((t) => t.querySelector('.tests-tile-label').textContent), ['Last 4 runs', 'Last Optimize']);
  const cpu = () => tiles()[0].querySelector('.tests-tile-big').textContent, was = cpu();
  const d2 = clone(d);
  d2.panels.tests.data.tests.files.find((f) => f.file === MERGE).cpu += 5;
  next(w, d2);
  assert.notEqual(cpu(), was, `a refresh draws CPU now again: ${was}`);
});

// Bugs it catches: Test settings' Hard box drawn as a control you can change; an Auto-file rule whose Measure offers
// other than the four measures, or whose limit is not a number field.
test('v2 Tests: Settings shows the Hard box read-only and the four Auto-file measures with a number limit', () => {
  const s = show('?tab=tests&view=settings'), box = sp(s).querySelector('[data-limit="box"]');
  assert.ok(box, 'Settings shows the Hard box');
  assert.equal(box.querySelector('input, select, button, textarea'), null, 'the Hard box has no control');
  const measure = act(sp(s), 'rule-measure-field');
  assert.deepEqual(Array.from(measure.options, (o) => o.value), ['usual', 'clock', 'flaky', 'failed']);
  assert.equal(act(sp(s), 'rule-limit-field').type, 'number');
});

// Bug it catches: the ids that tie an opened row's tabs to their panes came from a counter that went up at each draw,
// so each refresh gave the tabs new ids: aria-controls changed under a screen reader, and patch() rewrote each of them.
test('v2 Tests: an opened row keeps its tab and pane ids through a refresh, and another row gets other ids', () => {
  const d = data(), w = show('?tab=tests', d);
  const ids = (f) => Array.from(open(w, f).querySelectorAll('[role="tab"]'), (t) => [t.id, t.getAttribute('aria-controls')]);
  const before = ids(MERGE);
  const d2 = clone(d);
  d2.panels.tests.data.tests.files.forEach((f) => { if (f.cpu !== null) f.cpu += 1; });
  next(w, d2);
  assert.deepEqual(ids(MERGE), before, 'the refresh kept the ids');
  before.forEach(([, pane]) => assert.ok(w.document.getElementById(pane), `the pane ${pane} is on the page`));
  const other = ids(X).map(([id]) => id);
  assert.equal(other.filter((id) => before.some(([b]) => b === id)).length, 0, 'X\'s tabs have ids of their own');
});

// Bugs it catches: Bulk Optimize's preview drawn in the bar of the files selected, under the table, not in a modal in
// the middle of the page (the mockup's); the runner (whole suite only) in it; Esc that closed the modal but left the
// preview asked, so the next refresh drew it again (the note then says nothing was filed: only an ended preview says it).
test('v2 Tests: Bulk Optimize opens a centred modal with the runner left out; Esc ends it and a refresh does not open it again', () => {
  const d = data(), w = show('?tab=tests', d);
  pick(w, MERGE); pick(w, X);
  act(tp(w), 'bulk-optimize').click();
  assert.ok(modal(w) && !modal(w).hidden, 'the preview is a modal in the overlay slot');
  assert.ok($(w, '#overlay-bg').classList.contains('center') && !$(w, '#overlay-bg').hidden, 'in the middle of the page');
  assert.equal(modal(w).getAttribute('aria-modal'), 'true');
  assert.equal(tp(w).querySelector('.tests-selbar-preview'), null, 'the bar draws no preview of its own');
  assert.deepEqual(items(w), [MERGE], 'one issue: the runner is not in it');
  assert.match(modal(w).textContent, new RegExp(`Left out: ${X.replace(/[.]/g, '\\.')}: It runs other test files`));
  assert.equal(w.document.activeElement, act(modal(w), 'many-title'), 'the focus is on the first title');
  key(w, 'Escape', w.document.activeElement);
  assert.ok(modal(w).hidden, 'Esc closes the modal');
  // New figures: a snapshot the same as the last one draws nothing again, so it would not reach the modal at all.
  const d2 = clone(d);
  d2.panels.tests.data.tests.files.find((f) => f.file === MERGE).cpu += 1;
  next(w, d2);
  assert.ok(modal(w).hidden, 'a refresh does not open it again');
  assert.equal(tp(w).querySelector('.tests-note').textContent, 'Closed. Nothing was filed.', 'the preview ended');
  assert.deepEqual(w.posts, [], 'nothing was filed');
});

// Bugs it catches: a draft that could not be taken out of Bulk Optimize (the mockup's Remove), or File N issues that
// kept the old N or still sent the file removed.
test('v2 Tests: Remove takes one draft out of Bulk Optimize, and File sends only the others', async () => {
  const w = show();
  const third = names(w).find((f) => f !== MERGE && f !== X && f !== NEW);
  pick(w, MERGE); pick(w, third);
  act(tp(w), 'bulk-optimize').click();
  assert.deepEqual(items(w).sort(), [MERGE, third].sort());
  act(modal(w).querySelector(`.tests-preview [data-file="${MERGE}"]`), 'many-remove').click();
  assert.deepEqual(items(w), [third], 'the removed draft is gone');
  assert.equal(act(modal(w), 'bulk-file').textContent, 'File 1 issue');
  w.reply = results([{ file: third, id: 'https://github.com/example/sample/issues/602' }]);
  act(modal(w), 'bulk-file').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body.args[0]), [third], 'only the draft kept is filed');
  assert.ok(modal(w).hidden, 'filed: the modal closed');
});

// Bugs it catches: while File N issues waits for the build machine, the modal showed no progress (the bar that says it
// is behind the modal), and Close or Esc dismissed it as if nothing were filed while the filing went on.
test('v2 Tests: Bulk Optimize shows its progress and keeps Close, Esc and its fields off while it files', async () => {
  const w = show();
  pick(w, MERGE);
  act(tp(w), 'bulk-optimize').click();
  let answer;
  w.reply = { ok: true, status: 200, text: () => new Promise((r) => { answer = r; }) };
  act(modal(w), 'bulk-file').click();
  await settle();
  assert.ok(modal(w).querySelector('.tests-sending progress'), 'the modal shows a bar');
  assert.match(modal(w).querySelector('.tests-sending').textContent, /Filing 1 issue: sent to the build machine/);
  assert.ok(['bulk-close', 'bulk-file', 'bulk-cancel', 'many-remove', 'many-title'].every((a) => act(modal(w), a).disabled), 'its controls are off');
  key(w, 'Escape', w.document.body);
  assert.ok(!modal(w).hidden, 'Esc does not close it while it files');
  answer(JSON.stringify({ results: [{ file: MERGE, id: 'https://github.com/example/sample/issues/603' }] }));
  await settle();
  assert.ok(modal(w).hidden, 'the answer closes it');
});

// Bugs it catches: a title made empty in the modal, or a file the build machine refused, said why only in the bar
// behind it, which the modal hides; the modal stayed open after the issues were filed.
test('v2 Tests: Bulk Optimize says in the modal why it files nothing, files the issue typed, then closes', async () => {
  const w = show();
  pick(w, MERGE);
  act(tp(w), 'bulk-optimize').click();
  const title = act(modal(w), 'many-title');
  type(title, '');
  act(modal(w), 'bulk-file').click();
  assert.equal(modal(w).querySelector('.tests-refused').textContent, `Type a title of one line and a text for the issue about ${MERGE} first.`);
  assert.deepEqual(w.posts, [], 'nothing was filed');
  type(title, 'Merge the setup of the merge cases');
  const body = act(modal(w), 'many-body').value.trim();
  w.reply = { ok: false, status: 400, text: () => Promise.resolve('The GitHub token is missing.') };
  act(modal(w), 'bulk-file').click();
  await settle();
  assert.ok(!modal(w).hidden, 'refused: the modal stays open');
  assert.match(modal(w).querySelector('.tests-refused').textContent, new RegExp(`^${MERGE.replace(/[.]/g, '\\.')}: .*token is missing`));
  w.posts.splice(0);
  w.reply = results([{ file: MERGE, id: 'https://github.com/example/sample/issues/601' }]);
  act(modal(w), 'bulk-file').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'test-issue', repo: 'sample', args: [MERGE, 'Merge the setup of the merge cases', body] } }]);
  assert.ok(modal(w).hidden, 'filed: the modal closed');
  assert.match(tp(w).querySelector('.tests-selbar').textContent, /issues\/601/, 'the bar shows the answer');
});
