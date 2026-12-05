// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests destination (index.html) drawn in place (#1938, parts/rules-place.js placed with
// parts/tests-rows.js PLACE): a fold or a group of rows (Recent actions, the files not mapped, an opened file's details,
// the Auto-file guards and rules) keeps its node at a refresh, so it stays open, and a list's rows keep their nodes by
// the data they show, never by their place. A button keeps its node and takes its new copy's handler. Each refresh here
// also checks that nothing in either panel is drawn again with replaceChildren (spy); a kept control keeps the focus.
// Each case is on the view that shows its part: File Explorer (the table and an opened row), Test Map & Suite Speed
// (the files not mapped), Edits, Removed & Actions (Recent actions, Test edits) and Test Settings & Auto-file. The
// file table and Test limits rows are in dashboard-inplace.test.mjs. Shared setup: dashboard-view.helpers.mjs (TA) and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, clone, iso, cases, act, fail, P, T0, TA } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { MERGE, X, ID1, RULES, rec, snap, tp, sp, results, resultRow, open, opened, auto, type } = TA;
// v2's page at the Tests view v (explorer, map, history or settings).
const page = (v) => v2({ query: `?tab=tests&view=${v}` });
// Each call of replaceChildren from now on on a node on the page in the Tests or Test settings panel: its class.
function spy(w) {
  const own = w.Element.prototype.replaceChildren, on = [];
  w.Element.prototype.replaceChildren = function (...a) {
    if (this.isConnected && [tp(w), sp(w)].some((p) => p.contains(this))) on.push(this.className || this.tagName);
    return own.apply(this, a);
  };
  return on;
}
const fileOf = (d, f) => d.panels.tests.data.tests.files.find((x) => x.file === f);

// Bug it catches: a refresh that changed a running action's time replaced the open Recent actions fold and each row
// in it, so the fold flashed and the row the user read was a new node.
test('v2 Tests in place: an open Recent actions fold and its action row stay the nodes they were, with the new time', () => {
  const w = page('history');
  deliver(w, snap({ acts: [rec()] }));
  const fold = results(w), row = resultRow(w, ID1);
  fold.open = true;
  const was = row.textContent, calls = spy(w);
  next(w, snap({ acts: [rec({ start: iso(Date.now() - 300000) })] }));
  assert.deepEqual(calls, [], 'no replaceChildren in the panels, the action row among them');
  assert.equal(results(w), fold, 'the fold is the node it was');
  assert.ok(fold.open, 'the fold is still open');
  assert.equal(resultRow(w, ID1), row, 'the action row is the node it was');
  assert.notEqual(row.textContent, was, `the row shows its new time: ${row.textContent}`);
});

// Bug it catches: the Test map's fold of the files not mapped was put in anew at each refresh, so it closed while the
// user read it.
test('v2 Tests in place: the open fold of the files not mapped stays open, the same node, its rows by their file', () => {
  const w = page('map');
  const map = (files) => { const d = snap(); d.panels.tests.data.testMap = { state: 'made', sources: 12, tests: 5, age: 0, made: iso(Date.now()), seconds: 9, build: null, notMapped: files.map((file) => ({ file, why: `${file} failed` })) }; return d; };
  deliver(w, map(['a.test.sh', 'b.test.sh']));
  const fold = tp(w).querySelector('.tests-map-not'), b = fold.querySelector('li:nth-child(2)');
  fold.open = true;
  const calls = spy(w);
  next(w, map(['new.test.sh', 'a.test.sh', 'b.test.sh']));
  assert.deepEqual(calls, [], 'no replaceChildren in the panels, the fold of the files not mapped among them');
  assert.equal(tp(w).querySelector('.tests-map-not'), fold, 'the fold is the node it was');
  assert.ok(fold.open, 'the fold is still open');
  assert.equal(fold.querySelector('li:nth-child(3)'), b, 'b.test.sh keeps its row node when a file comes above it');
  assert.match(b.textContent, /^b\.test\.sh: /);
});

// Bug it catches: an opened file's details (its tabs and its Overview) were put in anew at each refresh.
test('v2 Tests in place: an opened file\'s details and Overview stay the nodes they were', () => {
  const w = page('explorer');
  const d = snap();
  deliver(w, d);
  const more = open(w, MERGE).querySelector('.tests-more'), ov = more.querySelector('.tests-overview');
  const d2 = clone(d);
  d2.panels.tests.data.tests.files.forEach((f) => { f.cpu += 1; });
  const calls = spy(w);
  next(w, d2);
  assert.deepEqual(calls, [], 'no replaceChildren in the panels, the kept details and Overview among them');
  assert.equal(opened(w, MERGE).querySelector('.tests-more'), more, 'the details are the node they were');
  assert.equal(more.querySelector('.tests-overview'), ov, 'the Overview is the node it was');
});

// Bug it catches: two cards that edit one test file: the newer edit came first and took the older edit's row node,
// as rows were keyed by the file alone.
test('v2 Tests in place: a test edit keeps its row by its card and file when a newer edit of the file comes', () => {
  const w = page('history');
  const edit = (card, issue, time) => ({ card, issue, time, file: MERGE, read: true, removedAsserts: 1, changedExpected: 0, skipsAdded: 0, timeoutsRaised: 0, casesDeleted: 0 });
  const withEdits = (edits) => { const d = snap(); d.panels.tests.data.tests.edits = edits; return d; };
  const older = edit('c-1', 41, '2026-11-09T10:00:00Z');
  deliver(w, withEdits([older]));
  const row = tp(w).querySelector('.tests-edits .tests-edit');
  const calls = spy(w);
  next(w, withEdits([edit('c-5', 45, '2026-11-12T10:00:00Z'), older]));
  assert.deepEqual(calls, [], 'no replaceChildren in the panels, the edit rows among them');
  const rows = Array.from(tp(w).querySelectorAll('.tests-edits .tests-edit'));
  assert.equal(rows.length, 2);
  assert.equal(rows[1], row, 'the older edit is the node it was');
  assert.match(row.textContent, /^#41/, `the older edit's node still shows its own card: ${row.textContent}`);
});

// Bug it catches: a refresh replaced the Auto-file guards and rules (each holds fields), and keyed Files slow on purpose,
// the Preview and the log by their place, so a row that came at the top took the next row's node.
test('v2 Test settings in place: Auto-file groups stay, and slow files, Preview and log rows keep their nodes by their data', () => {
  const w = page('settings');
  const d = snap();
  deliver(w, d);
  const guards = auto(w).querySelector('.tests-auto-guards'), rule = auto(w).querySelector('.tests-rule[data-rule="over usual"]');
  const slow = sp(w).querySelector('[data-limit="purpose"] li'), match = auto(w).querySelector('.tests-auto-match'), line = auto(w).querySelector('.tests-auto-line');
  const [slowText, matchText, lineText] = [slow, match, line].map((n) => n.textContent);
  const d2 = clone(d), t = d2.panels.tests.data.tests, r = clone(RULES);
  t.settings.files = { 'a/first.test.sh': { slowOnPurpose: 'boots a VM' }, ...t.settings.files };
  r.perDay = 4;
  r.last.matches.unshift({ ...r.last.matches[1], file: 'a/first.test.sh' });
  r.log.unshift({ ...r.log[0], time: iso(Date.now()), file: 'a/first.test.sh', issue: 481 });
  d2.panels.tests.data.tests.rules = r;
  const calls = spy(w);
  next(w, d2);
  assert.deepEqual(calls, [], 'no replaceChildren in the panels, the Auto-file rule rows among them');
  assert.equal(auto(w).querySelector('.tests-auto-guards'), guards, 'the guards are the node they were');
  assert.equal(auto(w).querySelector('.tests-rule[data-rule="over usual"]'), rule, 'the rule is the node it was');
  for (const [n, text, sel] of [[slow, slowText, '[data-limit="purpose"] li'], [match, matchText, '.tests-auto-match'], [line, lineText, '.tests-auto-line']]) {
    const all = Array.from(sp(w).querySelectorAll(sel));
    assert.equal(all.length >= 2 && all[1], n, `${sel}: the row of before is the node it was, below the row that came`);
    assert.equal(n.textContent, text, `${sel}: it shows its own data`);
  }
});

// Bug it catches: a file that came changed the All count, and the All button was put in anew; the header checkbox,
// kept, still ran the handler of its first draw and selected only the files of before.
test('v2 Tests in place: the All filter and the header checkbox keep their nodes when a file comes, and the checkbox selects the files shown now', () => {
  const w = page('explorer');
  const d = snap();
  deliver(w, d);
  const all = () => tp(w).querySelector('[data-act="filter"][data-filter="all"]'), box = () => act(tp(w), 'select-all');
  const [b, c] = [all(), box()];
  const d2 = clone(d), fs = d2.panels.tests.data.tests.files;
  fs.push({ ...clone(fs[0]), file: 'conveyor/tests/new.test.sh' });
  const calls = spy(w);
  next(w, d2);
  assert.deepEqual(calls, [], 'no replaceChildren in the panels');
  assert.equal(all(), b, 'the All button is the node it was');
  assert.equal(b.textContent, `All ${fs.length}`, 'it shows the new count');
  assert.equal(box(), c, 'the header checkbox is the node it was');
  c.click();
  const checked = Array.from(tp(w).querySelectorAll('[data-act="select"]')).filter((x) => x.checked).length;
  assert.equal(checked, fs.length, 'the kept checkbox selects every file shown now, the one that came among them');
});

// Bug it catches: the Debug button made the Failures group a control, so a refresh that changed only the CPU time put
// in the whole group anew, each failure row with it; a failure that came at the top took the next row's node.
test('v2 Tests in place: an opened file\'s Failures group, its rows and Debug buttons keep their nodes, and a kept Debug button opens its case', () => {
  const w = page('explorer');
  const d = snap();
  fileOf(d, MERGE).failures = [fail(509, 2, 'main', ['mergeclean'])];
  deliver(w, d);
  const group = open(w, MERGE).querySelector('.tests-failures'), row = group.querySelector('.tests-fail'), dbg = act(row, 'debug-case');
  const d2 = clone(d);
  fileOf(d2, MERGE).cpu += 1;
  fileOf(d2, MERGE).failures.unshift(fail(512, 1, 'flaky', ['mergewait']));
  const calls = spy(w);
  next(w, d2);
  assert.deepEqual(calls, [], 'no replaceChildren in the panels');
  assert.equal(opened(w, MERGE).querySelector('.tests-failures'), group, 'the Failures group is the node it was');
  const rows = Array.from(group.querySelectorAll('.tests-fail'));
  assert.equal(rows.length, 2);
  assert.equal(rows[1], row, 'the failure of before is the node it was, below the one that came');
  assert.match(row.textContent, /#509/, `it shows its own failure: ${row.textContent}`);
  assert.equal(act(row, 'debug-case'), dbg, 'its Debug button is the node it was');
  dbg.click();
  const start = act(opened(w, MERGE), 'debug-start');
  assert.ok(start && /mergeclean/.test(start.getAttribute('aria-label')), 'the kept Debug button opens Debug a case on its case');
});

// Bug it catches: a judge's verdict line holds Full report, so a refresh put the line in anew.
test('v2 Tests in place: the judge\'s verdict line and its Full report button keep their nodes', () => {
  const w = page('explorer');
  const judged = rec({ state: 'done', end: iso(Date.now()), verdict: 'keep' }), d = snap({ acts: [judged] });
  deliver(w, d);
  const line = open(w, MERGE).querySelector('.tests-diag-verdict'), report = act(line, 'judge-report');
  const d2 = snap({ acts: [judged] });
  fileOf(d2, MERGE).cpu += 1;
  const calls = spy(w);
  next(w, d2);
  assert.deepEqual(calls, [], 'no replaceChildren in the panels');
  assert.equal(opened(w, MERGE).querySelector('.tests-diag-verdict'), line, 'the verdict line is the node it was');
  assert.equal(act(line, 'judge-report'), report, 'Full report is the node it was');
});

// Bug it catches: an event was keyed by the time it shows, so an Optimize that landed (its time now the landing's)
// lost its row; hollow cases and causes were keyed by their place, so one that came above took the next one's node.
test('v2 Tests in place: an Optimize row keeps its node when its issue lands, and a hollow case and a cause keep their rows when one comes above', () => {
  const w = page('explorer');
  const judge = (causes) => rec({ state: 'done', end: iso(T0 - 60000), verdict: 'keep', text: 'VERDICT: keep\n', causes });
  const cause = { case: 'mergeclean', kind: 'shared state', reason: 'two cases write the same lock file' };
  const d = snap({ acts: [judge([cause])] }), merge = fileOf(d, MERGE);
  merge.optimize = [{ issue: 610, url: `${P}/610`, time: iso(T0 - 1800000), state: 'open', reason: null, sha: null, landed: null, fix: null, into: [], before: null, after: null, since: null, sinceRuns: 0 }];
  merge.hollow = [{ case: 'loads', kind: 'no-assert', reason: 'no expect or assert call' }];
  deliver(w, d);
  const opt = open(w, MERGE).querySelector('.tests-tl .tests-opt[data-issue="610"]'), hollow = opened(w, MERGE).querySelector('.tests-hollow-case');
  const causeRow = opened(w, MERGE).querySelector('.tests-cause');
  assert.ok(causeRow, 'the judge\'s cause shows');
  const d2 = clone(d), m2 = fileOf(d2, MERGE);
  Object.assign(m2.optimize[0], { state: 'landed', sha: 'abc1234def5678', landed: iso(T0 - 600000), fix: 'sped up', before: 11, after: 6 });
  m2.hollow.unshift({ case: 'has a value', kind: 'defined-only', reason: 'its only assertions are toBeDefined or toBeTruthy' });
  d2.panels.tests.data.testActions.actions[0].causes.unshift({ case: 'mergeorder', kind: 'order', reason: 'a card changed the order' });
  const calls = spy(w);
  next(w, d2);
  assert.deepEqual(calls, [], 'no replaceChildren in the panels');
  assert.equal(opened(w, MERGE).querySelector('.tests-tl .tests-opt[data-issue="610"]'), opt, 'the Optimize row is the node it was');
  assert.match(opt.textContent, /landed as abc1234/, `it shows that it landed: ${opt.textContent}`);
  const cases = Array.from(opened(w, MERGE).querySelectorAll('.tests-hollow-case'));
  assert.equal(cases.length, 2);
  assert.equal(cases[1], hollow, 'the hollow case of before is the node it was, below the one that came');
  assert.match(hollow.textContent, /^loads /);
  const causes = Array.from(opened(w, MERGE).querySelectorAll('.tests-cause'));
  assert.equal(causes.length, 2);
  assert.equal(causes[1], causeRow, 'the cause of before is the node it was, below the one that came');
  assert.match(causeRow.textContent, /^mergeclean \| shared state/, `it shows its own cause: ${causeRow.textContent}`);
});

// Bug it catches: a refresh focused the first control with the focused control's action: the Waits filter chip gave
// the focus to All, the second Recent actions row's file button to the first row's, and the second rule's field to
// the first rule's. The chip is Waits by name: the snapshot has a file Slow on purpose, a chip after Waits. Each
// refresh also checks, with the spy, that nothing in the panels is drawn again with replaceChildren. Each control is
// focused in the view that shows it (File Explorer, Edits, Removed & Actions, Test Settings & Auto-file), one page.
test('v2 Tests in place: a refresh leaves the focus on the control that had it, not on the first control with its action', async () => {
  const w = page('explorer');
  const d = snap({ acts: [rec(), rec({ id: 'fedcba987654', file: X, start: iso(Date.now() - 200000) })] });
  d.panels.tests.data.tests.rules.list.push({ name: 'flaky often', on: true, measure: 'flaky', limit: 2, runs: 1, minRuns: 0, days: 7 });
  deliver(w, d);
  const waits = () => tp(w).querySelector('.tests-filters [data-act="filter"][data-filter="waits"]');
  // The rule's field is drawn anew at a refresh unless it has the focus and is drawn the same, so it is found again by
  // its rule; the chip and the button are kept.
  const steps = [
    ['explorer', 'the Waits filter chip', waits,
      () => assert.ok(waits() && waits() !== tp(w).querySelector('.tests-filters [data-act="filter"]'), 'the Waits filter chip, not the first chip, shows')],
    ['history', 'the second action row\'s file button', () => act(resultRow(w, 'fedcba987654'), 'goto'),
      () => { results(w).open = true; assert.equal(results(w).querySelectorAll('[data-act="goto"]').length, 2, 'two action rows with a file button show'); }],
    ['settings', 'the second rule\'s limit field', () => auto(w).querySelector('.tests-rule[data-rule="flaky often"] [data-act="rule-limit-field"]'), () => {}]];
  for (const [i, [view, name, find, ready]] of steps.entries()) {
    if (i) { $(w, `#sub-${view}`).click(); await settle(); }
    ready();
    const el = find();
    el.focus();
    const d2 = clone(d);
    d2.panels.tests.data.tests.files.forEach((f) => { f.cpu += i + 1; });
    const calls = spy(w);
    next(w, d2);
    assert.deepEqual(calls, [], `no replaceChildren in the panels at the refresh with ${name} focused`);
    assert.equal(w.document.activeElement, find(), `${name} has the focus after a refresh that changed only the CPU figures`);
    if (i < 2) assert.equal(find(), el, `${name} is the node it was`);
  }
});

// Bug it catches: the focused field a refresh keeps lost its input handler (placed() given the parts, not the draw), so a
// rule's limit typed after the refresh left Save hidden and no Unsaved mark, and Save could not post it.
test('v2 Test settings in place: a rule\'s limit field kept focused at a refresh shows Save when typed in, and Save posts the value', async () => {
  const w = page('settings'), d = snap();
  deliver(w, d);
  const rule = () => auto(w).querySelector('[data-rule="over usual"]'), el = act(rule(), 'rule-limit-field');
  el.focus();
  const d2 = clone(d);
  d2.panels.tests.data.tests.files.forEach((f) => { f.cpu += 1; });
  next(w, d2);
  assert.equal(act(rule(), 'rule-limit-field'), el, 'the focused limit field is the node it was after a refresh of the CPU figures');
  type(el, '1.5');
  // The limit row's Unsaved chip is found and checked shown: textContent has its word even while it is hidden.
  const flag = Array.from(el.closest('.rules-row').querySelectorAll('.chip')).find((c) => c.textContent.includes('Unsaved'));
  assert.ok(!act(rule(), 'rule-limit-save').hidden && flag && !flag.hidden, 'typing 1.5 after the refresh shows Save and the limit row\'s Unsaved chip');
  act(rule(), 'rule-limit-save').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'testrules', args: ['set', 'over usual', 'limit', '1.5'], repo: 'sample' } }]);
});
