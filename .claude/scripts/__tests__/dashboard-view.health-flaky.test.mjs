// SPDX-License-Identifier: Apache-2.0
// The Health panel's Flaky tests row: one line a test file with Fix failures, its cases under it with Keep this case
// off and their issue links, and a link to the Tests page with only its Flaky files shown. Shared setup:
// dashboard-view.helpers.mjs (TA.snap(): the Tests part's files with the Tests model; fail(): one failed test step).
import assert from 'node:assert/strict';
import { boot, panel, deliver, next, settle, act, cases, fail, clone, openEvery, TA } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const { MERGE, X, tp, opened } = TA;
const RUNNER = 'conveyor/conveyor.test.sh';
// Two flaky cases of merge.test.sh (one with its issue) and one of x.test.mjs; merge.test.sh has a flaky failure on
// record from a card's test step (cards: 1), so the Tests page has a Fix failures preview for it; x.test.mjs's case
// came from a push only (cards: 0). edit(d) changes the snapshot before it is sent.
function show(edit = () => {}) {
  const d = TA.snap(), files = d.panels.tests.data.tests.files;
  files.find((x) => x.file === MERGE).failures = [fail(435, 3, 'flaky', ['mergeclean'])];
  d.panels.health.data.records[0].flaky = [
    { case: `${MERGE}: mergeclean`, count: 3, cards: 1, issue: 16, url: 'https://github.com/example/sample/issues/16', files: [MERGE] },
    { case: `${MERGE}: mergewait`, count: 1, cards: 0, issue: null, files: [MERGE] },
    { case: `${X}: one`, count: 2, cards: 0, issue: null, files: [X] }];
  edit(d);
  const w = boot({ tab: 'overview' });
  deliver(w, d);
  return w;
}
const row = (w) => panel(w, 'health').querySelector('dt[data-check="Flaky tests"]').nextElementSibling;
// The row's Show output, opened as a reader does: its lines are built only once it opens (#2628).
const out = (w) => row(w).querySelector(':scope > details.output');
const shown = (w) => { if (!out(w).open) openEvery(w, out(w)); return row(w); };
const fileLines = (w) => Array.from(shown(w).querySelectorAll('details.output > ul.flaky-list > li'));
const fileLine = (w, file) => fileLines(w).find((li) => li.querySelector('.finding-text').textContent === file);
const caseLine = (w, name) => Array.from(shown(w).querySelectorAll('ul.flaky-list ul.flaky-list > li')).find((li) => li.querySelector('.finding-text').textContent === name);
const address = (w) => new URL(w.location.href).searchParams;
const preview = (w, file) => { const more = opened(w, file); return more && act(more, 'issue-title'); };

// Bug it guards: the row listed each case on a line of its own, with nothing to do from it but read; a file's cases
// were not together, and no line could ask for a fix or keep a case off. Fix failures shows only on a file with a
// card's failed step (cards): a file flaky only in a push's hook has no failure the Tests page can preview a fix for.
test('Health flaky: one line a file with its cases, and the case with an issue links it', () => {
  const w = show(), lines = fileLines(w);
  assert.deepEqual(lines.map((li) => li.querySelector('.finding-text').textContent), [MERGE, X], 'one line a file, each named once');
  assert.deepEqual(lines.map((li) => li.querySelectorAll(':scope > ul > li').length), [2, 1], 'each file line holds its own cases');
  assert.deepEqual(lines.map((li) => !!act(li, 'flaky-fix')), [true, false], 'Fix failures on the file with a card\'s failure only');
  const link = caseLine(w, 'mergeclean').querySelector('.issue');
  assert.ok(link, 'the case with an issue shows its link');
  assert.match(link.getAttribute('href') || link.querySelector('a')?.getAttribute('href') || '', /\/issues\/16$/);
  assert.equal(caseLine(w, 'mergewait').querySelector('.issue'), null, 'a case with no issue shows none');
});

// Bug it guards: a runner's case (recorded under conveyor.test.sh) showed under the runner alone, though the snapshot
// names the case file that defines it (files), whose Tests row is the one with the case's failures.
test('Health flaky: a runner\'s case shows under each file the snapshot names for it', () => {
  const w = show((d) => {
    d.panels.health.data.records[0].flaky = [{ case: `${RUNNER}: mergetogether`, count: 1, cards: 1, issue: null, files: [RUNNER, MERGE] }];
  });
  assert.deepEqual(fileLines(w).map((li) => li.querySelector('.finding-text').textContent), [RUNNER, MERGE]);
  for (const file of [RUNNER, MERGE]) {
    const li = fileLine(w, file);
    assert.deepEqual(Array.from(li.querySelectorAll(':scope > ul > li .finding-text'), (p) => p.textContent), ['mergetogether'], `${file} holds the case`);
    assert.ok(act(li, 'flaky-fix'), `${file} has Fix failures`);
  }
});

// Bug it guards: there was no way from Health to keep a flaky case off card test steps; the button must send the
// Tests page's flaky-off with that case, not the file or another case of it.
test('Health flaky: Keep this case off posts flaky-off with that case', async () => {
  const w = show();
  act(caseLine(w, 'mergewait'), 'flaky-off').click();
  await settle();
  const sent = w.posts.splice(0);
  assert.equal(sent.length, 1, JSON.stringify(sent));
  assert.equal(sent[0].url, 'control');
  assert.equal(sent[0].body.action, 'flaky-off');
  assert.equal(sent[0].body.repo, 'sample');
  assert.equal(sent[0].body.args[0], `${MERGE}: mergewait`, `the case sent: ${JSON.stringify(sent[0].body)}`);
});

// Bug it guards: Fix failures must open the Tests page's own preview of that file (its row opened, the Fix failures
// draft in it), not a copy of the draft made on Health.
test('Health flaky: Fix failures opens the Tests page preview of that file', () => {
  const w = show();
  act(fileLine(w, MERGE), 'flaky-fix').click();
  assert.equal(address(w).get('tab'), 'tests');
  const more = opened(w, MERGE);
  assert.ok(more, 'the file\'s row is open on the Tests page');
  assert.equal(act(more, 'issue-title').value, `Fix the failures of the test file ${MERGE}`);
  assert.match(act(more, 'issue-body').value, /^Make this test file succeed reliably/);
  assert.equal(address(w).get('fixfails'), null, 'the ask is read once, then cleared from the address');
});

// Bug it guards: Health wrote the ask in the Overview's address before it opened Tests, so Back, then the Tests tab,
// read the ask again and replaced the draft the user had edited.
test('Health flaky: Back after Fix failures, then the Tests tab, keeps the edited draft', async () => {
  const w = show();
  act(fileLine(w, MERGE), 'flaky-fix').click();
  const title = preview(w, MERGE);
  title.value = 'My own title';
  title.dispatchEvent(new w.Event('input', { bubbles: true }));
  const back = new Promise((ok) => w.addEventListener('popstate', ok, { once: true }));
  w.history.back();
  await back;
  assert.equal(address(w).get('tab'), 'overview', 'Back returns to the Overview');
  assert.equal(address(w).get('fixfails'), null, `the Overview's address holds no ask: ${w.location.href}`);
  w.document.getElementById('tab-tests').click();
  assert.equal(preview(w, MERGE)?.value, 'My own title', 'the Tests tab keeps the edited draft');
});

// Bug it guards: back on a Tests tab drawn before from the same part, the Board skipped the draw, and the ask in the
// address was never read: the click went to Tests and opened nothing.
test('Health flaky: Fix failures opens the preview on a Tests tab already drawn from the same part', () => {
  const w = show();
  w.document.getElementById('tab-tests').click();
  assert.ok(tp(w).querySelector('.tests-row'), 'the Tests tab is drawn');
  assert.equal(preview(w, MERGE) ?? null, null, 'no preview before the ask');
  w.document.getElementById('tab-overview').click();
  act(fileLine(w, MERGE), 'flaky-fix').click();
  assert.ok(preview(w, MERGE), 'the Tests page opened the file\'s preview');
});

// Bug it guards: with Cards with no GitHub issue On, the ask in the address went to askIssue(), which posts test-issue
// and starts a card with no press: an address (a link, a reload) must never start a card.
test('Health flaky: with Cards with no GitHub issue On, Fix failures opens the row and starts no card', async () => {
  const w = show((d) => { const t = d.panels.tests.data; t.control = { ...t.control, rules: { testissues: false } }; });
  act(fileLine(w, MERGE), 'flaky-fix').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [], 'nothing is sent');
  const more = opened(w, MERGE);
  assert.ok(more, 'the file\'s row is open on the Tests page');
  assert.equal(act(more, 'issue-title'), null, 'no preview opens');
  const row = Array.from(tp(w).querySelectorAll('.tests-row')).find((r) => r.dataset.file === MERGE);
  assert.ok(act(row, 'fix-failures') || act(more, 'fix-failures'), 'the row keeps its own Fix failures, the one press that starts the card');
});

// Bug it guards: with more than one project and Show at every project, the click named the project in ?repo= only,
// and Tests showed the project choice in place of the file's preview.
test('Health flaky: Fix failures picks the record\'s project on a Board with two projects', () => {
  const w = show((d) => {
    d.panels.machine.data.repos = ['sample', 'widgetshop'];
    const t = d.panels.tests.data;
    Object.assign(t, { repos: ['sample', 'widgetshop'], others: { widgetshop: { ...clone(t), repo: 'widgetshop' } } });
  });
  act(fileLine(w, MERGE), 'flaky-fix').click();
  assert.equal(address(w).get('project'), 'sample');
  assert.ok(preview(w, MERGE), 'the Tests page shows the file\'s preview, not the project choice');
});

// Bug it guards: the Tests tab ignored ?filter=, so the row's link could not show the Flaky files only.
test('Health flaky: the Tests link opens the Tests tab with only Flaky files shown', () => {
  const w = show(), a = act(row(w), 'flaky-tests');
  assert.equal(a.textContent, 'Show the flaky files on the Tests page');
  assert.equal(new URL(a.href, w.location.href).searchParams.get('filter'), 'flaky');
  a.click();
  assert.equal(address(w).get('tab'), 'tests');
  const pressed = Array.from(tp(w).querySelectorAll('[data-act="filter"][aria-pressed="true"]'), (b) => b.dataset.filter);
  assert.deepEqual(pressed, ['flaky'], 'the Flaky filter is the one on');
  const shown = Array.from(tp(w).querySelectorAll('.tests-row'), (r) => r.dataset.file);
  assert.ok(shown.length, 'some file shows');
  const flaky = TA.snap().panels.tests.data.tests.files.filter((f) => f.flaky > 0).map((f) => f.file);
  assert.deepEqual(shown.sort(), flaky.sort(), 'only the files with the Flaky status show');
});

// Bug it guards (#2628): the closed Show output built every file and case line at each draw, thousands of nodes no one
// saw that froze the Overview. Closed, it holds none; opened, its lines are built, and a refresh while it is open draws
// them from the new snapshot (a draw that left it empty would close the list on the reader).
test('Health flaky: Show output builds its lines only once opened, and a refresh keeps them while open', () => {
  let d;
  const w = show((x) => { d = x; });
  assert.equal(out(w).open, false, 'Show output starts closed');
  assert.equal(out(w).querySelectorAll('li').length, 0, `closed, it holds no file or case line: ${out(w).textContent}`);
  assert.deepEqual(fileLines(w).map((li) => li.querySelector('.finding-text').textContent), [MERGE, X], 'opened, each file line is built');
  const more = clone(d);
  more.panels.health.data.records[0].flaky.pop();
  next(w, more);
  assert.equal(out(w).open, true, 'it stays open through the refresh');
  assert.deepEqual(Array.from(out(w).querySelectorAll(':scope > ul.flaky-list > li .finding-text'), (p) => p.textContent).filter((t) => t === MERGE || t === X), [MERGE],
    'the refresh draws the lines of the new snapshot in the open box');
});
