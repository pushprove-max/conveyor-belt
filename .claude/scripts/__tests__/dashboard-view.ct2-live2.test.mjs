// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Live Floor Release view (Board v2 Card 6, part 1) on its page, in jsdom: the Release panel
// (panels/release.js and its parts release-scan.js, release-notes.js and release-skip.js) as v2.html draws it: the
// Diff Scan warnings and their shortcut to Tests > Diff Scan, Draft notes and the typed version's checks, the notes'
// Edit | Preview switch, Release without tests, the changes 10 at a time, the /units link's address, and the run's
// states the panel keeps. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (v2.html's page).
import assert from 'node:assert/strict';
import { deliver, next, full, panel, act, settle, cases } from './dashboard-view.helpers.mjs';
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
  next(w, data({ ...RUN, step: 'release', ended: '2026-11-14T08:25:00Z', state: 'released', failed: 0, cases: [] }, { tag: 'v1.1.0', next: '1.2.0' }));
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

// Bug it catches: the /units link (?notesOf=…&notes=…#release-notes) opened v2 at another view, or with the field at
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
  const bar = stepOf(w, 'full-suite').querySelector('progress');
  assert.deepEqual([bar.value, bar.max], [12, 140]);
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
  assert.match(stepOf(w, 'full-suite').querySelector('[data-figure="rerun"]').textContent, /^Running the failed cases again: 1 of 2 cases done, now a\.test: breaks/);
  next(w, data({ ...RED, fixes: [{ issue: 753, state: 'landed' }, { issue: 754, state: 'open' }] }));
  assert.match(stepOf(w, 'full-suite').querySelector('[data-list="fixes"]').textContent, /Fixes of this run: 1 of 2 landed/);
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
