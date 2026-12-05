// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests › File Explorer (index.html) (#520): the figures and the table of test files, its filters, a
// row opened, and a file's "slow on purpose" mark saved from its row. No test file has a CPU budget (#349). Shared
// setup: dashboard-view.helpers.mjs (TESTS: three files, merge.test.sh slower than usual) and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { P, TESTS, clone, deliver, next, settle, full, act, panel, cases } from './dashboard-view.helpers.mjs';
import { v2, showAt } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const tp = (w) => panel(w, 'tests');
const page = () => v2({ query: '?tab=tests&view=explorer' });
const MERGE = 'conveyor/tests/merge.test.sh';
const rows = (w) => Array.from(tp(w).querySelectorAll('.tests-row'));
const cells = (r) => Array.from(r.children, (td) => td.textContent);
const rowOf = (w, f) => rows(w).find((r) => r.dataset.file === f);
const opened = (w, f) => Array.from(tp(w).querySelectorAll('.tests-open')).find((r) => r.dataset.file === f);
const said = (w) => tp(w).querySelector('.tests-note').textContent;
const type = (el, v) => { el.value = v; el.dispatchEvent(new el.ownerDocument.defaultView.Event('input')); };
const figure = (w, k) => { const f = tp(w).querySelector(`[data-figure="${k}"]`); return f && f.querySelector('.rules-big').textContent; };
const open = (w, f) => { act(rowOf(w, f), 'open').click(); return opened(w, f); };
// An item of an opened row's More menu picked (issue 73); the row as it is then.
const menu = (w, f, item) => { act(opened(w, f), 'more').click(); act(opened(w, f), item).click(); return opened(w, f); };

// Bug: a file that got three times slower showed no change when it was over the one budget from the start. Each row
// compares the file with its own median, and the files that need a look come first. Bug caught too (#349): a row or
// figure still flags a file over a CPU budget, which no test file has.
test('v2 Tests: a snapshot with 3 files gives 3 rows with now, median and change; the file slower than usual has that chip and comes first', () => {
  const w = page();
  deliver(w, full());
  assert.deepEqual(rows(w).map((r) => cells(r).slice(0, 4)), [
    [MERGE, '12.0', '6.0', '+100%'],
    ['conveyor/tests/e2e.test.sh', '40.0', '39.0', '+3%'],
    ['.claude/scripts/__tests__/x.test.mjs', '2.0', '4.0', '-50%']], 'merge needs a look: first; then the highest CPU s');
  assert.deepEqual(cells(rowOf(w, MERGE)).slice(5, 7), ['2.5×', '7']);
  assert.match(rowOf(w, MERGE).querySelector('.tests-status .rules-marks').textContent, /^Slower than usual.*Waits.*Flaky.*Fails often.*#480$/);
  assert.doesNotMatch(cells(rowOf(w, 'conveyor/tests/e2e.test.sh')).at(-1), /Slower than usual/, 'slow on purpose: not "Slower than usual"');
  // The Suite speed box's Target (min) line (.tests-speed-budget, 2faf6c860) names the machine's CPU budget, not a
  // file's: that line alone is left out.
  const view = tp(w).cloneNode(true);
  view.querySelectorAll('.tests-speed-budget').forEach((x) => x.remove());
  assert.doesNotMatch(view.textContent, /budget/i, 'no row, figure or chip names a budget');
  assert.match(cells(rowOf(w, 'conveyor/tests/e2e.test.sh')).at(-1), /Slow on purpose/);
  assert.match(cells(rows(w)[2]).at(-1), /Faster/);
  assert.equal(rowOf(w, MERGE).querySelector('.tests-bars').getAttribute('aria-label'), 'Last runs, oldest first: 11.0, 11.5, 12.0 CPU s');
  assert.deepEqual(['files', 'over', 'slower', 'waits', 'wait', 'run'].map((k) => figure(w, k)), ['3', null, '1', '1', '2 min', '1 h 00 min']);
});

test('v2 Tests: a filter chip shows only its rows, and its count matches', () => {
  const w = page();
  deliver(w, full());
  const chips = () => Array.from(tp(w).querySelectorAll('[data-act="filter"]'), (b) => b.textContent);
  assert.deepEqual(chips(), ['All 3', 'Slower than usual 1', 'Faster 1', 'Waits 1', 'Flaky 1', 'Fails often 1', 'Has an issue 1', 'Slow on purpose 1'],
    'a status no file has gets no chip');
  const pick = (k) => Array.from(tp(w).querySelectorAll('[data-act="filter"]')).find((b) => b.dataset.filter === k).click();
  pick('purpose');
  assert.deepEqual(rows(w).map((r) => r.dataset.file), ['conveyor/tests/e2e.test.sh']);
  assert.equal(tp(w).querySelector('[data-filter="purpose"]').getAttribute('aria-pressed'), 'true');
  pick('faster');
  assert.deepEqual(rows(w).map((r) => r.dataset.file), ['.claude/scripts/__tests__/x.test.mjs']);
  pick('all');
  assert.equal(rows(w).length, 3);
});

test('v2 Tests: a row opens to list its runs, each with a link to its card, its median and its mark', () => {
  const w = page();
  deliver(w, full());
  const more = open(w, MERGE);
  assert.equal(act(rowOf(w, MERGE), 'open').getAttribute('aria-expanded'), 'true');
  // Its runs are on its Timeline (issue 130), newest first.
  assert.deepEqual(Array.from(more.querySelectorAll('.tests-run a.issue'), (a) => [a.textContent, a.getAttribute('href')]),
    [['#509', `${P}/509`], ['#451', `${P}/451`], ['#435', `${P}/435`]], 'the cards that ran it, newest first');
  assert.equal(more.querySelector('.tests-run .tests-tl-what').textContent, '12.0 CPU s · 30.0 s on the clock · card #509');
  assert.match(more.querySelectorAll('.tests-run')[2].textContent, /clock not recorded/);
  // Its median is under CPU now, on its Overview, and no budget (#349).
  assert.equal(more.querySelector('[data-tile="cpu"] .tests-tile-sub').textContent, 'Median: 6.0 CPU s.');
  assert.doesNotMatch(more.textContent, /budget/i);
  // Issue 73: the mark is set from the More menu; its editor shows once picked there, with where it saves. No item
  // sets a budget (#349).
  assert.equal(more.querySelector('.rules-row'), null, 'no editor until picked from More');
  act(opened(w, MERGE), 'more').click();
  assert.equal(act(opened(w, MERGE), 'menu-budget'), null, 'no Set a budget for this file');
  act(opened(w, MERGE), 'menu-mark').click();
  assert.deepEqual(Array.from(opened(w, MERGE).querySelectorAll('.rules-row'), (r) => [r.querySelector('.board-label').textContent, r.querySelector('.tests-where').textContent]),
    [['Mark as slow on purpose', 'Saves to: Pack file: this project']]);
  act(rowOf(w, MERGE), 'open').click();
  assert.equal(opened(w, MERGE), undefined, 'and closes again');
});

// The mark asks for the reason: the engine refuses a mark with none, so the page sends none.
test('v2 Tests: Mark as slow on purpose with no reason does not post; with one it posts the reason', async () => {
  const w = page();
  deliver(w, full());
  open(w, MERGE);
  let more = menu(w, MERGE, 'menu-mark');
  assert.ok(act(more, 'slow-mark-field'), 'it asks for the reason');
  act(more, 'slow-mark-save').click();
  await settle();
  assert.deepEqual(w.posts, [], 'no reason: nothing sent');
  assert.equal(said(w), 'Type why the file is slow on purpose first.');
  type(act(more, 'slow-mark-field'), '  merges 40 branches  ');
  act(more, 'slow-mark-save').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'test-settings', args: ['slow-mark', MERGE, 'merges 40 branches'], repo: 'sample' }]);
});

test('v2 Tests: a project with no file times shows its step figures and the state, and no table', () => {
  const w = page();
  const d = full();
  d.panels.tests.data.tests = { ...clone(TESTS), files: [], slower: [], totals: { files: 0, slower: 0, steps: { count: 4, waitSec: 30, runSec: 600 } } };
  deliver(w, d);
  assert.match(tp(w).textContent, /No file times for this project/);
  assert.match(tp(w).textContent, /conveyor\/tools\/testtime\.sh prints this line/, 'with what starts the record');
  assert.equal(tp(w).querySelector('.tests-table'), null);
  assert.deepEqual([figure(w, 'files'), figure(w, 'wait'), figure(w, 'run')], [null, '30 s', '10 min']);
  assert.match(tp(w).textContent, /Slot wait, 4 test steps in 7 days/);
});

test('v2 Tests: the project switch changes the rows to that project\'s', () => {
  const w = page();
  const d = full();
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  const shop = { ...clone(TESTS), files: [{ ...clone(TESTS.files[2]), file: 'tests/shop.test.sh' }] };
  Object.assign(d.panels.tests.data, { repos: ['sample', 'widgetshop'], others: { widgetshop: { repo: 'widgetshop', tests: shop, machine: d.panels.tests.data.machine } } });
  deliver(w, d);
  // Picked on v2's Scope control, as a user picks it: a switch that skips it would miss a Scope button that no longer
  // sets the project.
  showAt(w, 'sample');
  assert.equal(rows(w).length, 3);
  assert.equal(tp(w).querySelector('.panel-title').textContent, 'Tests: sample');
  showAt(w, 'widgetshop');
  assert.deepEqual(rows(w).map((r) => r.dataset.file), ['tests/shop.test.sh']);
  assert.equal(tp(w).querySelector('.panel-title').textContent, 'Tests: widgetshop');
});

// Bug (#557): the table was built new with each snapshot and its sideways scroll went back to the left edge, under a
// reader who had scrolled right to read a file's chips.
test('v2 Tests: a new snapshot keeps the table\'s sideways scroll', () => {
  const w = page();
  const data = full();
  deliver(w, data);
  const wide = () => tp(w).querySelector('.tests-scroll');
  const was = wide();
  was.scrollLeft = 240;
  data.panels.tests.data.tests.files[0].cpu += 1;
  next(w, data);
  assert.equal(wide(), was, 'the table is drawn in place (#1938): its scroll box is the node it was');
  assert.equal(wide().scrollLeft, 240);
});

// #152. Bug: a file timed only by its test runner's report (clock seconds, no CPU seconds) showed "Not timed yet", so
// a project whose runner gives no CPU time had no times on the page. Its row shows its clock time, empty CPU columns
// and "Wall only".
test('v2 Tests: a file with clock times only shows its last run\'s clock time and Wall only, not Not timed yet', () => {
  const w = page();
  const d = full();
  d.panels.tests.data.tests.files.push({ runs: [{ cpu: null, sec: 4.2, card: 'c1-509', time: d.updatedAt, issue: 509, repo: 'sample', url: `${P}/509` }],
    file: 'src/a.test.ts', cpu: null, median: null, change: null, lastRun: { sec: 4.2, cpu: null, clockPerCpu: null }, timedRuns: 0, failedSteps: 0, flaky: 0,
    issue: null, slowOnPurpose: null, usual: null, slower: false });
  deliver(w, d);
  const row = rowOf(w, 'src/a.test.ts');
  assert.ok(row, 'the file has a row');
  assert.doesNotMatch(row.textContent, /Not timed yet/);
  assert.deepEqual(cells(row).slice(1, 4), ['—', '—', '—'], 'no CPU seconds');
  assert.equal(cells(row)[7], '4 s', 'its last run took');
  assert.match(cells(row).at(-1), /Wall only/);
  assert.doesNotMatch(cells(rowOf(w, MERGE)).at(-1), /Wall only/, 'a file with CPU times is not Wall only');
});
