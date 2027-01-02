// SPDX-License-Identifier: Apache-2.0
// Commit Patterns relocated into Self-heals › Code Audits hub (parts/heals-patterns.js, parts/heals-audits-hub.js,
// parts/ct-shell-heals.js, parts/ct-shell-rules.js, parts/ct-shell-heals-keys.js, parts/heals-audit.js; issue 4683):
// verifies Commit Patterns renders as the last pill with open proposal count and live dot/LIVE state included in
// the Code Audits badge, all Range/Source/Models/Proposals/History/Landed Impact/Self-Heal Triage controls work from
// the Self-heals snapshot alone, switching pills preserves unsaved form/edit/triage state, Tests renders 6 subtabs
// without Commit Patterns, legacy ?tab=tests&view=patterns redirects cleanly, and '/' focuses the filter input.
import assert from 'node:assert/strict';
import { T0, advance, cases, full, settle, tick } from './dashboard-view.helpers.mjs';
import { $, live, key, snap, resizeTo } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const RUN = 'abcdef012345';
const SHA = '1234567890abcdef1234567890abcdef12345678';
const AT = new Date(T0 - 60000).toISOString();

const makePatternScan = (overrides = {}) => ({
  watermarkSha: SHA,
  commitsSinceWatermark: 4,
  lastScanId: RUN,
  lastScanAt: AT,
  running: null,
  patterns: [
    { id: 'p-open', status: 'proposed', severity: 'P1', tier: 'LINT', summary: 'Open lint pattern' },
    { id: 'p-landed', status: 'landed', severity: 'P2', tier: 'AREA-RULE', summary: 'Landed pattern', signature: 'sig-a', signatureKnown: true },
    { id: 'p-closed', status: 'closed', severity: 'P3', tier: 'BRIEF-HINT', summary: 'Closed pattern', closedAt: AT, closedReason: 'Obsolete' },
  ],
  tracked: [
    { id: 'p-landed', landedSha: SHA, before: { hits: 4, exposed: 40 }, after: { hits: 1, exposed: 40 }, outcome: 'Lower after', estimate: null },
  ],
  latest: {
    id: RUN,
    start: AT,
    end: AT,
    patterns: [
      { id: 'p-open', severity: 'P1', tier: 'LINT', target: 'src/a.js', summary: 'Open lint pattern', baselinePerWeek: 2 },
      { id: 'p-landed', severity: 'P2', tier: 'AREA-RULE', target: 'src/b.js', summary: 'Landed pattern', baselinePerWeek: 1 },
      { id: 'p-closed', severity: 'P3', tier: 'BRIEF-HINT', target: 'src/c.js', summary: 'Closed pattern', baselinePerWeek: 1 },
    ],
    cards: [
      { n: 1, pattern: 'p-open', wave: 1, title: 'Guard helper input', body: 'Check input before parsing.', proof: [SHA] },
    ],
    filed: {},
    promoteHarm: [{ id: 'h1', severity: 'P1', reason: 'Real defect' }],
    dropStale: [{ id: 'h2', kind: 'stale', reason: 'File deleted' }],
    clusterBatches: [],
    selfHeals: { promoteHarm: [], dropStale: [], clusters: [], escalationRadar: { count: 0, areas: [], files: [], families: [] } },
  },
  ...overrides,
});

function makeSnap(overrides = {}) {
  const d = full();
  // Ensure Tests panel has NO patternScan so we prove Commit Patterns renders from Self-heals alone.
  d.panels.tests = { error: null, data: { repo: 'sample', tests: { files: [] }, testActions: { actions: [] } } };
  d.panels.declined.data.heals = [{
    repo: 'sample',
    repoUrl: 'https://github.com/example/sample',
    days: 30,
    areas: [],
    docs: { areas: [], entries: [] },
    dropped: [],
    entries: [
      { repo: 'sample', id: 'h1', area: 'area:core', effect: 'self-heals', heal: 'wait', time: AT, finding: '[P1] src/a.js:1 wait' },
      { repo: 'sample', id: 'h2', area: 'area:core', effect: 'self-heals', heal: 'again', time: AT, finding: '[P2] src/b.js:2 retry' },
    ],
    batched: {},
    clis: { claude: { models: ['claude-sonnet-5-5', 'claude-opus-5-6'], efforts: ['low', 'medium', 'high'] } },
    models: { claude: ['claude-sonnet-5-5', 'claude-opus-5-6'] },
    testsSeat: { cli: 'claude', model: 'claude-sonnet-5-5', effort: 'medium' },
    audits: {},
    ssot: { run: { id: RUN, state: 'done' }, open: [{ pairId: 'diverged-contract:1111111111111111', condition: 'Diverged', cardN: 1, scanId: RUN, kind: 'Helper', summary: 'SSOT drift', canonical: { path: 'a.js', startLine: 1, endLine: 1, quote: 'a' }, copy: { path: 'b.js', startLine: 1, endLine: 1, quote: 'b' }, card: { title: 'Fix SSOT', body: 'Use a.' } }], dismissed: [], filed: [] },
    patternScan: makePatternScan(),
    ...overrides,
  }];
  return d;
}

test('Commit Patterns keeps one paid start through 45 seconds and ignores a different running scan', async () => {
  const w = live({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' }, makeSnap());
  w.DASH_APP.update.setMe({ role: 'admin' });
  const pane = $(w, '.sh-pane-patterns');
  const run = () => pane.querySelector('[data-act="pattern-run"]');
  let answer;
  w.replies = { control: new Promise(resolve => { answer = resolve; }) };
  run().click();
  const model = pane.querySelector('[data-act="pattern-model"]');
  model.value = 'claude-opus-5-6';
  model.dispatchEvent(new w.Event('change', { bubbles: true }));
  run().click();
  await settle();
  assert.match(pane.querySelector('.sh-audit-confirm').textContent, /Incremental.*claude-opus-5-6/);
  assert.equal(w.posts.length, 0);
  run().click();
  assert.match(pane.textContent, /Starting/);
  advance(w, 2804);
  const id = 'aaaaaaaaaaaa';
  answer({ ok: true, status: 200, text: async () => id });
  await settle();
  await settle();
  const scan = makePatternScan();
  for (const ms of [2528, 39668]) {
    advance(w, ms);
    snap(w, makeSnap({ patternScan: scan }));
    assert.equal(run(), null);
    assert.match(pane.textContent, /Started/);
    assert.match(pane.textContent, /Previous scan results/);
  }
  snap(w, makeSnap({ patternScan: { ...scan, running: { id: 'bbbbbbbbbbbb', state: 'running' } } }));
  assert.ok(pane.querySelector('.sh-audit-wait'));
  assert.deepEqual(w.posts.map(p => p.body.action), ['pattern-scan']);
  const fetch = w.fetch;
  let reads = 0;
  let stopMode = false;
  let holdRead = null;
  w.fetch = async (url, opts) => {
    if (url !== 'api/audit-findings?repo=sample&audit=patterns&status=progress&id=' + id) return fetch(url, opts);
    reads++;
    if (holdRead) return holdRead();
    return { ok: true, json: async () => ({ run: { id, state: typeof stopMode === 'string' ? stopMode : stopMode ? 'stopped' : 'running', action: 'pattern-scan',
      start: new Date(w.clock - 5000).toISOString(),
      total: 3, reviewed: 1, remaining: 2, activeWindow: 2 } }) };
  };
  $(w, '.sh-audits-hub [data-audit="ssot"]').click();
  tick(w, 1000);
  assert.equal(reads, 0, 'an inactive scan must not poll');
  $(w, '.sh-audits-hub [data-audit="patterns"]').click();
  tick(w, 1000);
  await settle();
  assert.match(pane.textContent, /Reviewing window 2.*Reviewed 1 of 3/);
  assert.equal(pane.querySelector('.audit-duration').textContent, '5 s', 'redraw must use the tick clock format');
  assert.equal(pane.querySelector('.sh-audit-wait'), null);

  // Bug it catches (#4962 E6): non-admin members must not have Stop scan enabled.
  w.DASH_APP.update.setMe({ role: 'member' });
  assert.equal(pane.querySelector('[data-act="pattern-stop"]').disabled, true, 'member cannot confirm Stop scan');
  w.DASH_APP.update.setMe({ role: 'admin' });

  // Bug it catches (#4962 E3): switching Commit Patterns to All projects must detach the watcher and stop polling.
  const makeTwo = (ps) => {
    const t = makeSnap({ patternScan: ps });
    t.panels.machine.data.repos = ['sample', 'other'];
    t.panels.declined.data.heals.push({ ...t.panels.declined.data.heals[0], repo: 'other', patternScan: makePatternScan() });
    return t;
  };
  const activeScan = { ...scan, running: { id, state: 'running', start: new Date(w.clock - 5000).toISOString(), total: 3, reviewed: 1, remaining: 2, activeWindow: 2 } };
  snap(w, makeTwo(activeScan));
  w.CT_OVERLAYS.setProject('');
  await settle();
  const readsAtAll = reads;
  tick(w, 5000);
  assert.equal(reads, readsAtAll, 'All projects must not poll Commit Patterns');
  // Bug it catches (F8): All projects with 1 loaded row and 1 healsMissing row must also stop polling.
  const missingTwo = makeTwo(activeScan);
  missingTwo.panels.declined.data.heals = [missingTwo.panels.declined.data.heals[0]];
  missingTwo.panels.declined.data.healsMissing = [{ repo: 'other', error: 'other offline' }];
  w.sources.at(-1).readyState = 1;
  w.sources.at(-1).emit('open');
  w.sources.at(-1).emit('snapshot', missingTwo);
  tick(w, 5000);
  assert.equal(reads, readsAtAll, 'All projects with healsMissing must not poll Commit Patterns');
  assert.match(pane.textContent, /Show one project to scan commit patterns/);
  // Bug it catches (#4962 E2): All projects when a second project has no Self-heals snapshot yet (no healsMissing row) must also stop polling.
  const unseededTwo = makeTwo(activeScan);
  unseededTwo.panels.declined.data.heals = [unseededTwo.panels.declined.data.heals[0]];
  delete unseededTwo.panels.declined.data.healsMissing;
  w.sources.at(-1).emit('snapshot', unseededTwo);
  tick(w, 5000);
  assert.equal(reads, readsAtAll, 'All projects with unseeded second repo must not poll Commit Patterns');
  assert.match(pane.textContent, /Show one project to scan commit patterns/);
  w.CT_OVERLAYS.setProject('sample');
  await settle();
  // Bug it catches (#4962 E9): a cached snapshot between windows (same reviewed count, activeWindow null)
  // must not overwrite fresh direct progress showing Reviewing window 2 on redraw.
  const betweenWindows = { ...scan, running: { id, state: 'running', start: new Date(w.clock - 5000).toISOString(), total: 3, reviewed: 1, remaining: 2, activeWindow: null } };
  w.sources.at(-1).readyState = 1;
  w.sources.at(-1).emit('open');
  w.sources.at(-1).emit('snapshot', makeTwo(betweenWindows));
  tick(w, 5000);
  await settle();
  assert.match(pane.textContent, /Reviewing window 2.*Reviewed 1 of 3/);

  // Bug it catches (F3): temporary read failure must show Status unavailable in coverage heading too.
  holdRead = () => Promise.resolve({ ok: false, status: 502, text: async () => 'Host offline' });
  tick(w, 5000);
  await settle();
  assert.equal(pane.querySelector('.audit-coverage-title').textContent, 'Status unavailable');
  holdRead = null;
  tick(w, 1000);
  await settle();
  assert.equal(pane.querySelector('.audit-coverage-title').textContent, 'Scan running');

  // Bug it catches (#4962 E4, E10, E11): a lost or HTTP 502 Stop reply must not report Not stopped, must keep
  // Stopping disabled, and must not re-enable Stop on a running read because TERM may still be taking effect.
  let resolveLost;
  const readsBeforeLost = reads;
  holdRead = () => new Promise(resolve => { resolveLost = resolve; });
  const stop = pane.querySelector('[data-act="pattern-stop"]');
  stop.click();
  assert.equal(w.posts.length, 1, 'Stop scan requires a second action');
  w.replies = { control: Promise.resolve({ ok: false, status: 502, text: async () => 'devbox did not answer' }) };
  stop.click();
  await settle();
  await settle();
  assert.equal(reads, readsBeforeLost + 1, 'HTTP 502 Stop reply forces a status read');
  assert.equal(pane.querySelector('[data-act="pattern-stop"]').disabled, true, 'Stop stays disabled while checking');
  assert.match(pane.querySelector('[data-act="pattern-stop"]').textContent, /Stopping/);
  assert.doesNotMatch(pane.textContent, /Not stopped/);
  assert.match(pane.querySelector('.tests-note').textContent, /devbox did not answer/);

  holdRead = null;
  resolveLost({ ok: true, json: async () => ({ run: { id, state: 'running', action: 'pattern-scan',
    start: new Date(w.clock - 5000).toISOString(), total: 3, reviewed: 1, remaining: 2, activeWindow: 2 } }) });
  await settle();
  const stopStill = pane.querySelector('[data-act="pattern-stop"]');
  assert.equal(stopStill.disabled, true, 'running read after lost Stop must not re-enable Stop scan');
  assert.match(stopStill.textContent, /Stopping/);
  assert.match(pane.querySelector('.audit-age').textContent, /devbox did not answer/);
  stopMode = true;
  tick(w, 1000);
  await settle();
  assert.equal(reads, readsBeforeLost + 2, 'keeps polling after running read following lost Stop');
  assert.equal(pane.querySelector('[data-act="pattern-stop"]'), null, 'confirmed stopped clears Stop scan');
  w.sources.at(-1).emit('snapshot', makeTwo({ ...scan, latest: { ...scan.latest, id } }));
  delete w.replies;

  // Bug it catches (#4962): a Stop reply arriving after switching away to another audit pane must not poll
  // while hidden, and a done progress read must title Stop feedback Scan finished instead of Scan stopped.
  const id2 = 'cccccccccccc';
  stopMode = false;
  w.sources.at(-1).emit('snapshot', makeTwo({ ...scan, running: { id: id2, state: 'running',
    start: new Date(w.clock - 2000).toISOString(), total: 3, reviewed: 0, remaining: 3, activeWindow: 1 } }));
  let resolveHiddenStop;
  const readsBeforeHiddenStop = reads;
  w.replies = { control: new Promise(resolve => { resolveHiddenStop = resolve; }) };
  const stop2 = pane.querySelector('[data-act="pattern-stop"]');
  stop2.click();
  stop2.click();
  $(w, '.sh-audits-hub [data-audit="ssot"]').click();
  await settle();
  resolveHiddenStop({ ok: true, status: 200, text: async () => id2 });
  await settle();
  await settle();
  assert.equal(reads, readsBeforeHiddenStop, 'hidden Commit Patterns Stop reply must not poll');
  delete w.replies;
  stopMode = 'done';
  w.fetch = async (url, opts) => {
    if (url !== 'api/audit-findings?repo=sample&audit=patterns&status=progress&id=' + id2) return fetch(url, opts);
    reads++;
    return { ok: true, json: async () => ({ run: { id: id2, state: 'done', action: 'pattern-scan',
      start: new Date(w.clock - 5000).toISOString(), total: 3, reviewed: 3, remaining: 0 } }) };
  };
  $(w, '.sh-audits-hub [data-audit="patterns"]').click();
  tick(w, 1000);
  await settle();
  assert.equal(reads, readsBeforeHiddenStop + 1);
  const patFb = w.ACT_FEEDBACK.stateOf(`tests:sample:pattern-stop:sample:${id2}`);
  assert.equal(patFb.doneText, 'Scan finished');
  assert.match(patFb.okMsg, /Scan ended: done\./);
  assert.equal(run().disabled, true, 'a finished scan must wait for checkpoint compatibility');
  assert.doesNotMatch(run().textContent, /Run scan/);
  w.sources.at(-1).emit('snapshot', makeTwo({ ...scan, latest: { ...scan.latest, id: id2 } }));
  assert.equal(run().disabled, false);
  const readsAfterDone = reads;
  tick(w, 5000);
  assert.equal(reads, readsAfterDone, 'the terminal scan must stop action reads');
  assert.deepEqual(w.posts[2].body.args, ['stop', id2]);
});

test('Commit Patterns reports a failed action when the last successful result has not changed', async () => {
  const w = live({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' }, makeSnap());
  w.DASH_APP.update.setMe({ role: 'admin' });
  const id = 'bbbbbbbbbbbb';
  w.reply = { ok: true, status: 200, text: async () => id };
  const run = () => $(w, '.sh-pane-patterns [data-act="pattern-run"]');
  run().click();
  await settle();
  run().click();
  await settle();
  await settle();
  const checks = [], refresh = w.CT_OVERLAYS.refreshTests;
  w.CT_OVERLAYS.refreshTests = repo => checks.push(repo);
  try {
    $(w, '.sh-pane-patterns .sh-audit-wait button').click();
    assert.deepEqual(checks, ['sample']);
  } finally {
    w.CT_OVERLAYS.refreshTests = refresh;
  }
  const d = makeSnap();
  d.panels.tests.data.testActions.actions = [{ action: 'pattern-scan', id, state: 'failed', reason: 'Model refused' }];
  snap(w, d);
  tick(w, 1000);
  assert.match($(w, '.sh-pane-patterns .tests-refused').textContent, /Failed.*Model refused/);
  assert.equal(run().disabled, false);

  // Bug it catches (#4962 E12): a refused start leaves a refused entry in psSent; the watcher must ignore it
  // and poll the next live scan published for the same project.
  const mode = $(w, '.sh-pane-patterns [data-act="pattern-mode"]');
  mode.value = 'area';
  mode.dispatchEvent(new w.Event('change', { bubbles: true }));
  const area = $(w, '.sh-pane-patterns [data-act="pattern-area"]');
  area.value = 'missing/area';
  area.dispatchEvent(new w.Event('input', { bubbles: true }));
  w.reply = { ok: false, status: 400, text: async () => 'area does not exist' };
  run().click();
  await settle();
  run().click();
  await settle();
  await settle();
  assert.match($(w, '.sh-pane-patterns .tests-refused').textContent, /Not started: area does not exist/);
  const liveId = 'cccccccccccc';
  const origFetch = w.fetch;
  let liveReads = 0;
  w.fetch = async (url, opts) => {
    if (url !== `api/audit-findings?repo=sample&audit=patterns&status=progress&id=${liveId}`) return origFetch(url, opts);
    liveReads++;
    return { ok: true, json: async () => ({ run: { id: liveId, state: 'running', action: 'pattern-scan',
      start: new Date(w.clock - 3000).toISOString(), total: 4, reviewed: 2, remaining: 2, activeWindow: 3 } }) };
  };
  snap(w, makeSnap({ patternScan: { ...makePatternScan(), running: { id: liveId, state: 'running',
    start: new Date(w.clock - 3000).toISOString(), total: 4, reviewed: 0, remaining: 4, activeWindow: 1 } } }));
  tick(w, 1000);
  await settle();
  assert.equal(liveReads, 1, 'refused start must not block watching the next live scan');
  assert.match($(w, '.sh-pane-patterns').textContent, /Reviewing window 3.*Reviewed 2 of 4/);
});

test('Coverage never credits excluded groups or starts an unconfirmed or stale checkpoint', async () => {
  const run = { id: RUN, commit: SHA, start: AT, state: 'done', model: 'm', findingCount: 30 };
  const legacy = { scannedFiles: 1191, candidateGroupsTotal: 145, includedGroups: 57, handledGroups: 0, truncated: true, truncationReason: 'quota' };
  const audit = (r, coverage) => makeSnap({ ssot: { run: { ...r, coverage }, open: [], dismissed: [], filed: [] } });
  const w = live({ query: '?tab=selfheals&view=audits&audit=ssot&project=sample' }, audit(run, legacy));
  w.DASH_APP.update.setMe({ role: 'admin' });
  const status = () => $(w, '.audit-coverage').textContent;
  const visible = () => Array.from($(w, '.audit-coverage').children).filter(el => el.tagName !== 'DETAILS').map(el => el.textContent).join(' ');
  const more = () => $(w, '[data-act="audit-continue"]');
  assert.match($(w, '.sh-ssot-trunc-text').textContent, /scanner selection limit.*88 excluded/);
  assert.match(visible(), /Coverage incomplete.*Review count unknown.*30 findings in this run/);
  assert.doesNotMatch(status(), /100% reviewed/);
  assert.equal(more(), null);
  assert.equal($(w, '.sh-ssot-meta .chip-ok'), null);
  const invalid = { ...run, state: 'failed', findingCount: 59, canContinue: true,
    reason: 'Some pairs have no valid decision. Start the audit again to review them.' };
  const incomplete = audit(invalid, { ...legacy, truncated: false, reviewedGroups: 140, remainingGroups: 5,
    reviewedPairs: 114, remainingPairs: 5, submittedPairs: 119 });
  const results = incomplete.panels.declined.data.heals[0].ssot;
  results.openTotal = 66;
  results.unjudged = Array.from({ length: 5 }, (_, i) => ({ pairId: String(i), cause: 'invalid_output' }));
  snap(w, incomplete);
  assert.match($(w, '.sh-ssot-meta').textContent, /Coverage incomplete/);
  assert.match(visible(), /Reviewed 114 of 119 pairs\. 5 remaining across 5 groups\..*59 findings in this run.*no valid decision.*5 invalid outputs\..*Continue/);
  assert.match($(w, '.sh-pane-ssot .vfy-kpis').textContent, /66/, 'stored open count stays in the Open control');
  assert.doesNotMatch(status(), /stored open|again|new audit/);
  const editors = $(w, '.sh-unjudged');
  for (const el of [more(), $(w, '.audit-coverage')]) assert.ok(el.compareDocumentPosition(editors) & 4);
  snap(w, audit({ ...run, state: 'failed', reason: 'No valid decisions.', findingCount: 0 }, null));
  assert.match($(w, '.sh-ssot-meta').textContent, /Failed/);
  assert.match(visible(), /Coverage unknown.*No findings in this run.*No valid decisions/);
  const empty = { scannedFiles: 0, candidateGroupsTotal: 0, includedGroups: 0, handledGroups: 0,
    reviewedGroups: 0, remainingGroups: 0, reviewedPairs: 0, remainingPairs: 0 };
  snap(w, audit({ ...run, findingCount: 0 }, empty));
  assert.match(visible(), /No findings in this run.*No eligible groups found.*0 files scanned/);
  assert.doesNotMatch(status(), /100% reviewed/);
  assert.match(status(), /Eligible groups0.*Submitted this runUnknown.*Excluded filesUnknown/);
  snap(w, audit({ ...run, state: 'timed out' }, { scannedFiles: 3 }));
  assert.match(visible(), /Eligible group count and review count unknown.*No compatible checkpoint/);
  assert.match(status(), /Unknown/, 'legacy missing counts stay distinct from zero');
  assert.match($(w, '.sh-ssot-meta').textContent, /Timed out/);
  const counts = { scannedFiles: 3, candidateGroupsTotal: 2, includedGroups: 1, handledGroups: 1,
    reviewedGroups: 0, remainingGroups: 1, reviewedPairs: 1, remainingPairs: 2, submittedPairs: 3 };
  const current = { ...run, id: 'aaaaaaaaaaaa', state: 'running' };
  const partial = { ...current, state: 'failed', reason: 'Daily spending limit reached.', canContinue: true };
  for (const width of [1280, 660, 390]) {
    resizeTo(w, width, 800);
    current.id = String(width).padStart(12, '0');
    snap(w, audit(current, counts));
    assert.match(visible(), /Reviewed 1 of 3 pairs/);
    snap(w, audit({ ...partial, id: current.id }, counts));
    assert.match(visible(), /Daily spending limit.*can incur charges/);
    more().focus();
    assert.equal(w.document.activeElement, more());
    snap(w, audit({ ...run, id: current.id, resumedFrom: RUN }, { ...counts, reviewedGroups: 1, remainingGroups: 0, reviewedPairs: 3, remainingPairs: 0 }));
    assert.equal($(w, '.sh-ssot-meta .chip-ok').textContent, 'Done');
    assert.match(visible(), /30 findings in the continued audit.*Reviewed 1 group \(3 pairs\), including saved\. Of 2 eligible groups, 1 was already handled\./);
    assert.doesNotMatch(visible(), /in this run/);
    assert.equal(more(), null);
  }
  snap(w, audit({ ...partial, canContinue: false }, counts));
  assert.match(status(), /No compatible checkpoint/);
  assert.equal(more(), null);
  snap(w, audit(partial, counts));
  w.posts.splice(0);
  const b = more();
  b.click();
  assert.equal(w.posts.length, 0);
  b.click();
  b.click();
  await settle();
  assert.deepEqual(w.posts.map(p => p.body.args), [['--continue', partial.id]]);
});

test('Commit Patterns keeps stopped evidence separate from earlier proposals and confirms Continue once', async () => {
  const status = { id: '123456789abc', state: 'stopped', commit: SHA, model: 'm', scannedCommits: 20001,
    total: 3, reviewed: 2, remaining: 1, canContinue: true };
  const stale = { ...status, canContinue: false, checkpointReason: 'The current revision differs from the saved revision.' };
  const w = live({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' }, makeSnap({ patternScan: makePatternScan({ status: stale }) }));
  w.DASH_APP.update.setMe({ role: 'admin' });
  assert.match($(w, '.audit-coverage').textContent, /revision differs.*Run scan/);
  assert.equal($(w, '[data-act="audit-continue"]'), null);
  snap(w, makeSnap({ patternScan: makePatternScan({ status }) }));
  assert.match($(w, '.audit-coverage').textContent, /Stopped with work remaining.*Reviewed 2 of 3 evidence windows.*20,001 commits scanned/);
  assert.match($(w, '.tests-patterns-mark').textContent, /Last completed scan.*Evidence coverage unknown/);
  const b = $(w, '[data-act="audit-continue"]');
  w.posts.splice(0);
  w.replies = { control: Promise.reject(new Error('connection lost')) };
  b.click();
  assert.equal(w.posts.length, 0);
  b.click();
  await settle();
  assert.deepEqual(w.posts.map(p => p.body), [{ action: 'pattern-scan', args: ['--continue', status.id], repo: 'sample' }]);
  assert.match($(w, '.tests-patterns-live').textContent, /The audit may have started\./);
  const next = { ...status, id: RUN, action: 'pattern-scan', state: 'running', activeWindow: 3, start: new Date(w.Date.now()).toISOString() };
  snap(w, makeSnap({ patternScan: makePatternScan({ running: next }) }));
  assert.match($(w, '.audit-coverage').textContent, /Reviewing window 3/);
  assert.equal($(w, '[data-act="audit-continue"]'), null);
  // Opening Review details keeps state and focus across live Commit Patterns refresh (rules-place.js).
  const det = $(w, '.audit-coverage-details');
  const sum = det.querySelector('summary');
  sum.focus();
  det.open = true;
  assert.equal(w.document.activeElement, sum);
  snap(w, makeSnap({ patternScan: makePatternScan({ status: { ...next, state: 'done', reviewed: 3, remaining: 0, activeWindow: null } }) }));
  assert.equal($(w, '.audit-coverage-details').open, true, 'Review details stays open when Commit Patterns finishes');
  assert.match($(w, '.audit-coverage').textContent, /Done.*3 patterns in this scan.*Reviewed 3 of 3 evidence windows/);
  assert.doesNotMatch($(w, '.audit-coverage').textContent, /100% reviewed/);
  // Focus and open state survive live refresh across desktop, medium, and narrow widths.
  for (const width of [1280, 660, 390]) {
    resizeTo(w, width, 800);
    const doneSum = $(w, '.audit-coverage-details summary');
    doneSum.focus();
    $(w, '.audit-coverage-details').open = true;
    snap(w, makeSnap({ patternScan: makePatternScan({ status: { ...next, state: 'done', reviewed: 3, remaining: 0, scannedCommits: 20002 + width, activeWindow: null } }) }));
    assert.equal($(w, '.audit-coverage-details').open, true, `Review details stays open at ${width}px`);
    assert.equal(w.document.activeElement, $(w, '.audit-coverage-details summary'), `summary focus survives live refresh at ${width}px`);
  }
  // Zero-pattern scan and unknown-count scan stay distinct; closing all stored entries does not alter the scan outcome.
  snap(w, makeSnap({ patternScan: makePatternScan({ latest: { ...makePatternScan().latest, id: RUN, patterns: [], cards: [] },
    status: { ...next, id: RUN, state: 'done', reviewed: 3, remaining: 0, activeWindow: null } }) }));
  assert.equal($(w, '.audit-coverage-title').textContent, 'No patterns in this scan');
  snap(w, makeSnap({ patternScan: makePatternScan({ latest: { ...makePatternScan().latest, id: '999999999999' },
    status: { ...next, id: RUN, state: 'done', reviewed: 3, remaining: 0, activeWindow: null } }) }));
  assert.equal($(w, '.audit-coverage-title').textContent, 'Scan complete');
  assert.match($(w, '.audit-coverage-details').textContent, /Patterns in this scanUnknown/);
});

// Bug it catches (#4683): Commit Patterns stayed on the Tests tab, appeared out of order in Code Audits,
// omitted open proposal count / LIVE state from the pill and Code Audits tab badge, or failed without Tests data loaded.
test('Commit Patterns hub: recommended order, badge count, LIVE dot, and full workspace controls without Tests data', async () => {
  const w = live({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' }, makeSnap());
  const pills = Array.from(w.document.querySelectorAll('.sh-audits-hub [data-audit]'), (b) => b.dataset.audit);
  assert.deepEqual(pills, ['security', 'deadcode', 'ssot', 'contracts', 'concurrency',
    'fallbacks', 'leaks', 'guards', 'perf', 'patterns']);
  assert.equal($(w, '.sh-audits-hub [data-audit="patterns"] .chip').textContent, '1', 'only open proposal p-open counts');
  assert.equal($(w, '#subribbon [data-sub="audits"] .sub-count').textContent, '2', 'tab badge sums 1 pattern + 1 SSOT open');
  assert.equal($(w, '.sh-audits-hub [data-audit="patterns"] .sh-audit-dot-live'), null);

  // Range, Source, Model picker controls present and populated from Self-heals CLI catalog.
  assert.ok($(w, '.sh-pane-patterns [data-act="pattern-mode"]'));
  assert.ok($(w, '.sh-pane-patterns [data-act="pattern-source"]'));
  assert.equal($(w, '.sh-pane-patterns [data-act="pattern-model"]').value, 'claude-sonnet-5-5');
  assert.equal($(w, '.sh-pane-patterns [data-act="pattern-effort"]').value, 'medium');

  // '/' focuses the visible Proposals search input.
  key(w, '/');
  assert.equal(w.document.activeElement, $(w, '.sh-pane-patterns [data-act="pattern-search"]'));

  // Proposals, Self-Heal Triage, Landed Impact, and History tabs all render from Self-heals data.
  assert.match($(w, '.sh-pane-patterns .tests-patterns-drawer').textContent, /Guard helper input/);
  const tabBtn = (name) => Array.from(w.document.querySelectorAll('.sh-pane-patterns .vfy-tabs button')).find((b) => b.textContent.startsWith(name));

  tabBtn('Self-Heal Triage').click();
  await settle();
  assert.match($(w, '.sh-pane-patterns .tests-patterns-harm').textContent, /h1/);
  assert.match($(w, '.sh-pane-patterns .tests-patterns-drop').textContent, /h2/);

  tabBtn('Landed Impact').click();
  await settle();
  assert.match($(w, '.sh-pane-patterns .tests-patterns-landed').textContent, /Lower after/);

  tabBtn('History').click();
  await settle();
  assert.match($(w, '.sh-pane-patterns .tests-patterns-history').textContent, /p-closed/);

  // LIVE dot & badge when a pattern scan is running.
  snap(w, makeSnap({
    patternScan: makePatternScan({ running: { id: 'run123456789', action: 'pattern-scan', state: 'running', start: AT } }),
  }));
  assert.equal($(w, '#subribbon [data-sub="audits"] .sub-count').textContent, 'LIVE');
  assert.equal($(w, '.sh-audits-hub [data-audit="patterns"] .chip').textContent, 'LIVE');
  assert.ok($(w, '.sh-audits-hub [data-audit="patterns"] .sh-audit-dot-live'));
});

// Bug it catches (#4683): switching scanner pills dropped Commit Patterns' mounted pane, resetting unsaved scan mode,
// card title edits, and triage checkboxes.
test('Commit Patterns hub: switching pills preserves form choices, card edits, and triage checkboxes', async () => {
  const w = live({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' }, makeSnap());
  const mode = $(w, '.sh-pane-patterns [data-act="pattern-mode"]');
  mode.value = '30d';
  mode.dispatchEvent(new w.Event('change'));
  const editDetails = $(w, '.sh-pane-patterns .tests-patterns-edit');
  editDetails.open = true;
  const titleIn = $(w, '.sh-pane-patterns [data-act="pattern-card-title"]');
  titleIn.value = 'Edited pattern card title';
  titleIn.dispatchEvent(new w.Event('input'));

  // Switch to Self-Heal Triage and toggle h1 checkbox.
  const tabBtn = (name) => Array.from(w.document.querySelectorAll('.sh-pane-patterns .vfy-tabs button')).find((b) => b.textContent.startsWith(name));
  tabBtn('Self-Heal Triage').click();
  await settle();
  const h1Box = $(w, '.sh-pane-patterns [data-act="pattern-harm"]');
  assert.equal(h1Box.checked, true);
  h1Box.checked = false;
  h1Box.dispatchEvent(new w.Event('change'));

  // Switch away to SSOT Drift and back to Commit Patterns.
  $(w, '.sh-audits-hub [data-audit="ssot"]').click();
  await settle();
  assert.equal($(w, '.sh-pane-patterns').hidden, true);
  assert.equal($(w, '.sh-pane-ssot').hidden, false);

  $(w, '.sh-audits-hub [data-audit="patterns"]').click();
  await settle();
  assert.equal($(w, '.sh-pane-patterns').hidden, false);
  assert.equal($(w, '.sh-pane-patterns [data-act="pattern-mode"]').value, '30d');
  assert.equal($(w, '.sh-pane-patterns [data-act="pattern-harm"]').checked, false);

  tabBtn('Proposals').click();
  await settle();
  assert.equal($(w, '.sh-pane-patterns [data-act="pattern-card-title"]').value, 'Edited pattern card title');
});

// Bug it catches (#4683): Tests still showed Commit Patterns as a subtab, or legacy ?tab=tests&view=patterns
// failed to redirect to Self-heals › Code Audits › Commit Patterns.
test('Tests subribbon has 7 pure test tabs and legacy ?tab=tests&view=patterns redirects to Code Audits', () => {
  const wTests = live({ query: '?tab=tests&view=explorer&project=sample' }, makeSnap());
  const tabs = Array.from(wTests.document.querySelectorAll('#subribbon [role="tab"]'), (b) => b.dataset.sub);
  assert.deepEqual(tabs, ['explorer', 'diffscan', 'map', 'history', 'reset', 'trim', 'settings']);
  assert.equal(tabs.includes('patterns'), false);

  const wLegacy = live({ query: '?tab=tests&view=patterns&project=sample' }, makeSnap());
  const u = new URL(wLegacy.location.href);
  assert.equal(u.searchParams.get('tab'), 'selfheals');
  assert.equal(u.searchParams.get('view'), 'audits');
  assert.equal(u.searchParams.get('audit'), 'patterns');
  assert.equal(wLegacy.document.documentElement.dataset.ctDest, 'selfheals');
  assert.equal(wLegacy.document.documentElement.dataset.ctSub, 'audits');
  assert.equal($(wLegacy, '.sh-audits-hub [data-audit="patterns"]').getAttribute('aria-selected'), 'true');
  assert.equal($(wLegacy, '.sh-pane-patterns').hidden, false);
});

// Bug it catches (#4683): Checks & Auto-Fix 'Open results' link still routed to Tests instead of Code Audits › Commit Patterns.
test('Checks & Auto-Fix Open results routes directly to Self-heals › Code Audits › Commit Patterns', async () => {
  const w = live({ query: '?tab=selfheals&view=tools&project=sample' }, makeSnap());
  const openBtn = Array.from(w.document.querySelectorAll('.sh-pane-tools button')).find((b) => b.textContent === 'Open results');
  assert.ok(openBtn, 'Open results button exists');
  openBtn.click();
  await settle();
  const u = new URL(w.location.href);
  assert.equal(u.searchParams.get('tab'), 'selfheals');
  assert.equal(u.searchParams.get('view'), 'audits');
  assert.equal(u.searchParams.get('audit'), 'patterns');
  assert.equal($(w, '.sh-pane-patterns').hidden, false);
});

// Bug it catches (#4683 E1): running pattern-scan in Code Audits omitted Show output and Copy log when hasText was true.
test('Commit Patterns hub: running scan with hasText shows Show output, loads log, and renders Copy log', async () => {
  const rid = 'abcdef012345';
  const w = live({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' }, makeSnap({
    patternScan: makePatternScan({ running: { id: rid, action: 'pattern-scan', state: 'running', start: AT, hasText: true,
      total: 3, reviewed: null } }),
  }));
  await settle();
  assert.equal($(w, '.tests-patterns-live progress').hasAttribute('value'), false, 'unknown reviewed count must not show zero progress');
  const origFetch = w.fetch;
  const requested = [];
  w.fetch = (url, opts) => {
    const s = String(url);
    if (s.includes(`output=${rid}`)) {
      requested.push(s);
      return Promise.resolve({ ok: true, status: 200, json: async () => ({ text: 'scanning commit history...' }), text: async () => '' });
    }
    return origFetch.call(w, url, opts);
  };
  const showBtn = $(w, '.sh-pane-patterns [data-act="show-output"]');
  assert.ok(showBtn, 'Show output button renders when hasText is true');
  showBtn.click();
  await settle();
  await settle();
  assert.equal(requested.length, 1);
  assert.match($(w, '.sh-pane-patterns .tests-out').textContent, /scanning commit history/);
  assert.ok($(w, '.sh-pane-patterns [data-act="pattern-copy"]'), 'Copy log button renders once output is loaded');
});

// Bug it catches (#4683 E2): duplicated fileCards() in heals-patterns.js dropped ACT_FEEDBACK refreshHeals polling on slow/lost filings.
test('Commit Patterns hub: slow card filing polls CT_OVERLAYS.refreshHeals', async () => {
  const w = live({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' }, makeSnap());
  w.DASH_APP.update.setMe({ role: 'admin' });
  const origPost = w.fetch;
  let resolvePost;
  w.fetch = (url, opts) => {
    if (opts?.method === 'POST' && String(url).includes('control')) {
      return new Promise((resolve) => { resolvePost = resolve; });
    }
    return origPost.call(w, url, opts);
  };
  let refreshed = null;
  const origRefresh = w.CT_OVERLAYS.refreshHeals;
  w.CT_OVERLAYS.refreshHeals = (repo) => { refreshed = repo; };
  try {
    const fileBtn = $(w, '.sh-pane-patterns [data-act="pattern-file"]');
    assert.ok(fileBtn, 'File button exists');
    fileBtn.click();
    fileBtn.click();
    await advance(w, 2500);
    assert.equal(refreshed, 'sample', 'in-flight filing triggers refreshHeals polling for the repo');
    resolvePost?.({ ok: true, status: 200, headers: { get: () => null }, text: async () => 'Card 1, wave 1: #10' });
    await settle();
  } finally {
    w.CT_OVERLAYS.refreshHeals = origRefresh;
  }
});

// Bug it catches (#4683 E3): opening Commit Patterns from the Command Palette failed to switch panes from another scanner,
// polluted the previous Tests history entry, and Back to a legacy ?tab=tests&view=patterns entry stayed on SSOT Drift.
test('Command Palette and Back switch Code Audits panes without polluting Tests history', async () => {
  const w = live({ query: '?tab=tests&view=explorer&project=sample' }, makeSnap());
  const pushed = [];
  const origPush = w.history.pushState.bind(w.history);
  w.history.pushState = (st, title, url) => {
    pushed.push({ prev: w.location.href, next: String(url) });
    return origPush(st, title, url);
  };
  // Open from Tests › Explorer via Command Palette.
  $(w, '#btn-cmdk').click();
  const cmdIn = $(w, '#cmdk-in');
  cmdIn.value = 'Commit Patterns';
  cmdIn.dispatchEvent(new w.Event('input'));
  await settle();
  const patHit = Array.from(w.document.querySelectorAll('#cmdk-list [data-cmd]')).find((b) => b.textContent.includes('Commit Patterns'));
  assert.ok(patHit, 'palette lists Commit Patterns');
  patHit.click();
  await settle();
  assert.equal(new URL(pushed[0].prev).searchParams.get('audit'), null, 'Tests history entry not polluted with audit=');
  assert.equal(new URL(w.location.href).searchParams.get('audit'), 'patterns');
  assert.equal($(w, '.sh-pane-patterns').hidden, false);

  // Switch to SSOT Drift, then re-open Commit Patterns via Command Palette.
  $(w, '.sh-audits-hub [data-audit="ssot"]').click();
  await settle();
  assert.equal($(w, '.sh-pane-ssot').hidden, false);
  assert.equal($(w, '.sh-pane-patterns').hidden, true);
  $(w, '#btn-cmdk').click();
  cmdIn.value = 'Commit Patterns';
  cmdIn.dispatchEvent(new w.Event('input'));
  await settle();
  Array.from(w.document.querySelectorAll('#cmdk-list [data-cmd]')).find((b) => b.textContent.includes('Commit Patterns')).click();
  await settle();
  assert.equal(new URL(w.location.href).searchParams.get('audit'), 'patterns');
  assert.equal($(w, '.sh-pane-patterns').hidden, false);
  assert.equal($(w, '.sh-pane-ssot').hidden, true);

  // Simulate Back from ?audit=ssot to a legacy ?tab=tests&view=patterns entry.
  $(w, '.sh-audits-hub [data-audit="ssot"]').click();
  await settle();
  assert.equal($(w, '.sh-pane-ssot').hidden, false);
  w.history.replaceState({}, '', '?tab=tests&view=patterns&project=sample');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  await settle();
  assert.equal(new URL(w.location.href).searchParams.get('tab'), 'selfheals');
  assert.equal(new URL(w.location.href).searchParams.get('audit'), 'patterns');
  assert.equal($(w, '.sh-pane-patterns').hidden, false);
  assert.equal($(w, '.sh-pane-ssot').hidden, true);
});

// Bug it catches (#4683 F1): window.DASH_APP.openAuditPane was assigned inside the lazy heals-audit-actions
// factory, so clicking Show on a Commit Patterns toast before opening another scanner pill threw TypeError.
test('Commit Patterns hub: toast Show opens Commit Patterns before another scanner pill loads', async () => {
  const w = live({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' }, makeSnap());
  w.DASH_APP.update.setMe({ role: 'admin' });
  assert.equal(typeof w.DASH_APP.openAuditPane, 'function', 'openAuditPane is defined before any other scanner opens');
  const origFetch = w.fetch;
  let resolvePost;
  w.fetch = (url, opts) => {
    if (opts?.method === 'POST' && String(url).includes('control')) {
      return new Promise((resolve) => { resolvePost = resolve; });
    }
    return origFetch.call(w, url, opts);
  };
  $(w, '.sh-pane-patterns [data-act="pattern-file"]').click();
  $(w, '.sh-pane-patterns [data-act="pattern-file"]').click();
  await settle();
  w.CT_OVERLAYS.go('queue', 'board');
  await settle();
  const toast = $(w, '#toast-stack .toast.run');
  assert.ok(toast, 'running toast appears on Queue tab');
  const showBtn = [...toast.querySelectorAll('button')].find((b) => b.textContent === 'Show');
  assert.ok(showBtn, 'toast has Show button');
  showBtn.click();
  await settle();
  const u = new URL(w.location.href);
  assert.equal(u.searchParams.get('tab'), 'selfheals');
  assert.equal(u.searchParams.get('view'), 'audits');
  assert.equal(u.searchParams.get('audit'), 'patterns');
  assert.equal(w.document.documentElement.dataset.ctDest, 'selfheals');
  assert.equal(w.document.documentElement.dataset.ctSub, 'audits');
  assert.equal($(w, '.sh-pane-patterns').hidden, false);
  assert.equal($(w, '#toast-stack .toast.run'), null, 'toast clears once Commit Patterns is visible again');
  resolvePost?.({ ok: true, status: 200, headers: { get: () => null }, text: async () => 'Card 1, wave 1: #10' });
  await settle();
});

// Bug it catches (#4683 F2): heals-patterns never captured clicked buttons into localS.lastBtn, so clicks that
// keep focus elsewhere (jsdom .click() / Safari) fell back to pattern-send:* instead of the button's data-focus,
// skipping ACT_FEEDBACK binding and raising spurious off-view toasts.
test('Commit Patterns hub: clicks keeping focus elsewhere bind ACT_FEEDBACK to button data-focus without off-view toast', async () => {
  const w = live({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' }, makeSnap());
  w.DASH_APP.update.setMe({ role: 'admin' });
  const origFetch = w.fetch;
  let resolvePost;
  w.fetch = (url, opts) => {
    if (opts?.method === 'POST' && String(url).includes('control')) {
      return new Promise((resolve) => { resolvePost = resolve; });
    }
    return origFetch.call(w, url, opts);
  };

  // Case 1: Confirm dismiss clicked while focus remains in pattern-why input.
  $(w, '.sh-pane-patterns [data-act="pattern-dismiss"]').click();
  await settle();
  const whyInput = $(w, '.sh-pane-patterns [data-act="pattern-why"]');
  assert.ok(whyInput, 'inline dismiss reason input rendered');
  whyInput.focus();
  whyInput.value = 'Accepted limit';
  whyInput.dispatchEvent(new w.Event('input'));
  assert.equal(w.document.activeElement, whyInput, 'focus is on pattern-why input');
  const confirmBtn = $(w, '.sh-pane-patterns button[data-act="pattern-dismiss"]');
  assert.equal(confirmBtn.textContent, 'Confirm dismiss');
  confirmBtn.click();
  await settle();
  w.ACT_FEEDBACK.refreshToasts();
  const dismissFocus = 'pattern-dismiss:sample:p-open';
  const dismissSt = w.ACT_FEEDBACK.stateOf(`tests:sample:${dismissFocus}`);
  assert.ok(dismissSt, 'ACT_FEEDBACK keyed by Confirm dismiss data-focus');
  assert.equal(w.ACT_FEEDBACK.stateOf('tests:sample:pattern-send:sample:pattern-scan-dismiss'), null, 'no pattern-send fallback');
  assert.equal(dismissSt.focus, dismissFocus);
  assert.equal(dismissSt.inView, true, 'Confirm dismiss button recognized as in-view');
  assert.equal($(w, '#toast-stack .toast.run'), null, 'no spurious off-view toast while viewing Confirm dismiss');
  resolvePost?.({ ok: true, status: 200, headers: { get: () => null }, text: async () => 'Dismissed p-open' });
  await settle();

  // Case 2: Run scan clicked while focus remains on pattern-search input.
  const searchInput = $(w, '.sh-pane-patterns [data-act="pattern-search"]');
  searchInput.focus();
  assert.equal(w.document.activeElement, searchInput, 'focus is on pattern-search input');
  $(w, '.sh-pane-patterns [data-act="pattern-run"]').click();
  await settle();
  $(w, '.sh-pane-patterns [data-act="pattern-run"]').click();
  await settle();
  w.ACT_FEEDBACK.refreshToasts();
  const runFocus = 'pattern-run:sample';
  const runSt = w.ACT_FEEDBACK.stateOf(`tests:sample:${runFocus}`);
  assert.ok(runSt, 'ACT_FEEDBACK keyed by Run scan data-focus');
  assert.equal(w.ACT_FEEDBACK.stateOf('tests:sample:pattern-send:sample:pattern-scan'), null, 'no pattern-send fallback');
  assert.equal(runSt.focus, runFocus);
  // sentBox() replaces runRow() while a scan is in flight, so only key/focus binding is asserted here.
  resolvePost?.({ ok: true, status: 200, headers: { get: () => null }, text: async () => 'abcdef012345' });
  await settle();
});

// Bug it catches (#4963): Commit Patterns must render live cost beside the active model during a scan,
// update on cost-only progress reads without resetting focus, and keep final cost in the summary after ending.
test('Commit Patterns hub: shows live cost beside active model and terminal cost after completion', async () => {
  const id = 'eeeeeeeeeeee';
  const start = new Date(Date.parse('2027-01-01T12:00:00Z') - 10000).toISOString();
  const baseScan = makePatternScan();
  const running = {
    id, state: 'running', action: 'pattern-scan', start, model: 'claude-sonnet-4-6', total: 3, reviewed: 1, remaining: 2, activeWindow: 2,
    cost: { usd: 0.0042, state: 'estimated', freshness: 'live', complete: false, estimated: true, pendingCall: false, unpriced: 0, model: 'claude-sonnet-4-6' },
  };
  const w = live({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' }, makeSnap({ patternScan: { ...baseScan, running } }));
  w.DASH_APP.update.setMe({ role: 'admin' });
  const pane = $(w, '.sh-pane-patterns');
  assert.match(pane.querySelector('.tests-box-head .audit-model-cost .audit-cost').textContent, /~<\$0\.01 est\./);
  assert.match(pane.querySelector('.tests-box-head .audit-model-cost .audit-model').textContent, /sonnet/i);

  const origFetch = w.fetch;
  let nextRun = { ...running, cost: { ...running.cost, usd: 0.19, model: 'claude-opus-4-6' } };
  w.fetch = (url, opts) => {
    if (!String(url).includes('status=progress')) return origFetch.call(w, url, opts);
    return Promise.resolve({ ok: true, json: async () => ({ run: nextRun }) });
  };
  tick(w, 1000);
  await settle();
  assert.match(pane.querySelector('.tests-box-head .audit-model-cost .audit-cost').textContent, /~\$0\.19 est\./);
  assert.match(pane.querySelector('.tests-box-head .audit-model-cost .audit-model').textContent, /opus/i);

  const doneStatus = {
    ...running, state: 'done', end: new Date(Date.parse(start) + 40000).toISOString(), reviewed: 3, remaining: 0, activeWindow: null,
    cost: { usd: 0.31, state: 'exact', freshness: 'final', complete: true, estimated: false, pendingCall: false, unpriced: 0, model: 'claude-opus-4-6' },
  };
  snap(w, makeSnap({ patternScan: { ...baseScan, running: null, status: doneStatus } }));
  await settle();
  assert.match(pane.querySelector('.audit-coverage-meta .audit-cost').textContent, /^\$0\.31$/);
});

// Bug it catches (#4972 Design): Commit Patterns shows range/commits/windows and estimated/unknown cost before launch,
// cancels without posting, and passes --preview-id on confirm.
test('Commit Patterns hub: prepares read-only preview with windows and cost before paid launch', async () => {
  const w = live({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' }, makeSnap());
  w.DASH_APP.update.setMe({ role: 'admin' });
  const pane = $(w, '.sh-pane-patterns');
  const run = () => pane.querySelector('[data-act="pattern-run"]');
  w.previewReply = {
    ok: true, status: 200,
    json: async () => ({
      previewId: '112233445566', action: 'pattern-scan', commit: SHA,
      source: 'both', cli: 'claude', model: 'claude-sonnet-5-5', effort: 'medium',
      coverage: { range: `${SHA.slice(0, 7)}..${SHA.slice(0, 7)}`, scannedCommits: 18, bugCommits: 5, selfHealsOpen: 2, batchCount: 3, totalWindows: 3 },
      cost: { state: 'estimated', basis: 'measured', usd: 0.9, usdLow: 0.6, usdHigh: 1.2, perBatchUsd: 0.3, sampleCalls: 4, uncertainty: 'Window count is fixed before start; reading depth inside each window and retries vary.' },
      reused: false,
    }),
  };
  run().click();
  await settle();
  await settle();
  const box = pane.querySelector('.sh-audit-confirm');
  assert.equal(box.hidden, false);
  assert.match(box.textContent, /18/);
  assert.match(box.textContent, /3 windows/);
  assert.match(box.textContent, /~\$0\.60–\$1\.20 est\./);
  assert.match(box.textContent, /reading depth inside each window/);
  assert.equal(w.posts.length, 0);

  // Bug it catches (#4972 E6): Area / file preview must keep area even when range is "all",
  // and a historical Diff preview must display cov.headSha instead of the branch SHA pv.commit.
  box.querySelector('button').click();
  await settle();
  const olderSha = 'deadbeef0123456789abcdef0123456789abcdef';
  w.previewReply = {
    ok: true, status: 200,
    json: async () => ({
      previewId: '223344556677', action: 'pattern-scan', commit: SHA, area: 'conveyor/lib',
      source: 'both', cli: 'claude', model: 'claude-sonnet-5-5', effort: 'medium',
      coverage: { range: 'all', headSha: olderSha, scannedCommits: 5, bugCommits: 1, selfHealsOpen: 0, batchCount: 1, totalWindows: 1 },
      cost: { state: 'unknown', usd: null, reason: 'Cost is unknown.' },
      reused: false,
    }),
  };
  run().click();
  await settle();
  await settle();
  const metaText = pane.querySelector('.sh-audit-preview-meta').textContent;
  assert.match(metaText, /conveyor\/lib/, 'area must stay visible when range is all');
  assert.match(metaText, /deadbee/, 'historical diff preview must show cov.headSha');
  assert.doesNotMatch(metaText, new RegExp(SHA.slice(0, 7)), 'must not label historical diff with current branch SHA');

  w.reply = { ok: true, status: 200, text: async () => 'abcdef012345' };
  run().click();
  await settle();
  await settle();
  assert.equal(w.posts.length, 1);
  assert.equal(w.posts[0].body.action, 'pattern-scan');
  assert.deepEqual(w.posts[0].body.args.slice(0, 2), ['--preview-id', '223344556677']);
});
