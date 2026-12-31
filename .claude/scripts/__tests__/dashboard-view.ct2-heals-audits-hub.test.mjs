// SPDX-License-Identifier: Apache-2.0
// Unified Code Audits hub (parts/heals-audits-hub.js, parts/ct-shell-heals.js, parts/ct-shell-rules.js,
// parts/ct-shell-heals-keys.js, parts/heals-codeaudit.js, parts/heals-audit-actions.js; issue 4673):
// verifies 6 subribbon tabs, summed/LIVE badge, pill switching preserving drafts/filters/selections,
// legacy ?view=ssot|fallbacks|guards deep-link redirects, visible search focus on '/', dynamic registry
// extensibility without pool leakage, toast Show routing back to the active scanner, and configurable
// impactLabel plus checked/mismatch/effect callouts (tests-mutation.js *-audit stop routing is in
// dashboard-logic.tests-mutation.test.mjs).
import assert from 'node:assert/strict';
import { cases, full, settle } from './dashboard-view.helpers.mjs';
import { $, live, key, snap } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const RUN = '0123456789ab';

const ssotFinding = (n = 1) => ({
  pairId: `diverged-contract:${String(n).repeat(16)}`, condition: 'Diverged', cardN: n, scanId: RUN,
  kind: 'Helper', summary: `SSOT drift ${n}`,
  canonical: { path: 'src/a.js', startLine: 1, endLine: 2, quote: 'export const X = 1;' },
  copy: { path: 'src/b.js', startLine: 1, endLine: 2, quote: 'export const X = 2;' },
  card: { title: `SSOT card ${n}`, body: 'Use canonical X.' },
});
const fallbackFinding = (n = 1) => ({
  pairId: `swallowed-error:${String(n).repeat(16)}`, condition: 'Hides failure', cardN: n, scanId: RUN,
  kind: 'IO', summary: `Fallback ${n}`, trigger: 'Disk full', hiddenEffect: 'Returns empty',
  site: { path: 'src/io.js', startLine: 4, endLine: 5, quote: 'catch { return ""; }' },
  card: { title: `Fallback card ${n}`, body: 'Surface disk error.' },
});
const guardFinding = (n = 1) => ({
  pairId: `guard-blocks-feature:${String(n).repeat(16)}`, condition: 'Breaks feature', cardN: n, scanId: RUN,
  kind: 'Hook', summary: `Guard ${n}`, trigger: 'Write draft', impact: 'Draft lost',
  guard: { path: 'hook.js', startLine: 2, endLine: 2, quote: 'deny("Write");' },
  conflict: { path: 'save.js', startLine: 8, endLine: 8, quote: 'use("Write");' },
  card: { title: `Guard card ${n}`, body: 'Allow draft save.' },
});

function makeSnap(overrides = {}) {
  const d = full();
  d.panels.declined.data.heals = [{
    repo: 'sample', repoUrl: 'https://github.com/example/sample', days: 30,
    entries: [], dropped: [], areas: [], docs: { areas: [], entries: [] },
    ssot: { run: { id: RUN, state: 'done' }, open: [ssotFinding(1), ssotFinding(2)], dismissed: [], filed: [] },
    fallbacks: { run: { id: RUN, state: 'done' }, open: [fallbackFinding(1)], dismissed: [], filed: [] },
    guards: { run: { id: RUN, state: 'done' }, open: [guardFinding(1)], dismissed: [], filed: [] },
    ...overrides,
  }];
  return d;
}

// Bug it catches (#4673): Self-heals stayed at 8 subribbon tabs, failed to sum open counts across scanners or show
// LIVE when a secondary scanner ran, or rendered Code Audits without matching pill badges and live dots.
test('Code Audits hub: 6 subribbon tabs, summed open count, and LIVE badge with live dot', () => {
  const w = live({ query: '?tab=selfheals&view=audits&project=sample' }, makeSnap());
  const tabs = Array.from(w.document.querySelectorAll('#subribbon [role="tab"]'), (b) => b.dataset.sub);
  assert.deepEqual(tabs, ['areas', 'entries', 'docs', 'audits', 'tools', 'dropped']);
  assert.equal($(w, '#subribbon [data-sub="audits"] .sub-count').textContent, '4');
  assert.equal($(w, '.sh-audits-hub [data-audit="ssot"] .chip').textContent, '2');
  assert.equal($(w, '.sh-audits-hub [data-audit="fallbacks"] .chip').textContent, '1');
  assert.equal($(w, '.sh-audits-hub [data-audit="guards"] .chip').textContent, '1');
  assert.equal($(w, '.sh-audits-hub .sh-audit-dot-live'), null);

  snap(w, makeSnap({
    guards: { run: { id: RUN, state: 'running' }, open: [guardFinding(1)], dismissed: [], filed: [] },
  }));
  assert.equal($(w, '#subribbon [data-sub="audits"] .sub-count').textContent, 'LIVE');
  assert.equal($(w, '.sh-audits-hub [data-audit="guards"] .chip').textContent, 'LIVE');
  assert.ok($(w, '.sh-audits-hub [data-audit="guards"] .sh-audit-dot-live'));
  assert.equal($(w, '.sh-audits-hub [data-audit="ssot"] .sh-audit-dot-live'), null);
});

// Bug it catches (#4673): switching scanner pills unmounted inactive panes or shared UI state, wiping unsaved card
// edits, expanded cards, condition filters, and checkbox selections across scanners.
test('Code Audits hub: switching scanner pills preserves per-scanner drafts, filters, and selections', async () => {
  const w = live({ query: '?tab=selfheals&view=audits&audit=ssot&project=sample' }, makeSnap());
  $(w, '.sh-pane-ssot [data-act="ssot-open"]').click();
  const titleIn = $(w, '.sh-pane-ssot [data-act="ssot-edit-title"]');
  titleIn.value = 'Unsaved SSOT title';
  titleIn.dispatchEvent(new w.Event('input'));
  const check = $(w, '.sh-pane-ssot [data-act="ssot-check"]');
  check.checked = true;
  check.dispatchEvent(new w.Event('change'));

  // Switch to Silent Fallbacks, apply search + condition filter.
  $(w, '.sh-audits-hub [data-audit="fallbacks"]').click();
  await settle();
  assert.equal(new URL(w.location.href).searchParams.get('audit'), 'fallbacks');
  assert.equal($(w, '.sh-pane-ssot').hidden, true);
  assert.equal($(w, '.sh-pane-fallbacks').hidden, false);
  const fbSearch = $(w, '.sh-pane-fallbacks input[type="search"]');
  fbSearch.value = 'Disk full';
  fbSearch.dispatchEvent(new w.Event('input'));
  $(w, '.sh-pane-fallbacks [data-cond="Hides failure"]').click();

  // Switch back to SSOT Drift: draft, expanded editor, and checkbox remain intact.
  $(w, '.sh-audits-hub [data-audit="ssot"]').click();
  await settle();
  assert.equal($(w, '.sh-pane-ssot').hidden, false);
  assert.equal($(w, '.sh-pane-ssot [data-act="ssot-edit-title"]').value, 'Unsaved SSOT title');
  assert.equal($(w, '.sh-pane-ssot [data-act="ssot-check"]').checked, true);

  // Switch back to Silent Fallbacks: search and condition filter remain intact.
  $(w, '.sh-audits-hub [data-audit="fallbacks"]').click();
  await settle();
  assert.equal($(w, '.sh-pane-fallbacks input[type="search"]').value, 'Disk full');
  assert.equal($(w, '.sh-pane-fallbacks [data-cond="Hides failure"]').getAttribute('aria-pressed'), 'true');
});

// Bug it catches (#4673): legacy ?view=ssot|fallbacks|guards links landed on Overview & Areas or dropped the scanner
// key during URL normalization, and pressing '/' focused the first hidden scanner's search input instead of the active one.
test('Code Audits hub: legacy deep links open the matching scanner and / focuses its visible search box', () => {
  for (const scanner of ['ssot', 'fallbacks', 'guards']) {
    const w = live({ query: `?tab=selfheals&view=${scanner}&project=sample` }, makeSnap());
    const u = new URL(w.location.href);
    assert.equal(u.searchParams.get('view'), 'audits', `legacy ?view=${scanner} normalizes to view=audits`);
    assert.equal(u.searchParams.get('audit'), scanner, `legacy ?view=${scanner} sets audit=${scanner}`);
    assert.equal($(w, `.sh-audits-hub [data-audit="${scanner}"]`).getAttribute('aria-selected'), 'true');
    assert.equal($(w, `.sh-pane-${scanner}`).hidden, false);
    key(w, '/');
    assert.equal(w.document.activeElement, $(w, `.sh-pane-${scanner} input[type="search"]`), `/ focuses ${scanner} search`);
  }
});

// Bug it catches (#4673): heals-codeaudit.js hardcoded 'Broken functionality:' instead of cfg.impactLabel (default
// 'Impact:') and omitted f.checked / f.mismatch / f.effect callouts; dynamic scanners failed to mount from the registry.
test('Code Audits hub: dynamically registered scanner renders default Impact, Checked, Mismatch, and Effect callouts', async () => {
  const customCfg = {
    key: 'contracts', prefix: 'contract', title: 'Contract Drift', name: 'contract', subject: 'contract drift',
    lede: 'Compare API producers and consumers.', first: 'Run a contract scan.', judge: 'Model checks contracts.',
    finding: 'drift', left: 'Producer', right: 'Consumer', leftKey: 'site', rightKey: 'caller',
    callouts: true, pairId: /^contract-drift:[0-9a-f]{16}$/,
    conditions: [{ label: 'Mismatch', chip: 'mismatch', tone: 'bad', priority: 'P1' }],
  };
  const d = makeSnap({
    contracts: {
      run: { id: RUN, state: 'done' },
      open: [{
        pairId: 'contract-drift:aaaaaaaaaaaaaaaa', condition: 'Mismatch', cardN: 1, scanId: RUN,
        kind: 'API', summary: 'Response field mismatch',
        impact: 'Client crashes', checked: 'Verified producer schema', mismatch: 'status vs state', effect: 'Silent 500',
        site: { path: 'api.py', startLine: 1, endLine: 1, quote: 'return {"state": "ok"}' },
        card: { title: 'Align contract', body: 'Match status field.' },
      }],
      dismissed: [], filed: [],
    },
  });
  const extra = `
    window.DASH_APP.part('heals-contracts', (deps) => window.DASH_APP.use('heals-codeaudit', { cfg: ${JSON.stringify({ ...customCfg, pairId: undefined })}, deps }));
    window.DASH_APP.codeAudits.push({ key: 'contracts', label: 'Contract Drift', part: 'heals-contracts' });
  `;
  const w = live({ query: '?tab=selfheals&view=audits&audit=contracts&project=sample', extra }, d);
  // Also re-sync via pill click since extra runs after boot()'s initial start() for tests that push at runtime.
  $(w, '.sh-audits-hub [data-audit="contracts"]').click();
  await settle();
  assert.equal($(w, '.sh-pane-contracts').hidden, false);
  const text = $(w, '.sh-pane-contracts .sh-ssot-detail').textContent;
  assert.match(text, /Impact: Client crashes/);
  assert.doesNotMatch(text, /Broken functionality:/);
  assert.match(text, /Checked: Verified producer schema/);
  assert.match(text, /Mismatch: status vs state/);
  assert.match(text, /Effect: Silent 500/);
  assert.equal($(w, '#subribbon [data-sub="audits"] .sub-count').textContent, '5');
});

// Bug it catches (#4673 E1): once Code Audits had been opened, nested .sh-pane-ssot stayed without [hidden] inside
// the hidden .sh-pane-audits, so pressing '/' on Dropped & Harm matched .sh-pane-ssot instead of the active view pane.
test('Code Audits hub: / still focuses Dropped & Harm search after opening Code Audits', async () => {
  const w = live({ query: '?tab=selfheals&view=audits&audit=ssot&project=sample' }, makeSnap({
    dropped: [{
      repo: 'sample', repoUrl: 'https://github.com/example/sample', id: 'd1', area: 'area:board',
      effect: 'self-heals', heal: 'wait', why: 'expired', time: '2026-12-01T00:00:00Z',
      finding: '[P2] src/d1.js:4 stale row', dropped: { why: 'expired', time: '2026-12-02T00:00:00Z' },
    }],
  }));
  $(w, '#subribbon [data-sub="dropped"]').click();
  await settle();
  key(w, '/');
  assert.equal(w.document.activeElement, $(w, '.sh-pane-dropped input[type="search"]'));
});

// Bug it catches (#4673 E2): boot() shared PAGE_LISTS.DASH_CODE_AUDITS by reference across tests, leaking a pushed
// scanner into later tests in the same worker thread.
test('Code Audits hub: mutating window.DASH_APP.codeAudits does not leak to a fresh page', () => {
  const w1 = live({ query: '?tab=selfheals&view=audits&project=sample' }, makeSnap());
  w1.DASH_APP.codeAudits.push({ key: 'phantom', label: 'Phantom', part: 'heals-phantom' });
  const w2 = live({ query: '?tab=selfheals&view=audits&project=sample' }, makeSnap());
  assert.equal(w2.DASH_APP.codeAudits.some((e) => e.key === 'phantom'), false);
  assert.equal($(w2, '.sh-audits-hub [data-audit="phantom"]'), null);
});

// Bug it catches (#4673 E3): switching scanner pills kept data-ct-sub="audits", so ACT_FEEDBACK showed no running
// toast for a hidden scanner and clicking Show left the hidden scanner closed (or failed to return from another tab).
test('Code Audits hub: running toast shows on pill switch and Show opens the right scanner', async () => {
  const w = live({ query: '?tab=selfheals&view=audits&audit=fallbacks&project=sample' }, makeSnap());
  let resolveRun;
  const pending = new Promise((res) => { resolveRun = res; });
  w.fetch = (url) => (String(url).includes('control') ? pending : Promise.resolve({ ok: true, status: 200, text: async () => '' }));

  // Arm and confirm Silent Fallbacks audit start.
  const runBtn = $(w, '.sh-pane-fallbacks [data-act="fallback-run"]');
  runBtn.click();
  $(w, '.sh-pane-fallbacks [data-act="fallback-run"]').click();
  await settle();
  assert.equal($(w, '#toast-stack .toast.run'), null, 'no running toast while Silent Fallbacks is visible');

  // Switch to SSOT Drift: toast appears for hidden Silent Fallbacks action.
  $(w, '.sh-audits-hub [data-audit="ssot"]').click();
  await settle();
  const toast1 = $(w, '#toast-stack .toast.run');
  assert.ok(toast1, 'running toast appears after switching to SSOT Drift pill');
  const showBtn1 = [...toast1.querySelectorAll('button')].find((b) => b.textContent === 'Show');
  assert.ok(showBtn1, 'toast has Show button');
  showBtn1.click();
  await settle();
  assert.equal(new URL(w.location.href).searchParams.get('audit'), 'fallbacks');
  assert.equal($(w, '.sh-pane-fallbacks').hidden, false);
  assert.equal($(w, '.sh-pane-ssot').hidden, true);
  assert.equal($(w, '#toast-stack .toast.run'), null, 'toast clears once Silent Fallbacks is visible again');

  // Switch to SSOT Drift, then leave to Queue; Show navigates back directly to Silent Fallbacks.
  $(w, '.sh-audits-hub [data-audit="ssot"]').click();
  await settle();
  w.CT_OVERLAYS.go('queue', 'board');
  await settle();
  const toast2 = $(w, '#toast-stack .toast.run');
  assert.ok(toast2, 'running toast stays visible on Queue tab');
  [...toast2.querySelectorAll('button')].find((b) => b.textContent === 'Show').click();
  await settle();
  assert.equal(w.document.documentElement.dataset.ctDest, 'selfheals');
  assert.equal(w.document.documentElement.dataset.ctSub, 'audits');
  assert.equal(new URL(w.location.href).searchParams.get('audit'), 'fallbacks');
  assert.equal($(w, '.sh-pane-fallbacks').hidden, false);
  assert.equal($(w, '.sh-pane-ssot').hidden, true);

  resolveRun({ ok: true, status: 200, text: async () => 'aaaaaaaaaaaa' });
  await settle();
});
