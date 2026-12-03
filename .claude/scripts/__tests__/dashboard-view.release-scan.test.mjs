// SPDX-License-Identifier: Apache-2.0
// The Release panel's diff scan warnings (parts/release-scan.js): the snapshot's release.patternWarnings, release-prep's
// scan from the newest tag (lib/relscan.sh), as a callout above the version and Release <version> while count is 1 or
// more. A warning stops nothing: Release stays as the suite and the notes leave it. Shared setup:
// dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, deliver, next, full, panel, act, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const page = () => boot({ list: ['release'], open: ['release'] });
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
test('warnings since the tag: a callout above Release lists each with file:line in code spans, and Release stays enabled', () => {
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
test('count 0, a failed scan or no scan: no callout, and Release stays enabled', () => {
  const w = page();
  [{ sha: HEAD, baseTag: 'v1.0.0', count: 0, items: [], error: null },
    { sha: HEAD, baseTag: 'v1.0.0', count: 0, items: [], error: 'the diff scan ran over 15 seconds' }, null, undefined].forEach((pw, i) => {
    (i ? next : deliver)(w, data(pw));
    assert.equal(scan(w), null, `no callout for ${JSON.stringify(pw)}`);
    assert.equal(release(w).disabled, false, `Release enabled for ${JSON.stringify(pw)}`);
  });
});
