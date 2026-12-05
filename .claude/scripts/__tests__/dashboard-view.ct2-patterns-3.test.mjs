// SPDX-License-Identifier: Apache-2.0
// The self-heal triage of a pattern scan (#2668) on Control Tower v2's page (index.html): the Commit patterns box's Source
// (parts/tests-patterns.js) and the four triage parts of the drawer of a scan that read the self-heals (Promote to
// harm, Drop stale / duplicate, Root-cause clusters, Escalation radar), at Tests › Commit Patterns, and the Self-heals
// destination's Audit self-heal patterns (parts/heals-audit.js). Shared setup: dashboard-view.helpers.mjs (TA.snap(),
// full()) and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, act, cases, full, panel, TA } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { snap, tp, pick, said, type } = TA;
// v2's page at Tests › Commit Patterns, the view that shows the box; and at Self-heals.
const page = () => v2({ query: '?tab=tests&view=patterns' });
const healsPage = () => v2({ query: '?tab=selfheals' });
const SCAN = 'ccccccccccc2', A = 'a'.repeat(40);
const H = (x) => `h0000000000${x}`;
const box = (w) => tp(w).querySelector('.tests-patterns');
const part = (w, k) => box(w).querySelector(`[data-item="triage:${k}"]`);
const posts = (w) => w.posts.splice(0).map((p) => [p.body.action, p.body.args]);
// A scan of both sources: its own lines name a1 (harm), b1 (drop) and two clusters; its dossier names a1 again and a2
// (harm), b1 again and b2 (drop), and two moves up to harm before. Card 1 cites c1 of the cluster test-leak.
const LATEST = {
  id: SCAN, start: '2026-11-21T00:00:00Z', end: '2026-11-21T00:10:00Z', commit: A, cli: 'claude', model: 'm', effort: 'low', mode: 'history',
  since: 'all', area: null, diffSpec: null, diffs: 'hotspots', source: 'both', skipped: [], filed: {},
  patterns: [{ id: 'temp-leak', tier: 'TEST-INVARIANT', severity: 'P2', summary: 'Tests leave temp folders', target: 'conveyor/tests/ckpt.sh', signature: null, baselinePerWeek: 1 }],
  cards: [{ n: 1, title: 'Remove temp folders', pattern: 'temp-leak', tier: 'TEST-INVARIANT', target: 'conveyor/tests/ckpt.sh', proof: [A, H('c1')], body: 'Clean up.\n\n## Done when\n- none left' }],
  promoteHarm: [{ id: H('a1'), severity: 'P1', reason: 'Lost `state.json` writes' }],
  dropStale: [{ id: H('b1'), kind: 'duplicate', reason: 'Same line as a newer entry' }],
  clusterBatches: [
    { id: 'test-leak', area: 'engine', count: 2, ids: [H('c1'), H('c2')], cause: 'Tests leave `tmp` folders' },
    { id: 'lock-wait', area: 'multi', count: 1, ids: [H('c3')], cause: 'A wait with no lock' }],
  selfHeals: {
    promoteHarm: [{ id: H('a1'), severity: 'P1', effect: 'harm', area: 'engine', file: 'conveyor/lib/a.sh', reason: 'open P1 harm' },
      { id: H('a2'), severity: 'P0', effect: 'harm', area: 'engine', file: 'conveyor/lib/b.sh', reason: 'open P0 harm' }],
    dropStale: [{ id: H('b1'), kind: 'duplicate', file: 'conveyor/lib/c.sh', line: 4, keptId: H('b9') },
      { id: H('b2'), kind: 'missing-file', file: 'conveyor/lib/gone.sh', line: 1, keptId: null }],
    escalationRadar: { count: 2, areas: [{ area: 'engine', count: 2 }], files: [{ file: 'conveyor/lib/a.sh', count: 2 }], families: [{ family: 'race', count: 1 }] },
    clusters: [{ id: 'race', count: 1, areaCount: 1, sampleIds: [H('c3')] }],
  },
};
const PS = (latest) => ({ running: null, latest, watermarkSha: A, commitsSinceWatermark: 0, lastScanId: SCAN, lastScanAt: LATEST.end,
  patterns: [{ id: 'temp-leak', status: 'proposed', baselinePerWeek: 1 }], tracked: [] });
function withScan(latest = LATEST) {
  const d = snap();
  d.panels.tests.data.tests.patternScan = PS(latest);
  return d;
}
const rows = (w, k) => Array.from(part(w, k).querySelectorAll('.tests-patterns-heal'), (li) => [li.dataset.item, li.querySelector('input').checked]);

// Bug it guards: the Source picked was not sent, so a scan of the self-heals alone read the commits too, or a scan of
// the commits alone read the self-heals the owner left out; Commits + Self-heals picked for a Diff scan was not sent,
// so the engine read the commits alone; the Source label was drawn as plain text, not through text.fill.
test('Commit patterns: Source lists its three choices and sends the one picked as --source', async () => {
  const w = page();
  deliver(w, withScan());
  assert.ok(box(w).querySelector('.tests-patterns-source > .board-label .notes-line'), 'the Source label is drawn by text.fill');
  const src = act(box(w), 'pattern-source');
  assert.deepEqual(Array.from(src.options, (o) => [o.value, o.textContent]),
    [['both', 'Commits + Self-heals'], ['commits', 'Commits only'], ['selfheals', 'Self-heals only']]);
  assert.equal(src.value, 'both', 'Commits + Self-heals is the first choice');
  for (const v of ['selfheals', 'commits']) {
    pick(act(box(w), 'pattern-source'), v);
    assert.equal(w.posts.length, 0, 'picking a source sends nothing');
    act(box(w), 'pattern-run').click();
    assert.deepEqual(posts(w), [['pattern-scan', ['--source', v]]], `the source ${v}`);
    await settle();
  }
  pick(act(box(w), 'pattern-mode'), 'diff');
  type(act(box(w), 'pattern-diff'), 'v1.0.0..main');
  pick(act(box(w), 'pattern-source'), 'both');
  act(box(w), 'pattern-run').click();
  assert.deepEqual(posts(w), [['pattern-scan', ['--diff', 'v1.0.0..main', '--source', 'both']]], 'both, picked, goes with a Diff scan');
  await settle();
});

// Bugs it guards: the drawer of a scan of the self-heals had no triage, so its findings could not be acted on; an
// entry both the scan and its dossier name was listed twice; an entry the dossier alone gives was checked at first;
// Move N up to harm sent on the first click, or sent another command than heals harm; an entry moved up could be sent
// again.
test('Self-heal triage: Promote to harm lists each entry once and sends heals harm on the second click', async () => {
  const w = page();
  deliver(w, withScan());
  const heads = Array.from(box(w).querySelectorAll('[data-item^="triage:"] > .board-label'), (x) => x.textContent);
  assert.deepEqual(heads, ['Promote to harm', 'Drop stale / duplicate', 'Root-cause clusters', 'Escalation radar']);
  assert.deepEqual(rows(w, 'harm'), [[`harm:${H('a1')}`, true], [`harm:${H('a2')}`, false]], 'a1 once, checked (the scan\'s line); a2 not checked (the dossier\'s)');
  const a1 = part(w, 'harm').querySelector(`[data-item="harm:${H('a1')}"]`);
  assert.deepEqual(Array.from(a1.querySelectorAll('code'), (c) => c.textContent), [H('a1'), 'conveyor/lib/a.sh', 'state.json'],
    'the id, the file the dossier gives and the reason\'s backticks are code spans');
  assert.ok(!a1.textContent.includes('`'), `no backtick shows: ${a1.textContent}`);
  const move = () => act(part(w, 'harm'), 'pattern-harm-move');
  assert.equal(move().textContent, 'Move 1 up to harm');
  assert.ok(move().querySelector('.notes-line'), 'its words are drawn by text.fill');
  move().click();
  assert.equal(w.posts.length, 0, 'the first click sends nothing');
  assert.equal(move().textContent, 'Click again to move 1 up to harm');
  move().click();
  assert.deepEqual(posts(w), [['heals', ['harm', H('a1')]]]);
  await settle();
  const done = part(w, 'harm').querySelector(`[data-item="harm:${H('a1')}"]`);
  assert.equal(done.querySelector('input').disabled, true, 'an entry moved up can no longer be checked');
  assert.match(done.textContent, /Moved up to harm/);
  assert.equal(move().disabled, true, 'nothing is left checked to send');
});

// Bug it guards: Move 11 up to harm sent the 11 ids in one request, which the build machine refuses (it takes at most
// HEALS_HARM_MAX, 10, a request), so no entry moved up.
test('Self-heal triage: Move N up to harm sends more entries than one request takes in parts, one after another', async () => {
  const ids = Array.from({ length: 11 }, (_, i) => `h00000000${String(i).padStart(4, '0')}`);
  const w = page();
  deliver(w, withScan({ ...LATEST, promoteHarm: ids.map((id) => ({ id, severity: 'P1', reason: 'r' })) }));
  const move = () => act(part(w, 'harm'), 'pattern-harm-move');
  assert.equal(move().textContent, 'Move 11 up to harm', 'the 11 lines are checked; the dossier\'s a1 and a2 are not');
  move().click(); move().click();
  assert.deepEqual(posts(w), [['heals', ['harm', ...ids.slice(0, 10)]]], 'the first request takes 10');
  await settle();
  assert.deepEqual(posts(w), [['heals', ['harm', ids[10]]]], 'the rest go in the next request');
  await settle();
  assert.match(said(w), /^Moved up to harm: .*; /, 'the answers of both requests are said');
  assert.equal(move().disabled, true, 'every entry sent is marked moved up');
  assert.ok(ids.every((id) => part(w, 'harm').querySelector(`[data-item="harm:${id}"] input`).disabled), 'each of the 11 is marked moved up');
});

// Bugs it guards: Drop N stale/duplicate sent on the first click, kept its armed click after the entries checked
// changed (or changed and changed back) or after the 5 s of the shared guard (so a second click dropped entries the
// owner did not confirm), or sent
// another command than heals drop; the line of a duplicate that the scan and its dossier both name lost the dossier's
// keptId, so it did not name the entry that stays; the ask, or the label put back after it, was plain text, not
// drawn by text.fill.
test('Self-heal triage: Drop stale / duplicate asks again after a change or 5 s and sends heals drop of the entries checked', async () => {
  const w = page();
  deliver(w, withScan());
  assert.deepEqual(rows(w, 'drop'), [[`drop:${H('b1')}`, true], [`drop:${H('b2')}`, false]]);
  assert.match(part(w, 'drop').querySelector(`[data-item="drop:${H('b1')}"]`).textContent, new RegExp(`Same line as a newer entry .*The newer entry ${H('b9')} stays\\.`));
  const drop = () => act(part(w, 'drop'), 'pattern-drop-now');
  drop().click();
  assert.equal(drop().textContent, 'Click again to drop 1 now');
  assert.ok(drop().querySelector('.notes-line'), 'the ask is drawn by text.fill');
  // 5 s on the fake clock: the arming's timer runs, and the next click only arms again.
  const arm = w.timeouts.filter((t) => t.ms === 5000);
  assert.equal(arm.length, 1, 'the first click set one 5 s timer');
  w.timeouts = w.timeouts.filter((t) => t.ms !== 5000);
  w.clock += 5000;
  arm[0].fn();
  assert.equal(drop().textContent, 'Drop 1 stale/duplicate', '5 s later it asks again');
  assert.ok(drop().querySelector('.notes-line'), 'the label put back is the one text.fill drew');
  drop().click();
  assert.equal(w.posts.length, 0, 'a click after the 5 s sends nothing');
  assert.equal(drop().textContent, 'Click again to drop 1 now');
  const b2 = part(w, 'drop').querySelector(`[data-item="drop:${H('b2')}"] input`);
  b2.checked = true; b2.dispatchEvent(new w.Event('change'));
  assert.equal(drop().textContent, 'Drop 2 stale/duplicate', 'a change of the entries checked ends the armed click');
  b2.checked = false; b2.dispatchEvent(new w.Event('change'));
  assert.equal(drop().textContent, 'Drop 1 stale/duplicate', 'unchecking b2 again inside the 5 s does not bring back the ended click');
  drop().click();
  assert.equal(w.posts.length, 0, 'the first click after the change sends nothing');
  const b2again = part(w, 'drop').querySelector(`[data-item="drop:${H('b2')}"] input`);
  b2again.checked = true; b2again.dispatchEvent(new w.Event('change'));
  drop().click();
  assert.equal(w.posts.length, 0, 'the first click for b1 and b2 sends nothing');
  drop().click();
  assert.deepEqual(posts(w), [['heals', ['drop', H('b1'), H('b2')]]]);
  await settle();
});

// Bug it guards: a draw while Drop N stale/duplicate was armed (an entry of Promote to harm checked) showed its label
// again, but the kept button stayed armed, so the next click dropped the entry with no ask shown.
test('Self-heal triage: a draw while Drop N stale/duplicate is armed still shows its ask, which the next click confirms', async () => {
  const w = page();
  deliver(w, withScan());
  const drop = () => act(part(w, 'drop'), 'pattern-drop-now');
  drop().click();
  const a2 = part(w, 'harm').querySelector(`[data-item="harm:${H('a2')}"] input`);
  a2.checked = true; a2.dispatchEvent(new w.Event('change'));
  assert.equal(act(part(w, 'harm'), 'pattern-harm-move').textContent, 'Move 2 up to harm', 'the change drew the page again');
  assert.equal(drop().textContent, 'Click again to drop 1 now', 'the ask still shows after the draw');
  assert.equal(drop().getAttribute('aria-pressed'), 'true');
  assert.ok(drop().querySelector('.notes-line'), 'the ask is drawn by text.fill');
  drop().click();
  assert.deepEqual(posts(w), [['heals', ['drop', H('b1')]]], 'the click after the ask shown drops the entry');
  await settle();
});

// Bugs it guards: a cluster whose cause a card of the scan prevents offered no way to file that card; a cluster with
// none had no Batch-fix, filed its batch cards on the first click, or sent multi as an area label (heals batch takes -
// for entries of no one area); the cause showed its backticks; the escalation radar was not shown.
test('Self-heal triage: clusters file their prevention card or a batch card, and the radar shows the moves up to harm by place', async () => {
  const w = page();
  deliver(w, withScan());
  const leak = part(w, 'clusters').querySelector('[data-item="cluster:test-leak"]');
  assert.equal(act(leak, 'pattern-cluster-batch'), null, 'a cluster with a prevention card offers that card');
  assert.equal(leak.querySelector('.tests-patterns-summary code:last-child').textContent, 'tmp', 'the cause draws its code span');
  act(leak, 'pattern-cluster-file').click();
  assert.deepEqual(posts(w), [['pattern-scan-file', [SCAN, '--cards', '1']]]);
  await settle();
  const batch = () => act(part(w, 'clusters').querySelector('[data-item="cluster:lock-wait"]'), 'pattern-cluster-batch');
  batch().click();
  assert.equal(w.posts.length, 0, 'the first click of Batch-fix cluster sends nothing');
  assert.equal(batch().textContent, 'Click again to file batch cards of 1 entry');
  batch().click();
  assert.deepEqual(posts(w), [['heals', ['batch', '-', H('c3')]]], 'multi is sent as -');
  await settle();
  assert.match(said(w), /^Batch cards filed: /);
  const radar = part(w, 'radar');
  assert.match(radar.textContent, /2 self-heals were moved up to harm before\./);
  assert.deepEqual(Array.from(radar.querySelectorAll('.tests-patterns-radar-hit'), (x) => x.textContent), ['engine: 2', 'conveyor/lib/a.sh: 2', 'race: 1']);
});

// Bug it guards: a scan of the commits alone (no selfHeals, no triage line) showed four empty triage parts.
test('Self-heal triage: a scan of the commits alone shows no triage part', () => {
  const w = page();
  deliver(w, withScan({ ...LATEST, source: 'commits', selfHeals: null, promoteHarm: [], dropStale: [], clusterBatches: [] }));
  assert.ok(box(w).querySelector('.tests-patterns-drawer'), 'the drawer shows');
  assert.equal(box(w).querySelectorAll('[data-item^="triage:"]').length, 0);
});

const REPO = 'https://github.com/example/sample-project';
const heals = (repo) => ({ repo, repoUrl: REPO, sorted: null, days: 30, areas: [], dropped: [], entries: [{ repo, repoUrl: REPO, id: H('e1'), card: 'c1', issue: 63,
  from: 'review', seen: null, sightings: null, area: 'area:board', time: '2026-11-01T00:00:00Z', why: 'w', finding: '[P2] a.js:1 a finding', effect: 'self-heals', heal: 'wait' }] });
const audit = (w) => act(panel(w, 'selfheals'), 'heals-audit');

// Bugs it guards: the Self-heals tab had no way to start a scan of its list; the button started one on the first
// click, of the commits too, or of no project; it left the owner on the Self-heals tab, where the scan does not show;
// its label was drawn as plain text, not through text.fill.
test('Self-heals: Audit self-heal patterns starts a selfheals scan of the project shown on the second click, then opens the Tests tab', async () => {
  const w = healsPage(), d = full();
  d.panels.declined.data.heals = [heals('sample')];
  deliver(w, d);
  assert.equal(audit(w).textContent, 'Audit self-heal patterns');
  assert.ok(audit(w).querySelector('.notes-line'), 'its label is drawn by text.fill');
  assert.equal(audit(w).disabled, false);
  audit(w).click();
  assert.equal(w.posts.length, 0, 'the first click sends nothing');
  assert.equal(audit(w).textContent, 'Click again to start a scan of the self-heals');
  assert.ok(audit(w).querySelector('.notes-line'), 'its ask is drawn by text.fill');
  audit(w).click();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'pattern-scan', args: ['--source', 'selfheals'], repo: 'sample' }]);
  await settle(); await settle();
  const u = new URL(w.location.href);
  assert.deepEqual([u.searchParams.get('tab'), u.searchParams.get('repo')], ['tests', 'sample'], 'the Tests tab of that project opens');
});

// Bugs it guards: with two projects shown, the button scanned one of them the owner did not pick; a refusal of the
// build machine (no Tests model) was not said.
test('Self-heals: Audit self-heal patterns is disabled with two projects shown, and a refusal shows in the note', async () => {
  const w = healsPage(), d = full();
  d.panels.declined.data.heals = [heals('sample'), heals('other')];
  deliver(w, d);
  assert.equal(audit(w).disabled, true);
  assert.equal(audit(w).title, 'Show one project (Show, above the tabs) to audit its self-heals.');
  const one = full();
  one.panels.declined.data.heals = [heals('sample')];
  next(w, one);
  w.reply = { ok: false, status: 400, text: () => Promise.resolve('conveyor: set the Tests model first') };
  audit(w).click(); audit(w).click();
  await settle(); await settle();
  assert.match(panel(w, 'selfheals').querySelector('.sh-note').textContent, /^Not started: /);
  assert.equal(new URL(w.location.href).searchParams.get('tab'), 'selfheals', 'a refused scan stays on the Self-heals tab');
});
