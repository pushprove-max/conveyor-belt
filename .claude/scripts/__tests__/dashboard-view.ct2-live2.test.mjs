// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Live Floor Release view (Board v2 Card 6, part 1) on its page, in jsdom: the Release panel
// (panels/release.js and its parts release-scan.js, release-notes.js and release-skip.js) as index.html draws it: the
// Diff Scan warnings and their shortcut to Tests > Diff Scan, Draft notes and the typed version's checks, the notes'
// Edit | Preview switch, Release without tests, the changes 10 at a time, the /units pane's link address, and the run's
// states the panel keeps. Part 2: the Landed Today view (panels/landed.js) and the Declined Findings view
// (panels/declined.js) as index.html draws them. Card 6B: the Lanes view (panels/lanes.js) and its landing states. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs
// (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, full, panel, act, settle, cases, iso, T0, P, trackOf, openEvery, factText } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const HEAD = 'b'.repeat(40);
// 26 changes since the tag, newest first.
const COMMITS = Array.from({ length: 26 }, (_, i) => ({ sha: (100 + i).toString(16).padStart(40, '0'), subject: `fix(plugin): change ${26 - i} (#${126 - i})` }));
const RUN = { kind: 'release', version: '1.1.0', step: 'release-prep', sha: HEAD, since: '2026-11-14T08:00:00Z', moved: false, reasons: [] };
const RED = { ...RUN, ended: '2026-11-14T08:15:00Z', state: 'failed', failed: 1, cases: ['a.test: breaks'], files: { done: 9, of: 9, failed: ['a.test'] } };
// The plugin: tagged v1.0.0, docs/releases/1.0.0.md on main, the 1.1.0 draft in the state folder, its changes.
function data(run = null, rel = {}, rule = null) {
  const d = full();
  d.panels.release.data.records = [{ repo: 'plugin', url: 'https://github.com/example/plugin', suiteMachine: rule, suites: run ? [run] : [],
    release: { tag: 'v1.0.0', count: 26, next: '1.1.0', notes: false, written: ['1.0.0'], drafts: ['1.1.0'], head: HEAD, releases: true, commits: COMMITS, ...rel } }];
  return d;
}
function show(d = data(), query = '?tab=overview&view=release') { const w = v2({ query }); deliver(w, d); return w; }
const card = (w) => panel(w, 'release').querySelector('[data-project="plugin"]');
const stepOf = (w, name) => card(w).querySelector(`[data-step="${name}"]`);
const field = (w) => card(w).querySelector('[data-field="version"]');
const type = (w, v) => { const f = field(w); f.value = v; f.dispatchEvent(new w.Event('input')); };
const label = (w, a) => (act(card(w), a) ? act(card(w), a).textContent : null);
const notesOf = (w) => card(w).querySelector('.release-notes');
const lines = (el, sel) => Array.from(el.querySelectorAll(sel), (x) => x.textContent);

// Bugs it catches: v2's Release with no Diff Scan callout, or a shortcut that opened the Tests tab's first view (File
// Explorer) and not Diff Scan.
test('v2 Release: the Diff Scan warnings callout shows, and Open the Diff Scan opens Tests > Diff Scan', async () => {
  const pw = { sha: HEAD, baseTag: 'v1.0.0', count: 1, error: null,
    items: [{ kind: 'trap', id: 'raw-fsync', severity: null, file: 'conveyor/s.py', line: 12, summary: 'A raw `os.fsync` call' }] };
  const w = show(data({ ...RUN, ended: '2026-11-14T08:15:00Z', state: 'passed', failed: 0, cases: [], patternWarnings: pw }, { patternWarnings: pw }));
  const box = card(w).querySelector('.release-scan');
  assert.ok(box, 'the callout shows for one warning');
  assert.deepEqual(lines(box, 'li'), ['Trap raw-fsync at conveyor/s.py:12: A raw os.fsync call.']);
  // Bug it catches: the link (a click with a key held opens it) was index.html?tab=tests#panel-release-diffscan, the
  // old Board, not v2's Diff Scan view.
  const link = new w.URL(act(box, 'release-scan-open').href), page = new w.URL(w.location.href).pathname;
  assert.deepEqual([link.pathname, link.searchParams.get('tab'), link.searchParams.get('view'), link.hash],
    [page, 'tests', 'diffscan', '#panel-release-diffscan'], `the link: ${link}`);
  act(box, 'release-scan-open').click();
  await settle();
  const u = new w.URL(w.location.href);
  assert.deepEqual([u.searchParams.get('tab'), u.searchParams.get('view')], ['tests', 'diffscan'], `the address: ${w.location.href}`);
  assert.equal(panel(w, 'release-diffscan').hidden, false, 'the Diff Scan view shows');
});

// Bugs it catches: a typed version whose button and step 1 stayed those of the version before; a version with no
// notes that offered no Draft notes, or a draft or notes on main not counted; a version not in the strict X.Y.Z form
// (1.2, 01.2.0) that could start a run.
test('v2 Release: a typed version is checked at once against drafts, written notes and the X.Y.Z form', () => {
  const w = show();
  assert.equal(label(w, 'release-prep'), 'Run the full test suite', '1.1.0 has its draft');
  type(w, '1.2.0');
  assert.equal(label(w, 'release-prep'), 'Draft notes', '1.2.0 has no notes');
  assert.match(stepOf(w, 'release-notes').textContent, /1\.2\.0\.md in the state folder: missing: Draft notes writes it/);
  assert.match(label(w, 'release'), /^Release 1\.2\.0: needs the release notes draft 1\.2\.0\.md in the state folder$/);
  type(w, '1.0.0');
  assert.match(stepOf(w, 'release-notes').textContent, /docs\/releases\/1\.0\.0\.md on main: written/, '1.0.0 has its notes on main');
  for (const bad of ['1.2', '01.2.0', '1.2.0-rc1']) {
    type(w, bad);
    assert.equal(act(card(w), 'release-prep').disabled, true, `no run for ${bad}`);
    assert.equal(label(w, 'release'), `Release ${bad}: needs a version such as 1.2.0`);
  }
  assert.equal(w.document.activeElement, field(w), 'the field keeps the focus through each check');
});

// Bug it catches: Draft notes sent the run on one click, or with no mode the owner chose.
test('v2 Release: Draft notes, pressed twice, asks the mode and sends release-run prep of the typed version', async () => {
  const w = show(data(null, { drafts: [] }));
  act(card(w), 'release-prep').click();
  assert.equal(label(w, 'release-prep'), 'Click again to draft the notes', 'one press only asks');
  act(card(w), 'release-prep').click();
  act(card(w), 'mode-serial').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.map((p) => p.body), [{ action: 'release-run', args: ['prep', '1.1.0', '--serial'], repo: 'plugin' }]);
});

// Bugs it catches: the open notes box with no Edit | Preview switch (mockup M8456-8461); a Preview that showed the
// notes as read, not the text typed; a Preview that took the box out of the page, so a new copy of the page reloaded
// over the edit (app-feed.js busy() looks for it) or Save sent nothing; a box that opened again at Preview.
test('v2 Release: the notes box\'s Edit | Preview switch shows the typed text as the notes show, and Save sends it', async () => {
  const w = v2({ query: '?tab=overview&view=release' });
  w.notesBody = () => ({ source: 'draft', text: '## Fixed\n- Old text.\n' });
  deliver(w, data());
  await settle(); await settle();
  act(notesOf(w), 'notes-edit').click();
  await settle(); await settle(); await settle();
  const box = notesOf(w).querySelector('textarea');
  const mode = () => lines(notesOf(w), '[role="group"] [aria-pressed="true"]');
  assert.deepEqual(lines(notesOf(w), '[role="group"][aria-label="Release notes mode"] button'), ['Edit', 'Preview']);
  assert.deepEqual(mode(), ['Edit'], 'the box opens at Edit');
  box.value = '## Added\n- The `release-run` line.\n'; box.dispatchEvent(new w.Event('input'));
  act(notesOf(w), 'notes-mode-preview').click();
  await settle();
  assert.deepEqual(mode(), ['Preview']);
  const ta = notesOf(w).querySelector('textarea');
  assert.ok(ta && ta.hidden, 'the box stays in the page, hidden');
  assert.equal(notesOf(w).querySelector('.release-notes-head').textContent, 'Added', 'the preview is of the typed text');
  assert.equal(notesOf(w).querySelector('.release-notes-list code').textContent, 'release-run', 'backticks show as a code span');
  act(notesOf(w), 'notes-mode-edit').click();
  await settle();
  assert.equal(notesOf(w).querySelector('textarea').hidden, false);
  assert.equal(notesOf(w).querySelector('.release-notes-text'), null, 'Edit shows no preview');
  act(notesOf(w), 'notes-mode-preview').click();
  await settle();
  w.replies = { 'release-notes': { ok: true, status: 200, json: () => Promise.resolve({ checked: true, findings: [] }) } };
  act(notesOf(w), 'notes-save').click();
  await settle(); await settle(); await settle();
  assert.deepEqual(w.posts.map((p) => p.body), [{ repo: 'plugin', version: '1.1.0', text: '## Added\n- The `release-run` line.\n' }], 'Save in Preview sends the typed text');
  act(notesOf(w), 'notes-edit').click();
  await settle(); await settle(); await settle();
  assert.deepEqual(mode(), ['Edit'], 'the box opens at Edit again');
});

// Bug it catches: Release without tests offered for a version at or under the newest tag, or for a version just
// released (release-prep refuses a tag that exists).
test('v2 Release: Release without tests hides for a version at or under the newest tag and for one released', () => {
  const w = show();
  assert.equal(label(w, 'release-skip'), 'Release without tests', 'shown for 1.1.0, above v1.0.0');
  for (const v of ['1.0.0', '0.9.9']) { type(w, v); assert.equal(act(card(w), 'release-skip'), null, `hidden for ${v}`); }
  // The newest tag stays v1.0.0 (not read again yet), so only the released record's own version hides the button: a
  // skipOf() that lost that check offers Release without tests for 1.1.0 here.
  next(w, data({ ...RUN, step: 'release', ended: '2026-11-14T08:25:00Z', state: 'released', failed: 0, cases: [] }, { next: '1.2.0' }));
  type(w, '1.1.0');
  assert.equal(act(card(w), 'release-skip'), null, 'hidden for 1.1.0 once released');
});

// Bug it catches: the changes list drawn whole (26 rows), or a Show more that did not add 10 at a time.
test('v2 Release: the changes list shows 10 rows at a time', () => {
  const w = show(), box = card(w).querySelector('details[data-list="changes"]');
  assert.equal(box.querySelector('summary').textContent, 'Show 26 changes');
  box.open = true;
  const rows = () => box.querySelectorAll('.release-change').length;
  assert.equal(rows(), 10);
  act(box, 'list-more').click();
  assert.equal(rows(), 20);
  act(box, 'list-more').click();
  assert.equal(rows(), 26, 'the last page holds the 6 left');
});

// Bug it catches: the /units pane's link (?notesOf=…&notes=…#release-notes) opened v2 at another view, or with the field at
// the next version, not the drafted one it names.
test('v2 Release: ?notesOf=plugin&notes=1.1.0#release-notes opens Release at that project\'s notes', async () => {
  const w = show(data(null, { next: '1.2.0', drafts: ['1.1.0'] }), '?tab=overview&notesOf=plugin&notes=1.1.0#release-notes');
  await settle();
  assert.equal(panel(w, 'release').hidden, false, 'Release shows');
  assert.equal(field(w).value, '1.1.0', 'the field holds the version of the link');
  assert.equal(w.document.getElementById('release-notes'), notesOf(w), 'the anchor is on the plugin\'s notes');
});

// Bugs it catches: v2 Release losing the run's progress bar, its timed-out cases or the scope of a reused run.
test('v2 Release: a run shows its progress bar, its timed-out cases and the reuse scope', () => {
  const w = show(data({ ...RUN, ended: null, state: 'running', done: 120, of: 1400, failed: 0, cases: [], files: { done: 12, of: 140, failed: [] } }));
  // #2955: the progress bar is the Test files measure's bar (12 of 140: 9%).
  assert.equal(stepOf(w, 'full-suite').querySelector('[data-figure="progress"] .fact-fill').style.width, '9%');
  next(w, data({ ...RED, failed: 2, cases: ['stall', 'metrics'], timedout: ['metrics'] }));
  assert.deepEqual(lines(stepOf(w, 'full-suite'), '[data-list="timedout"] li'), ['metrics: timed out']);
  next(w, data({ ...RUN, ended: '2026-11-14T08:15:00Z', state: 'passed', failed: 0, cases: [], reused: { sha: 'c'.repeat(40), ran: ['t/f1.test.sh'], kept: 2 } }));
  assert.equal(stepOf(w, 'full-suite').querySelector('[data-figure="suite-scope"]').textContent, 'Reran 1 file, reused 2 passed files from cccccccccccc');
});

// Bugs it catches: v2 Release losing the rerun's bar, the fix count of a red run, or a Release anyway confirm that does
// not name the failed cases it releases over.
test('v2 Release: a red run shows its rerun, Fixes of this run: X of Y landed, and Release anyway names the failed cases', () => {
  const w = show(data({ ...RED, ended: null, state: 'running',
    rerun: { round: 2, judged: 1, total: 2, case: 'a.test: breaks', at: '2026-11-14T08:21:00Z', done: 3, failed: 1, files: { done: 1, of: 4, failed: ['a.test'] } } }));
  assert.equal(factText(stepOf(w, 'full-suite').querySelector('[data-figure="rerun"] > .fact-measure')), 'Running the failed cases again 1 of 2 cases done ');
  assert.equal(stepOf(w, 'full-suite').querySelector('[data-figure="rerun"] > code').textContent, 'a.test: breaks');
  next(w, data({ ...RED, fixes: [{ issue: 753, state: 'landed' }, { issue: 754, state: 'open' }] }));
  assert.equal(factText(stepOf(w, 'full-suite').querySelector('[data-list="fixes"] .fact-measure')), 'Fixes of this run 1 of 2 landed ');
  act(card(w), 'release-anyway').click();
  assert.match(label(w, 'release-anyway'), /Failed files: a\.test\. Failed cases: a\.test: breaks\.$/);
});

// Bug it catches: a devbox run that did not start (its lease not given) left no way on: no devbox login line.
test('v2 Release: a devbox run that did not start says to run devbox login, and offers both ways on', () => {
  const machine = { kind: 'devbox', name: 'Namespace Devbox XL', target: null, dir: null, lease: null, step: 'start', secs: { start: 3 }, reason: 'Not logged in to Namespace' };
  const w = show(data({ ...RUN, ended: '2026-11-14T08:01:00Z', state: 'not started', machine, reasons: ['Not logged in to Namespace'] }, {},
    { kind: 'devbox', size: 'XL', tag: 'conveyor-suite-plugin', idleStop: '15m' }));
  assert.equal(card(w).querySelector('[data-figure="machine-fix"]').textContent, 'Run devbox login once in a terminal on the build machine, then press Run suite again.');
  assert.deepEqual([label(w, 'run-here'), label(w, 'release-prep')], ['Run on this machine instead', 'Run suite again']);
});

// Landed Today: a landed card of the sample project, as the snapshot's landed part gives it.
const landedCard = (card, over = {}) => ({ repo: 'sample', card, issue: 7, title: card, url: `${P}/7`, step: 'landed', time: iso(T0 - 3600000),
  start: iso(T0 - 5400000), tookSec: 1800, usd: 1, reviews: 1, followups: [], sha: 'abc', pushed: true, ...over });
function landedData(cards, count = cards.length) { const d = full(); d.panels.landed.data = { day: '2026-11-09', count, cards }; return d; }
const showLanded = (d) => show(d, '?tab=overview&view=landed');
const landedRow = (w, card) => panel(w, 'landed').querySelector(`li[data-key="sample/${card}"]`);

// Bugs it catches: a v2 Landed Today row with made-up figures in place of the card's record: no steps to open or steps
// not from its record, no review rounds or a verdict not its own, an overall time that does not say it holds an
// earlier attempt, no Done-when line or seats (the Board part's) or ones not its own, or a start and overall time drawn for a card whose record has none.
test('v2 Landed Today: a row shows the card\'s own steps, reviews, earlier attempt, Done-when and seats, and no time it did not read', () => {
  const records = ['building', 'review 1 (GO)', 'landing'].map((name, i) => ({ name, state: 'done', sec: 60, at: iso(T0 - 1800000 + i * 60000) }));
  const d = landedData([
    landedCard('c5-7', { track: trackOf('++++++', '', { at: null, since: null, records }), rounds: [{ round: 1, verdict: 'NO-GO' }, { round: 2, verdict: 'GO' }],
      earlier: [{ card: 'c4-7', start: iso(T0 - 9000000), end: iso(T0 - 7200000), sec: 1800, reason: 'the rebase failed', track: { records } }] }),
    landedCard('c9-9', { issue: 9, url: `${P}/9`, start: null, tookSec: null }),
  ]);
  d.panels.board.data.landed = [{ ...d.panels.board.data.landed[0], card: 'c5-7', doneWhen: { items: 3, met: 3, failed: [] },
    seats: { builder: { model: 'claude-fable-5-2', by: 'judge' } } }];
  const w = showLanded(d), row = landedRow(w, 'c5-7');
  assert.equal(panel(w, 'landed').hidden, false, 'Landed Today shows');
  const det = openEvery(w, row.querySelector('details.track-detail'));
  // Each value below is the fixture's own (the records' step names and clock times, the two rounds' verdicts, 3 of 3
  // met, the Judge's claude-fable-5-2): a row of fixed steps, a fixed verdict or fixed Done-when and seat text fails.
  // The landed card's own timeline, a child of its details: the earlier attempt's timeline (drawn first, inside it,
  // from the same records) must not stand in for a landed card whose own steps are gone.
  const tl = det.querySelector(':scope > ol.timeline');
  assert.ok(tl, `its steps open from its record: ${det.outerHTML}`);
  assert.deepEqual(Array.from(tl.querySelectorAll('.tl-tip'), (x) => x.textContent), ['Build: done, 1 min, 11:29 AM to 11:30 AM',
    'Review 1: done, 1 min, 11:30 AM to 11:31 AM', 'Land: done, 1 min, 11:31 AM to 11:32 AM'], 'the steps and times of its records');
  assert.deepEqual(Array.from(row.querySelectorAll(':scope > .reviews > li .review-parts'), (p) => p.textContent), ['Review 1: changes asked', 'Review 2: passed'], 'each review round with its verdict');
  assert.ok(Array.from(row.querySelectorAll('[title]')).some((x) => /^Includes the earlier attempt/.test(x.title)), 'its overall time says it holds the earlier attempt');
  assert.equal(row.querySelector('summary[data-act="donewhen"]')?.textContent, 'Done when: 3 of 3 met', 'its Done-when line, from the Board part');
  assert.match(row.querySelector('.board-seats-line')?.textContent ?? '', /The Judge chose claude-fable-5-2/, 'its seats, from the Board part');
  assert.match(landedRow(w, 'c9-9').textContent, /start not read.*overall time not read/, 'no start or time is made up');
});

// Bugs it catches: the umbrella of a split (Split, not built: it landed nothing) counted in the day's cards or cost; a
// shut part not marked Already on main; a push that left the issue open not marked so; a sum not at list prices.
test('v2 Landed Today: Split, not built stays out of the totals; Already on main and Issue still open show', () => {
  const failed = trackOf('+++++!', '', { at: 5, reason: 'GitHub did not close the issue #8 after the push' });
  const w = showLanded(landedData([
    landedCard('c5-7', { usd: 2.5 }),
    landedCard('c6-8', { issue: 8, url: `${P}/8`, sha: '', pushed: null, usd: 0.5 }),
    landedCard('c7-9', { issue: 9, url: `${P}/9`, pushed: false, track: failed, usd: 0 }),
    landedCard('c8-10', { issue: 10, url: `${P}/10`, step: 'closed', sha: '', pushed: null, usd: 4, split: { result: 'split', filed: [11, 12] } }),
  ], 3));
  assert.equal(panel(w, 'landed').querySelector('p.foot').textContent, '3 cards, $3.00 at list prices');
  assert.match(landedRow(w, 'c8-10').textContent, /Split, not built/);
  assert.match(landedRow(w, 'c6-8').textContent, /Already on main/);
  assert.match(landedRow(w, 'c7-9').textContent, /Issue still open/);
});

// Bugs it catches: File on GitHub offered on a card with no landed commit (no sha read: `conveyor.sh cardissue`
// refuses it) or on a card that has an issue; a card with no issue that lost its Card text.
test('v2 Landed Today: File on GitHub shows only on a committed card with no issue, under its Card text', () => {
  const w = showLanded(landedData([
    landedCard('c1-0', { issue: 0, url: null, sha: 'abd', body: 'Make **it** cheaper.' }),
    landedCard('c2-0', { issue: 0, url: null, sha: null, body: 'No commit read.' }),
    landedCard('c5-7'),
  ]));
  const filer = (card) => act(landedRow(w, card), 'card-issue');
  assert.deepEqual(['c1-0', 'c2-0', 'c5-7'].map((c) => Boolean(filer(c))), [true, false, false], 'only the committed card with issue 0');
  const text = landedRow(w, 'c1-0').querySelector('details.row-body');
  assert.equal(text.querySelector('summary').textContent, 'Card text');
  assert.equal(text.querySelector('strong').textContent, 'it', 'its text is formatted (ctx.md)');
});

// Bug it catches: Landed Today drawn whole, or paged by row and not by landing (a batch cut in two).
test('v2 Landed Today: the list shows 5 landings at a time, a batch as one', () => {
  const batch = ['c1-1', 'c2-2'];
  const cards = Array.from({ length: 8 }, (_, i) => landedCard(`c${i + 1}-${i + 1}`, { issue: i + 1, time: iso(T0 - (i + 1) * 60000), batch: i < 2 ? batch : null }));
  const w = showLanded(landedData(cards));
  const tops = () => panel(w, 'landed').querySelector('ul.rows').querySelectorAll(':scope > li').length;
  assert.equal(tops(), 5, 'the batch and 4 cards');
  act(panel(w, 'landed'), 'list-more').click();
  assert.equal(tops(), 7, 'the last page holds the 2 left');
});

// Declined Findings: lines of the sample project, newest first, as the snapshot's declined part gives them.
const declLine = (n, over = {}) => ({ repo: 'sample', repoUrl: 'https://github.com/example/sample-project', id: `d${String(n).padStart(12, '0')}`, time: iso(T0 - n * 60000), card: `c${n}-${n}`, issue: n,
  url: `${P}/${n}`, finding: `[P2] a${n}.txt:1 wrong word ${n}`, by: 'judge', why: 'not in scope', built: null, dismissed: null, ...over });
function declData(lines, rest = []) { const d = full(); d.panels.declined.data = { ...d.panels.declined.data, lines, rest }; return d; }
const showDecl = (d, more = '') => show(d, `?tab=overview&view=declined${more}`);
const bulk = (w) => ['dismiss-all', 'dismiss-every'].filter((a) => act(panel(w, 'declined'), a));

// Bug it catches (the safety fix): Dismiss all, which dismisses every line the panel counts, offered in the Show every
// line view or on one card's lines, where the owner sees other lines than the ones it would dismiss.
test('v2 Declined Findings: Dismiss all shows only on the open list with no card filter', () => {
  const d = declData([declLine(1), declLine(2)]);
  let w = showDecl(d);
  assert.deepEqual(bulk(w), ['dismiss-all', 'dismiss-every'], 'the open list');
  assert.equal(act(panel(w, 'declined'), 'dismiss-every').textContent, 'Dismiss all (2)');
  w = showDecl(d, '&declined=all');
  assert.deepEqual(bulk(w), ['dismiss-all'], '?declined=all');
  w = showDecl(d, '&declined=c1-1');
  assert.deepEqual(bulk(w), ['dismiss-all'], '?declined=c1-1');
});

// Bugs it catches: a reason's `file:line` that did not name the finding another card declined there (kin); a
// dismissed line with no Dismissed by <who> <ago>; the row's buttons not named as the mockup names them.
test('v2 Declined Findings: a file:line names its kin, a dismissed line says who and when, the buttons keep their labels', () => {
  const kin = declLine(50, { finding: '[P2] lib/x.sh:9 slow loop. Proof: none' });
  const gone = declLine(60, { dismissed: { by: 'the owner', time: iso(T0 - 7200000) } });
  const w = showDecl(declData([declLine(1, { why: 'This repeats the declined finding at `lib/x.sh:9`.' })], [kin, gone]), '&declined=all');
  const rowOf = (n) => Array.from(panel(w, 'declined').querySelectorAll('li.row')).find((li) => li.textContent.includes(`a${n}.txt:1`));
  const at = rowOf(1).querySelector('a.why-at');
  assert.equal(at.title, 'Declined on #50: [P2] lib/x.sh:9 slow loop.');
  at.click();
  assert.equal(rowOf(1).querySelector('.finding-said').textContent, 'Declined on #50: [P2] lib/x.sh:9 slow loop.', 'a click opens it under the reason');
  assert.deepEqual(Array.from(rowOf(60).querySelector('.mark').children, (x) => x.textContent), ['Dismissed by the owner', '2 h 00 min ago']);
  assert.deepEqual(['build', 'dismiss'].map((a) => act(rowOf(1), a).textContent), ['Build this finding (costs a build)', 'Dismiss (do not build)']);
});

// Bug it catches: Declined Findings drawn whole, or a Show more that did not add 5 rows at a time.
test('v2 Declined Findings: the list shows 5 rows at a time', () => {
  const w = showDecl(declData(Array.from({ length: 12 }, (_, i) => declLine(i + 1))));
  const rows = () => panel(w, 'declined').querySelector('ul.rows').querySelectorAll(':scope > li').length;
  assert.equal(rows(), 5);
  act(panel(w, 'declined'), 'list-more').click();
  assert.equal(rows(), 10);
});

// Lanes (Card 6B): a Fast lane of each project, 1 commit ahead of main (level: none ahead), its landing in the shapes the server's
// landing() gives (dashboard_panels.sh): belt, waiting, blocked, landed today, landed on an earlier day, none; and
// null for every lane, with cardsError, when no card was read.
const REPOS = ['onbelt', 'waits', 'stuck', 'today', 'before', 'idle', 'level'];
const fastLane = (landing, ahead = 1) => ({ present: true, branch: 'fix-1-fast', ahead, subject: 'Lane commit', first: 'Lane commit', dirty: 0, run: null, landing });
function lanesData(landings, cardsError = null) {
  const d = full();
  d.panels.lanes.data = { records: REPOS.map((repo, i) => ({ repo, fast: fastLane(landings[i], repo === 'level' ? 0 : 1), research: null })), cardsError };
  return d;
}
const laneRow = (w, repo) => panel(w, 'lanes').querySelector(`li[data-key="${repo}:Fast lane"]`);
// The landing line's parts, joined by ' | ' (the row's second p.row-meta: its first is the branch), or null with none.
const said = (w, repo) => { const p = laneRow(w, repo).querySelectorAll('p.row-meta')[1]; return p ? Array.from(p.children, (x) => x.textContent).join(' | ') : null; };

// Bugs it catches: a v2 Lanes view that drops or mislabels one of the landing states of the Fast lane (on the belt
// with its card's ID and review round, waiting for your yes with its reason's code spans, blocked with its reason's
// first line cut to one line and its log
// under Show output, landed today at its time, landed on an earlier day with no time, not landing with the command
// that starts it, not read with the reason on tap only), or that draws a landing for a lane with nothing ahead of main.
test('v2 Lanes: the Fast lane shows each of the 6 landing states, and no landing with nothing ahead of main', () => {
  const reason = `${'rebase onto main conflicts in lib/x.sh '.repeat(4)}\nsecond line`;
  const d = lanesData([
    { state: 'belt', card: 'c9-1', step: 'review', review: 1, of: 3, since: iso(T0 - 120000) },
    { state: 'waiting', card: 'c9-2', reason: 'The review asks for your yes on `lib/x.sh`.', since: iso(T0 - 60000) },
    { state: 'blocked', card: 'c9-3', reason, tail: 'CONFLICT (content): lib/x.sh', since: iso(T0 - 60000), repoUrl: 'https://github.com/example/sample-project' },
    { state: 'landed', card: 'c9-4', since: '2026-11-09T16:30:00Z', reviews: 1 },
    { state: 'landed', card: 'c9-5', since: null, reviews: null },
    { state: 'none' },
    { state: 'none' },
  ]);
  const w = show(d, '?tab=overview&view=lanes');
  assert.equal(panel(w, 'lanes').hidden, false, 'Lanes shows');
  assert.match(said(w, 'onbelt'), /^Landing: on the belt \| c9-1 \| Review1 of 3 +\| 2 min in this step$/, 'the landing card\'s ID after the chip');
  // The review round, a number with a limit, is a measure with its share bar: drawn as plain words it has no bar.
  assert.equal(laneRow(w, 'onbelt').querySelector('.lane-landing .fact-measure.fact-share .fact-bar')?.getAttribute('aria-label'), '1 of 3', 'the review round as a measure');
  assert.ok(laneRow(w, 'stuck').querySelector('p.landing-reason').classList.contains('why-block'), 'a blocked landing\'s reason stays a sentence in the reason block');
  // A waiting landing's reason is a sentence in the reason block too: in the chip's line it has no block's look.
  assert.equal(said(w, 'waits'), 'Landing: waiting for your yes');
  const waits = laneRow(w, 'waits').querySelector('p.landing-reason');
  assert.ok(waits.classList.contains('why-block'), 'a waiting landing\'s reason in the reason block');
  assert.equal(waits.textContent, 'The review asks for your yes on lib/x.sh.');
  assert.equal(laneRow(w, 'waits').querySelector('.lane-landing code')?.textContent, 'lib/x.sh', 'the waiting reason\'s backticks draw a code span');
  assert.equal(said(w, 'stuck'), 'Landing: blocked');
  const why = laneRow(w, 'stuck').querySelector('p.landing-reason');
  // The whole text, not only its length: a reason other than this lane's, or its whole cut in place of its first
  // line, shows other words.
  assert.equal(why.textContent, `${'rebase onto main conflicts in lib/x.sh '.repeat(2)}rebase onto main conf…`, 'the reason\'s first line, cut to one line');
  assert.equal(why.title, reason.trim(), 'the whole reason on hover');
  const out = laneRow(w, 'stuck').querySelector('details');
  assert.equal(out.querySelector('summary').textContent, 'Show output', 'its log is under Show output');
  assert.match(openEvery(w, out).textContent, /CONFLICT \(content\).*lib\/x\.sh/, 'the log\'s tail');
  assert.match(said(w, 'today'), /^Landed \| at \d{1,2}:\d{2}[^;]*; reset the lane to main before the next change$/, 'landed today: at its time of day');
  assert.equal(said(w, 'before'), 'Landed | on an earlier day; reset the lane to main before the next change');
  assert.equal(said(w, 'idle'), 'Not landing | conveyor.sh lane fast land starts it');
  assert.equal(said(w, 'level'), null, 'nothing ahead of main: no landing line');
  assert.doesNotMatch(laneRow(w, 'level').textContent, /Landing|Landed/);
  next(w, lanesData(REPOS.map(() => null), 'buildhost did not answer'));
  assert.match(said(w, 'onbelt'), /^Landing not read \| 1 commit ahead of main \| The Board could not read the cards\./);
  assert.equal(Array.from(laneRow(w, 'onbelt').querySelectorAll('[data-tip]')).find((x) => /could not read/.test(x.textContent)).dataset.tip, 'Details: buildhost did not answer');
  assert.doesNotMatch(panel(w, 'lanes').textContent, /did not answer/, 'the reader\'s reason stays on tap');
});

// Lanes as the mockup's cards: a project with both lanes (its Fast lane 2 commits ahead and 3 files not committed, its
// landing blocked), a project whose card landed and whose Research lane has no worktree, and a project with no lane.
const laneCard = (w, key) => panel(w, 'lanes').querySelector(`li[data-key="${key}"]`);
function cardsData(fastLanding) {
  const d = full();
  d.panels.lanes.data = { cardsError: fastLanding ? null : 'buildhost did not answer', records: [
    { repo: 'shop', fast: { ...fastLane(fastLanding, 2), branch: 'fix-7-fast', dirty: 3 }, research: { present: true, branch: 'research', ahead: 0, dirty: 1, run: null } },
    { repo: 'done', fast: fastLane({ state: 'landed', card: 'c9-8', since: null, reviews: 1 }), research: { present: false } },
    { repo: 'bare', fast: null, research: null }] };
  return d;
}
// Bugs it catches: both lanes of a project in one plain list with no project tag (F2); a lane that shows only the first
// of its states, so 3 files not committed hide its 2 commits ahead (F2); a lane or a project with no lane whose command
// shows only in a sentence, with no Copy (F3); a blocked reason drawn as plain text, its backticks shown (F4); a landing
// not read that leaves out how many commits wait (F4).
test('v2 Lanes: each lane is a card with its project tag, branch and counts, the command that applies with Copy, and its reason\'s code spans', () => {
  const w = show(cardsData({ state: 'blocked', card: 'c9-7', reason: 'tests failed in `lib/pay.sh`\nmore', tail: 'not ok 1', since: iso(T0 - 60000), repoUrl: 'https://github.com/example/shop' }), '?tab=overview&view=lanes');
  const keys = ['shop:Fast lane', 'shop:Research lane', 'done:Fast lane', 'done:Research lane', 'bare:none'];
  assert.deepEqual(Array.from(panel(w, 'lanes').querySelectorAll('li.finding-card'), (li) => li.dataset.key), keys, 'a card a lane');
  assert.deepEqual(keys.map((k) => laneCard(w, k).querySelector('.row-main .project-tag')?.textContent), ['shop', 'shop', 'done', 'done', 'bare'], 'each card carries its project tag');
  const chips = (k) => Array.from(laneCard(w, k).querySelectorAll('.lane-branch .chip'), (c) => c.textContent);
  assert.equal(laneCard(w, 'shop:Fast lane').querySelector('.lane-branch code').textContent, 'fix-7-fast', 'the branch as code');
  assert.deepEqual(chips('shop:Fast lane'), ['2 ahead', '3 uncommitted'], 'the commits ahead and the files not committed, each counted');
  assert.deepEqual(chips('shop:Research lane'), ['1 uncommitted']);
  const cmd = (k) => laneCard(w, k).querySelector('.lane-cmd code')?.textContent ?? null;
  assert.deepEqual(keys.map(cmd), ['conveyor.sh lane fast land', null, 'conveyor.sh lane fast reset', 'conveyor.sh lane research create', 'conveyor.sh lane fast create'], 'the command that applies to each lane now');
  const got = [];
  Object.defineProperty(w.navigator, 'clipboard', { configurable: true, value: { writeText: (t) => { got.push(t); return Promise.resolve(); } } });
  // Each lane with a command, the configured ones too, has its own Copy: a lane card that shows its command with no
  // Copy, or a Copy that puts another lane's command, fails here.
  const copies = keys.map((k) => laneCard(w, k).querySelector('.lane-cmd button'));
  assert.deepEqual(copies.map((b) => b?.textContent ?? null), ['Copy', null, 'Copy', 'Copy', 'Copy'], 'a Copy beside each command');
  copies.forEach((b) => b?.click());
  assert.deepEqual(got, ['conveyor.sh lane fast land', 'conveyor.sh lane fast reset', 'conveyor.sh lane research create', 'conveyor.sh lane fast create'], 'Copy puts its own lane\'s command on the clipboard');
  const why = laneCard(w, 'shop:Fast lane').querySelector('p.landing-reason');
  assert.equal(why.textContent, 'tests failed in lib/pay.sh', 'the first line, with no backticks');
  assert.equal(why.querySelector('code')?.textContent, 'lib/pay.sh', 'the backticks draw a code span');
  next(w, cardsData(null));
  assert.match(laneCard(w, 'shop:Fast lane').querySelector('.lane-landing').textContent, /^Landing not read2 commits ahead of main/, 'the count of the commits whose landing was not read');
});
