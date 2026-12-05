// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests › File Explorer (index.html): the opened row (issue 130, the owner's mockup D): the tabs
// Overview, Timeline (N), Judge and Mutation; Overview's diagnosis box (the state, the judge's verdict in one line, the
// next step suggested as the primary button), its six tiles and its 3 latest events; the Timeline's filters; the judge's
// report folded on the Judge tab with its verdict said once; Optimize with this verdict scrolled to with the cursor in
// its body; the preview's Last runs without "card null". Shared setup: dashboard-view.helpers.mjs (TA.snap(): the three
// files of TESTS) and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, act, cases, iso, T0, P, TA, css, settle } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { MERGE, rec, snap, opened, open } = TA;
const show = (d) => { const w = v2({ query: '?tab=tests&view=explorer' }); deliver(w, d); return w; };
const pane = (w, k) => opened(w, MERGE).querySelector(`.tests-pane[data-pane="${k}"]`);
const words = (els) => Array.from(els, (x) => x.textContent);
const REPORT = '**What it tests**\nIt proves the merge of two cards, which no other test file checks. It is slow.\n\n- one\n\nVERDICT: keep\n';
const judged = (verdict, text) => rec({ state: 'done', end: iso(Date.now()), verdict, text });
// MERGE (12 CPU s, median 6, three card runs 1 to 3 hours ago) with #600 landed between them (11 → 6 CPU s).
function landed(acts = []) {
  const d = snap({ acts });
  d.panels.tests.data.tests.files.find((f) => f.file === MERGE).optimize = [
    { issue: 600, url: `${P}/600`, time: iso(T0 - 5 * 3600000), state: 'landed', reason: null, sha: 'abc1234def5678', landed: iso(T0 - 2.5 * 3600000),
      fix: 'sped up', into: [], before: 11, after: 6, since: 7.5, sinceRuns: 2 }];
  return d;
}

// Bug it catches: an opened row was one long column of plain text that said neither what state the file was in nor
// what to do next; its runs were sentences with no trend; and its Optimize numbers a run of text that did not say
// whether the Optimize helped. Bug caught too (#349): the state and the CPU tile still held the file to a budget.
test('Tests row: Overview opens first with the diagnosis, the next step as the primary button, six tiles and the 3 latest events', () => {
  const w = show(landed());
  const more = open(w, MERGE);
  assert.deepEqual(words(more.querySelectorAll('[role="tab"]')), ['Overview', 'Timeline (4)', 'Judge', 'Mutation']);
  assert.deepEqual(Array.from(more.querySelectorAll('.tests-pane'), (p) => [p.dataset.pane, p.hidden]),
    [['overview', false], ['timeline', true], ['judge', true], ['mutation', true]], 'Overview open, the others folded');
  const diag = pane(w, 'overview').querySelector('.tests-diag');
  assert.equal(diag.querySelector('.tests-diag-state').textContent,
    '12.0 CPU s after one Optimize card (-45%). It is slower than usual: +100% against its median.');
  assert.equal(diag.querySelector('.tests-diag-verdict').textContent, 'Judge: Not judged yet.');
  // Slower than usual and not judged yet: Judge is the step suggested.
  const primary = diag.querySelectorAll('.btn-primary');
  assert.deepEqual(words(primary), ['Judge']);
  assert.deepEqual(Array.from(pane(w, 'overview').querySelectorAll('.tests-tile'), (t) => [t.dataset.tile, t.querySelector('.tests-tile-label').textContent]),
    [['cpu', 'CPU now'], ['runs', 'Last 4 runs'], ['optimize', 'Last Optimize'], ['clock', 'Clock'], ['caught', 'Bugs caught'], ['mutants', 'Mutants']]);
  const tile = (k) => pane(w, 'overview').querySelector(`[data-tile="${k}"]`);
  assert.deepEqual(words(tile('cpu').children).slice(1), ['12.0 CPU s', 'Median: 6.0 CPU s.']);
  assert.deepEqual(words(tile('optimize').children).slice(1), ['-45%', '#600 · 11.0 → 6.0 CPU s Helped']);
  assert.deepEqual(words(tile('clock').children).slice(1), ['30 s', '2.5× clock / CPU']);
  assert.equal(tile('mutants').querySelector('.tests-tile-big').textContent, 'not checked');
  // The runs as a trend: a bar a run, oldest first, its value on hover (title) and on focus (focusable, named).
  const bars = Array.from(tile('runs').querySelectorAll('.tests-bar'));
  assert.deepEqual(bars.map((b) => [b.dataset.value, b.tabIndex]), [['11.0', 0], ['11.5', 0], ['12.0', 0]]);
  assert.match(bars[2].getAttribute('aria-label'), /^12\.0 CPU s, card #509, /);
  assert.equal(bars[2].title, bars[2].getAttribute('aria-label'));
  const latest = Array.from(pane(w, 'overview').querySelectorAll('.tests-latest .tests-tl-item'));
  assert.deepEqual(latest.map((li) => li.dataset.kind), ['runs', 'runs', 'optimize'], 'the 3 newest');
  assert.doesNotMatch(more.textContent, /c\d-\d{3}/, 'no card id anywhere in the row');
  act(pane(w, 'overview'), 'timeline-all').click();
  assert.equal(pane(w, 'timeline').hidden, false);
  assert.equal(w.document.activeElement, act(opened(w, MERGE), 'tab-timeline'));
  // Bug it catches: the page head, which stays at the top of the window, covered the opened row's text as the page
  // scrolled; a pane is at most the window under the head, and scrolls inside. Drawn through jsdom's cascade with
  // ct-shell.css's one-line .tests-pane rules (the whole file costs jsdom far more to match). jsdom drops a value that
  // holds var(), so each var() is filled in: --head-h as app-feed.js sets it from the head's height, the others from :root.
  const root = w.document.documentElement;
  root.style.setProperty('--head-h', '100px');
  const value = (name, fallback) => root.style.getPropertyValue(name) || (new RegExp(`^ {2}.*${name}: ([^;]+);`, 'm').exec(css) || [])[1] || fallback;
  const rules = css.split('\n').filter((l) => /^\.tests-pane\b.*\{.*\}$/.test(l)).join('\n');
  assert.ok(rules, 'ct-shell.css has one-line rules for .tests-pane');
  const sheet = w.document.createElement('style');
  sheet.textContent = rules.replace(/var\((--[\w-]+)(?:, ([^)]+))?\)/g, (_, name, fallback) => value(name, fallback));
  w.document.head.append(sheet);
  const drawn = w.getComputedStyle(pane(w, 'timeline'));
  assert.equal(drawn.maxHeight, `${w.innerHeight - 100 - 2 * 12}px`, `the window under a 100px head, less the gaps: ${sheet.textContent}`);
  assert.equal(drawn.overflowY, 'auto', 'a pane scrolls inside');
});

// One row, judged keep, for four bugs (one render, as each costs the run a page boot).
// Bug it catches: the next step did not follow from the file's state and its judge's verdict. Judged, the slow file's
// next step is Run; no step raises a budget, which no test file has (#349).
test('Tests row: a keep verdict on a slow file suggests Run and folds its report; a new snapshot keeps the place read; the arrows and the Timeline\'s filters', () => {
  const d = landed([judged('keep', REPORT)]);
  const w = show(d);
  const diag = open(w, MERGE).querySelector('.tests-diag');
  assert.deepEqual(words(diag.querySelectorAll('.btn-primary')), ['Run']);
  assert.equal(act(diag, 'raise-budget'), null);
  assert.doesNotMatch(diag.textContent, /budget/i);
  // Bug it catches: the judge's text, about 60 lines, was shown whole and open and pushed the rest off the screen; it
  // said its verdict three times.
  assert.equal(pane(w, 'overview').querySelector('.tests-md'), null, 'no report on Overview');
  const line = pane(w, 'overview').querySelector('.tests-diag-verdict');
  assert.equal(line.querySelector('.chip').textContent, 'keep');
  assert.equal(line.querySelector('.tests-diag-why').textContent, 'It proves the merge of two cards, which no other test file checks.');
  assert.equal(pane(w, 'judge').hidden, true, 'folded');
  act(line, 'judge-report').click();
  const judge = pane(w, 'judge');
  assert.equal(judge.hidden, false);
  assert.equal(pane(w, 'overview').hidden, true);
  assert.ok(judge.querySelector('.tests-md').textContent.includes('no other test file checks'));
  assert.equal((judge.textContent.match(/keep/gi) || []).length, 1, `the verdict once: ${judge.textContent}`);
  // Bug it catches: each snapshot built the panes new, so a reader part way down the Judge report was put back at its top.
  judge.scrollTop = 300;
  d.panels.tests.data.tests.files.find((f) => f.file === MERGE).cpu += 1;
  next(w, d);
  assert.equal(pane(w, 'judge'), judge, 'the pane is drawn in place (#1938): it is the node it was');
  assert.equal(pane(w, 'judge').hidden, false);
  assert.equal(pane(w, 'judge').scrollTop, 300);
  // Bug it catches: the Timeline's filter chips did not show one kind of event alone; the left and right arrows did
  // not move between the tabs (the left arrow from the first tab goes round to the last).
  const key = (k, name) => act(opened(w, MERGE), `tab-${k}`).dispatchEvent(new w.KeyboardEvent('keydown', { key: name, bubbles: true }));
  key('overview', 'ArrowLeft');
  assert.equal(pane(w, 'mutation').hidden, false);
  key('mutation', 'ArrowRight');
  key('overview', 'ArrowRight');
  assert.deepEqual(Array.from(opened(w, MERGE).querySelectorAll('.tests-pane'), (p) => p.hidden), [true, false, true, true]);
  const tl = pane(w, 'timeline');
  assert.deepEqual(words(tl.querySelectorAll('[data-filter]')), ['All 5', 'Runs 3', 'Optimize 1', 'Test edits 0', 'Judge 1']);
  assert.deepEqual(Array.from(tl.querySelectorAll('.tests-tl-item'), (li) => li.dataset.kind), ['judge', 'runs', 'runs', 'optimize', 'runs']);
  act(tl, 'tl-judge').click();
  const only = Array.from(pane(w, 'timeline').querySelectorAll('.tests-tl-item'));
  assert.deepEqual(only.map((li) => li.dataset.kind), ['judge']);
  assert.equal(only[0].querySelector('.chip').textContent, 'keep');
});

// Bug it catches (#219): after a judge with a verdict and a newer one that failed, Overview said the first one's verdict
// but Full report opened the failed one, so the report behind that verdict could not be read.
test('Tests row: Full report opens the judge behind Overview\'s verdict when a newer judge failed', () => {
  const failed = rec({ id: TA.ID2, state: 'failed', end: iso(Date.now()), verdict: null, text: 'the model stopped\n' });
  const w = show(snap({ acts: [failed, judged('keep', REPORT)] }));
  open(w, MERGE);
  const line = pane(w, 'overview').querySelector('.tests-diag-verdict');
  assert.equal(line.querySelector('.chip').textContent, 'keep');
  act(line, 'judge-report').click();
  const judge = pane(w, 'judge');
  assert.deepEqual(Array.from(judge.querySelectorAll('.tests-box'), (b) => b.dataset.id), [TA.ID1], 'the report behind the verdict');
  assert.ok(judge.querySelector('.tests-md').textContent.includes('no other test file checks'));
  assert.equal(judge.querySelector('.tests-judge-newer').textContent, 'A newer judge ended with no verdict (Failed). It shows on Timeline.');
});

// Bug it catches (owner, 2026-11-16): Optimize with this verdict opened a preview off the screen, with
// the cursor in its title, and the preview did not show the verdict. Bug caught too (owner, 2026-11-16): a
// whole-suite run was "card null" in the preview's Last runs; and (#1036) a survey's saved time was "a card".
test('Tests row: Optimize with this verdict scrolls to the preview, puts the cursor in its body, and shows the verdict; its Last runs say "whole suite, passed" or "whole suite, failed", a card run its issue, and a survey time the survey', () => {
  const d = snap({ acts: [judged('delete', REPORT.replace('keep', 'delete'))] });
  d.panels.tests.data.tests.files.find((f) => f.file === MERGE).runs = [
    { cpu: 12, sec: 30, card: null, time: iso(T0 - 3600000), whole: true, result: 'ok' },
    { cpu: 11, sec: 28, card: null, time: iso(T0 - 7200000), whole: true, result: 'fail' },
    { cpu: 10, sec: 20, card: 'c3-509', issue: 509, url: `${P}/509`, time: iso(T0 - 10800000), whole: false },
    // #1036: a time the test-speed survey saved has no card and is no whole-suite run; it was said "a card".
    { cpu: 9, sec: 18, card: null, time: iso(T0 - 14400000), whole: false, survey: true }];
  const w = show(d);
  const scrolled = [];
  w.HTMLElement.prototype.scrollIntoView = function (o) { scrolled.push([this.className, JSON.stringify(o)]); };
  open(w, MERGE);
  act(pane(w, 'judge').querySelector('.tests-verdict'), 'optimize-verdict').click();
  const body = act(opened(w, MERGE), 'issue-body');
  assert.equal(pane(w, 'overview').hidden, false, 'the preview is on Overview, open');
  assert.equal(w.document.activeElement, body);
  assert.deepEqual([body.selectionStart, body.selectionEnd], [0, 0]);
  assert.deepEqual(scrolled, [['tests-preview', '{"block":"start"}']]);
  assert.equal(opened(w, MERGE).querySelector('.tests-preview-verdict .chip').textContent, 'delete');
  assert.ok(body.value.includes('- Last runs, newest first: 12.0 CPU s (whole suite, passed), 11.0 CPU s (whole suite, failed), 10.0 CPU s (card #509), 9.0 CPU s (test-speed survey)'), body.value);
  assert.doesNotMatch(body.value, /card null|c3-509/);
});

// Bugs it catches (#217, #251): the snapshot's runs and edits hold a file's newest five alone, so a sixth run or test
// edit took the oldest off the Timeline; and the snapshot carried every older run of every file, so data.js grew with
// no bound. The older ones are read from the page server for one file when its Timeline is opened, not before, and
// listed after the newest, oldest last.
test('Tests row: opening the Timeline reads the file\'s older runs and test edits and lists them after the newest', async () => {
  const d = landed(), t = d.panels.tests.data.tests;
  const edit = (n, h) => ({ card: `c${h}-${n}`, issue: n, time: iso(T0 - h * 3600000), file: MERGE, read: true, removedAsserts: 0, changedExpected: 0, skipsAdded: 0, timeoutsRaised: 0, casesDeleted: 0 });
  t.edits = [edit(44, 1.5)];
  const w = show(d);
  w.olderReply = { ok: true, status: 200, json: () => Promise.resolve({ file: MERGE,
    olderRuns: [{ cpu: 9, sec: 20, card: 'c20-401', issue: 401, url: `${P}/401`, time: iso(T0 - 20 * 3600000), whole: false }], olderEdits: [edit(402, 21)] }) };
  open(w, MERGE);
  assert.equal(w.olderAsks, undefined, 'nothing is read before the Timeline is opened');
  act(opened(w, MERGE), 'tab-timeline').click();
  assert.deepEqual(w.olderAsks, [`older?repo=${encodeURIComponent(d.panels.tests.data.repo)}&file=${encodeURIComponent(MERGE)}`]);
  assert.equal(pane(w, 'timeline').querySelector('.tests-tl-older').textContent, 'Reading the older runs and test edits…');
  await settle(); await settle();
  const tl = pane(w, 'timeline');
  assert.deepEqual(words(tl.querySelectorAll('[data-filter]')), ['All 7', 'Runs 4', 'Optimize 1', 'Test edits 2', 'Judge 0']);
  const items = Array.from(tl.querySelectorAll('.tests-tl-item'));
  assert.deepEqual(items.map((li) => li.dataset.kind), ['runs', 'edits', 'runs', 'optimize', 'runs', 'runs', 'edits']);
  assert.match(items[5].textContent, /#401/);
  assert.match(items[6].textContent, /#402/);
  assert.equal(tl.querySelector('.tests-tl-older'), null, 'no reading line once it is read');
  assert.equal(w.olderAsks.length, 1, 'a redraw does not read it again');
  // A newer run pushes the oldest of the newest five out of the snapshot: the older ones are read again, else that
  // run would be on neither list.
  const d2 = landed(), f2 = d2.panels.tests.data.tests.files.find((x) => x.file === MERGE);
  d2.panels.tests.data.tests.edits = [edit(44, 1.5)];
  f2.runsOnRecord = (f2.runsOnRecord || 0) + 1;
  next(w, d2);
  assert.equal(w.olderAsks.length, 2, 'a run pushed out of the newest reads the older ones again');
  // #1036: a new survey time replaces the last one, so the runs on record stay as they were, but it pushes a card run
  // out of the newest five: the older ones are read again, else that run would be on neither list.
  await settle(); await settle();
  const d3 = landed(), f3 = d3.panels.tests.data.tests.files.find((x) => x.file === MERGE);
  d3.panels.tests.data.tests.edits = [edit(44, 1.5)];
  f3.runsOnRecord = f2.runsOnRecord;
  f3.runs = [{ cpu: 8, sec: 16, card: null, time: iso(T0 - 600000), whole: false, survey: true }].concat((f3.runs || []).slice(0, -1));
  next(w, d3);
  assert.equal(w.olderAsks.length, 3, 'a survey time that pushes a run out of the newest reads the older ones again');
  // #1045: a newer survey replaces that survey, so the runs on record, the count of runs and the fact that a survey
  // is there all stay as they were; only the survey's time changes. A stamp that tracks only whether a survey is there
  // misses this one.
  await settle(); await settle();
  const d4 = landed(), f4 = d4.panels.tests.data.tests.files.find((x) => x.file === MERGE);
  d4.panels.tests.data.tests.edits = [edit(44, 1.5)];
  f4.runsOnRecord = f3.runsOnRecord;
  f4.runs = [{ ...f3.runs[0], time: iso(T0 - 60000) }].concat(f3.runs.slice(1));
  assert.equal(f4.runs.length, f3.runs.length);
  next(w, d4);
  assert.equal(w.olderAsks.length, 4, 'a survey that replaces the last survey reads the older ones again');
});

// Bug it catches (#251): a read of the older runs that failed left the Timeline looking whole, with the oldest
// events missing and nothing said.
test('Tests row: a failed read of the older runs is said on the Timeline', async () => {
  const w = show(landed());
  w.olderReply = { ok: false, status: 502, text: () => Promise.resolve('dashboard: devbox gave no older runs: refused\n') };
  open(w, MERGE);
  act(opened(w, MERGE), 'tab-timeline').click();
  await settle(); await settle();
  assert.equal(pane(w, 'timeline').querySelector('.tests-tl-older').textContent,
    'The Board could not read the older runs and test edits: dashboard: devbox gave no older runs: refused');
  assert.deepEqual(words(pane(w, 'timeline').querySelectorAll('[data-filter]')).slice(0, 1), ['All 4'], 'the newest events still show');
  assert.equal(w.olderAsks.length, 1, 'a redraw does not ask again after a failure');
  act(opened(w, MERGE), 'tab-overview').click();
  act(opened(w, MERGE), 'tab-timeline').click();
  assert.equal(w.olderAsks.length, 2, 'opening the Timeline again tries the read again');
});
