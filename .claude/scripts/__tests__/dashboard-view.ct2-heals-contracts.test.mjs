// SPDX-License-Identifier: Apache-2.0
// Contract Drift pane in the Code Audits hub (parts/heals-contracts.js, panels/index.js):
// verifies shared registry loading, condition filter chips, Producer and Consumer quotes,
// and that both File held and File & queue submit through the registered contract-audit actions.
import assert from 'node:assert/strict';
import { cases, full, settle } from './dashboard-view.helpers.mjs';
import { live, snap } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const id = '0123456789ab';
const finding = (det, condition, cardN) => ({
  pairId: det + ':' + String(cardN).repeat(16), condition, cardN, scanId: id,
  kind: det === 'cli-flag-drift' ? 'CLI flag' : det === 'payload-key-drift' ? 'JSON payload' : 'Env/config',
  fix: 'ALIGN-CONSUMER',
  summary: `Drift ${det} ${cardN}`,
  mismatch: `Mismatch for ${det}`,
  impact: `Impact for ${det}`,
  producer: { path: `srv/p${cardN}.py`, startLine: 1, endLine: 2, quote: `producer_${cardN} = "ok"` },
  consumer: { path: `web/c${cardN}.py`, startLine: 4, endLine: 4, quote: `consumer_${cardN}()` },
  card: { title: `Align ${det}`, body: `Align both sides.\n\n## Done when\n- Add focused cross-boundary test.` },
});
const snapshot = (contracts) => {
  const data = full();
  data.panels.declined.data.heals = [{ repo: 'sample', entries: [], dropped: [], areas: [], contracts }];
  return data;
};

// Bug it catches: heals-contracts.js missing from DASH_CODE_AUDITS/DASH_PARTS, missing Producer/Consumer quotes,
// broken condition chips, or File held / File & queue missing or submitting under the wrong action prefix.
test('Contract Drift loads from shared registry, shows Producer/Consumer quotes, and routes controls to contract-audit', async () => {
  const w = live({ query: '?tab=selfheals&view=contracts&project=sample' }, snapshot({ open: [] }));
  const get = (selector) => w.document.querySelector(selector);
  const act = (name) => get(`[data-act="contract-${name}"]`);
  const badge = () => get('#subribbon [data-sub="audits"] .sub-count').textContent;
  const pillBadge = () => get('.sh-audits-hub [data-audit="contracts"] .chip').textContent;
  const post = async (name, action, args, reply) => {
    const button = act(name);
    if (reply) {
      w.reply = { ok: true, status: 200, text: async () => reply };
      button.click();
      await settle();
      assert.equal(w.posts.length, 0, name + ' must arm before posting');
    }
    button.click();
    await settle();
    await settle();
    assert.deepEqual(w.posts.splice(0).map(p => p.body), [{ action, args, repo: 'sample' }]);
  };

  // Legacy ?view=contracts resolves into Code Audits hub via shared DASH_CODE_AUDITS registry.
  const u = new URL(w.location.href);
  assert.equal(u.searchParams.get('view'), 'audits');
  assert.equal(u.searchParams.get('audit'), 'contracts');
  assert.equal(get('.sh-audits-hub [data-audit="contracts"]').getAttribute('aria-selected'), 'true');
  assert.equal(get('.sh-pane-contracts').hidden, false);

  await post('run', 'contract-audit', [], id);
  w.ACT_FEEDBACK.clear('contract-audit:sample:start');
  snap(w, snapshot({ run: { id, state: 'running' } }));
  assert.equal(badge(), 'LIVE');
  assert.equal(pillBadge(), 'LIVE');
  await post('stop', 'contract-audit-stop', [id], id);

  const breaks = finding('cli-flag-drift', 'Breaks call', 1);
  const missing = finding('payload-key-drift', 'Missing requirement', 2);
  const incompat = finding('env-name-drift', 'Incompatible response', 3);
  snap(w, snapshot({ run: { id, state: 'done' }, open: [breaks, missing, incompat], filed: [], dismissed: [] }));
  assert.equal(badge(), '3');
  assert.equal(pillBadge(), '3');

  get('.sh-pane-contracts [data-cond="Breaks call"]').click();
  assert.deepEqual(Array.from(w.document.querySelectorAll('.sh-pane-contracts .sh-ssot-row'), el => el.dataset.pair), [breaks.pairId]);
  const detailText = get('.sh-pane-contracts .sh-ssot-detail').textContent;
  assert.match(detailText, /Mismatch: Mismatch for cli-flag-drift/);
  assert.match(detailText, /Impact: Impact for cli-flag-drift/);
  assert.match(detailText, /Producer.*producer_1 = "ok".*Consumer.*consumer_1\(\)/s);

  act('open').click();
  assert.equal(act('file-held').disabled, false);
  assert.equal(act('file-queue').disabled, false);
  await post('file-held', 'contract-file', [id, '--cards', '1', '--prio', 'P1', '--held'], 'Card 1, wave 1: #51');

  get('.sh-pane-contracts [data-cond="Incompatible response"]').click();
  assert.deepEqual(Array.from(w.document.querySelectorAll('.sh-pane-contracts .sh-ssot-row'), el => el.dataset.pair), [incompat.pairId]);
  act('open').click();
  assert.equal(act('file-queue').disabled, false);
  await post('file-queue', 'contract-file', [id, '--cards', '3', '--prio', 'P2', '--queue'], 'Card 3, wave 1: #52');
});

// Bug it catches (#4973): completed runs with zero open findings hid why accepted skips were rejected,
// failed to keep earlier unavailable runs or partial unjudged replies distinct, or leaked reasons across runs.
test('Contract Drift Review details lazily loads paged accepted review skips with keyboard focus and run isolation', async () => {
  const sha1 = 'a'.repeat(40), sha2 = 'b'.repeat(40);
  const r1 = '111111111111', r2 = '222222222222', rOld = '333333333333', rBig = '444444444444';
  const repoUrl = 'https://github.com/o/r';
  const snapWithRepo = (contracts) => {
    const data = snapshot(contracts);
    data.panels.declined.data.heals[0].repoUrl = repoUrl;
    return data;
  };
  const makeRows = (n, tag, sha) => Array.from({ length: n }, (_, i) => ({
    pairId: `payload-key-drift:${i.toString(16).padStart(16, '0')}`,
    reason: i === 0 ? `${tag} reason ${String(i).padStart(3, '0')} (\`conveyor/lib/codeaudit.sh:741\`)` : `${tag} reason ${String(i).padStart(3, '0')}`,
    location: `src/f${i}.py:${i + 1} | fn_${i}`,
    fingerprint: String(i).padStart(64, '0'),
    line: i + 1,
    scanSha: sha,
  }));
  const twoRows = makeRows(2, 'Run1', sha1);
  const bigRows = makeRows(120, 'Big', sha1);
  const calls = [];
  const cov = (reviewed, remaining = 0) => ({
    scannedFiles: 1230, candidateGroupsTotal: reviewed + remaining, handledGroups: 0,
    includedGroups: reviewed + remaining, submittedPairs: reviewed, reviewedGroups: reviewed,
    remainingGroups: remaining, reviewedPairs: reviewed, remainingPairs: remaining,
    truncated: false, skipped: { binary: 5 },
  });
  const baseRun = (rid, sha, acceptedSkips, extra = {}) => ({
    id: rid, state: 'done', start: '2027-01-01T12:00:00Z', end: '2027-01-01T12:00:25Z',
    commit: sha, findingCount: 0, acceptedSkips, ...extra,
  });

  const w = live({ query: '?tab=selfheals&view=contracts&project=sample' }, snapWithRepo({
    run: baseRun(r1, sha1, { available: true, count: 2, runId: r1, sha: sha1, revision: 'rev1' }, { coverage: cov(2) }),
    coverage: cov(2), open: [], filed: [], dismissed: [],
    unjudged: [{ pairId: 'route-drift:9999999999999999', cause: 'no_answer' }],
  }));
  let releaseBigPage3 = null;
  const origFetch = w.fetch;
  w.fetch = async (url, opts) => {
    if (!String(url).includes('api/audit-findings?') || !String(url).includes('status=skips')) return origFetch(url, opts);
    calls.push(String(url));
    const p = new URL('http://local/' + url).searchParams;
    const rid = p.get('id'), sha = p.get('sha'), page = Number(p.get('page'));
    const all = rid === rBig ? bigRows : rid === r1 ? twoRows : makeRows(1, 'Run2', sha2);
    const rows = all.slice((page - 1) * 50, page * 50);
    if (rid === rBig && page === 3) {
      await new Promise((resolve) => { releaseBigPage3 = resolve; });
    }
    return {
      ok: true, status: 200,
      text: async () => '',
      json: async () => ({
        repo: p.get('repo'), audit: p.get('audit'), runId: rid, sha,
        available: true, total: all.length, page, pageSize: 50, revision: rid === rBig ? 'revbig' : 'rev1', rows,
      }),
    };
  };

  const det = () => w.document.querySelector('.sh-pane-contracts details.audit-coverage-details');
  const skipsEl = () => det().querySelector('.audit-coverage-skips');
  // Collapsed by default: zero fetch and zero reasons in DOM.
  assert.equal(det().open, false);
  assert.equal(calls.length, 0);
  assert.match(skipsEl().textContent, /Accepted review skips.*2/);
  assert.doesNotMatch(skipsEl().textContent, /Run1 reason 000/);

  // Open via keyboard-compatible toggle event: loads both reasons with zero open findings and keeps unjudged separate.
  det().querySelector('summary').focus();
  det().open = true;
  det().dispatchEvent(new w.Event('toggle'));
  await settle();
  await settle();
  assert.equal(calls.length, 1);
  assert.match(skipsEl().textContent, /Run1 reason 000/);
  assert.match(skipsEl().textContent, /Run1 reason 001/);
  assert.equal(skipsEl().querySelector('.audit-skip-reason a.notes-at')?.getAttribute('href'),
    `${repoUrl}/blob/${sha1}/conveyor/lib/codeaudit.sh#L741`);
  assert.match(skipsEl().textContent, /src\/f0\.py:1 \| fn_0/);
  assert.match(skipsEl().textContent, /Reply line 1/);
  assert.doesNotMatch(skipsEl().textContent, /\bLine 1\b/);
  assert.doesNotMatch(skipsEl().textContent, /route-drift:9999999999999999/);
  assert.equal(w.document.querySelector('.sh-pane-contracts .state-empty').textContent,
    'Review incomplete: 1 unjudged. No open contract drift findings confirmed yet.');

  // Earlier run without skippedByRun says Unavailable instead of 0.
  snap(w, snapshot({
    run: baseRun(rOld, sha1, { available: false, count: null, runId: rOld, sha: sha1, reason: 'Accepted skip reasons are not recorded for this run.' }, { coverage: cov(2) }),
    coverage: cov(2), open: [], filed: [], dismissed: [],
  }));
  await settle();
  assert.match(skipsEl().textContent, /Unavailable/);
  assert.match(skipsEl().textContent, /not recorded for this run/);
  assert.doesNotMatch(skipsEl().textContent, /Run1 reason 000/);

  // Large 120-skip fixture pages cleanly and keeps focus inside paging bar.
  snap(w, snapshot({
    run: baseRun(rBig, sha1, { available: true, count: 120, runId: rBig, sha: sha1, revision: 'revbig' }, { coverage: cov(120) }),
    coverage: cov(120), open: [], filed: [], dismissed: [],
  }));
  await settle();
  await settle();
  assert.match(skipsEl().textContent, /1–50 of 120/);
  assert.match(skipsEl().textContent, /Big reason 000/);
  const nextBtn = () => skipsEl().querySelectorAll('.sh-audit-pages button')[1];
  nextBtn().focus();
  nextBtn().click();
  await settle();
  await settle();
  assert.match(skipsEl().textContent, /51–100 of 120/);
  assert.ok(skipsEl().querySelector('.sh-audit-pages').contains(w.document.activeElement), 'focus stays in paging bar');
  nextBtn().click();
  await settle();
  // Bug it catches: while page 3 is in flight, paging must not label page 2 rows as 101–150 of 120.
  assert.match(skipsEl().textContent, /51–100 of 120/, 'in-flight paging must keep the displayed page range');
  assert.match(skipsEl().textContent, /Big reason 050/);
  assert.ok(Array.from(skipsEl().querySelectorAll('.sh-audit-pages button')).every((b) => b.disabled));
  releaseBigPage3();
  await settle();
  await settle();
  assert.match(skipsEl().textContent, /101–120 of 120/);
  assert.match(skipsEl().textContent, /Big reason 119/);

  // Switching to a later run clears previous reasons and loads only the new run's reasons.
  snap(w, snapWithRepo({
    run: baseRun(r2, sha2, { available: true, count: 1, runId: r2, sha: sha2, revision: 'rev2' }, { coverage: cov(1) }),
    coverage: cov(1), open: [], filed: [], dismissed: [],
  }));
  await settle();
  await settle();
  assert.match(skipsEl().textContent, /Run2 reason 000/);
  assert.doesNotMatch(skipsEl().textContent, /Big reason/);
  assert.equal(skipsEl().querySelector('.audit-skip-reason a.notes-at')?.getAttribute('href'),
    `${repoUrl}/blob/${sha2}/conveyor/lib/codeaudit.sh#L741`);

  // Focus moved away to Review details summary while Next is in flight must not be stolen when Next resolves.
  const gates = [];
  const baseFetch = w.fetch;
  w.fetch = (url, opts) => {
    if (!String(url).includes('status=skips')) return baseFetch(url, opts);
    const p = new URL('http://local/' + url).searchParams;
    const rid = p.get('id'), sha = p.get('sha'), page = Number(p.get('page'));
    return new Promise((resolve) => {
      gates.push({ rid, sha, page, resolve });
    });
  };
  const rLive = '555555555555';
  const liveRows1 = makeRows(1, 'Wave1', sha1);
  const liveRows2 = makeRows(60, 'Wave2', sha1);
  const mkRes = (rid, sha, page, rows, revision) => ({
    ok: true, status: 200, text: async () => '',
    json: async () => ({
      repo: 'sample', audit: 'contract', runId: rid, sha,
      available: true, total: rows.length, page, pageSize: 50, revision,
      rows: rows.slice((page - 1) * 50, page * 50),
    }),
  });
  // Live wave update while first skip request is in flight triggers the new revision and ignores the stale reply.
  snap(w, snapshot({
    run: baseRun(rLive, sha1, { available: true, count: 1, runId: rLive, sha: sha1, revision: 'w1' }, { state: 'running', coverage: cov(1, 59) }),
    coverage: cov(1, 59), open: [], filed: [], dismissed: [],
  }));
  await settle();
  assert.equal(gates.length, 1);
  snap(w, snapshot({
    run: baseRun(rLive, sha1, { available: true, count: 60, runId: rLive, sha: sha1, revision: 'w2' }, { state: 'running', coverage: cov(60, 0) }),
    coverage: cov(60, 0), open: [], filed: [], dismissed: [],
  }));
  await settle();
  assert.equal(gates.length, 2, 'live revision update must fetch even while earlier revision is in flight');
  gates[0].resolve(mkRes(rLive, sha1, 1, liveRows1, 'w1'));
  await settle();
  gates[1].resolve(mkRes(rLive, sha1, 1, liveRows2, 'w2'));
  await settle();
  await settle();
  assert.match(skipsEl().textContent, /1–50 of 60/);
  assert.match(skipsEl().textContent, /Wave2 reason 000/);
  assert.doesNotMatch(skipsEl().textContent, /Wave1 reason 000/);

  // Clicking Next then moving focus to Review details summary keeps focus on summary after response arrives.
  const sum = det().querySelector('summary');
  nextBtn().focus();
  nextBtn().click();
  await settle();
  assert.equal(gates.length, 3);
  sum.focus();
  assert.equal(w.document.activeElement, sum);
  gates[2].resolve(mkRes(rLive, sha1, 2, liveRows2, 'w2'));
  await settle();
  await settle();
  assert.match(skipsEl().textContent, /51–60 of 60/);
  assert.equal(w.document.activeElement, sum, 'paging response must not steal focus moved to summary');
});
