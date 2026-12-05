// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Release view: its diff scan warnings (parts/release-scan.js) on index.html's page, in jsdom. The
// snapshot's release.patternWarnings, release-prep's scan from the newest tag (lib/relscan.sh), as a callout above the
// version and Release <version> while count is 1 or more. A warning stops nothing: Release stays as the suite and the
// notes leave it. And the Tests > Diff Scan view of the same scan. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, full, panel, act, settle, cases } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const page = () => v2({ list: ['release'], query: '?tab=overview&view=release' });
const testsPage = () => v2({ list: ['release'], query: '?tab=tests&view=diffscan' });
const HEAD = 'b'.repeat(40);
const RUN = { kind: 'release', version: '1.1.0', step: 'release-prep', sha: HEAD, since: '2026-11-14T08:00:00Z', ended: '2026-11-14T08:15:00Z',
  state: 'passed', failed: 0, cases: [], moved: false, reasons: [] };
// The plugin: tagged v1.0.0, the 1.1.0 notes drafted and the suite passed on main's head, so Release waits for nothing.
function data(pw) {
  const d = full();
  d.panels.release.data.records = [{ repo: 'plugin', url: 'https://github.com/example/plugin', suites: [RUN],
    release: { tag: 'v1.0.0', count: 3, next: '1.1.0', notes: false, written: [], drafts: ['1.1.0'], head: HEAD, releases: true, commits: [], patternWarnings: pw } }];
  return d;
}
const card = (w) => panel(w, 'release').querySelector('[data-project="plugin"]');
const scan = (w) => card(w).querySelector('[data-figure="scan"]');
const release = (w) => act(card(w), 'release');

// Bug this guards: release-prep's warnings since the tag were kept in run.json but never shown, so the owner tagged a
// release over a known trap with no word of it; or a callout drawn under the button, or one that disabled Release.
test('v2 Release: warnings since the tag: a callout above Release lists each with file:line in code spans, and Release stays enabled', () => {
  const w = page();
  deliver(w, data({ sha: HEAD, baseTag: 'v1.0.0', count: 5, error: null, items: [
    { kind: 'trap', id: 'raw-fsync', severity: null, file: 'conveyor/s.py', line: 12, summary: 'A raw `os.fsync` call' },
    { kind: 'pattern', id: 'stale-lock', severity: 'P2', file: 'conveyor/lib/lock.sh', line: 40, summary: 'A lock read twice' },
    { kind: 'cascade', id: null, severity: 'P1', file: 'conveyor/lib/land.sh', line: null, summary: '5 review findings in 7 days' },
    { kind: 'odd', id: 'x', file: 'a.sh', line: 1, summary: 'a kind the scan never gives' },
  ] }));
  const box = scan(w);
  assert.ok(box, 'a callout for count 5');
  assert.ok(box.compareDocumentPosition(release(w)) & w.Node.DOCUMENT_POSITION_FOLLOWING, 'the callout is above Release 1.1.0');
  assert.deepEqual(Array.from(box.querySelectorAll('li'), (li) => li.textContent), [
    'Trap raw-fsync at conveyor/s.py:12: A raw os.fsync call.',
    'Pattern stale-lock (P2) at conveyor/lib/lock.sh:40: A lock read twice.',
    'Cascade (P1) at conveyor/lib/land.sh: 5 review findings in 7 days.',
    '2 more not shown here.',
  ], 'each warning it reads with its file:line; the item of an unknown kind is counted as not shown');
  assert.deepEqual(Array.from(box.querySelectorAll('code'), (c) => c.textContent),
    [`v1.0.0..${HEAD.slice(0, 12)}`, 'raw-fsync', 'conveyor/s.py:12', 'os.fsync', 'stale-lock', 'conveyor/lib/lock.sh:40', 'conveyor/lib/land.sh'],
    'backticks drawn as code spans, never as text');
  assert.ok(!box.textContent.includes('`'), `no backtick shows: ${box.textContent}`);
  assert.match(box.textContent, /found 5 warnings\. A warning does not stop the release\./);
  assert.deepEqual([release(w).disabled, release(w).textContent], [false, 'Release 1.1.0'], 'the warnings never disable Release');
  // Bug this guards: a callout already on screen kept after a new release-prep's clean scan (an in-place redraw).
  next(w, data({ sha: HEAD, baseTag: 'v1.0.0', count: 0, items: [], error: null }));
  assert.equal(scan(w), null, 'a clean scan clears the callout already shown');
  assert.equal(release(w).disabled, false, 'Release still enabled after the clean scan');
});
// Bug this guards: a callout for a clean scan, a scan that failed (count 0 with its error) or no scan at all, which
// tells the owner of warnings that do not exist.
test('v2 Release: count 0, a failed scan or no scan: no callout, and Release stays enabled', () => {
  const w = page();
  [{ sha: HEAD, baseTag: 'v1.0.0', count: 0, items: [], error: null },
    { sha: HEAD, baseTag: 'v1.0.0', count: 0, items: [], error: 'the diff scan ran over 15 seconds' }, null, undefined].forEach((pw, i) => {
    (i ? next : deliver)(w, data(pw));
    assert.equal(scan(w), null, `no callout for ${JSON.stringify(pw)}`);
    assert.equal(release(w).disabled, false, `Release enabled for ${JSON.stringify(pw)}`);
  });
});

// ---- the Diff Scan view on the Tests tab (#2677) ----
const view = (w) => panel(w, 'release-diffscan').querySelector('[data-project="plugin"]');
// Any time as ctx.when writes a time it read (a date when not today, then 3:04 PM or 15:04): only to refuse the
// 'not read' fallback, which '.+' passed, so a broken time went unseen.
const AT = String.raw`(?:\d{2}/\d{2}/\d{4}, )?\d{1,2}:\d{2}(?: [AP]M)?`;
// The scan's own time, the run's start (since), by the Board's stamp(): the page's clock (T0) is another day, so with
// its date. AT matched the run's end (ended, 15 minutes on) as well, so a view that showed the end time passed.
const START = (w) => w.DASH_APP.stamp(Date.parse(RUN.since), { date: true }).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
const TWO = { sha: HEAD, baseTag: 'v1.0.0', count: 2, error: null, items: [
  { kind: 'trap', id: 'raw-fsync', severity: null, file: 'conveyor/s.py', line: 12, summary: 'A raw `os.fsync` call' },
  { kind: 'pattern', id: 'stale-lock', severity: 'P2', file: 'conveyor/lib/lock.sh', line: 40, summary: 'A lock read twice' },
] };
// As the snapshot gives it: the scan in release, from the release-prep run that holds it (its time).
function scanned(pw) {
  const d = data(pw);
  d.panels.release.data.records[0].suites = [{ ...RUN, patternWarnings: pw }];
  return d;
}
// Bug this guards: the Tests tab had no place that showed release-prep's scan, so the owner saw only the items the
// callout lists; or a view that kept the last scan's rows after a clean scan, or said nothing for one.
test('v2 Diff Scan view: two warnings each with kind, id, severity, file:line and summary; none says no scan warnings', async () => {
  const w = testsPage();
  deliver(w, scanned(TWO));
  await settle();
  const rows = Array.from(view(w).querySelectorAll('tbody tr'), (tr) => Array.from(tr.cells, (c) => c.textContent));
  assert.deepEqual(rows, [['Trap', 'raw-fsync', '', 'conveyor/s.py:12', 'A raw os.fsync call'],
    ['Pattern', 'stale-lock', 'P2', 'conveyor/lib/lock.sh:40', 'A lock read twice']], 'both warnings, each with its file:line');
  assert.deepEqual(Array.from(view(w).querySelectorAll('tbody code'), (c) => c.textContent),
    ['raw-fsync', 'conveyor/s.py:12', 'os.fsync', 'stale-lock', 'conveyor/lib/lock.sh:40'], 'file:line, ids and code as code spans');
  assert.match(view(w).textContent, new RegExp(`The diff scan of v1\\.0\\.0\\.\\.${HEAD.slice(0, 12)} by release-prep at ${START(w)}: 2 warnings\\.`), 'its range and start time');
  next(w, scanned({ sha: HEAD, baseTag: 'v1.0.0', count: 0, items: [], error: null }));
  assert.equal(view(w).querySelector('table'), null, 'a clean scan leaves no rows of the last one');
  assert.match(view(w).textContent, /: no scan warnings\./, 'and says it found none');
  // The time check refuses the 'not read' fallback: with '.+' it matched a run time ctx.when cannot parse.
  const bad = scanned(TWO);
  bad.panels.release.data.records[0].suites[0].since = 'not a time';
  next(w, bad);
  assert.match(view(w).textContent, /by release-prep at not read: 2 warnings\./, 'an unreadable time shows its fallback');
  assert.doesNotMatch(view(w).textContent, new RegExp(`by release-prep at ${AT}: 2 warnings\\.`), 'the time check refuses that fallback');
});
// Bug this guards: a view that reads a scan it does not have as a clean one (no scan yet, no tag to scan from, a scan
// that failed), or drops the warnings it cannot draw with no word.
test('v2 Diff Scan view: no scan, no tag, a failed scan and items it cannot draw each say so', async () => {
  const w = testsPage();
  const says = (pw, re, why) => {
    next(w, scanned(pw));
    assert.match(view(w).textContent, re, `${why}: ${JSON.stringify(pw)}`);
  };
  deliver(w, data(null));
  await settle();
  assert.match(view(w).textContent, /No diff scan yet/, 'no scan in the record');
  says({ sha: HEAD, baseTag: null, count: 0, items: [], error: null }, new RegExp(`No release is tagged yet, so the diff scan by release-prep at ${START(w)} read no commits\\.`), 'no tag');
  says({ sha: HEAD, baseTag: 'v1.0.0', count: 0, items: [], error: 'the diff scan ran over 15 seconds' }, /failed, so it gave no warnings: the diff scan ran over 15 seconds$/, 'its error');
  assert.equal(view(w).querySelector('table'), null, 'a failed scan has no table');
  says({ ...TWO, count: 4, items: [TWO.items[0], { kind: 'odd', file: 'a.sh' }] }, /4 warnings\..*3 more not shown here\.$/, 'items it cannot draw');
  assert.equal(view(w).querySelectorAll('tbody tr').length, 1, 'the one item of a known shape');
});
// Bug this guards: the callout listed the warnings with no way to the whole scan (issue #2667 left it out), or a way
// that opened the view with focus left on the Release view.
test('v2 Release: the callout\'s Open the Diff Scan opens Tests > Diff Scan in focus, showing the scan the callout named', async () => {
  const w = page();
  deliver(w, scanned(TWO));
  scan(w).querySelector('a[data-act="release-scan-open"]').click();
  await settle();
  assert.equal(w.document.activeElement, panel(w, 'release-diffscan'), 'with the Diff Scan view in focus');
  assert.equal(view(w).querySelectorAll('tbody tr').length, 2, 'showing the scan the callout named');
});
// Each file:line link of el, as [the code span's text, its link's address].
const links = (el) => Array.from(el.querySelectorAll('a code'), (c) => [c.textContent, c.parentElement.getAttribute('href')]);
// The scan kept from an older commit than main's head (HEAD): its lines are that commit's, and may have moved on main.
const OLD = 'a'.repeat(40), KEPT = { ...TWO, sha: OLD };
const LINES = [['conveyor/s.py:12', `https://github.com/example/plugin/blob/${OLD}/conveyor/s.py#L12`],
  ['conveyor/lib/lock.sh:40', `https://github.com/example/plugin/blob/${OLD}/conveyor/lib/lock.sh#L40`]];
// Bug this guards: the Diff Scan drew each warning's file:line as a code span with no link (its text was filled with
// no repository), though the project is on GitHub and the mockup links each to its line; and a link to the line on
// blob/HEAD, where a scan kept from an older commit names a line that has moved since (the link must be at the scan's
// commit). A scan with no full commit id gives no link rather than one at a guessed commit.
test('v2 Diff Scan view: each file:line links to that line at the scanned commit on GitHub', async () => {
  const w = testsPage();
  deliver(w, scanned(KEPT));
  await settle();
  assert.deepEqual(links(view(w)), LINES);
  for (const sha of [undefined, null, '', OLD.slice(0, 12), `${OLD}x`, 'HEAD']) {
    next(w, scanned({ ...TWO, sha }));
    assert.deepEqual(links(view(w)), [], `no link for a scan whose sha is ${JSON.stringify(sha)}`);
    assert.equal(view(w).querySelectorAll('tbody code').length, 5, `its file:line still drawn as code for sha ${JSON.stringify(sha)}`);
  }
});
// Bug this guards: the Release callout drew the same warnings' file:line with no link to the line, as the Diff Scan did,
// and then linked them to blob/HEAD, not to the commit the scan read.
test('v2 Release: the callout\'s file:line links to that line at the scanned commit on GitHub', () => {
  const w = page();
  deliver(w, scanned(KEPT));
  assert.deepEqual(links(scan(w)), LINES);
});
