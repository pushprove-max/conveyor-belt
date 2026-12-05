// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests views Commit Patterns and Diff Scan (index.html): Commit Patterns shows the Tests panel's
// Commit patterns box alone (parts/tests-patterns.js, window.CT_SHELL.testsParts) and the other Tests views leave it
// out; Diff Scan shows the release-diffscan panel (parts/release-scan.js), a row for each project that releases with
// Conveyor. The box's controls are dashboard-view.ct2-patterns-2.test.mjs's and its self-heal triage
// dashboard-view.ct2-patterns-3.test.mjs's; the Diff Scan's states are dashboard-view.ct2-release-scan.test.mjs's. Shared
// setup: dashboard-view.helpers.mjs (TA.snap()) and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, settle, act, cases, panel, TA } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { snap, tp } = TA;
const SCAN = 'ccccccccccc3', A = 'a'.repeat(40), HEAD = 'b'.repeat(40);
const H = (x) => `h0000000000${x}`;
const TIERS = ['LINT', 'TEST-INVARIANT', 'AREA-RULE', 'BRIEF-HINT', 'REFACTOR', 'RULE-AUDIT'];
const pat = (tier, i) => ({ id: `p${i}`, tier, severity: 'P2', summary: `Pattern ${i}`, target: 'conveyor/lib/a.sh', signature: null, baselinePerWeek: 1 });
// A scan of both sources with a pattern in each of the 6 tiers, a card, and an entry in each of the 4 triage parts;
// the store has a landed pattern with its rate before and after.
const LATEST = {
  id: SCAN, start: '2026-11-21T00:00:00Z', end: '2026-11-21T00:10:00Z', commit: A, cli: 'claude', model: 'm', effort: 'low', mode: 'history',
  since: 'all', area: null, diffSpec: null, diffs: 'hotspots', source: 'both', skipped: [], filed: {},
  patterns: TIERS.map(pat),
  cards: [{ n: 1, title: 'Lint the pattern', pattern: 'p0', tier: 'LINT', target: 'conveyor/lib/a.sh', proof: [A], body: 'Add a lint.\n\n## Done when\n- it fails' }],
  promoteHarm: [{ id: H('a1'), severity: 'P1', reason: 'Lost writes' }],
  dropStale: [{ id: H('b1'), kind: 'duplicate', reason: 'Same line as a newer entry' }],
  clusterBatches: [{ id: 'test-leak', area: 'engine', count: 1, ids: [H('c1')], cause: 'Tests leave folders' }],
  selfHeals: { promoteHarm: [], dropStale: [], clusters: [],
    escalationRadar: { count: 1, areas: [{ area: 'engine', count: 1 }], files: [], families: [] } },
};
function data() {
  const d = snap();
  d.panels.tests.data.tests.patternScan = { running: null, latest: LATEST, watermarkSha: A, commitsSinceWatermark: 3, lastScanId: SCAN, lastScanAt: LATEST.end,
    patterns: [...TIERS.map((t, i) => ({ id: `p${i}`, status: 'proposed', baselinePerWeek: 1 })),
      { id: 'landed-one', status: 'landed', summary: 'A landed pattern', signature: 'sig-1', baselinePerWeek: 2 }],
    tracked: [{ id: 'landed-one', baselinePerWeek: 2, afterPerWeek: 0.5 }] };
  return d;
}
function show(query) { const w = v2({ query }); deliver(w, data()); return w; }
const box = (w) => tp(w).querySelector('.tests-patterns');
const off = (w, id) => panel(w, id).closest('.panel').hasAttribute('data-ct-off');

// Bugs it catches: the Commit Patterns view showed the whole Tests panel (the File Explorer's table, the Test map and
// Suite speed) with the box at its foot, not the box alone; a tier, a triage part, the launcher or Landed patterns
// left out of the view; a triage button (Promote to harm, Drop stale / duplicate or Batch-fix cluster) that sent on its
// first click there; Landed patterns drawn as a list, not the table of Pattern, Summary, Recurrence and Outcome.
test('v2 Commit Patterns: the box alone, with its 6 tiers, 4 triage parts, scan launcher and landed rates', async () => {
  const w = show('?tab=tests&view=patterns');
  assert.equal($(w, '#sub-patterns').getAttribute('aria-selected'), 'true', 'Commit Patterns is the view shown');
  assert.deepEqual(Array.from(tp(w).querySelector('.panel-body > .tests').children, (c) => c.className), ['tests-patterns'], 'the panel draws the box and nothing else');
  // The File Explorer's section (.tests-files): Landed patterns' table has the shared .tests-table style too.
  assert.equal(tp(w).querySelector('.tests-files, .tests-row'), null, 'no File Explorer row');
  const d = box(w).querySelector('details.tests-patterns-drawer');
  assert.ok(d && d.open, 'the latest scan is an inline section, open');
  assert.deepEqual(Array.from(d.querySelectorAll('.tests-patterns-tier > .board-label'), (x) => x.textContent),
    ['Lint checks', 'Test invariants', 'Area rules', 'Brief hints', 'Refactors', 'Ignored rules']);
  assert.deepEqual(Array.from(d.querySelectorAll('[data-item^="triage:"]'), (x) => x.dataset.item),
    ['triage:harm', 'triage:drop', 'triage:clusters', 'triage:radar']);
  assert.ok(act(box(w), 'pattern-run') && act(box(w), 'pattern-source'), 'the launcher: Source and Run scan');
  const landed = box(w).querySelector('[data-item="landed"] table');
  assert.deepEqual(Array.from(landed.querySelectorAll('th'), (x) => x.textContent), ['Pattern', 'Summary', 'Recurrence', 'Outcome']);
  assert.deepEqual(Array.from(landed.querySelector('tr[data-item="landed:landed-one"]').cells, (c) => c.textContent),
    ['landed-one', 'A landed pattern', 'Before → After: 2 → 0.5 a week', 'Helped'], 'a row of the landed pattern');
  const sends = () => w.posts.splice(0).map((p) => p.body.args);
  const twice = async (part, name, args) => {
    const b = () => act(box(w).querySelector(`[data-item="triage:${part}"]`), name);
    b().click();
    assert.deepEqual(sends(), [], `the first click of ${name} sends nothing`);
    b().click();
    assert.deepEqual(sends(), [args], `the second click of ${name} sends it`);
    await settle();
  };
  await twice('harm', 'pattern-harm-move', ['harm', H('a1')]);
  await twice('drop', 'pattern-drop-now', ['drop', H('b1')]);
  await twice('clusters', 'pattern-cluster-batch', ['batch', 'engine', H('c1')]);
});

// Bugs it catches: a tier with no pattern left out of the scan (a scan of one LINT pattern showed Lint checks alone), and
// Landed patterns left off the page while no pattern has landed, in place of the table that says so.
test('v2 Commit Patterns: a scan of one LINT pattern shows all 6 tiers, and no landed pattern shows the empty table', () => {
  const d = data(), ps = d.panels.tests.data.tests.patternScan;
  Object.assign(ps, { latest: { ...LATEST, patterns: [pat('LINT', 0)], promoteHarm: [], dropStale: [], clusterBatches: [], selfHeals: null },
    patterns: [{ id: 'p0', status: 'proposed', baselinePerWeek: 1 }], tracked: [] });
  const w = v2({ query: '?tab=tests&view=patterns' }); deliver(w, d);
  const tiers = Array.from(box(w).querySelectorAll('.tests-patterns-tier'), (t) => [t.querySelector('.board-label').textContent,
    t.querySelectorAll('.tests-patterns-pattern').length, (t.querySelector('.tests-patterns-none') || {}).textContent || '']);
  const none = 'No patterns in this tier.';
  assert.deepEqual(tiers, [['Lint checks', 1, ''], ['Test invariants', 0, none], ['Area rules', 0, none], ['Brief hints', 0, none],
    ['Refactors', 0, none], ['Ignored rules', 0, none]], 'each tier, the empty ones with a line that says so');
  const landed = box(w).querySelector('[data-item="landed"]');
  assert.ok(landed, 'Landed patterns shows with no landed pattern');
  assert.deepEqual(Array.from(landed.querySelectorAll('tbody td'), (c) => [c.textContent, c.colSpan]), [['No landed patterns measured yet.', 4]]);
});

// Bugs it catches: the File Explorer view also showed the Commit patterns box; a move to Commit Patterns on the view
// ribbon kept the panel drawn for the last view until the next snapshot (no redraw at the view's change).
test('v2 Tests: File Explorer leaves the box out, and a move to Commit Patterns and back draws each view at once', async () => {
  const w = show('?tab=tests&view=explorer');
  assert.equal(box(w), null, 'File Explorer shows no Commit patterns box');
  assert.ok(tp(w).querySelector('.tests-row'), 'File Explorer shows the files');
  $(w, '#sub-patterns').click();
  await settle();
  assert.ok(box(w), 'Commit Patterns shows the box with no new snapshot');
  assert.equal(tp(w).querySelector('.tests-row'), null, 'and no row of the files');
  $(w, '#sub-explorer').click();
  await settle();
  assert.deepEqual([box(w), Boolean(tp(w).querySelector('.tests-row'))], [null, true], 'File Explorer again: the files, no box');
});

// Bugs it catches: the Diff Scan view of v2 drew the Tests panel, or a row of the first project that releases only;
// its heading gave no total of the warnings over the projects (two projects of one warning each showed no "2 warnings").
test('v2 Diff Scan: the scan table of each project that releases, with the Tests panel off the page', () => {
  const d = data(), rec = (repo, file) => ({ repo, url: `https://github.com/example/${repo}`, suites: [],
    release: { tag: 'v1.0.0', next: '1.1.0', head: HEAD, releases: true, commits: [], drafts: [], written: [],
      patternWarnings: { sha: HEAD, baseTag: 'v1.0.0', count: 1, error: null, items: [{ kind: 'trap', id: 'raw-fsync', severity: 'P2', file, line: 3, summary: 'A raw call' }] } } });
  d.panels.release.data.records = [rec('plugin', 'a.py'), rec('shop', 'b.py'), { repo: 'quiet', suites: [], release: { releases: false } }];
  const w = v2({ query: '?tab=tests&view=diffscan' }); deliver(w, d);
  assert.deepEqual([off(w, 'tests'), off(w, 'release-diffscan')], [true, false], 'Diff Scan shows its panel alone');
  const rows = Array.from(panel(w, 'release-diffscan').querySelectorAll('.release-scan-view'), (r) => r.dataset.project);
  assert.deepEqual(rows, ['plugin', 'shop'], 'a row for each project that releases');
  const total = panel(w, 'release-diffscan').querySelector('.panel-head .panel-count');
  assert.deepEqual([total.textContent, total.hidden], ['2 warnings', false], 'the total in the heading');
  const t = panel(w, 'release-diffscan').querySelector('[data-project="shop"] table');
  assert.deepEqual(Array.from(t.querySelectorAll('th'), (x) => x.textContent), ['Kind', 'Id', 'Severity', 'File:line', 'Summary']);
  assert.equal(t.querySelector('tbody tr td:nth-child(4)').textContent, 'b.py:3');
});
