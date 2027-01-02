// SPDX-License-Identifier: Apache-2.0
// Concurrency pane in the Code Audits hub (parts/heals-concurrency.js, panels/index.js):
// verifies shared registry loading, condition filter chips, Risky site and Contender quote labels
// (with Contender omitted when absent), and standard filing/dismiss controls routed to concurrency-* actions.
import assert from 'node:assert/strict';
import { advance, cases, cssAt, full, settle, tick } from './dashboard-view.helpers.mjs';
import { live, snap, resizeTo } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const id = '0123456789ab';
const id2 = 'b2e5dbaa52ce';
const otherId = 'fedcba987654';
const finding = (det, condition, cardN, withContender = false) => ({
  pairId: det + ':' + String(cardN).repeat(16), condition, cardN, scanId: id,
  kind: det === 'unsafe-write' ? 'File state' : det === 'blocking-lock' ? 'Lock scope' : det === 'stale-async' ? 'Async UI' : 'Network/DB',
  fix: det === 'unsafe-write' ? 'ATOMIC-WRITE' : det === 'blocking-lock' ? 'MOVE-OUT-OF-LOCK' : det === 'stale-async' ? 'GUARD-STALE-ASYNC' : 'ADD-TIMEOUT',
  summary: `Concurrency ${det} ${cardN}`,
  trigger: `Trigger for ${det}`,
  impact: `Impact for ${det}`,
  site: { path: `app/m${cardN}.py`, startLine: 10, endLine: 12, quote: `risky_${cardN}()` },
  ...(withContender ? { contender: { path: `app/m${cardN}.py`, startLine: 30, endLine: 32, quote: `contend_${cardN}()` } } : {}),
  card: { title: `Fix ${det}`, body: `## Cause\nRace.\n\n## Design\nSynchronize.\n\n## Done when\n- Safe under contention.` },
});
const snapshot = (concurrency) => {
  const data = full();
  data.panels.declined.data.heals = [{ repo: 'sample', entries: [], dropped: [], areas: [], concurrency }];
  return data;
};

// Bug it catches: heals-concurrency.js missing from DASH_CODE_AUDITS/DASH_PARTS, missing Risky site or
// Contender quote labels, broken condition filters, or filing controls missing or using the wrong prefix.
test('Concurrency loads from shared registry, shows Risky site/Contender quotes, and routes controls to concurrency-audit', async () => {
  const w = live({ query: '?tab=selfheals&view=concurrency&project=sample' }, snapshot({ open: [] }));
  const get = (selector) => w.document.querySelector(selector);
  const all = (selector) => Array.from(w.document.querySelectorAll(selector));
  const act = (name) => get(`[data-act="concurrency-${name}"]`);
  const badge = () => get('#subribbon [data-sub="audits"] .sub-count').textContent;
  const pillBadge = () => get('.sh-audits-hub [data-audit="concurrency"] .chip').textContent;
  const post = async (name, action, args, reply) => {
    const button = act(name);
    w.reply = { ok: true, status: 200, text: async () => reply };
    button.click();
    await settle();
    assert.equal(w.posts.length, 0, `${name} must arm before posting`);
    button.click();
    await settle();
    await settle();
    assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action, args, repo: 'sample' }]);
  };

  // Legacy ?view=concurrency resolves into Code Audits hub via shared DASH_CODE_AUDITS registry.
  const u = new URL(w.location.href);
  assert.equal(u.searchParams.get('view'), 'audits');
  assert.equal(u.searchParams.get('audit'), 'concurrency');
  assert.equal(get('.sh-audits-hub [data-audit="concurrency"]').getAttribute('aria-selected'), 'true');
  assert.equal(get('.sh-pane-concurrency').hidden, false);

  await post('run', 'concurrency-audit', [], id);
  w.ACT_FEEDBACK.clear('concurrency-audit:sample:start');
  snap(w, snapshot({ run: { id, state: 'running' } }));
  assert.equal(badge(), 'LIVE');
  assert.equal(pillBadge(), 'LIVE');
  await post('stop', 'concurrency-audit-stop', [id], id);

  const corrupts = finding('unsafe-write', 'Corrupts state', 1, true);
  const hangs = finding('missing-timeout', 'Hangs forever', 2, false);
  const stale = finding('stale-async', 'Stale response', 3, true);
  const stalls = finding('blocking-lock', 'Stalls work', 4, true);
  snap(w, snapshot({ run: { id, state: 'done' }, open: [corrupts, hangs, stale, stalls], filed: [], dismissed: [] }));
  assert.equal(badge(), '4');
  assert.equal(pillBadge(), '4');

  // Corrupts state finding includes both Risky site and Contender quotes.
  get('.sh-pane-concurrency [data-cond="Corrupts state"]').click();
  assert.deepEqual(all('.sh-pane-concurrency .sh-ssot-row').map((el) => el.dataset.pair), [corrupts.pairId]);
  const corruptsText = get('.sh-pane-concurrency .sh-ssot-detail').textContent;
  assert.match(corruptsText, /Trigger: Trigger for unsafe-write/);
  assert.match(corruptsText, /Impact: Impact for unsafe-write/);
  assert.match(corruptsText, /Risky site.*risky_1\(\).*Contender.*contend_1\(\)/s);

  act('open').click();
  assert.equal(act('file-held').disabled, false);
  assert.equal(act('file-queue').disabled, false);
  await post('file-held', 'concurrency-file', [id, '--cards', '1', '--prio', 'P1', '--held'], 'Card 1, wave 1: #61');

  // Hangs forever finding without contender evidence omits the Contender quote pane.
  get('.sh-pane-concurrency [data-cond="Hangs forever"]').click();
  assert.deepEqual(all('.sh-pane-concurrency .sh-ssot-row').map((el) => el.dataset.pair), [hangs.pairId]);
  const hangsText = get('.sh-pane-concurrency .sh-ssot-detail').textContent;
  assert.match(hangsText, /Risky site.*risky_2\(\)/s);
  assert.doesNotMatch(hangsText, /Contender/);

  // Dismiss sends through concurrency-dismiss.
  const whyIn = act('dismiss-why');
  whyIn.value = 'Bounded by external wrapper timeout';
  whyIn.dispatchEvent(new w.Event('input'));
  w.reply = { ok: true, status: 200, text: async () => 'Dismissed.' };
  act('dismiss').click();
  await settle();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{
    action: 'concurrency-dismiss',
    args: [hangs.pairId, '--why', 'Bounded by external wrapper timeout'],
    repo: 'sample',
  }]);

  // Stale response finding submits File & queue through the shared dashboard action path.
  get('.sh-pane-concurrency [data-cond="Stale response"]').click();
  assert.deepEqual(all('.sh-pane-concurrency .sh-ssot-row').map((el) => el.dataset.pair), [stale.pairId]);
  act('open').click();
  assert.equal(act('file-queue').disabled, false);
  await post('file-queue', 'concurrency-file', [id, '--cards', '3', '--prio', 'P2', '--queue'], 'Card 3, wave 1: #62');

  // Stalls work condition filter maps to P3 findings and shows both quotes.
  get('.sh-pane-concurrency [data-cond="Stalls work"]').click();
  assert.deepEqual(all('.sh-pane-concurrency .sh-ssot-row').map((el) => el.dataset.pair), [stalls.pairId]);
  assert.match(get('.sh-pane-concurrency .sh-ssot-detail').textContent, /Risky site.*risky_4\(\).*Contender.*contend_4\(\)/s);
});

const twoProjectSnap = (sampleConcurrency, otherConcurrency) => {
  const data = full();
  data.panels.machine.data.repos = ['sample', 'other'];
  data.panels.declined.data.heals = [
    { repo: 'sample', entries: [], dropped: [], areas: [], concurrency: sampleConcurrency },
    { repo: 'other', entries: [], dropped: [], areas: [], concurrency: otherConcurrency },
  ];
  return data;
};

// Bug it catches (#4962): watcher stopped after 16 reads, Stop cleared busy and reported stopped before
// confirmation, late running snapshots reverted Stopped to Running/LIVE, elapsed clock kept advancing,
// or terminal results refreshed more than once.
test('Concurrency keeps checking beyond 16 reads, holds Stopping until confirmed, and ignores late running snapshots', async () => {
  const cov = (over = {}) => ({
    scannedFiles: 120, candidateGroupsTotal: 40, handledGroups: 0, includedGroups: 40,
    submittedPairs: 40, reviewedGroups: 0, remainingGroups: 40, reviewedPairs: 0, remainingPairs: 40,
    truncated: false, truncationReason: null, ...over,
  });
  const startIso = new Date(Date.UTC(2027, 0, 1, 0, 0, 0)).toISOString();
  const w = live({ query: '?tab=selfheals&view=audits&audit=concurrency&project=sample' }, snapshot({ open: [] }));
  w.clock = Date.parse(startIso);
  const get = (sel) => w.document.querySelector(sel);
  const all = (sel) => Array.from(w.document.querySelectorAll(sel));
  const badge = () => get('#subribbon [data-sub="audits"] .sub-count').textContent;
  const pillBadge = () => get('.sh-audits-hub [data-audit="concurrency"] .chip').textContent;
  const runningRun = { id: id2, state: 'running', start: startIso, batch: 1, batches: 4, coverage: cov() };

  const id3 = 'cccccccccccc';
  const progressUrl = `api/audit-findings?repo=sample&audit=concurrency&status=progress&id=${id2}`;
  const progressUrl3 = `api/audit-findings?repo=sample&audit=concurrency&status=progress&id=${id3}`;
  const origFetch = w.fetch;
  let reads = 0;
  let reads3 = 0;
  let mode3 = 'running';
  let mode = 'running';
  let pendingRead = null;
  const aborts = [];
  w.fetch = (url, opts) => {
    if (url === progressUrl3) {
      reads3 += 1;
      if (mode3 === 'done') {
        const endIso3 = new Date(Date.parse(startIso) + 5000).toISOString();
        return Promise.resolve({ ok: true, json: async () => ({ run: { id: id3, state: 'done', start: startIso, end: endIso3,
          coverage: cov({ candidateGroupsTotal: 0, includedGroups: 0, submittedPairs: 0, reviewedPairs: 0, remainingPairs: 0, remainingGroups: 0 }) } }) });
      }
      return Promise.resolve({ ok: true, json: async () => ({ run: { id: id3, state: 'running', start: startIso, batch: 1, batches: 1, coverage: cov() } }) });
    }
    if (url !== progressUrl) return origFetch.call(w, url, opts);
    reads += 1;
    if (mode === 'hold') {
      return new Promise((resolve, reject) => {
        pendingRead = { resolve, reject };
        opts?.signal?.addEventListener('abort', () => {
          aborts.push(reads);
          const e = new w.Error('aborted');
          e.name = 'AbortError';
          reject(e);
        });
      });
    }
    if (mode === 'stopped') {
      const endIso = new Date(Date.parse(startIso) + 244000).toISOString();
      return Promise.resolve({
        ok: true,
        json: async () => ({ run: { id: id2, state: 'stopped', start: startIso, end: endIso, batch: 1, batches: 4, coverage: cov() } }),
      });
    }
    return Promise.resolve({ ok: true, json: async () => ({ run: runningRun }) });
  };
  const refreshes = [];
  const origRefresh = w.CT_OVERLAYS.refreshHeals;
  w.CT_OVERLAYS.refreshHeals = (repo) => refreshes.push(repo);

  try {
    // Reopen an already-running snapshot without a pending start.
    snap(w, snapshot({ run: runningRun, open: [] }));
    assert.equal(badge(), 'LIVE');
    assert.equal(pillBadge(), 'LIVE');
    assert.equal(all('[data-act="concurrency-stop"]').length, 1);

    // Run beyond the old 16-read cap (1s x 3, then 5s x 15 = 78s).
    for (let i = 0; i < 18; i++) {
      tick(w, i < 3 ? 1000 : 5000);
      await settle();
    }
    assert.ok(reads > 16, `expected >16 progress reads, got ${reads}`);

    // Start a pre-stop read and hold it open while Stop runs.
    mode = 'hold';
    tick(w, 5000);
    await settle();
    const preStopReads = reads;
    const stopBtn = get('[data-act="concurrency-stop"]');
    assert.ok(stopBtn);
    w.reply = { ok: true, status: 200, text: async () => id2 };
    stopBtn.click();
    assert.equal(w.posts.length, 0, 'Stop requires confirmation click');
    mode = 'stopped';
    stopBtn.click();
    await settle();
    await settle();
    assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'concurrency-audit-stop', args: [id2], repo: 'sample' }]);
    assert.equal(aborts.length, 1, 'forced post-stop read aborts stale pre-stop read');
    assert.ok(reads >= preStopReads + 1, 'Stop forces a fresh progress read');

    // Terminal response clears LIVE badge, removes Stop, freezes elapsed time, refreshes once.
    assert.equal(get('[data-act="concurrency-stop"]'), null, 'no duplicate or lingering Stop button');
    assert.match(get('.sh-ssot-meta').textContent, /Stopped/);
    assert.notEqual(badge(), 'LIVE');
    assert.notEqual(pillBadge(), 'LIVE');
    assert.equal(refreshes.length, 1);
    assert.deepEqual(refreshes, ['sample']);
    const frozenText = get('.audit-coverage').textContent;
    assert.match(get('.audit-coverage-meta').textContent, /(?:^|·)4 min$/);
    assert.match(get('.audit-coverage-line').textContent, /40 remaining/);
    assert.match(frozenText, /Submitted this run40/);

    // Late running snapshot after terminal confirmation must be ignored without polling or LIVE badge.
    snap(w, snapshot({ run: { ...runningRun, batch: 2 }, open: [] }));
    const readsAfterStop = reads;
    tick(w, 60000);
    await settle();
    assert.equal(reads, readsAfterStop, 'no polling after terminal confirmation');
    assert.equal(get('[data-act="concurrency-stop"]'), null);
    assert.match(get('.sh-ssot-meta').textContent, /Stopped/);
    assert.notEqual(badge(), 'LIVE');
    assert.notEqual(pillBadge(), 'LIVE');
    assert.equal(get('.audit-coverage').textContent, frozenText, 'elapsed time stays frozen');

    // Final terminal snapshot clears awaitingResults and shows accurate outstanding counts.
    const endIso = new Date(Date.parse(startIso) + 244000).toISOString();
    snap(w, snapshot({
      run: { id: id2, state: 'stopped', start: startIso, end: endIso, batch: 1, batches: 4, coverage: cov({ reviewedPairs: 1, remainingPairs: 39 }) },
      unjudged: [{ pairId: 'unsafe-write:' + '1'.repeat(16), cause: 'invalid_output' }],
      open: [finding('unsafe-write', 'Corrupts state', 1, false)],
      dismissed: [], filed: [],
    }));
    assert.match(get('.audit-coverage-meta').textContent, /(?:^|·)4 min$/);
    assert.match(get('.audit-coverage-line').textContent, /Reviewed 1 of 40 pairs\. 39 remaining/);
    assert.match(get('.audit-coverage-cause').textContent, /1 invalid output\./);
    assert.match(get('.sh-pane-concurrency .vfy-kpis').textContent, /Open Verified.*1/);
    assert.equal(refreshes.length, 1, 'terminal refresh fires only once');
    assert.ok(pendingRead, 'pre-stop read was held open before Stop aborted it');

    // Bug it catches (#4962 E2): a late running snapshot arriving after final stopped results
    // must not drop invalid outputs or replace stored open findings with the older response.
    const finalText = get('.audit-coverage').textContent;
    snap(w, snapshot({ run: { ...runningRun, batch: 2 }, unjudged: [], open: [] }));
    assert.equal(get('.audit-coverage').textContent, finalText);
    assert.match(get('.sh-pane-concurrency .vfy-kpis').textContent, /Open Verified.*1/);
    assert.match(finalText, /Stopped/);
    assert.notEqual(badge(), 'LIVE');

    // Bug it catches (F7): switching to All projects clears inst.ui.cur; returning while a late running
    // snapshot is cached must still preserve final invalid outputs and stored open findings.
    const twoLate = twoProjectSnap({ run: { ...runningRun, batch: 2 }, unjudged: [], open: [] }, { open: [] });
    snap(w, twoLate);
    w.CT_OVERLAYS.setProject('');
    await settle();
    assert.match(get('[data-repo="sample"] .audit-coverage-cause').textContent, /1 invalid output\./);
    w.CT_OVERLAYS.setProject('sample');
    await settle();
    w.sources.at(-1).readyState = 1;
    w.sources.at(-1).emit('open');
    w.sources.at(-1).emit('snapshot', twoLate);
    await settle();
    assert.match(get('.audit-coverage-line').textContent, /Reviewed 1 of 40 pairs\. 39 remaining/);
    assert.match(get('.audit-coverage-cause').textContent, /1 invalid output\./);
    assert.match(get('.sh-pane-concurrency .vfy-kpis').textContent, /Open Verified.*1/);
    assert.notEqual(badge(), 'LIVE');

    // Bug it catches (#4962 E1): starting a new run while the panel still holds the previous
    // ended run's terminal snapshot must not clear the new run's watcher.
    // Bug it catches (#4962 E8): a pending start whose first progress read returns done must keep
    // the terminal response instead of reverting to start wait, and must not be polled again or
    // be replaced by a delayed active snapshot of the previous ended run.
    mode3 = 'done';
    const runBtn = get('[data-act="concurrency-run"]');
    w.reply = { ok: true, status: 200, text: async () => id3 };
    runBtn.click();
    await settle();
    runBtn.click();
    await settle();
    await settle();
    tick(w, 1000);
    await settle();
    assert.equal(reads3, 1, 'new run must be polled despite previous terminal snapshot');
    assert.equal(get('.sh-audit-wait'), null, 'confirmed terminal run must not revert to start wait');
    assert.match(get('.audit-coverage-line').textContent, /No eligible groups found\./);
    assert.equal(get('[data-act="concurrency-run"]').disabled, true);
    assert.equal(get('[data-act="concurrency-run"]').textContent, 'Loading results');
    snap(w, snapshot({ run: { ...runningRun, batch: 2 }, unjudged: [], open: [] }));
    assert.match(get('.audit-coverage-line').textContent, /No eligible groups found\./);
    tick(w, 5000);
    await settle();
    assert.equal(reads3, 1, 'confirmed terminal pending start must not be polled again');
  } finally {
    w.CT_OVERLAYS.refreshHeals = origRefresh;
  }
});

// Bug it catches (#4962): reopening a live run failed to poll, wrong-ID/error responses looked Running,
// Stop stayed stuck after POST refusal, hidden tabs kept polling, project switches leaked polling,
// and natural completion without Stop left LIVE or duplicate Stop controls.
test('Concurrency handles reopening, Stop failure, backoff, hidden tabs, project changes, and completion without Stop', async () => {
  const startIso = new Date(Date.UTC(2027, 0, 1, 1, 0, 0)).toISOString();
  const runA = { id: id2, state: 'running', start: startIso, batch: 1, batches: 3, coverage: { scannedFiles: 10, submittedPairs: 5 } };
  const runB = { id: otherId, state: 'running', start: startIso, batch: 1, batches: 2, coverage: { scannedFiles: 8, submittedPairs: 2 } };
  const w = live({ query: '?tab=selfheals&view=audits&audit=concurrency&project=sample' }, twoProjectSnap({ run: runA, open: [] }, { run: runB, open: [] }));
  w.clock = Date.parse(startIso);
  const get = (sel) => w.document.querySelector(sel);
  const badge = () => get('#subribbon [data-sub="audits"] .sub-count').textContent;
  const pillBadge = () => get('.sh-audits-hub [data-audit="concurrency"] .chip').textContent;
  const origFetch = w.fetch;
  const calls = [];
  let responseFor = () => ({ ok: true, json: async () => ({ run: runA }) });
  w.fetch = (url, opts) => {
    if (!String(url).includes('status=progress')) return origFetch.call(w, url, opts);
    calls.push({ url: String(url), at: w.clock });
    return responseFor(String(url), opts);
  };
  const refreshes = [];
  const origRefresh = w.CT_OVERLAYS.refreshHeals;
  w.CT_OVERLAYS.refreshHeals = (repo) => refreshes.push(repo);

  let hidden = false;
  Object.defineProperty(w.document, 'hidden', { configurable: true, get: () => hidden });

  try {
    // 1. Reopened live run polls without a pending start and avoids duplicate in-flight reads.
    let releaseHold;
    responseFor = () => new Promise((resolve) => { releaseHold = resolve; });
    tick(w, 1000);
    tick(w, 1000);
    assert.equal(calls.length, 1, 'no duplicate polling while a read is in flight');
    releaseHold({ ok: true, json: async () => ({ run: runA }) });
    await settle();

    // 2. Temporary read failure shows Status unavailable distinct from Running and backs off (1s -> 2s -> 4s).
    responseFor = () => Promise.resolve({ ok: false, text: async () => 'Host offline' });
    tick(w, 1000);
    await settle();
    assert.match(get('.sh-ssot-running .chip').textContent, /Status unavailable/);
    assert.equal(get('.audit-coverage-title').textContent, 'Status unavailable');
    assert.match(get('.audit-age').textContent, /Status unavailable\. Host offline\./);
    assert.equal(calls.length, 2);
    tick(w, 500);
    assert.equal(calls.length, 2, 'respects 1s backoff after first error');
    tick(w, 500);
    await settle();
    assert.equal(calls.length, 3);
    tick(w, 1000);
    assert.equal(calls.length, 3, 'respects 2s backoff after second error');

    // 3. Wrong-ID progress response is rejected and keeps backoff.
    responseFor = () => Promise.resolve({ ok: true, json: async () => ({ run: { ...runA, id: 'aaaaaaaaaaaa', state: 'done' } }) });
    tick(w, 1000);
    await settle();
    assert.equal(calls.length, 4);
    assert.ok(get('[data-act="concurrency-stop"]'), 'wrong-ID terminal response ignored');

    // 4. Valid recovery clears Status unavailable back to Running.
    responseFor = () => Promise.resolve({ ok: true, json: async () => ({ run: runA }) });
    tick(w, 4000);
    await settle();
    assert.equal(calls.length, 5);
    assert.match(get('.sh-ssot-running .chip').textContent, /^Running$/);
    assert.equal(get('.audit-coverage-title').textContent, 'Audit running');

    // 4b. Bug it catches (#4962 E5): a slow read failure must back off from failure time, not request start.
    // After 5 polls, the steady-state interval is 5s.
    let rejectSlow;
    responseFor = () => new Promise((_, reject) => { rejectSlow = reject; });
    tick(w, 5000);
    assert.equal(calls.length, 6);
    tick(w, 30000);
    rejectSlow(new w.Error('Slow failure'));
    await settle();
    tick(w, 500);
    assert.equal(calls.length, 6, 'slow failure must still respect backoff after failure time');
    responseFor = () => Promise.resolve({ ok: true, json: async () => ({ run: runA }) });
    tick(w, 500);
    await settle();
    assert.equal(calls.length, 7);

    // 5. Stop POST failure restores Stop audit and shows refusal reason.
    const stopBtn = get('[data-act="concurrency-stop"]');
    w.reply = { ok: false, status: 500, text: async () => 'Stop refused' };
    stopBtn.click();
    stopBtn.click();
    await settle();
    await settle();
    assert.equal(get('[data-act="concurrency-stop"]').disabled, false);
    assert.match(get('.sh-pane-concurrency').textContent, /Not stopped: Stop refused/);

    // 6. Hidden tab suspends polling and returning refreshes immediately once.
    const beforeHide = calls.length;
    hidden = true;
    w.document.dispatchEvent(new w.Event('visibilitychange'));
    tick(w, 30000);
    assert.equal(calls.length, beforeHide, 'hidden tab must not poll');
    hidden = false;
    w.document.dispatchEvent(new w.Event('visibilitychange'));
    await settle();
    assert.equal(calls.length, beforeHide + 1, 'returning to visible tab refreshes immediately');

    // 7. Bug it catches (#4962 E3): switching to All projects must stop polling the previous project.
    w.CT_OVERLAYS.setProject('');
    await settle();
    const beforeAll = calls.length;
    tick(w, 5000);
    assert.equal(calls.length, beforeAll, 'All projects must not poll previous project');
    hidden = true;
    w.document.dispatchEvent(new w.Event('visibilitychange'));
    hidden = false;
    w.document.dispatchEvent(new w.Event('visibilitychange'));
    await settle();
    assert.equal(calls.length, beforeAll, 'visibility return on All projects must not poll previous project');

    // 8. Project change stops polling old project and binds to the new project's live run.
    w.CT_OVERLAYS.setProject('other');
    await settle();
    const beforeOther = calls.length;
    tick(w, 1000);
    await settle();
    assert.equal(calls.length, beforeOther + 1);
    assert.match(calls.at(-1).url, /repo=other.*id=fedcba987654/);

    // 8. Completion without Stop ends polling, clears LIVE, freezes clock, and refreshes once.
    const endIso = new Date(Date.parse(startIso) + 180000).toISOString();
    responseFor = () => Promise.resolve({
      ok: true,
      json: async () => ({ run: { id: otherId, state: 'done', start: startIso, end: endIso, coverage: { scannedFiles: 8, candidateGroupsTotal: 2, handledGroups: 0, includedGroups: 2, reviewedGroups: 2, remainingGroups: 0, reviewedPairs: 2, remainingPairs: 0, submittedPairs: 2, truncated: false } } }),
    });
    tick(w, 1000);
    await settle();
    assert.match(get('.sh-ssot-meta').textContent, /Done/);
    assert.match(get('.audit-coverage-meta').textContent, /(?:^|·)3 min$/);
    assert.equal(get('[data-act="concurrency-stop"]'), null);
    assert.deepEqual(refreshes, ['other']);
    const afterDone = calls.length;
    tick(w, 60000);
    assert.equal(calls.length, afterDone, 'no polling after done');

    // Returning to sample ignores sample's live run only if ended (sample is still running -> LIVE stays accurate).
    w.CT_OVERLAYS.setProject('sample');
    await settle();
    assert.equal(pillBadge(), 'LIVE');
    assert.equal(badge(), 'LIVE');

    // Bug it catches (#4962 E10): a lost Stop reply in Code Audits must hold Stopping and force a status read
    // instead of reporting Not stopped and re-enabling Stop before checking the first request.
    let resolveLostStop;
    const beforeLost = calls.length;
    responseFor = () => new Promise((resolve) => { resolveLostStop = resolve; });
    w.replies = { control: Promise.reject(new w.Error('connection lost')) };
    const sampleStop = get('[data-act="concurrency-stop"]');
    sampleStop.click();
    sampleStop.click();
    await settle();
    await settle();
    assert.equal(calls.length, beforeLost + 1, 'lost Stop reply forces a progress read');
    assert.equal(get('[data-act="concurrency-stop"]').disabled, true, 'Stop stays disabled while checking');
    assert.match(get('[data-act="concurrency-stop"]').textContent, /Stopping/);
    assert.doesNotMatch(get('.sh-pane-concurrency').textContent, /Not stopped/);
    delete w.replies;
    const stoppedEnd = new Date(Date.parse(startIso) + 244000).toISOString();
    resolveLostStop({ ok: true, json: async () => ({ run: { ...runA, state: 'stopped', end: stoppedEnd } }) });
    await settle();
    assert.equal(get('[data-act="concurrency-stop"]'), null, 'confirmed Stop clears button without a second Stop');
    assert.match(get('.sh-ssot-meta').textContent, /Stopped/);
  } finally {
    w.CT_OVERLAYS.refreshHeals = origRefresh;
  }
});

// Bug it catches (#4962): HTTP 502/504 Stop replies let users send Stop again before checking status,
// late snapshots with lower submittedPairs rolled back Review details, All projects showed Running
// after confirmed Stop, stopping a newer run hid an older still-active run, Stop replies polled in a
// hidden pane, and Stop feedback titled a self-finished run as Audit stopped.
test('Concurrency reconciles 502/504 Stop, submittedPairs, All projects, older active run, hidden pane, and done feedback', async () => {
  const cov = (over = {}) => ({
    scannedFiles: 120, candidateGroupsTotal: 40, handledGroups: 0, includedGroups: 40,
    submittedPairs: 40, reviewedGroups: 0, remainingGroups: 40, reviewedPairs: 0, remainingPairs: 40,
    truncated: false, truncationReason: null, ...over,
  });
  const startOld = new Date(Date.UTC(2027, 0, 1, 2, 0, 0)).toISOString();
  const startNew = new Date(Date.UTC(2027, 0, 1, 2, 5, 0)).toISOString();
  const runOld = { id: otherId, state: 'running', start: startOld, batch: 1, batches: 2, coverage: cov({ submittedPairs: 2 }) };
  const runNew = { id: id2, state: 'running', start: startNew, batch: 1, batches: 4, coverage: cov({ submittedPairs: 40 }) };
  const w = live({ query: '?tab=selfheals&view=audits&audit=concurrency&project=sample' }, twoProjectSnap({ run: runNew, open: [] }, { open: [] }));
  w.clock = Date.parse(startNew);
  const get = (sel) => w.document.querySelector(sel);
  const origFetch = w.fetch;
  const calls = [];
  let responseFor = (url) => {
    const idMatch = url.includes(otherId) ? runOld : runNew;
    return Promise.resolve({ ok: true, json: async () => ({ run: idMatch }) });
  };
  w.fetch = (url, opts) => {
    if (!String(url).includes('status=progress')) return origFetch.call(w, url, opts);
    calls.push(String(url));
    return responseFor(String(url), opts);
  };
  const origRefresh = w.CT_OVERLAYS.refreshHeals;
  w.CT_OVERLAYS.refreshHeals = () => {};

  try {
    // 1. Snapshot between wave write and submission with lower submittedPairs must not roll back 40.
    tick(w, 1000);
    await settle();
    assert.match(get('.audit-coverage').textContent, /Submitted this run40/);
    snap(w, twoProjectSnap({ run: { ...runNew, coverage: cov({ submittedPairs: 0 }) }, open: [] }, { open: [] }));
    assert.match(get('.audit-coverage').textContent, /Submitted this run40/);

    // 2. Bug it catches (#4962 E11): HTTP 502 (SSH disconnect) on Stop holds Stopping and forces a progress read.
    // A running read cannot tell whether TERM reached the runner, so Stop must stay disabled until terminal confirmation.
    let resolveRead;
    const before502 = calls.length;
    responseFor = () => new Promise((resolve) => { resolveRead = resolve; });
    w.reply = { ok: false, status: 502, text: async () => 'devbox did not answer' };
    const stopBtn = get('[data-act="concurrency-stop"]');
    stopBtn.click();
    stopBtn.click();
    await settle();
    await settle();
    assert.equal(calls.length, before502 + 1, 'HTTP 502 Stop forces a progress read');
    assert.equal(get('[data-act="concurrency-stop"]').disabled, true);
    assert.match(get('[data-act="concurrency-stop"]').textContent, /Stopping/);
    assert.doesNotMatch(get('.sh-pane-concurrency').textContent, /Not stopped/);
    resolveRead({ ok: true, json: async () => ({ run: runNew }) });
    await settle();
    assert.equal(get('[data-act="concurrency-stop"]').disabled, true, 'running read after lost Stop must not re-enable Stop');
    assert.match(get('[data-act="concurrency-stop"]').textContent, /Stopping/);
    assert.match(get('.audit-age').textContent, /devbox did not answer/);
    const stoppedEnd = new Date(Date.parse(startNew) + 60000).toISOString();
    responseFor = () => Promise.resolve({ ok: true, json: async () => ({ run: { ...runNew, state: 'stopped', end: stoppedEnd } }) });
    tick(w, 1000);
    await settle();
    assert.equal(calls.length, before502 + 2, 'keeps polling after running read following lost Stop');
    assert.equal(get('[data-act="concurrency-stop"]'), null);
    assert.match(get('.sh-ssot-meta').textContent, /Stopped/);

    // 3. All projects shows Stopped (not cached Running) before the refreshed snapshot arrives.
    w.CT_OVERLAYS.setProject('');
    await settle();
    const sampleGrp = get('.sh-ssot-group[data-repo="sample"]');
    assert.ok(sampleGrp);
    assert.match(sampleGrp.querySelector('.sh-section-head').textContent, /Stopped/);
    assert.doesNotMatch(sampleGrp.querySelector('.sh-section-head').textContent, /Running/);

    // 4. After newer run stops, an older still-active run published by the snapshot becomes watched.
    w.CT_OVERLAYS.setProject('sample');
    await settle();
    const src = w.sources.at(-1);
    src.readyState = 1;
    src.emit('open');
    src.emit('snapshot', twoProjectSnap({ run: runOld, open: [] }, { open: [] }));
    const oldStop = get('[data-act="concurrency-stop"]');
    assert.ok(oldStop, 'older still-active run shows Stop');
    assert.equal(oldStop.dataset.key, `stop:sample:${otherId}`);
    assert.equal(get('.sh-audits-hub [data-audit="concurrency"] .chip').textContent, 'LIVE');

    // 5. HTTP 504 (timeout) on Stop holds Stopping, forces a read, and stays disabled on running until confirmed.
    const before504 = calls.length;
    responseFor = () => new Promise((resolve) => { resolveRead = resolve; });
    w.reply = { ok: false, status: 504, text: async () => 'devbox did not finish in time; the change may or may not have been made' };
    oldStop.click();
    oldStop.click();
    await settle();
    await settle();
    assert.equal(calls.length, before504 + 1, 'HTTP 504 Stop forces a progress read');
    assert.equal(get('[data-act="concurrency-stop"]').disabled, true);
    assert.doesNotMatch(get('.sh-pane-concurrency').textContent, /Not stopped/);
    resolveRead({ ok: true, json: async () => ({ run: runOld }) });
    await settle();
    assert.equal(get('[data-act="concurrency-stop"]').disabled, true, 'running read after HTTP 504 must not re-enable Stop');
    assert.match(get('.audit-age').textContent, /devbox did not finish in time/);

    // 6. Bug it catches (#4962 E13): switching to runHidden while runOld has an unresolved lost Stop
    // must hand off runOld's stop reconciliation instead of dropping its feedback controller.
    const id3 = 'cccccccccccc';
    const runHidden = { id: id3, state: 'running', start: new Date(Date.parse(startNew) + 120000).toISOString(), batch: 1, batches: 2, coverage: cov() };
    const callsBeforeSwitch = calls.length;
    src.emit('snapshot', twoProjectSnap({ run: runHidden, open: [] }, { open: [] }));
    await settle();
    assert.ok(calls.slice(callsBeforeSwitch).some((u) => u.includes(`id=${otherId}`)), 'reconciles old run after new run appears');
    const resolveOldDone = () => Promise.resolve({
      ok: true,
      json: async () => ({ run: { ...runOld, state: 'done', end: new Date(Date.parse(startOld) + 120000).toISOString(),
        coverage: cov({ reviewedPairs: 40, reviewedGroups: 40, remainingPairs: 0, remainingGroups: 0 }) } }),
    });
    responseFor = (url) => url.includes(otherId) ? resolveOldDone() : Promise.resolve({ ok: true, json: async () => ({ run: runHidden }) });
    resolveRead({ ok: true, json: async () => ({ run: runOld }) });
    await settle();
    assert.equal(w.ACT_FEEDBACK.stateOf(`concurrency-audit:sample:stop:${otherId}`).phase, 'run', 'old Stop stays active while old run is running');
    tick(w, 1000);
    await settle();
    const oldFb = w.ACT_FEEDBACK.stateOf(`concurrency-audit:sample:stop:${otherId}`);
    assert.equal(oldFb.phase, 'ok', 'handed-off Stop feedback finishes even after a newer run appears');
    assert.equal(oldFb.doneText, 'Audit finished');
    assert.match(oldFb.okMsg, /Audit ended: done\./);

    // Bug it catches (#4962 E13): Stop reply for runHidden arriving after runFourth is published
    // must not be aborted by redrawing runFourth, and must finish runHidden's feedback controller.
    const id4 = '444444444444';
    const runFourth = { id: id4, state: 'running', start: new Date(Date.parse(startNew) + 180000).toISOString(), batch: 1, batches: 2, coverage: cov() };
    let resolveStopPost;
    w.replies = { control: new Promise((resolve) => { resolveStopPost = resolve; }) };
    const hiddenStop = get('[data-act="concurrency-stop"]');
    assert.equal(hiddenStop.dataset.key, `stop:sample:${id3}`);
    hiddenStop.click();
    hiddenStop.click();
    src.emit('snapshot', twoProjectSnap({ run: runFourth, open: [] }, { open: [] }));
    const abortsE13 = [];
    responseFor = (url, opts) => {
      if (url.includes(id3)) {
        opts?.signal?.addEventListener('abort', () => abortsE13.push(url));
        return Promise.resolve({ ok: true, json: async () => ({ run: { ...runHidden, state: 'stopped', end: new Date(Date.parse(startNew) + 150000).toISOString() } }) });
      }
      return Promise.resolve({ ok: true, json: async () => ({ run: runFourth }) });
    };
    const beforeE13 = calls.length;
    resolveStopPost({ ok: true, status: 200, text: async () => id3 });
    await settle();
    await settle();
    delete w.replies;
    assert.ok(calls.slice(beforeE13).some((u) => u.includes(`id=${id3}`)), 'forces read for stopped older run');
    assert.equal(abortsE13.length, 0, 'redrawing newer run must not abort older run Stop read');
    const fb3 = w.ACT_FEEDBACK.stateOf(`concurrency-audit:sample:stop:${id3}`);
    assert.equal(fb3.phase, 'ok', 'older run Stop feedback must not stay stuck in run');
    assert.equal(get('[data-act="concurrency-stop"]').dataset.key, `stop:sample:${id4}`, 'newer run stays displayed with its Stop');

    // 7. Stop reply arriving after switching to another audit pane must not start a read while hidden.
    let resolveHiddenStopPost;
    w.replies = { control: new Promise((resolve) => { resolveHiddenStopPost = resolve; }) };
    get('[data-act="concurrency-stop"]').click();
    get('[data-act="concurrency-stop"]').click();
    get('.sh-audits-hub [data-audit="ssot"]').click();
    await settle();
    const callsWhileHidden = calls.length;
    resolveHiddenStopPost({ ok: true, status: 200, text: async () => id4 });
    await settle();
    await settle();
    assert.equal(calls.length, callsWhileHidden, 'hidden pane Stop reply must not poll');
    delete w.replies;

    // 8. Returning reconciles immediately; a done run titles Stop feedback Audit finished, not Audit stopped.
    const doneEnd = new Date(Date.parse(startNew) + 240000).toISOString();
    responseFor = () => Promise.resolve({
      ok: true,
      json: async () => ({ run: { ...runFourth, state: 'done', end: doneEnd, coverage: cov({ reviewedPairs: 40, reviewedGroups: 40, remainingPairs: 0, remainingGroups: 0 }) } }),
    });
    get('.sh-audits-hub [data-audit="concurrency"]').click();
    tick(w, 1000);
    await settle();
    assert.equal(calls.length, callsWhileHidden + 1);
    assert.match(calls.at(-1), new RegExp(`id=${id4}`));
    const fb4 = w.ACT_FEEDBACK.stateOf(`concurrency-audit:sample:stop:${id4}`);
    assert.equal(fb4.doneText, 'Audit finished');
    assert.match(fb4.okMsg, /Audit ended: done\./);

    // 9. Bug it catches (#4962 E14): stopping audit A, switching to audit B while A's Stop read is still
    // pending, then switching back to a cached running snapshot of A when B finishes must reuse A's
    // single in-flight read (no duplicate read, no abort) and keep A Stopped once that read returns.
    const idA = 'aaaaaaaaaaaa';
    const idB = 'bbbbbbbbbbbb';
    const startA = new Date(Date.parse(startNew) + 300000).toISOString();
    const startB = new Date(Date.parse(startNew) + 360000).toISOString();
    const endA = new Date(Date.parse(startA) + 90000).toISOString();
    const endB = new Date(Date.parse(startB) + 60000).toISOString();
    const runA = { id: idA, state: 'running', start: startA, batch: 1, batches: 2, coverage: cov({ submittedPairs: 40 }) };
    const runB = { id: idB, state: 'running', start: startB, batch: 1, batches: 1, coverage: cov({ submittedPairs: 10 }) };
    src.emit('snapshot', twoProjectSnap({ run: runA, open: [] }, { open: [] }));
    let resolveStopA;
    const abortsE14 = [];
    let readsA = 0;
    responseFor = (url, opts) => {
      if (url.includes(idA)) {
        readsA += 1;
        opts?.signal?.addEventListener('abort', () => abortsE14.push(readsA));
        return new Promise((resolve) => { resolveStopA = resolve; });
      }
      return Promise.resolve({ ok: true, json: async () => ({ run: runB }) });
    };
    const stopA = get('[data-act="concurrency-stop"]');
    assert.equal(stopA.dataset.key, `stop:sample:${idA}`);
    w.reply = { ok: true, status: 200, text: async () => idA };
    stopA.click();
    stopA.click();
    await settle();
    await settle();
    assert.equal(readsA, 1, 'Stop starts A progress read');

    // Audit B starts (hands off A), finishes, then next snapshot shows cached running A again.
    src.emit('snapshot', twoProjectSnap({ run: runB, open: [] }, { open: [] }));
    await settle();
    assert.equal(readsA, 1, 'handing off A keeps its in-flight Stop read without duplicating');
    src.emit('snapshot', twoProjectSnap({ run: { ...runB, state: 'done', end: endB,
      coverage: cov({ submittedPairs: 10, reviewedPairs: 10, reviewedGroups: 10, remainingPairs: 0, remainingGroups: 0 }) }, open: [] }, { open: [] }));
    src.emit('snapshot', twoProjectSnap({ run: runA, open: [] }, { open: [] }));
    tick(w, 1000);
    await settle();
    assert.equal(readsA, 1, 'returning to A reuses its pending Stop read instead of starting a second one');

    // Handed-off read confirms A stopped; A must stay Stopped with no LIVE badge and no Stop button.
    resolveStopA({ ok: true, json: async () => ({ run: { ...runA, state: 'stopped', end: endA } }) });
    await settle();
    assert.equal(abortsE14.length, 0, 'A Stop read must not be aborted when confirming stopped');
    assert.equal(get('.sh-pane-concurrency [data-act="concurrency-stop"]'), null, 'confirmed stopped A removes Stop button');
    assert.match(get('.sh-pane-concurrency .sh-ssot-meta').textContent, /Stopped/);
    assert.notEqual(get('.sh-audits-hub [data-audit="concurrency"] .chip').textContent, 'LIVE');
    assert.equal(w.ACT_FEEDBACK.stateOf(`concurrency-audit:sample:stop:${idA}`).phase, 'ok');
    src.emit('snapshot', twoProjectSnap({ run: { ...runA, batch: 2 }, open: [] }, { open: [] }));
    assert.equal(get('.sh-pane-concurrency [data-act="concurrency-stop"]'), null, 'late running snapshot must not revive stopped A');
    assert.match(get('.sh-pane-concurrency .sh-ssot-meta').textContent, /Stopped/);
    assert.notEqual(get('.sh-audits-hub [data-audit="concurrency"] .chip').textContent, 'LIVE');

    // 10. Bug it catches (F1): HTTP 502 status read failure for a handed-off Stop must appear on its toast.
    const idT1 = '111111111111', idT2 = '222222222222';
    const startTie = new Date(Date.parse(startNew) + 420000).toISOString();
    const runT1 = { id: idT1, state: 'running', start: startTie, asked: Date.parse(startTie) * 1000 + 100, batch: 1, batches: 2, coverage: cov() };
    const runT2 = { id: idT2, state: 'running', start: startTie, asked: Date.parse(startTie) * 1000 + 200, batch: 1, batches: 2, coverage: cov() };
    src.emit('snapshot', twoProjectSnap({ run: runT1, open: [] }, { open: [] }));
    let t1Fail = true;
    responseFor = (url) => {
      if (url.includes(idT1) && t1Fail) return Promise.resolve({ ok: false, status: 502, text: async () => 'SSH exit 255' });
      return Promise.resolve({ ok: true, json: async () => ({ run: url.includes(idT1) ? runT1 : runT2 }) });
    };
    w.reply = { ok: true, status: 200, text: async () => idT1 };
    const stopT1 = get('[data-act="concurrency-stop"]');
    stopT1.click();
    stopT1.click();
    await settle();
    await settle();
    // Bug it catches (F2): a second audit starting in the same second with higher asked must take over polling and Stop.
    src.emit('snapshot', twoProjectSnap({ run: runT2, open: [] }, { open: [] }));
    await settle();
    assert.equal(get('[data-act="concurrency-stop"]').dataset.key, `stop:sample:${idT2}`);
    const t1Fb = w.ACT_FEEDBACK.stateOf(`concurrency-audit:sample:stop:${idT1}`);
    assert.equal(t1Fb.phase, 'run');
    assert.match(t1Fb.summary, /Status unavailable\. SSH exit 255\./);
    assert.match(t1Fb.toastEl.querySelector('small').textContent, /Status unavailable\. SSH exit 255\./);
    t1Fail = false;
    tick(w, 1000);
    await settle();
    assert.equal(t1Fb.summary, '');

    // 11. Bug it catches (F8): All projects with 1 loaded row and 1 healsMissing row must stop polling.
    const missingSnap = twoProjectSnap({ run: runT2, open: [] }, { open: [] });
    missingSnap.panels.declined.data.heals = [missingSnap.panels.declined.data.heals[0]];
    missingSnap.panels.declined.data.healsMissing = [{ repo: 'other', error: 'other offline' }];
    w.CT_OVERLAYS.setProject('');
    await settle();
    w.sources.at(-1).readyState = 1;
    w.sources.at(-1).emit('open');
    w.sources.at(-1).emit('snapshot', missingSnap);
    await settle();
    const callsAtMissingAll = calls.length;
    tick(w, 10000);
    await settle();
    assert.equal(calls.length, callsAtMissingAll, 'All projects with healsMissing must not poll');

    // Bug it catches (#4962 E2): All projects when a second project has no Self-heals snapshot yet (no healsMissing row) must stop polling.
    const unseededSnap = twoProjectSnap({ run: runT2, open: [] }, { open: [] });
    unseededSnap.panels.declined.data.heals = [unseededSnap.panels.declined.data.heals[0]];
    delete unseededSnap.panels.declined.data.healsMissing;
    w.sources.at(-1).emit('snapshot', unseededSnap);
    await settle();
    tick(w, 10000);
    await settle();
    assert.equal(calls.length, callsAtMissingAll, 'All projects with unseeded second repo must not poll');

    // 12. Bug it catches (#4962 E3): returning to a stopped audit with 201 findings after a late running snapshot
    // must read findingsRev from the saved terminal snapshot so All projects and single view both paginate to #201.
    const id201 = '333333333333';
    const start201 = new Date(Date.parse(startNew) + 600000).toISOString();
    const end201 = new Date(Date.parse(start201) + 60000).toISOString();
    const rows201 = Array.from({ length: 201 }, (_, i) => finding('unsafe-write', 'Corrupts state', i + 1, false));
    const stopped201 = {
      run: { id: id201, state: 'stopped', start: start201, end: end201, batch: 1, batches: 2, coverage: cov({ reviewedPairs: 1, remainingPairs: 39 }) },
      open: rows201.slice(0, 200),
      openTotal: 201,
      findingsRev: 'rev-201',
      dismissed: [],
      filed: [],
    };
    const late201 = {
      run: { id: id201, state: 'running', start: start201, batch: 1, batches: 2, coverage: cov() },
      open: [],
      dismissed: [],
      filed: [],
    };
    const pageCalls = [];
    const prevFetch = w.fetch;
    w.fetch = (url, opts) => {
      const s = String(url);
      if (!s.includes('api/audit-findings?') || s.includes('status=progress')) return prevFetch(url, opts);
      const q = new URL(s, w.location.href).searchParams;
      const page = Number(q.get('page'));
      pageCalls.push({ repo: q.get('repo'), page });
      return Promise.resolve({
        ok: true,
        json: async () => ({
          page,
          revision: 'rev-201',
          total: rows201.length,
          totals: { open: rows201.length, filed: 0, dismissed: 0 },
          rows: rows201.slice((page - 1) * 50, page * 50),
          conditions: { 'Corrupts state': rows201.length },
          signalCounts: {},
        }),
      });
    };
    try {
      w.CT_OVERLAYS.setProject('sample');
      await settle();
      w.sources.at(-1).readyState = 1;
      w.sources.at(-1).emit('open');
      w.sources.at(-1).emit('snapshot', twoProjectSnap(stopped201, { open: [] }));
      await settle();
      const lateSnap201 = twoProjectSnap(late201, { open: [] });
      w.sources.at(-1).emit('snapshot', lateSnap201);
      await settle();
      pageCalls.length = 0;
      w.CT_OVERLAYS.setProject('');
      await settle();
      w.sources.at(-1).readyState = 1;
      w.sources.at(-1).emit('open');
      w.sources.at(-1).emit('snapshot', lateSnap201);
      await settle();
      assert.ok(pageCalls.some((c) => c.repo === 'sample' && c.page === 1), 'All projects fetches page 1 from saved findingsRev');
      assert.match(get('[data-repo="sample"]').textContent, /201 open/);
      assert.match(get('.sh-pane-concurrency .sh-audit-pages').textContent, /1–50 of 201/);
      pageCalls.length = 0;
      w.CT_OVERLAYS.setProject('sample');
      await settle();
      w.sources.at(-1).readyState = 1;
      w.sources.at(-1).emit('open');
      w.sources.at(-1).emit('snapshot', lateSnap201);
      await settle();
      assert.match(get('.sh-pane-concurrency').textContent, /1–50 of 201/);
      for (const expectedRange of ['51–100 of 201', '101–150 of 201', '151–200 of 201', '201–201 of 201']) {
        get('.sh-pane-concurrency .sh-audit-pages button:last-of-type').click();
        await settle();
        assert.match(get('.sh-pane-concurrency').textContent, new RegExp(expectedRange));
      }
      assert.match(get('.sh-pane-concurrency').textContent, /Concurrency unsafe-write 201/);
    } finally {
      w.fetch = prevFetch;
    }
  } finally {
    w.CT_OVERLAYS.refreshHeals = origRefresh;
  }
});

// Bug it catches (#4963): cost-only progress updates must update the cost next to the active model
// without resetting review progress age (.audit-age) or Stop focus, and terminal cost stays visible after refresh.
test('Concurrency audit: cost-only updates keep progress age and focus, and terminal cost stays visible', async () => {
  const start = new Date(Date.parse('2027-01-01T00:00:00Z') - 60000).toISOString();
  const id = 'dddddddddddd';
  const cov = (extra = {}) => ({ scannedFiles: 12, candidateGroupsTotal: 10, handledGroups: 0, includedGroups: 10,
    reviewedGroups: 0, remainingGroups: 10, reviewedPairs: 0, remainingPairs: 10, skipped: {}, truncated: false, ...extra });
  const baseRun = {
    id, state: 'running', start, model: 'claude-sonnet-4-6', batch: 1, batches: 3,
    coverage: cov({ submittedPairs: 10 }),
    cost: { usd: 0.12, state: 'estimated', freshness: 'live', complete: false, estimated: true, pendingCall: false, unpriced: 0, model: 'claude-sonnet-4-6', seq: 2, liveBytes: 100, attempts: 1, completed: 0 },
  };
  const w = live({ query: '?tab=selfheals&view=audits&audit=concurrency&project=sample' }, twoProjectSnap({ run: baseRun, open: [] }, { open: [] }));
  w.DASH_APP.update.setMe({ role: 'admin' });
  const get = (sel) => w.document.querySelector(sel);
  const src = w.sources.at(-1);
  src.readyState = 1;
  src.emit('open');
  const origFetch = w.fetch;
  let nextRun = baseRun;
  let polls = 0;
  w.fetch = (url, opts) => {
    if (!String(url).includes('status=progress')) return origFetch.call(w, url, opts);
    polls += 1;
    return Promise.resolve({ ok: true, json: async () => ({ run: nextRun }) });
  };
  // Model and live cost sit side by side inside .audit-model-cost.
  assert.match(get('.sh-ssot-running .audit-model-cost .audit-cost').textContent, /~\$0\.12 est\./);
  const stopBtn = get('[data-act="concurrency-stop"]');
  stopBtn.focus();
  assert.equal(w.document.activeElement, stopBtn);

  // Advance clock by 30 s with NO review progress change, only higher cost and fallback model change.
  tick(w, 1000);
  await settle();
  tick(w, 30000);
  nextRun = {
    ...baseRun,
    cost: { ...baseRun.cost, seq: 3, liveBytes: 400, usd: 0.45, model: 'claude-opus-4-6' },
  };
  tick(w, 1000);
  await settle();
  assert.equal(polls, 2, 'only normal watcher polls ran');
  assert.match(get('.sh-ssot-running .audit-model-cost .audit-cost').textContent, /~\$0\.45 est\./);
  assert.match(get('.sh-ssot-running .audit-model-cost .audit-model').textContent, /opus/i);
  assert.equal(w.document.activeElement, get('[data-act="concurrency-stop"]'), 'focus stays on Stop');
  assert.match(get('.audit-age').textContent, /No new progress reported for 3[12] s/, 'cost-only update did not reset progress age');

  // Bug it catches (#4963 E6): a delayed Board snapshot with an older cost/model must not roll back the live progress reply.
  const staleSnap = {
    ...baseRun,
    cost: { ...baseRun.cost, seq: 1, liveBytes: 100, usd: 0.12, model: 'claude-sonnet-4-6' },
  };
  src.emit('snapshot', twoProjectSnap({ run: staleSnap, open: [] }, { open: [] }));
  await settle();
  assert.match(get('.sh-ssot-running .audit-model-cost .audit-cost').textContent, /~\$0\.45 est\./);
  assert.match(get('.sh-ssot-running .audit-model-cost .audit-model').textContent, /opus/i);

  // Even when a delayed snapshot carries newer review progress, it keeps the newer cost and model.
  const mixedSnap = {
    ...staleSnap,
    batch: 2,
  };
  src.emit('snapshot', twoProjectSnap({ run: mixedSnap, open: [] }, { open: [] }));
  await settle();
  assert.match(get('.sh-ssot-running .audit-model-cost .audit-cost').textContent, /~\$0\.45 est\./);
  assert.match(get('.sh-ssot-running .audit-model-cost .audit-model').textContent, /opus/i);

  // A same-wave snapshot with a higher seq saved from earlier usage (fewer, equal, or more liveBytes) must not roll back the live cost (F1 / E1 / E6).
  for (const liveBytes of [100, 400, 500]) {
    const lateLowerSnap = {
      ...baseRun,
      cost: { ...baseRun.cost, seq: 4, liveBytes, usd: 0.12, model: 'claude-sonnet-4-6', attempts: 1, completed: 0 },
    };
    src.emit('snapshot', twoProjectSnap({ run: lateLowerSnap, open: [] }, { open: [] }));
    await settle();
    assert.match(get('.sh-ssot-running .audit-model-cost .audit-cost').textContent, /~\$0\.45 est\./);
    assert.match(get('.sh-ssot-running .audit-model-cost .audit-model').textContent, /opus/i);
  }

  // Bug it catches (F2): a delayed Board snapshot from the same wave must not clear a newer usage read error;
  // only a subsequent fresh progress read clears "Usage unavailable".
  nextRun = {
    ...mixedSnap,
    cost: { usd: null, state: 'error', freshness: 'error', complete: false, estimated: false, pendingCall: false, unpriced: 0, error: 'Cannot read usage snapshot dddddddddddd.usage', model: 'claude-opus-4-6', seq: 0 },
  };
  tick(w, 1000);
  await settle();
  assert.match(get('.sh-ssot-running .audit-model-cost .audit-cost').textContent, /^Usage unavailable$/);
  src.emit('snapshot', twoProjectSnap({ run: { ...mixedSnap, cost: { ...baseRun.cost, seq: 3, liveBytes: 400, usd: 0.45, model: 'claude-opus-4-6' } }, open: [] }, { open: [] }));
  await settle();
  assert.match(get('.sh-ssot-running .audit-model-cost .audit-cost').textContent, /^Usage unavailable$/);
  nextRun = {
    ...mixedSnap,
    cost: { ...baseRun.cost, seq: 4, liveBytes: 500, usd: 0.51, model: 'claude-opus-4-6' },
  };
  tick(w, 5000);
  await settle();
  assert.match(get('.sh-ssot-running .audit-model-cost .audit-cost').textContent, /~\$0\.51 est\./);

  // Check wrapping/shrinking CSS declarations at 1280, 660 and 390 px (jsdom performs no layout).
  const style = w.document.createElement('style');
  w.document.head.append(style);
  for (const width of [1280, 660, 390]) {
    resizeTo(w, width, 900);
    style.textContent = cssAt(width);
    const bar = get('.vfy-scanlive');
    const row = get('.sh-pane-audits .vfy-scan-row');
    const box = get('.sh-ssot-running');
    const head = get('.sh-ssot-running .sh-chk-head');
    const wrap = get('.sh-ssot-running .audit-model-cost');
    const modelChip = get('.sh-ssot-running .audit-model.chip');
    const costChip = get('.sh-ssot-running .audit-cost.chip');
    const stop = get('[data-act="concurrency-stop"]');
    assert.equal(w.getComputedStyle(bar).flexWrap, 'wrap', `scanlive wraps at ${width}px`);
    assert.equal(w.getComputedStyle(row).flexWrap, 'wrap', `scan-row wraps at ${width}px`);
    assert.equal(w.getComputedStyle(box).minWidth, '0px', `running box shrinks at ${width}px`);
    assert.equal(w.getComputedStyle(box).maxWidth, '100%', `running box bounded at ${width}px`);
    assert.equal(w.getComputedStyle(head).flexWrap, 'wrap', `chk-head wraps at ${width}px`);
    assert.equal(w.getComputedStyle(head).minWidth, '0px', `chk-head shrinks at ${width}px`);
    assert.equal(w.getComputedStyle(head).maxWidth, '100%', `chk-head bounded at ${width}px`);
    assert.equal(w.getComputedStyle(wrap).flexWrap, 'wrap', `model-cost wraps at ${width}px`);
    assert.equal(w.getComputedStyle(wrap).minWidth, '0px', `model-cost shrinks at ${width}px`);
    assert.equal(w.getComputedStyle(wrap).maxWidth, '100%', `model-cost bounded at ${width}px`);
    for (const [name, el] of [['model', modelChip], ['cost', costChip], ['stop', stop]]) {
      const cs = w.getComputedStyle(el);
      assert.equal(cs.minWidth, '0px', `${name} shrinks at ${width}px`);
      assert.equal(cs.maxWidth, '100%', `${name} bounded at ${width}px`);
      assert.equal(cs.whiteSpace, 'normal', `${name} wraps lines at ${width}px`);
      assert.equal(cs.overflowWrap, 'anywhere', `${name} breaks long tokens at ${width}px`);
    }
  }
  style.remove();

  // Terminal run retains final cost across subsequent snapshots.
  const end = new Date(Date.parse(start) + 95000).toISOString();
  const doneRun = {
    ...baseRun, state: 'done', end,
    coverage: cov({ submittedPairs: 10, reviewedPairs: 10, reviewedGroups: 10, remainingPairs: 0, remainingGroups: 0 }),
    cost: { usd: 0.68, state: 'exact', freshness: 'final', complete: true, estimated: false, pendingCall: false, unpriced: 0, model: 'claude-opus-4-6', seq: 5 },
  };
  src.emit('snapshot', twoProjectSnap({ run: doneRun, open: [] }, { open: [] }));
  await settle();
  assert.match(get('.audit-coverage-meta .audit-cost').textContent, /^\$0\.68$/);
  // Refreshing with the same terminal snapshot keeps the final cost visible.
  src.emit('snapshot', twoProjectSnap({ run: doneRun, open: [] }, { open: [] }));
  await settle();
  assert.match(get('.audit-coverage-meta .audit-cost').textContent, /^\$0\.68$/);

  // Bug it catches (E2): when both the progress read and delayed Board snapshots report that the audit ended,
  // a progress read reporting "Usage unavailable" must not be overwritten by the delayed snapshot's final amount.
  const errId = 'eeeeeeeeeeee';
  const errStart = new Date(Date.parse(start) + 120000).toISOString();
  const errEnd = new Date(Date.parse(errStart) + 30000).toISOString();
  const errActive = {
    ...baseRun, id: errId, start: errStart,
    cost: { usd: 0.68, state: 'exact', freshness: 'final', complete: true, estimated: false, pendingCall: false, unpriced: 0, model: 'claude-opus-4-6', seq: 1 },
  };
  nextRun = {
    ...errActive, state: 'done', end: errEnd,
    coverage: cov({ submittedPairs: 10, reviewedPairs: 10, reviewedGroups: 10, remainingPairs: 0, remainingGroups: 0 }),
    cost: { usd: null, state: 'error', freshness: 'error', complete: false, estimated: false, pendingCall: false, unpriced: 0, error: 'Cannot read usage snapshot eeeeeeeeeeee.usage', model: 'claude-opus-4-6', seq: 0 },
  };
  src.emit('snapshot', twoProjectSnap({ run: errActive, open: [] }, { open: [] }));
  await settle();
  tick(w, 1000);
  await settle();
  assert.match(get('.audit-coverage-meta .audit-cost').textContent, /^Usage unavailable$/);
  const delayedEnded = { ...errActive, state: 'done', end: errEnd, coverage: nextRun.coverage };
  src.emit('snapshot', twoProjectSnap({ run: delayedEnded, open: [] }, { open: [] }));
  await settle();
  assert.match(get('.audit-coverage-meta .audit-cost').textContent, /^Usage unavailable$/);
  src.emit('snapshot', twoProjectSnap({ run: delayedEnded, open: [] }, { open: [] }));
  await settle();
  assert.match(get('.audit-coverage-meta .audit-cost').textContent, /^Usage unavailable$/);
});

// Bug it catches (#4972 D1, D2, D3): Run must prepare a read-only preview before any paid dispatch,
// show 48 planned waves for 1885 candidates, never expire on a slow scan (>6s), abort on cancel/Escape,
// refuse blind launch on failed preview, keep Cost unknown distinct from $0, launch once with --preview-id,
// and wrap cleanly at 390, 660 and 1280px.
test('Concurrency preview: 1885 candidates/48 waves, slow scan, cancel, error, zero cost, keyboard and responsive styles', async () => {
  const w = live({ query: '?tab=selfheals&view=concurrency&project=sample' }, snapshot({ open: [] }));
  const get = (sel) => w.document.querySelector(sel);
  const pane = get('.sh-pane-concurrency');
  const run = () => get('[data-act="concurrency-run"]');
  const confirmBox = () => pane.querySelector('.sh-audit-confirm');
  const preview1885 = {
    previewId: '0123456789ab', action: 'concurrency-audit', commit: 'ce81341000000000000000000000000000000000',
    area: null, cli: 'claude', model: 'claude-opus-5-6', effort: 'high', fallbacks: [], skeptic: null,
    coverage: { scannedFiles: 312, handledGroups: 12, remainingCandidates: 1885, remainingGroups: 1885, batchCount: 48, truncated: false },
    cost: { state: 'unknown', usd: null, reason: 'No price is configured for claude-opus-5-6. Cost is unknown.', uncertainty: 'Retries and split rescue can add extra calls.' },
    reused: false,
  };
  let resolveSlow, aborted = false;
  w.previewReply = (_url, signal) => new Promise((resolve) => {
    signal.addEventListener('abort', () => { aborted = true; });
    resolveSlow = resolve;
  });
  // First Enter starts slow preview; no POST /control sent.
  run().focus();
  run().click();
  assert.equal(w.posts.length, 0);
  assert.equal(confirmBox().hidden, false);
  assert.match(confirmBox().textContent, /Preparing preview/);
  // Clicking Run while still loading does not launch.
  run().click();
  assert.equal(w.posts.length, 0);
  // Cancel aborts fetch and returns focus to Run.
  confirmBox().querySelector('button').click();
  assert.equal(aborted, true, 'cancel aborts in-flight preview');
  assert.equal(confirmBox().hidden, true);
  assert.equal(w.document.activeElement, run());
  // Slow preview taking > 6s (ARM_MS) stays open and never expires.
  aborted = false;
  w.previewReply = (_url, signal) => new Promise((resolve) => {
    signal.addEventListener('abort', () => { aborted = true; });
    resolveSlow = resolve;
  });
  run().click();
  const loadingCancel = confirmBox().querySelector('button');
  loadingCancel.focus();
  assert.equal(w.document.activeElement, loadingCancel, 'Cancel receives keyboard focus while loading');
  advance(w, 8000);
  await settle();
  assert.equal(confirmBox().hidden, false, 'slow preview must not expire confirmation');
  assert.match(confirmBox().textContent, /8 s/);
  resolveSlow({ ok: true, status: 200, json: async () => preview1885 });
  await settle();
  await settle();
  assert.equal(confirmBox().hidden, false);
  // Bug it catches (#4972 E7): finishing preview while Cancel has focus must restore focus to the new Cancel button
  // so Escape still reaches the confirmation key handler.
  const readyCancel = confirmBox().querySelector('button');
  assert.equal(w.document.activeElement, readyCancel, 'Cancel retains focus when preview finishes');
  assert.match(confirmBox().textContent, /ce81341/);
  assert.match(confirmBox().textContent, /312/);
  assert.match(confirmBox().textContent, /12 groups/);
  assert.match(confirmBox().textContent, /1,885/);
  assert.match(confirmBox().textContent, /48 waves/);
  assert.match(confirmBox().textContent, /Cost unknown/);
  assert.doesNotMatch(confirmBox().textContent, /\$0\.00/);
  assert.match(confirmBox().textContent, /Retries and split rescue/);
  // Check responsive wrap rules at 390, 660, 1280px.
  const style = w.document.createElement('style');
  w.document.head.append(style);
  for (const width of [1280, 660, 390]) {
    style.textContent = cssAt(width);
    assert.equal(w.getComputedStyle(confirmBox()).flexWrap, 'wrap', `confirm wraps at ${width}px`);
    assert.equal(w.getComputedStyle(confirmBox().querySelector('.sh-audit-preview-facts')).flexWrap, 'wrap', `facts wrap at ${width}px`);
  }
  style.remove();
  // Escape from focused Cancel closes preview and returns focus to Run with 0 launches.
  w.document.activeElement.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
  assert.equal(confirmBox().hidden, true);
  assert.equal(w.posts.length, 0);
  assert.equal(w.document.activeElement, run());
  // Failed preparation shows alert and second click retries preview instead of launching blind.
  w.previewReply = { ok: false, status: 502, text: async () => 'scanner crashed' };
  run().click();
  await settle();
  await settle();
  assert.match(confirmBox().textContent, /Preview failed: scanner crashed/);
  assert.equal(w.posts.length, 0);
  // Zero candidates reports $0.00 explicitly.
  w.previewReply = { ok: true, status: 200, json: async () => ({
    ...preview1885, previewId: 'fedcba987654',
    coverage: { scannedFiles: 10, handledGroups: 10, remainingCandidates: 0, remainingGroups: 0, batchCount: 0 },
    cost: { state: 'zero', usd: 0, usdLow: 0, usdHigh: 0, uncertainty: 'No model calls are planned for this scope.' },
  }) };
  run().click();
  await settle();
  await settle();
  assert.match(confirmBox().textContent, /\$0\.00/);
  assert.match(confirmBox().textContent, /0 waves/);
  assert.equal(w.posts.length, 0);
  // Second click on ready preview launches ONCE with --preview-id.
  w.reply = { ok: true, status: 200, text: async () => 'aaaaaaaaaaaa' };
  run().click();
  await settle();
  await settle();
  assert.deepEqual(w.posts.map((p) => p.body), [{ action: 'concurrency-audit', args: ['--preview-id', 'fedcba987654'], repo: 'sample' }]);
});

// Bug it catches (#4975): new start inherited prior run's progress age (0 s beside 5 min 15 s),
// hub pill showed 0 while running, lagging summary (>2 min, including after reload) kept Stop,
// running timer, and 6 old findings instead of reconciling via progress + scoped results (lastScanId),
// or delayed older reads / project switches bled state across runs or projects.
test('Code Audits reconcile live badge, timer, age and lagging summary counts across reload, newer run and project switch', async () => {
  const covOf = (rev, rem, count, over = {}) => ({
    scannedFiles: 90, candidateGroupsTotal: rev + rem, handledGroups: 0, includedGroups: rev + rem,
    submittedPairs: rev + rem, reviewedGroups: rev, remainingGroups: rem, reviewedPairs: rev, remainingPairs: rem,
    findingCount: count, skipped: {}, truncated: false, truncationReason: null, ...over,
  });
  const makeLeak = (n, condition = 'Never released') => ({
    pairId: `unbounded-growth:${String(n).padStart(16, '0')}`, condition, cardN: n, scanId: 'e41533bb0fe9',
    summary: `Leak ${n}`, card: { title: `Fix leak ${n}`, body: `## Cause\nLeak ${n}.\n\n## Design\nFree.\n\n## Done when\n- Freed.` },
  });
  const tStart = Date.UTC(2027, 0, 2, 2, 26, 40);
  const tEnd = tStart + (10 * 60 + 44) * 1000; // 02:37:24Z (10m44s)
  const tLag = Date.UTC(2027, 0, 2, 2, 39, 30); // >2 min after completion
  const oldRunId = 'c48ff5106106';
  const leakRunId = 'e41533bb0fe9';
  const newerRunId = 'f0f0f0f0f0f0';
  const sixFindings = Array.from({ length: 6 }, (_, i) => makeLeak(i + 1));
  const eightFindings = Array.from({ length: 8 }, (_, i) => makeLeak(i + 1, i < 5 ? 'Never released' : 'Grows forever'));
  const makeHubSnap = (sample = {}, other = {}) => {
    const data = full();
    data.panels.machine.data.repos = ['sample', 'other'];
    data.panels.declined.data.heals = [
      { repo: 'sample', entries: [], dropped: [], areas: [], ...sample },
      { repo: 'other', entries: [], dropped: [], areas: [], ...other },
    ];
    return data;
  };

  // D1: Prior active run accumulates 5 min 15 s age; a new start immediately resets age and shows LIVE pill before snapshot flips.
  const w1 = live({ query: '?tab=selfheals&view=audits&audit=ssot&project=sample' },
    makeHubSnap({ ssot: { run: { id: '111111111111', state: 'running', start: new Date(tStart).toISOString(), coverage: covOf(1, 9, 0) }, open: [] } }));
  w1.clock = tStart;
  const get1 = (sel) => w1.document.querySelector(sel);
  const pill1 = () => get1('.sh-audits-hub [data-audit="ssot"] .chip').textContent;
  const origFetch1 = w1.fetch;
  let prog1 = { id: '111111111111', state: 'running', start: new Date(tStart).toISOString(), coverage: covOf(1, 9, 0) };
  w1.fetch = (url, opts) => {
    if (!String(url).includes('status=progress')) return origFetch1.call(w1, url, opts);
    return Promise.resolve({ ok: true, json: async () => ({ run: prog1 }) });
  };
  tick(w1, 5 * 60 * 1000 + 15 * 1000);
  await settle();
  assert.match(get1('.audit-age').textContent, /5 min 15 s/);
  // Stop previous run and flip snapshot to done with 0 open.
  prog1 = { id: '111111111111', state: 'done', start: new Date(tStart).toISOString(), end: new Date(w1.clock).toISOString(), coverage: covOf(10, 0, 0) };
  snap(w1, makeHubSnap({ ssot: { run: prog1, open: [] } }));
  assert.equal(pill1(), '0');
  // Start new run c48ff5106106; snapshot still shows previous done run (0 open).
  const newStartIso = new Date(w1.clock).toISOString();
  w1.clock += 82;
  prog1 = { id: oldRunId, state: 'running', start: newStartIso, coverage: covOf(0, 5, 0) };
  w1.reply = { ok: true, status: 200, text: async () => oldRunId };
  w1.previewReply = { ok: true, status: 200, json: async () => ({
    previewId: 'abcdef012345', commit: '1'.repeat(40), scope: 'All areas',
    coverage: { scannedFiles: 10, handledGroups: 0, remainingCandidates: 5, remainingGroups: 5, batchCount: 1 },
    cost: { state: 'unknown', uncertainty: 'No history yet.' },
  }) };
  const runBtn1 = get1('[data-act="ssot-run"]');
  runBtn1.click();
  await settle();
  await settle();
  runBtn1.click();
  await settle();
  await settle();
  assert.equal(pill1(), 'LIVE', 'pill reads LIVE immediately on new run even while snapshot shows 0');
  assert.equal(get1('#subribbon [data-sub="audits"] .sub-count').textContent, 'LIVE');
  assert.doesNotMatch(get1('.audit-age')?.textContent || '', /5 min 15 s/, 'new start never shows prior run age');
  // Snapshot for c48ff5106106 arrives at 82 ms.
  snap(w1, makeHubSnap({ ssot: { run: prog1, open: [] } }));
  tick(w1, 0);
  await settle();
  assert.equal(get1('.audit-duration').textContent, '0 s');
  assert.doesNotMatch(get1('.audit-age')?.textContent || '', /5 min 15 s/);
  assert.equal(pill1(), 'LIVE');
  // Complete run and confirm pill clears with clock frozen at server end.
  const endNew = new Date(Date.parse(newStartIso) + 95000).toISOString();
  prog1 = { id: oldRunId, state: 'done', start: newStartIso, end: endNew, coverage: covOf(5, 0, 0) };
  snap(w1, makeHubSnap({ ssot: { run: prog1, open: [] } }));
  assert.equal(pill1(), '0');
  assert.match(get1('.audit-coverage-meta').textContent, /(?:^|·)1 min$/);
  w1.clock += 60000;
  tick(w1, 0);
  assert.match(get1('.audit-coverage-meta').textContent, /(?:^|·)1 min$/, 'elapsed stays frozen at server end');

  // D2 & D3: Reopen/reload with stale heals summary (02:39:30, running, 160/175, 6 findings) while server finished at 02:37:24 (10m44s, 175/175, 8 findings).
  const staleSnap = makeHubSnap(
    { leaks: { run: { id: leakRunId, state: 'running', start: new Date(tStart).toISOString(), coverage: covOf(160, 15, 6) }, open: sixFindings, dismissed: [], filed: [] } },
    { leaks: { run: { id: '222222222222', state: 'done', start: new Date(tStart).toISOString(), end: new Date(tEnd).toISOString(), coverage: covOf(1, 0, 1) }, open: [makeLeak(99)], dismissed: [], filed: [] } },
  );
  const w2 = live({ query: '?tab=selfheals&view=audits&audit=leaks&project=sample' }, staleSnap);
  w2.clock = tLag;
  const get2 = (sel) => w2.document.querySelector(sel);
  const all2 = (sel) => Array.from(w2.document.querySelectorAll(sel));
  const pill2 = () => get2('.sh-audits-hub [data-audit="leaks"] .chip').textContent;
  const badge2 = () => get2('#subribbon [data-sub="audits"] .sub-count').textContent;
  const origFetch2 = w2.fetch;
  let openLastScanId = 'old000000000';
  let holdOldOpen = null;
  let openCalls = 0;
  const doneRun = { id: leakRunId, state: 'done', start: new Date(tStart).toISOString(), end: new Date(tEnd).toISOString(), coverage: covOf(175, 0, 8) };
  w2.fetch = async (url, opts) => {
    const u = String(url);
    if (!u.startsWith('api/audit-findings?')) return origFetch2.call(w2, url, opts);
    const q = new URL(u, w2.location.href).searchParams;
    if (q.get('status') === 'progress' && q.get('id') === leakRunId) {
      return { ok: true, json: async () => ({ run: doneRun }) };
    }
    if (q.get('status') === 'progress' && q.get('id') === newerRunId) {
      return { ok: true, json: async () => ({ run: { id: newerRunId, state: 'running', start: new Date(tLag).toISOString(), coverage: covOf(0, 4, 0) } }) };
    }
    if (q.get('status') === 'open') {
      openCalls += 1;
      if (holdOldOpen) {
        const gate = holdOldOpen;
        holdOldOpen = null;
        return gate;
      }
      const cond = q.get('condition');
      const filtered = cond ? eightFindings.filter((f) => f.condition === cond) : eightFindings;
      const condCounts = Object.fromEntries(['Never released', 'Grows forever'].map((c) => [c, eightFindings.filter((f) => f.condition === c).length]));
      return {
        ok: true,
        json: async () => ({
          rows: filtered, total: filtered.length, page: 1, revision: 'a'.repeat(64),
          lastScanId: openLastScanId,
          totals: { open: 8, filed: 0, dismissed: 0 },
          filedCounts: { Filed: 0, Landed: 0, Verified: 0, 'Still present': 0, 'Could not verify': 0 },
          conditions: condCounts,
          signalCounts: { disputed: 0 },
        }),
      };
    }
    return origFetch2.call(w2, url, opts);
  };

  // First progress read discovers done; mismatched lastScanId keeps explicit updating state without relabeling 6 old rows.
  tick(w2, 1000);
  await settle();
  await settle();
  assert.equal(get2('[data-act="leak-stop"]'), null, 'Stop removed once progress confirms Done');
  assert.equal(pill2(), '…', 'pill shows updating while matching counts are unavailable');
  assert.match(get2('.sh-ssot-meta').textContent, /Done/);
  assert.match(get2('.sh-audit-pages').textContent, /Results for this run are not saved yet/);
  assert.equal(all2('.sh-pane-leaks [data-pair]').length, 0, 'old 6 rows are not relabeled as current');

  // Retry once findings.json matches leakRunId: Done, 175/175, 8 findings, frozen 10 min 44 s, pill 8, filters & selection work.
  openLastScanId = leakRunId;
  get2('.sh-audit-pages button').click();
  await settle();
  await settle();
  assert.equal(get2('[data-act="leak-stop"]'), null);
  assert.match(get2('.sh-ssot-meta').textContent, /Done/);
  assert.match(get2('.audit-coverage-title').textContent, /8 findings in this run/);
  assert.match(get2('.audit-coverage-line').textContent, /Reviewed 175 groups\./);
  assert.match(get2('.audit-coverage-details').textContent, /Reviewed175Remaining0/);
  assert.match(get2('.audit-coverage-meta').textContent, /(?:^|·)10 min$/);
  assert.equal(pill2(), '8');
  assert.equal(badge2(), '8');
  assert.doesNotMatch(get2('.sh-pane-leaks').textContent, /Previous audit results/, 'matching lastScanId is not labeled as previous results');
  assert.match(get2('.sh-pane-leaks .vfy-kpis').textContent, /Open Verified.*8/);
  assert.equal(all2('.sh-pane-leaks [data-pair]').length, 8);
  assert.match(get2('.sh-pane-leaks .sh-audit-pages').textContent, /1–8 of 8/);

  // Filter click works even while the lagging running snapshot is still in memory.
  get2('.sh-pane-leaks [data-cond="Grows forever"]').click();
  await settle();
  await settle();
  assert.equal(all2('.sh-pane-leaks [data-pair]').length, 3);
  assert.match(get2('.sh-pane-leaks .sh-audit-pages').textContent, /1–3 of 3/);
  // Selection works on reconciled rows.
  const firstCheck = get2('.sh-pane-leaks [data-pair] input[type="checkbox"]');
  firstCheck.click();
  await settle();
  assert.match(get2('.sh-ssot-bar').textContent, /1 selected/);

  // Delayed stale response from an earlier filter must not overwrite current selection/results.
  let resolveDelayed;
  holdOldOpen = new Promise((resolve) => { resolveDelayed = resolve; });
  get2('.sh-pane-leaks [data-cond="Never released"]').click();
  await settle();
  get2('.sh-pane-leaks [data-cond="all"]').click();
  await settle();
  await settle();
  const callsBeforeDelayed = openCalls;
  resolveDelayed({ ok: true, json: async () => ({ rows: [makeLeak(1)], total: 1, page: 1, revision: 'b'.repeat(64), lastScanId: leakRunId, totals: { open: 1, filed: 0, dismissed: 0 }, conditions: {}, signalCounts: { disputed: 0 } }) });
  await settle();
  assert.equal(openCalls, callsBeforeDelayed);
  assert.equal(all2('.sh-pane-leaks [data-pair]').length, 8);
  assert.equal(pill2(), '8');

  // Late stale running snapshot (freshly parsed object, not same reference) does not regress Done, timer, or 8 findings,
  // and does not block filters or page controls (E1).
  snap(w2, JSON.parse(JSON.stringify(staleSnap)));
  assert.equal(get2('[data-act="leak-stop"]'), null);
  assert.equal(pill2(), '8');
  assert.match(get2('.audit-coverage-meta').textContent, /(?:^|·)10 min$/);
  get2('.sh-pane-leaks [data-cond="Grows forever"]').click();
  await settle();
  await settle();
  assert.equal(all2('.sh-pane-leaks [data-pair]').length, 3, 'filter still works with fresh stale running snapshot');
  assert.match(get2('.sh-pane-leaks .sh-audit-pages').textContent, /1–3 of 3/);
  get2('.sh-pane-leaks [data-cond="all"]').click();
  await settle();
  await settle();
  assert.equal(all2('.sh-pane-leaks [data-pair]').length, 8);

  // Fresh terminal snapshot for the same run with one finding dismissed (8 -> 7) updates both pill and pane (E2),
  // and a subsequent stale running snapshot stays at 7 instead of reverting to 8 or 6.
  const doneSevenSnap = makeHubSnap(
    { leaks: { run: doneRun, open: eightFindings.slice(0, 7), dismissed: [eightFindings[7]], filed: [] } },
    { leaks: { run: { id: '222222222222', state: 'done', start: new Date(tStart).toISOString(), end: new Date(tEnd).toISOString(), coverage: covOf(1, 0, 1) }, open: [makeLeak(99)], dismissed: [], filed: [] } },
  );
  snap(w2, doneSevenSnap);
  assert.equal(pill2(), '7', 'fresh terminal snapshot updates pill to 7');
  assert.equal(all2('.sh-pane-leaks [data-pair]').length, 7, 'cached terminal snapshot must not hide dismissed finding');
  snap(w2, JSON.parse(JSON.stringify(staleSnap)));
  assert.equal(pill2(), '7', 'late stale snapshot keeps updated cached count 7');
  assert.equal(all2('.sh-pane-leaks [data-pair]').length, 7);

  // Project switch isolates state cleanly: other project shows its own 1 open finding (not sample's 7).
  w2.CT_OVERLAYS.setProject('other');
  await settle();
  assert.equal(pill2(), '1');
  assert.equal(all2('.sh-pane-leaks [data-pair]').length, 1);

  // Switch back to sample; a newer run flips pill to LIVE without keeping old run's 7 as current.
  w2.CT_OVERLAYS.setProject('sample');
  await settle();
  assert.equal(pill2(), '7');
  w2.sources.at(-1).readyState = 1;
  w2.sources.at(-1).emit('open');
  w2.sources.at(-1).emit('snapshot', makeHubSnap(
    { leaks: { run: { id: newerRunId, state: 'running', start: new Date(tLag).toISOString(), coverage: covOf(0, 4, 0) }, open: eightFindings.slice(0, 7), dismissed: [], filed: [] } },
    { leaks: { run: { id: '222222222222', state: 'done', start: new Date(tStart).toISOString(), end: new Date(tEnd).toISOString(), coverage: covOf(1, 0, 1) }, open: [makeLeak(99)], dismissed: [], filed: [] } },
  ));
  assert.equal(pill2(), 'LIVE');
  assert.ok(get2('[data-act="leak-stop"]'));
  assert.match(get2('.sh-pane-leaks').textContent, /Previous audit results/);

  // Stopping a new run before its first wave saves (0 reviewed, 0 findings) accepts the previous store
  // while the summary lags instead of locking on Loading results (E3).
  const stoppedEarlyId = '555555555555';
  const stoppedEarlyStart = new Date(tLag + 5000).toISOString();
  const stoppedEarlyEnd = new Date(tLag + 10000).toISOString();
  const w3 = live({ query: '?tab=selfheals&view=audits&audit=leaks&project=sample' }, makeHubSnap(
    { leaks: { run: { id: stoppedEarlyId, state: 'running', start: stoppedEarlyStart, coverage: covOf(0, 5, 0) }, open: sixFindings, dismissed: [], filed: [] } },
  ));
  w3.clock = tLag + 10000;
  const get3 = (sel) => w3.document.querySelector(sel);
  const all3 = (sel) => Array.from(w3.document.querySelectorAll(sel));
  const origFetch3 = w3.fetch;
  w3.fetch = async (url, opts) => {
    const u = String(url);
    if (!u.startsWith('api/audit-findings?')) return origFetch3.call(w3, url, opts);
    const q = new URL(u, w3.location.href).searchParams;
    if (q.get('status') === 'progress' && q.get('id') === stoppedEarlyId) {
      return { ok: true, json: async () => ({ run: { id: stoppedEarlyId, state: 'stopped', storeWritten: false, previousScanToken: 'tok-old-1', start: stoppedEarlyStart, end: stoppedEarlyEnd, coverage: covOf(0, 5, 0) } }) };
    }
    if (q.get('status') === 'open') {
      return {
        ok: true,
        json: async () => ({
          rows: sixFindings, total: 6, page: 1, revision: 'c'.repeat(64),
          lastScanId: 'old000000000',
          lastScanToken: 'tok-old-1',
          totals: { open: 6, filed: 0, dismissed: 0 },
          conditions: { 'Never released': 6 },
          signalCounts: { disputed: 0 },
        }),
      };
    }
    return origFetch3.call(w3, url, opts);
  };
  tick(w3, 1000);
  await settle();
  await settle();
  await settle();
  assert.equal(get3('.sh-ssot-run-btn').disabled, false, 'run button is enabled after stopping before first wave save');
  assert.doesNotMatch(get3('.sh-ssot-run-btn').textContent, /Loading results/);
  assert.match(get3('.sh-ssot-meta').textContent, /Stopped/);
  assert.equal(all3('.sh-pane-leaks [data-pair]').length, 6, 'previous findings stay visible');
  assert.equal(get3('.sh-audits-hub [data-audit="leaks"] .chip').textContent, '6');
  assert.match(get3('.sh-pane-leaks').textContent, /Previous audit results/, 'earlier findings stay labeled as previous results under the stopped run');
  // E1: once the stopped snapshot arrives (and on repeated freshly parsed snapshots), keep Previous audit results.
  const stoppedEarlySnap = makeHubSnap(
    { leaks: { run: { id: stoppedEarlyId, state: 'stopped', start: stoppedEarlyStart, end: stoppedEarlyEnd, coverage: covOf(0, 5, 0) }, open: sixFindings, dismissed: [], filed: [] } },
  );
  snap(w3, stoppedEarlySnap);
  assert.equal(all3('.sh-pane-leaks [data-pair]').length, 6, 'previous findings stay visible after stopped snapshot');
  assert.match(get3('.sh-pane-leaks').textContent, /Previous audit results/, 'stopped snapshot keeps Previous audit results label');
  snap(w3, JSON.parse(JSON.stringify(stoppedEarlySnap)));
  assert.equal(all3('.sh-pane-leaks [data-pair]').length, 6);
  assert.match(get3('.sh-pane-leaks').textContent, /Previous audit results/, 'repeated stopped snapshot keeps Previous audit results label');
  // Non-lagging snapshot confirming store matches this run clears Previous audit results.
  snap(w3, makeHubSnap(
    { leaks: { run: { id: stoppedEarlyId, state: 'stopped', storeWritten: true, previousResults: false, start: stoppedEarlyStart, end: stoppedEarlyEnd, coverage: covOf(0, 5, 0) }, open: sixFindings, dismissed: [], filed: [] } },
  ));
  assert.doesNotMatch(get3('.sh-pane-leaks').textContent, /Previous audit results/, 'matching snapshot previousResults=false clears stale label');

  // F3: reloading in a new tab after the stopped snapshot is available keeps Previous audit results
  // even with no remembered scoped result in memory.
  const w3Reload = live({ query: '?tab=selfheals&view=audits&audit=leaks&project=sample' }, makeHubSnap(
    { leaks: { run: { id: stoppedEarlyId, state: 'stopped', storeWritten: false, previousResults: true, start: stoppedEarlyStart, end: stoppedEarlyEnd, coverage: covOf(0, 5, 0) }, open: sixFindings, dismissed: [], filed: [] } },
  ));
  assert.equal(w3Reload.document.querySelectorAll('.sh-pane-leaks [data-pair]').length, 6);
  assert.match(w3Reload.document.querySelector('.sh-pane-leaks').textContent, /Previous audit results/, 'reloaded stopped snapshot shows Previous audit results');

  // F3: stopped snapshot with previousResults=true arriving before the scoped read resolves keeps the label.
  let resolveSlowOpen;
  const w3Race = live({ query: '?tab=selfheals&view=audits&audit=leaks&project=sample' }, makeHubSnap(
    { leaks: { run: { id: stoppedEarlyId, state: 'running', start: stoppedEarlyStart, coverage: covOf(0, 5, 0) }, open: sixFindings, dismissed: [], filed: [] } },
  ));
  w3Race.clock = tLag + 10000;
  const origFetch3Race = w3Race.fetch;
  w3Race.fetch = async (url, opts) => {
    const u = String(url);
    if (!u.startsWith('api/audit-findings?')) return origFetch3Race.call(w3Race, url, opts);
    const q = new URL(u, w3Race.location.href).searchParams;
    if (q.get('status') === 'progress' && q.get('id') === stoppedEarlyId) {
      return { ok: true, json: async () => ({ run: { id: stoppedEarlyId, state: 'stopped', storeWritten: false, previousScanToken: 'tok-old-1', start: stoppedEarlyStart, end: stoppedEarlyEnd, coverage: covOf(0, 5, 0) } }) };
    }
    if (q.get('status') === 'open') {
      return new Promise((resolve) => { resolveSlowOpen = resolve; });
    }
    return origFetch3Race.call(w3Race, url, opts);
  };
  tick(w3Race, 1000);
  await settle();
  await settle();
  snap(w3Race, makeHubSnap(
    { leaks: { run: { id: stoppedEarlyId, state: 'stopped', storeWritten: false, previousResults: true, start: stoppedEarlyStart, end: stoppedEarlyEnd, coverage: covOf(0, 5, 0) }, open: sixFindings, dismissed: [], filed: [] } },
  ));
  assert.equal(w3Race.document.querySelectorAll('.sh-pane-leaks [data-pair]').length, 6);
  assert.match(w3Race.document.querySelector('.sh-pane-leaks').textContent, /Previous audit results/, 'stopped snapshot before scoped read keeps Previous audit results');
  resolveSlowOpen({ ok: true, json: async () => ({ rows: sixFindings, total: 6, page: 1, revision: 'c'.repeat(64), lastScanId: 'old000000000', lastScanToken: 'tok-old-1', totals: { open: 6, filed: 0, dismissed: 0 }, conditions: { 'Never released': 6 }, signalCounts: { disputed: 0 } }) });
  await settle();

  // F1: stopping a continued SSOT Drift audit before its first save (resumedFrom set, restored reviewedPairs: 1,
  // storeWritten: false) after disjoint area B saved to the shared store (lastScanId = areaBId) accepts area B's
  // store while the summary lags and labels its findings as previous results.
  const resumedStopId = 'aaaaaaaaaaaa';
  const areaBId = '11111111111b';
  const resumedStart = new Date(tLag + 15000).toISOString();
  const resumedEnd = new Date(tLag + 20000).toISOString();
  const ssotFinding = {
    pairId: `diverged-contract:${'1'.padStart(16, '0')}`, condition: 'Diverged contract', cardN: 1, scanId: oldRunId,
    summary: 'Drifted constant', card: { title: 'Unify constant', body: '## Cause\nDrift.\n\n## Design\nShare.\n\n## Done when\n- Shared.' },
  };
  const w6 = live({ query: '?tab=selfheals&view=audits&audit=ssot&project=sample' }, makeHubSnap(
    { ssot: { run: { id: resumedStopId, state: 'running', resumedFrom: oldRunId, start: resumedStart, coverage: covOf(1, 4, 1) }, open: [ssotFinding], dismissed: [], filed: [] } },
  ));
  w6.clock = tLag + 20000;
  const get6 = (sel) => w6.document.querySelector(sel);
  const all6 = (sel) => Array.from(w6.document.querySelectorAll(sel));
  const origFetch6 = w6.fetch;
  w6.fetch = async (url, opts) => {
    const u = String(url);
    if (!u.startsWith('api/audit-findings?')) return origFetch6.call(w6, url, opts);
    const q = new URL(u, w6.location.href).searchParams;
    if (q.get('status') === 'progress' && q.get('id') === resumedStopId) {
      return { ok: true, json: async () => ({ run: { id: resumedStopId, state: 'stopped', resumedFrom: oldRunId, storeWritten: false, previousScanToken: 'tok-areaB-w1', start: resumedStart, end: resumedEnd, coverage: covOf(1, 4, 1) } }) };
    }
    if (q.get('status') === 'open') {
      return {
        ok: true,
        json: async () => ({
          rows: [ssotFinding], total: 1, page: 1, revision: 'd'.repeat(64),
          lastScanId: areaBId,
          lastScanToken: 'tok-areaB-w1',
          totals: { open: 1, filed: 0, dismissed: 0 },
          conditions: { 'Diverged contract': 1 },
          signalCounts: { disputed: 0 },
        }),
      };
    }
    return origFetch6.call(w6, url, opts);
  };
  tick(w6, 1000);
  await settle();
  await settle();
  await settle();
  assert.equal(get6('.sh-ssot-run-btn').disabled, false, 'run button is enabled after stopping a continued audit before first save');
  assert.doesNotMatch(get6('.sh-ssot-run-btn').textContent, /Loading results/);
  assert.match(get6('.sh-ssot-meta').textContent, /Coverage incomplete/);
  assert.match(get6('.audit-coverage-title').textContent, /Stopped with work remaining/);
  assert.equal(all6('.sh-pane-ssot [data-pair]').length, 1, 'previous SSOT finding stays visible');
  assert.equal(get6('.sh-audits-hub [data-audit="ssot"] .chip').textContent, '1');
  assert.match(get6('.sh-pane-ssot').textContent, /Previous audit results/, 'preceding SSOT finding stays labeled as previous results');

  // F2: a continued SSOT Drift audit with zero accepted decisions (0 reviewed, 0 findings, 0 skips) stopped after
  // saving a wave of only unjudged pairs (storeWritten: true) must reject a newer audit's lastScanId while the
  // first tab's summary still lags, in both single-project and All projects views.
  const resumedSavedId = 'bbbbbbbbbbbb';
  const newerOtherTabId = 'cccccccccccc';
  const resumedSavedStart = new Date(tLag + 25000).toISOString();
  const resumedSavedEnd = new Date(tLag + 30000).toISOString();
  const newerFinding = {
    pairId: `diverged-contract:${'2'.padStart(16, '0')}`, condition: 'Diverged contract', cardN: 2, scanId: newerOtherTabId,
    summary: 'Newer tab finding', card: { title: 'Unify newer', body: '## Cause\nNew drift.\n\n## Design\nShare.\n\n## Done when\n- Shared.' },
  };
  const w7LagSnap = makeHubSnap(
    { ssot: { run: { id: resumedSavedId, state: 'running', resumedFrom: oldRunId, start: resumedSavedStart, coverage: covOf(0, 3, 0) }, open: [ssotFinding], dismissed: [], filed: [] } },
    { ssot: { run: { id: 'dddddddddddd', state: 'done', start: new Date(tStart).toISOString(), end: new Date(tEnd).toISOString(), coverage: covOf(1, 0, 0) }, open: [], dismissed: [], filed: [] } },
  );
  const w7 = live({ query: '?tab=selfheals&view=audits&audit=ssot&project=sample' }, w7LagSnap);
  w7.clock = tLag + 30000;
  const get7 = (sel) => w7.document.querySelector(sel);
  const all7 = (sel) => Array.from(w7.document.querySelectorAll(sel));
  const origFetch7 = w7.fetch;
  w7.fetch = async (url, opts) => {
    const u = String(url);
    if (!u.startsWith('api/audit-findings?')) return origFetch7.call(w7, url, opts);
    const q = new URL(u, w7.location.href).searchParams;
    if (q.get('status') === 'progress' && q.get('id') === resumedSavedId) {
      return { ok: true, json: async () => ({ run: { id: resumedSavedId, state: 'stopped', resumedFrom: oldRunId, storeWritten: true, findingCount: 0, skipped: [], start: resumedSavedStart, end: resumedSavedEnd, coverage: covOf(0, 3, 0) } }) };
    }
    if (q.get('status') === 'open') {
      return {
        ok: true,
        json: async () => ({
          rows: [newerFinding], total: 1, page: 1, revision: 'e'.repeat(64),
          lastScanId: newerOtherTabId,
          totals: { open: 1, filed: 0, dismissed: 0 },
          conditions: { 'Diverged contract': 1 },
          signalCounts: { disputed: 0 },
        }),
      };
    }
    return origFetch7.call(w7, url, opts);
  };
  tick(w7, 1000);
  await settle();
  await settle();
  await settle();
  assert.equal(all7('.sh-pane-ssot [data-pair]').length, 0, 'single-project rejects newer scanId on stopped continued run');
  assert.doesNotMatch(get7('.sh-pane-ssot').textContent, /Newer tab finding/);
  assert.match(get7('.sh-audit-pages').textContent, /Results for this run are not saved yet/);
  w7.CT_OVERLAYS.setProject('');
  await settle();
  w7.sources.at(-1).readyState = 1;
  w7.sources.at(-1).emit('open');
  w7.sources.at(-1).emit('snapshot', w7LagSnap);
  await settle();
  await settle();
  await settle();
  assert.equal(all7('.sh-pane-ssot [data-pair]').length, 0, 'All projects rejects newer scanId on stopped continued run');
  assert.doesNotMatch(get7('.sh-pane-ssot').textContent, /Newer tab finding/);
  assert.match(get7('.sh-audit-pages').textContent, /Results for this run are not saved yet/);

  // E2/E4: when the stopped mismatched snapshot arrives (storeWritten: true, storeMismatch: true, no awaitingResults),
  // the Board does not show the newer audit's rows or label them as Previous audit results, keeps the pill on updating,
  // and leaves the Run button enabled (not stuck on Loading results).
  const e2Snap = makeHubSnap(
    { ssot: { run: { id: resumedSavedId, state: 'stopped', resumedFrom: oldRunId, storeWritten: true, storeMismatch: true, findingCount: 0, start: resumedSavedStart, end: resumedSavedEnd, coverage: covOf(0, 3, 0) }, open: [], dismissed: [], filed: [] } },
    { ssot: { run: { id: 'dddddddddddd', state: 'done', start: new Date(tStart).toISOString(), end: new Date(tEnd).toISOString(), coverage: covOf(1, 0, 0) }, open: [], dismissed: [], filed: [] } },
  );
  w7.sources.at(-1).emit('snapshot', e2Snap);
  await settle();
  await settle();
  assert.equal(all7('.sh-pane-ssot [data-pair]').length, 0, 'mismatched stopped snapshot hides newer audit rows in All projects');
  assert.doesNotMatch(get7('.sh-pane-ssot').textContent, /Newer tab finding/);
  assert.doesNotMatch(get7('.sh-pane-ssot').textContent, /Previous audit results/);
  assert.equal(get7('.sh-audits-hub [data-audit="ssot"] .chip').textContent, '…');
  w7.CT_OVERLAYS.setProject('sample');
  await settle();
  await settle();
  assert.equal(all7('.sh-pane-ssot [data-pair]').length, 0, 'mismatched stopped snapshot hides newer audit rows in single-project');
  assert.doesNotMatch(get7('.sh-pane-ssot').textContent, /Newer tab finding/);
  assert.doesNotMatch(get7('.sh-pane-ssot').textContent, /Previous audit results/);
  assert.match(get7('.sh-pane-ssot').textContent, /Another audit wrote the findings store/);
  assert.equal(get7('.sh-ssot-run-btn').disabled, false, 'E4: confirmed stopped storeMismatch snapshot leaves Run button enabled');
  assert.doesNotMatch(get7('.sh-ssot-run-btn').textContent, /Loading results/);
  assert.equal(get7('.sh-audits-hub [data-audit="ssot"] .chip').textContent, '…');

  // E4: reloading in a new tab after a confirmed stopped run's store was overwritten keeps Run enabled.
  const w7Reload = live({ query: '?tab=selfheals&view=audits&audit=ssot&project=sample' }, e2Snap);
  assert.equal(w7Reload.document.querySelector('.sh-ssot-run-btn').disabled, false, 'reloaded storeMismatch leaves Run button enabled');
  assert.doesNotMatch(w7Reload.document.querySelector('.sh-ssot-run-btn').textContent, /Loading results/);
  assert.equal(w7Reload.document.querySelectorAll('.sh-pane-ssot [data-pair]').length, 0);
  assert.doesNotMatch(w7Reload.document.querySelector('.sh-pane-ssot').textContent, /Previous audit results/);
  assert.match(w7Reload.document.querySelector('.sh-pane-ssot').textContent, /Another audit wrote the findings store/);
  assert.equal(w7Reload.document.querySelector('.sh-audits-hub [data-audit="ssot"] .chip').textContent, '…');

  // E1: a continuation stopped before its first save (storeWritten: false, no previousScanToken because a disjoint
  // audit saved while it ran) rejects that newer audit's store token in both single-project and All projects views.
  const e1Id = 'eeeeeeeeeeee';
  const e1NewerBId = 'ffffffffffff';
  const e1Start = new Date(tLag + 35000).toISOString();
  const e1End = new Date(tLag + 40000).toISOString();
  const w8LagSnap = makeHubSnap(
    { ssot: { run: { id: e1Id, state: 'running', resumedFrom: oldRunId, start: e1Start, coverage: covOf(1, 3, 0) }, open: [ssotFinding], dismissed: [], filed: [] } },
    { ssot: { run: { id: 'dddddddddddd', state: 'done', start: new Date(tStart).toISOString(), end: new Date(tEnd).toISOString(), coverage: covOf(1, 0, 0) }, open: [], dismissed: [], filed: [] } },
  );
  const w8 = live({ query: '?tab=selfheals&view=audits&audit=ssot&project=sample' }, w8LagSnap);
  w8.clock = tLag + 40000;
  const get8 = (sel) => w8.document.querySelector(sel);
  const all8 = (sel) => Array.from(w8.document.querySelectorAll(sel));
  const origFetch8 = w8.fetch;
  w8.fetch = async (url, opts) => {
    const u = String(url);
    if (!u.startsWith('api/audit-findings?')) return origFetch8.call(w8, url, opts);
    const q = new URL(u, w8.location.href).searchParams;
    if (q.get('status') === 'progress' && q.get('id') === e1Id) {
      return { ok: true, json: async () => ({ run: { id: e1Id, state: 'stopped', resumedFrom: oldRunId, storeWritten: false, start: e1Start, end: e1End, coverage: covOf(1, 3, 0) } }) };
    }
    if (q.get('status') === 'open') {
      return {
        ok: true,
        json: async () => ({
          rows: [newerFinding], total: 1, page: 1, revision: 'f'.repeat(64),
          lastScanId: e1NewerBId,
          lastScanToken: 'tok-e1-newer',
          totals: { open: 1, filed: 0, dismissed: 0 },
          conditions: { 'Diverged contract': 1 },
          signalCounts: { disputed: 0 },
        }),
      };
    }
    return origFetch8.call(w8, url, opts);
  };
  tick(w8, 1000);
  await settle();
  await settle();
  await settle();
  assert.equal(all8('.sh-pane-ssot [data-pair]').length, 0, 'single-project rejects concurrent/newer scanId on unsaved continuation');
  assert.doesNotMatch(get8('.sh-pane-ssot').textContent, /Newer tab finding/);
  assert.match(get8('.sh-audit-pages').textContent, /Results for this run are not saved yet/);
  w8.CT_OVERLAYS.setProject('');
  await settle();
  w8.sources.at(-1).readyState = 1;
  w8.sources.at(-1).emit('open');
  w8.sources.at(-1).emit('snapshot', w8LagSnap);
  await settle();
  await settle();
  await settle();
  assert.equal(all8('.sh-pane-ssot [data-pair]').length, 0, 'All projects rejects concurrent/newer scanId on unsaved continuation');
  assert.doesNotMatch(get8('.sh-pane-ssot').textContent, /Newer tab finding/);
  assert.match(get8('.sh-audit-pages').textContent, /Results for this run are not saved yet/);

  // E6: area B saved wave 1 before area A continued; A stopped before saving and progress approved B's wave 1 token.
  // When B saves wave 2 (same lastScanId, different lastScanToken) before the scoped read, both single-project
  // and All projects views reject B's wave 2 rows instead of displaying them as Previous audit results.
  const e6Id = '121212121212';
  const e6BId = '343434343434';
  const e6Start = new Date(tLag + 45000).toISOString();
  const e6End = new Date(tLag + 50000).toISOString();
  const w9LagSnap = makeHubSnap(
    { ssot: { run: { id: e6Id, state: 'running', resumedFrom: oldRunId, start: e6Start, coverage: covOf(1, 3, 0) }, open: [ssotFinding], dismissed: [], filed: [] } },
    { ssot: { run: { id: 'dddddddddddd', state: 'done', start: new Date(tStart).toISOString(), end: new Date(tEnd).toISOString(), coverage: covOf(1, 0, 0) }, open: [], dismissed: [], filed: [] } },
  );
  const w9 = live({ query: '?tab=selfheals&view=audits&audit=ssot&project=sample' }, w9LagSnap);
  w9.clock = tLag + 50000;
  const get9 = (sel) => w9.document.querySelector(sel);
  const all9 = (sel) => Array.from(w9.document.querySelectorAll(sel));
  const origFetch9 = w9.fetch;
  w9.fetch = async (url, opts) => {
    const u = String(url);
    if (!u.startsWith('api/audit-findings?')) return origFetch9.call(w9, url, opts);
    const q = new URL(u, w9.location.href).searchParams;
    if (q.get('status') === 'progress' && q.get('id') === e6Id) {
      return { ok: true, json: async () => ({ run: { id: e6Id, state: 'stopped', resumedFrom: oldRunId, storeWritten: false, previousScanToken: 'tok-b-wave1', start: e6Start, end: e6End, coverage: covOf(1, 3, 0) } }) };
    }
    if (q.get('status') === 'open') {
      return {
        ok: true,
        json: async () => ({
          rows: [newerFinding], total: 1, page: 1, revision: '9'.repeat(64),
          lastScanId: e6BId,
          lastScanToken: 'tok-b-wave2',
          totals: { open: 1, filed: 0, dismissed: 0 },
          conditions: { 'Diverged contract': 1 },
          signalCounts: { disputed: 0 },
        }),
      };
    }
    return origFetch9.call(w9, url, opts);
  };
  tick(w9, 1000);
  await settle();
  await settle();
  await settle();
  assert.equal(all9('.sh-pane-ssot [data-pair]').length, 0, 'E6: single-project rejects later wave from same lastScanId');
  assert.doesNotMatch(get9('.sh-pane-ssot').textContent, /Newer tab finding/);
  assert.doesNotMatch(get9('.sh-pane-ssot').textContent, /Previous audit results/);
  assert.match(get9('.sh-audit-pages').textContent, /Results for this run are not saved yet/);
  w9.CT_OVERLAYS.setProject('');
  await settle();
  w9.sources.at(-1).readyState = 1;
  w9.sources.at(-1).emit('open');
  w9.sources.at(-1).emit('snapshot', w9LagSnap);
  await settle();
  await settle();
  await settle();
  assert.equal(all9('.sh-pane-ssot [data-pair]').length, 0, 'E6: All projects rejects later wave from same lastScanId');
  assert.doesNotMatch(get9('.sh-pane-ssot').textContent, /Newer tab finding/);
  assert.doesNotMatch(get9('.sh-pane-ssot').textContent, /Previous audit results/);
  assert.match(get9('.sh-audit-pages').textContent, /Results for this run are not saved yet/);

  // Switching to All projects while scoped progress confirmed a newer run active (and summary still holds
  // the preceding Done run) shows the project row as Running matching its LIVE pill (E4).
  const activeAllId = '666666666666';
  const prevDoneSnap = makeHubSnap(
    { ssot: { run: { id: '444444444444', state: 'done', start: new Date(tStart).toISOString(), end: new Date(tEnd).toISOString(), coverage: covOf(5, 0, 0) }, open: [] } },
    { ssot: { run: { id: '777777777777', state: 'done', start: new Date(tStart).toISOString(), end: new Date(tEnd).toISOString(), coverage: covOf(1, 0, 0) }, open: [] } },
  );
  const w4 = live({ query: '?tab=selfheals&view=audits&audit=ssot&project=sample' }, prevDoneSnap);
  w4.clock = tLag;
  const get4 = (sel) => w4.document.querySelector(sel);
  w4.reply = { ok: true, status: 200, text: async () => activeAllId };
  w4.previewReply = { ok: true, status: 200, json: async () => ({
    previewId: 'fedcba012345', commit: '1'.repeat(40), scope: 'All areas',
    coverage: { scannedFiles: 10, handledGroups: 0, remainingCandidates: 5, remainingGroups: 5, batchCount: 1 },
    cost: { state: 'unknown', uncertainty: 'No history yet.' },
  }) };
  get4('[data-act="ssot-run"]').click();
  await settle();
  await settle();
  get4('[data-act="ssot-run"]').click();
  await settle();
  await settle();
  assert.equal(get4('.sh-audits-hub [data-audit="ssot"] .chip').textContent, 'LIVE');
  w4.CT_OVERLAYS.setProject('');
  await settle();
  w4.sources.at(-1).readyState = 1;
  w4.sources.at(-1).emit('open');
  w4.sources.at(-1).emit('snapshot', prevDoneSnap);
  await settle();
  assert.equal(get4('.sh-audits-hub [data-audit="ssot"] .chip').textContent, 'LIVE');
  assert.doesNotMatch(get4('[data-repo="sample"] .sh-section-head').textContent, /Done/, 'All projects row must not say Done while pill says LIVE');
  assert.match(get4('[data-repo="sample"] .sh-section-head').textContent, /Queued|Running/);

  // Commit Patterns: finishing a scan while summary still holds previous latest.patterns shows updating ellipsis (E5).
  const patPrevId = '888888888888';
  const patNewId = '999999999999';
  const patPrev = { id: patPrevId, start: new Date(tStart).toISOString(), end: new Date(tEnd).toISOString(), patterns: [{ id: 'p1' }, { id: 'p2' }] };
  const patRunning = { id: patNewId, state: 'running', start: new Date(tLag).toISOString(), reviewed: 1, total: 2 };
  const patLagSnap = makeHubSnap({
    patternScan: { running: patRunning, latest: patPrev, patterns: [], tracked: [] },
  });
  const w5 = live({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' }, patLagSnap);
  w5.clock = tLag + 5000;
  const get5 = (sel) => w5.document.querySelector(sel);
  const patPill = () => get5('.sh-audits-hub [data-audit="patterns"] .chip').textContent;
  const origFetch5 = w5.fetch;
  w5.fetch = async (url, opts) => {
    const u = String(url);
    if (u.startsWith('api/audit-findings?') && u.includes('status=progress') && u.includes(`id=${patNewId}`)) {
      return { ok: true, json: async () => ({ run: { id: patNewId, state: 'done', start: new Date(tLag).toISOString(), end: new Date(tLag + 5000).toISOString(), reviewed: 2, total: 2 } }) };
    }
    return origFetch5.call(w5, url, opts);
  };
  assert.equal(patPill(), 'LIVE');
  tick(w5, 1000);
  await settle();
  await settle();
  assert.equal(patPill(), '…', 'Commit Patterns pill shows updating instead of previous latest.patterns count');
  snap(w5, makeHubSnap({
    patternScan: { running: null, latest: { id: patNewId, start: new Date(tLag).toISOString(), end: new Date(tLag + 5000).toISOString(), patterns: [{ id: 'p3' }] }, patterns: [], tracked: [] },
  }));
  assert.equal(patPill(), '1', 'Commit Patterns pill updates once fresh summary arrives');
});
