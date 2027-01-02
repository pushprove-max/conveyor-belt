// SPDX-License-Identifier: Apache-2.0
// Unified Code Audits hub (parts/heals-audits-hub.js, parts/ct-shell-heals.js, parts/ct-shell-rules.js,
// parts/ct-shell-heals-keys.js, parts/heals-codeaudit.js, parts/heals-audit-actions.js; issue 4673):
// verifies 6 subribbon tabs, summed/LIVE badge, pill switching preserving drafts/filters/selections,
// legacy ?view=ssot|fallbacks|guards deep-link redirects, visible search focus on '/', dynamic registry
// extensibility without pool leakage, toast Show routing back to the active scanner, and configurable
// impactLabel plus checked/mismatch/effect callouts (tests-mutation.js *-audit stop routing is in
// dashboard-logic.tests-mutation.test.mjs).
import assert from 'node:assert/strict';
import { cases, cssAt, full, settle, tick } from './dashboard-view.helpers.mjs';
import { $, live, key, snap, v2, resizeTo, stubAuditProgress } from './dashboard-view.ct2-helpers.mjs';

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

const progressResponse = (filed) => Promise.resolve({ ok: true, json: async () => ({ run: { id: RUN, state: 'done', filed } }) });

test('Late audit pages cannot replace a filter, carry a hidden selection or lose clipped evidence', async () => {
  const w = v2({ query: '?tab=selfheals&view=audits&audit=ssot&project=sample', feed: true });
  const requests = [];
  const fetch = w.fetch;
  w.fetch = (url, opts) => url.startsWith('api/audit-findings?')
    ? new Promise(resolve => requests.push({ url: new URL(url, w.location.href), resolve }))
    : fetch(url, opts);
  stubAuditProgress(w, () => progressResponse({ 1: '#95' }));
  const reply = async (request, data) => {
    request.resolve({ ok: true, json: async () => data });
    await settle();
  };
  const first = ssotFinding(1), last = { ...ssotFinding(2), version: 'a'.repeat(64), previewCut: true };
  const result = { totals: { open: 51, filed: 0, dismissed: 0 }, total: 51, conditions: { Diverged: 51 },
    signalCounts: { disputed: 0 }, page: 1, rows: Array.from({ length: 50 }, (_, i) =>
      ({ ...first, pairId: 'duplicate-helper:' + i.toString(16).padStart(16, '0') })) };
  const pane = sel => $(w, '.sh-pane-ssot ' + sel);
  const style = w.document.createElement('style');
  w.document.head.append(style);
  const size = width => {
    resizeTo(w, width, 900);
    style.textContent = cssAt(width);
  };
  const range = text => {
    for (const width of [1280, 660, 390]) {
      size(width);
      assert.equal(w.getComputedStyle(pane('.sh-audit-pages')).flexWrap, 'wrap');
      assert.ok(pane('.sh-audit-pages').textContent.includes(text), width);
      assert.deepEqual([...pane('.sh-audit-pages').querySelectorAll('button')].map(b => b.textContent), ['Previous', 'Next']);
    }
  };
  snap(w, makeSnap({ ssot: { open: [first], openTotal: 51, findingsRev: 'one' } }));
  assert.match(pane('.sh-audit-pages').textContent, /Loading/);
  await reply(requests.shift(), result);
  range('1–50 of 51');
  pane('[data-act="ssot-pick-all"]').click();
  assert.ok(pane('[data-act="ssot-file-batch"]'));
  pane('.sh-audit-pages button:last-child').click();
  const next = requests.shift();
  assert.equal(next.url.searchParams.get('page'), '2');
  await reply(next, { ...result, rows: [last], page: 2 });
  range('51–51 of 51');
  assert.equal(pane('[data-act="ssot-file-batch"]'), null);
  assert.equal(pane('[data-act="ssot-check"]').checked, false);
  pane('.sh-audit-evidence button').click();
  const detail = requests.shift();
  assert.equal(detail.url.searchParams.get('id'), last.pairId);
  await reply(detail, { finding: { ...last, card: { body: 'b'.repeat(3100) + '<img>tail' } } });
  for (const width of [1280, 660, 390]) {
    size(width);
    assert.equal(w.getComputedStyle(pane('.sh-audit-evidence .why-block')).overflowWrap, 'anywhere');
    assert.match(pane('.sh-audit-evidence').textContent, /<img>tail/);
    assert.equal(pane('.sh-audit-evidence img'), null);
  }
  pane('.sh-audit-pages button').click();
  const stale = requests.shift();
  const search = pane('input[type=search]');
  search.focus();
  search.value = 'late';
  search.dispatchEvent(new w.Event('input'));
  assert.equal(w.document.activeElement, search);
  const filtered = requests.shift();
  assert.equal(filtered.url.searchParams.get('q'), 'late');
  filtered.resolve({ ok: false, text: async () => 'offline' });
  await settle();
  assert.match(pane('.sh-audit-pages').textContent, /offline/);
  pane('.sh-audit-pages button').click();
  await reply(requests.shift(), { ...result, total: 0, rows: [] });
  await reply(stale, result);
  assert.match(pane('.sh-ssot-work').textContent, /No open findings match/);
  assert.equal(pane('[data-pair]'), null);
  // A completed empty page must not steal focus when the next snapshot adds matches.
  pane('input[type=search]').focus();
  snap(w, makeSnap({ ssot: { open: [first, last], findingsRev: 'two' } }));
  await reply(requests.shift(), { ...result, rows: [first, last], total: 2 });
  assert.equal(w.document.activeElement, pane('input[type=search]'));

  // A partial filing refresh must preserve the failed check and retry only that card.
  pane('[data-act="ssot-pick-all"]').click();
  const batch = pane('[data-act="ssot-file-batch"]');
  w.reply = { ok: false, status: 409, text: async () =>
    'Card 1, wave 1: https://github.com/example/sample/issues/95\nconveyor: card 2 failed' };
  batch.click();
  batch.click();
  await settle();
  assert.equal(pane('[data-act="ssot-file-batch"]'), null);
  await reply(requests.shift(), { ...result, rows: [last], total: 1 });
  assert.equal(pane('[data-act="ssot-check"]').checked, true);
  const retry = pane('[data-act="ssot-file-batch"]');
  assert.match(retry.textContent, /Try the 1 again/);
  w.reply = { ok: true, status: 200, text: async () => 'Card 2, wave 1: #96' };
  retry.click();
  await settle();
  assert.equal(w.posts.length, 2);
  assert.deepEqual(w.posts[1].body.args.slice(0, 3), [RUN, '--cards', '2']);
  await reply(requests.shift(), { ...result, rows: [], total: 0 });
  pane('.vfy-tabs button:nth-child(2)').click();
  const filed = requests.shift();
  assert.equal(filed.url.searchParams.get('status'), 'filed');
  $(w, '.sh-audits-hub [data-audit="fallbacks"]').click();
  await reply(filed, result);
  $(w, '.sh-audits-hub [data-audit="ssot"]').click();
  assert.match(pane('.sh-audit-pages').textContent, /Loading/);
  await reply(requests.shift(), { ...result, rows: [last], total: 1 });
  assert.equal(pane('tbody tr').dataset.pair, last.pairId);
  assert.equal(pane('[data-act="ssot-check"]'), null);
});

test('Select all matching freezes 66 findings across pages and queues each once after confirmation', async () => {
  const open = Array.from({ length: 66 }, (_, i) => ({
    ...ssotFinding(i + 1), pairId: 'diverged-contract:' + String(i).padStart(16, '0'),
    scanId: i === 65 ? 'abcdef012345' : RUN,
  }));
  const w = live({ query: '?tab=selfheals&view=audits&audit=ssot&project=sample' }, makeSnap({ ssot: { open } }));
  const pane = sel => $(w, '.sh-pane-ssot ' + sel);
  const act = name => pane(`[data-act="ssot-${name}"]`);
  const count = n => assert.equal(pane('.sh-bar-n').textContent, `${n} selected`);
  act('pick-all').click();
  count(50);
  for (const width of [1280, 660, 390]) {
    resizeTo(w, width, 900);
    assert.equal(act('pick-matching').textContent, 'Select all matching (66)');
  }
  act('pick-matching').click();
  count(66);
  act('check').click();
  pane('.sh-audit-pages button:last-child').click();
  act('check').click();
  count(64);
  pane('.sh-audit-pages button:first-child').click();
  assert.equal(act('check').checked, false);
  act('pick-matching').click();
  act('file-batch').click();
  assert.match(act('file-batch').textContent, /File and queue 66/);
  assert.equal(w.posts.length, 0);
  let ref = 0;
  w.reply = { ok: true, status: 200, text: async () => {
    const nums = w.posts.at(-1).body.args[2];
    return `Batch 1 (cards ${nums}): #${++ref}`;
  } };
  act('file-batch').click();
  await settle();
  const sent = w.posts.flatMap(({ body }) => {
    assert.equal(body.action, 'ssot-file');
    assert.ok(body.args.includes('--queue'));
    const ids = body.args[2].split(',');
    assert.ok(ids.length <= 40);
    return ids.map(n => body.args[0] + ':' + n);
  });
  assert.deepEqual(sent.sort(), open.map(f => f.scanId + ':' + f.cardN).sort());
  assert.match($(w, '#toast-stack').textContent, /66 findings filed in 3 cards · 3 issues/);
});

test('Every source audit queues only visible checks, including the first 50 of 66 Dead Code findings', async () => {
  const w = v2({ query: '?tab=selfheals&view=audits&audit=deadcode&project=sample', feed: true });
  const audits = w.CT_SHELL.auditRegistry().filter(a => a.key !== 'patterns');
  const scans = {};
  for (const { key } of audits) {
    scans[key] = { open: Array.from({ length: key === 'deadcode' ? 66 : 1 }, (_, i) => ({
      ...ssotFinding(i + 1), pairId: 'unreferenced:' + String(i).padStart(16, '0'),
    })) };
  }
  snap(w, makeSnap(scans));
  w.reply = { ok: true, status: 200, text: async () => `Batch 1 (cards ${w.posts.at(-1).body.args[2]}): #31` };
  for (const { key } of audits) {
    $(w, `.sh-audits-hub [data-audit="${key}"]`).click();
    const pane = $(w, '.sh-pane-' + key);
    pane.querySelector('[data-act$="-pick-all"]').click();
    const file = pane.querySelector('[data-act$="-file-batch"]');
    file.click();
    assert.equal(w.posts.length, 0, key);
    file.click();
    await settle();
    const sent = w.posts.splice(0).flatMap(({ body }) => {
      assert.equal(body.action, file.dataset.act.replace('-batch', ''));
      assert.ok(body.args.includes('--queue'), key);
      return body.args[2].split(',').map(Number);
    });
    assert.deepEqual(sent, scans[key].open.slice(0, 50).map(f => f.cardN), key);
  }
});

test('Matching reads beyond 200, skips changed records and never adds arrivals on refresh', async () => {
  const w = v2({ query: '?tab=selfheals&view=audits&audit=ssot&project=sample', feed: true });
  let rows = Array.from({ length: 205 }, (_, i) => ({
    ...ssotFinding(i + 1), version: 'one', pairId: 'diverged-contract:' + String(i).padStart(16, '0'),
  }));
  let revision = 'one';
  const fetch = w.fetch;
  w.fetch = async (url, opts) => {
    if (!url.startsWith('api/audit-findings?')) return fetch(url, opts);
    const q = new URL(url, w.location.href).searchParams;
    assert.equal(q.get('disputed'), 'hide');
    const page = Number(q.get('page'));
    return { ok: true, json: async () => ({ page, revision, total: rows.length, totals: { open: rows.length },
      rows: rows.slice((page - 1) * 50, page * 50), conditions: {}, signalCounts: {} }) };
  };
  const refresh = async () => {
    snap(w, makeSnap({ ssot: { findingsRev: revision, open: rows.slice(0, 200) } }));
    await settle();
  };
  await refresh();
  $(w, '[data-act="ssot-pick-matching"]').click();
  await settle();
  assert.equal($(w, '.sh-pane-ssot .sh-bar-n').textContent, '205 selected');
  revision = 'two';
  rows = [ssotFinding(206), ...rows].map((f, i) => i === 0 || i === 205 ? { ...f, version: revision } : f);
  await refresh();
  assert.equal($(w, '.sh-pane-ssot .sh-bar-n').textContent, '204 selected');
  assert.equal($(w, '[data-act="ssot-check"]').checked, false);
  assert.match($(w, '.sh-pane-ssot').textContent, /1 skipped/);
  const file = $(w, '[data-act="ssot-file-batch"]');
  file.click();
  assert.match(file.textContent, /File and queue 204/);
  w.reply = { ok: true, status: 200, text: async () => {
    const nums = w.posts.at(-1).body.args[2];
    const filed = new Set(nums.split(',').map(Number));
    rows = rows.filter(f => !filed.has(f.cardN));
    return `Batch 1 (cards ${nums}): c${w.posts.length}`;
  } };
  file.click();
  await settle();
  assert.deepEqual(rows.map(f => f.cardN), [206, 205]);
  assert.equal($(w, '[data-act="ssot-file-batch"]'), null);
  assert.equal(w.document.querySelectorAll('.sh-pane-ssot .sh-ssot-row').length, 2);
});

test('Mandatory holds stay separate and a filed issue with a queue error is never refiled', async () => {
  const open = [guardFinding(1), { ...guardFinding(2), forceHeld: true }];
  const w = live({ query: '?tab=selfheals&view=audits&audit=guards&project=sample' }, makeSnap({ guards: { open } }));
  const act = name => $(w, `[data-act="guard-${name}"]`);
  act('pick-matching').click();
  const file = act('file-batch');
  assert.match(file.textContent, /File and queue 1.*1 held/);
  file.click();
  w.reply = { ok: false, status: 409, text: async () => 'Card 1, wave 1: #81\nconveyor: #81 is filed, but could not be queued: release it' };
  file.click();
  await settle();
  assert.match($(w, '#toast-stack').textContent, /#81.*release it/);
  assert.equal(w.posts.length, 1);
  const restoreProgress = stubAuditProgress(w, () => progressResponse({ 1: '#81' }));
  try {
    w.reply = { ok: true, status: 200, text: async () => 'Card 2, wave 1: card c123 queued with no GitHub issue' };
    act('file-batch').click();
    await settle();
    assert.deepEqual(w.posts.map(p => p.body.args.slice(2).join(' ')).sort(), ['1 --prio P1 --queue', '2 --prio P1 --held']);
  } finally {
    restoreProgress();
  }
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

test('Code Audits hub keeps an uncertain start separate from rejection and stale findings without polling or retry', async () => {
  const w = live({ query: '?tab=selfheals&view=audits&audit=ssot&project=sample' }, makeSnap());
  const pane = $(w, '.sh-pane-ssot');
  const run = () => pane.querySelector('[data-act="ssot-run"]');
  const send = async makeReply => {
    run().click();
    await settle();
    w.replies = { control: makeReply() };
    run().click();
    await settle();
    await settle();
  };
  await send(() => Promise.resolve({ ok: false, status: 409, text: async () => 'seat busy' }));
  assert.match(pane.textContent, /seat busy/);
  assert.equal(run().disabled, false);
  await send(() => Promise.reject(new Error('offline')));
  const checks = [], refresh = w.CT_OVERLAYS.refreshHeals;
  w.CT_OVERLAYS.refreshHeals = repo => checks.push(repo);
  try {
    $(w, '.sh-audits-hub [data-audit="guards"]').click();
    assert.equal($(w, '.sh-pane-guards .sh-audit-wait'), null);
    $(w, '.sh-audits-hub [data-audit="ssot"]').click();
    snap(w, makeSnap());
    assert.match(pane.textContent, /Previous audit results/);
    assert.match(pane.textContent, /may have started/);
    assert.equal(run().disabled, true);
    pane.querySelector('.sh-audit-wait button').click();
    tick(w, 300000);
    assert.deepEqual(checks, ['sample']);
    assert.equal(w.posts.length, 2);
    assert.equal(pane.querySelector('.sh-audit-wait button:last-child').hidden, false);
    snap(w, makeSnap({ ssot: { run: { id: 'cccccccccccc', state: 'failed', reason: 'seat unavailable' }, open: [] } }));
    assert.match(pane.textContent, /seat unavailable/);
    assert.equal(run().disabled, false);
  } finally {
    w.CT_OVERLAYS.refreshHeals = refresh;
  }
});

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
    key: 'webhooks', prefix: 'webhook', title: 'Webhook Drift', name: 'webhook', subject: 'webhook drift',
    lede: 'Compare webhook producers and consumers.', first: 'Run a webhook scan.', judge: 'Model checks webhooks.',
    finding: 'drift', left: 'Sender', right: 'Receiver', leftKey: 'site', rightKey: 'caller',
    callouts: true, pairId: /^webhook-drift:[0-9a-f]{16}$/,
    conditions: [{ label: 'Mismatch', chip: 'mismatch', tone: 'bad', priority: 'P1' }],
  };
  const d = makeSnap({
    webhooks: {
      run: { id: RUN, state: 'done' },
      open: [{
        pairId: 'webhook-drift:aaaaaaaaaaaaaaaa', condition: 'Mismatch', cardN: 1, scanId: RUN,
        kind: 'API', summary: 'Response field mismatch',
        impact: 'Client crashes', checked: 'Verified producer schema', mismatch: 'status vs state', effect: 'Silent 500',
        site: { path: 'api.py', startLine: 1, endLine: 1, quote: 'return {"state": "ok"}' },
        card: { title: 'Align webhook', body: 'Match status field.' },
      }],
      dismissed: [], filed: [],
    },
  });
  const extra = `
    window.DASH_APP.part('heals-webhooks', (deps) => window.DASH_APP.use('heals-codeaudit', { cfg: ${JSON.stringify({ ...customCfg, pairId: undefined })}, deps }));
    window.DASH_APP.codeAudits.push({ key: 'webhooks', label: 'Webhook Drift', part: 'heals-webhooks' });
  `;
  const w = live({ query: '?tab=selfheals&view=audits&audit=webhooks&project=sample', extra }, d);
  // Also re-sync via pill click since extra runs after boot()'s initial start() for tests that push at runtime.
  $(w, '.sh-audits-hub [data-audit="webhooks"]').click();
  await settle();
  assert.equal($(w, '.sh-pane-webhooks').hidden, false);
  const text = $(w, '.sh-pane-webhooks .sh-ssot-detail').textContent;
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
  const origFetch = w.fetch;
  w.fetch = (url, opts) => (String(url).includes('control') ? pending : origFetch(url, opts));

  // Arm and confirm Silent Fallbacks audit start.
  const runBtn = $(w, '.sh-pane-fallbacks [data-act="fallback-run"]');
  runBtn.click();
  await settle();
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

// Bug it catches (#4957): Filed & Landed KPI tile showed "Filed & Verified" and "Re-checked automatically after landing"
// for 66 unverified Landed Dead Code fixes across 2 pages, varied with pagination, or omitted verification details.
test('Filed & Landed distinguishes 66 Landed across two pages from Verified, updates on verification, and ignores empty rescans', async () => {
  const landedSha = '1'.repeat(40);
  const verifiedSha = '2'.repeat(40);
  const landedRows = Array.from({ length: 66 }, (_, i) => ({
    pairId: 'unreferenced-symbol:' + String(i).padStart(16, '0'),
    condition: 'Unreferenced',
    status: 'Landed',
    filedIssue: i + 1,
    landedSha,
    site: { path: `src/dead${i}.js`, startLine: 1, endLine: 2, quote: 'export function dead() {}' },
    card: { title: `Remove dead ${i}`, body: 'Delete unused export.' },
    version: 'a'.repeat(64),
  }));
  let rows = landedRows;
  let openRows = [];
  let counts = { Filed: 0, Landed: 66, Verified: 0, 'Still present': 0, 'Could not verify': 0 };
  let revision = 'rev1';
  const w = v2({ query: '?tab=selfheals&view=audits&audit=deadcode&project=sample', feed: true });
  const fetch = w.fetch;
  w.fetch = async (url, opts) => {
    if (!url.startsWith('api/audit-findings?')) return fetch(url, opts);
    const q = new URL(url, w.location.href).searchParams;
    const isOpen = q.get('status') === 'open';
    const src = isOpen ? openRows : rows;
    if (q.has('id')) {
      const finding = src.find((r) => r.pairId === q.get('id'));
      return { ok: true, json: async () => ({ finding }) };
    }
    const page = Number(q.get('page')) || 1;
    return {
      ok: true,
      json: async () => ({
        page, revision, total: src.length,
        totals: { open: openRows.length, filed: rows.length, dismissed: 0 },
        filedCounts: counts,
        conditions: isOpen ? { Unreferenced: openRows.length } : {},
        signalCounts: { disputed: 0 },
        rows: src.slice((page - 1) * 50, page * 50),
      }),
    };
  };
  const pane = (sel) => $(w, '.sh-pane-deadcode ' + sel);
  const filedTile = () => pane('.vfy-kpis .vfy-kpi:nth-child(2)');
  const pushSnap = (runId = RUN, filedSlice = rows.slice(0, 1), openSlice = []) => snap(w, makeSnap({
    deadcode: {
      run: { id: runId, state: 'done', commit: landedSha, findings: [] },
      open: openSlice, dismissed: [], filed: filedSlice, filedTotal: rows.length,
      filedCounts: counts, findingsRev: revision,
    },
  }));

  // Page 1 and page 2 of 66 Landed entries show 66 awaiting verification and 0 verified, with no automatic claim.
  pushSnap();
  pane('.vfy-tabs button:nth-child(2)').click();
  await settle();
  const check66 = () => {
    const t = filedTile();
    assert.equal(t.querySelector('.vfy-label').textContent, 'Filed & Landed');
    assert.equal(t.querySelector('.vfy-kpi-val').textContent, '66');
    assert.equal(t.querySelector('.chip').textContent, '66 awaiting verify');
    assert.ok(t.querySelector('.chip').classList.contains('chip-warn'));
    const sub = t.querySelector('.vfy-kpi-sub').textContent;
    assert.match(sub, /0 filed · 66 landed awaiting verification · 0 verified · 0 still present · 0 could not verify/);
    assert.doesNotMatch(sub, /Re-checked automatically/i);
    assert.equal(t.querySelector('.vfy-kpi-sub code').textContent, 'conveyor.sh deadcode-audit verify');
  };
  check66();
  assert.equal(pane('tbody').querySelectorAll('tr').length, 50);
  pane('.sh-audit-pages button:last-child').click();
  await settle();
  assert.equal(pane('tbody').querySelectorAll('tr').length, 16);
  check66();

  // An empty new completed audit does not change these counts.
  pushSnap('fedcba987654');
  await settle();
  check66();

  // Mixed statuses and a later verification update reflect counts, revision, result, and reason in row and details.
  rows = landedRows.map((r, i) => {
    if (i === 0) return { ...r, status: 'Verified', verifiedSha, verifiedAt: '2026-12-30T12:00:00Z', verifyReason: 'symbol deleted' };
    if (i === 1) return { ...r, status: 'Still present', verifiedSha, verifiedAt: '2026-12-30T12:00:00Z', verifyReason: 'still exported' };
    if (i === 2) return { ...r, status: 'Could not verify', verifiedSha, verifiedAt: '2026-12-30T12:00:00Z', verifyReason: 'parse error' };
    if (i === 3) return { ...r, status: 'Filed', landedSha: null };
    return r;
  });
  counts = { Filed: 1, Landed: 62, Verified: 1, 'Still present': 1, 'Could not verify': 1 };
  revision = 'rev2';
  pushSnap('fedcba987654');
  await settle();
  const tile = filedTile();
  assert.equal(tile.querySelector('.chip').textContent, '1 still present');
  assert.ok(tile.querySelector('.chip').classList.contains('chip-bad'));
  assert.match(tile.querySelector('.vfy-kpi-sub').textContent,
    /1 filed · 62 landed awaiting verification · 1 verified · 1 still present · 1 could not verify/);
  pane('.sh-audit-pages button:first-child').click();
  await settle();
  const firstRow = pane(`tbody tr[data-pair="${rows[0].pairId}"]`);
  assert.match(firstRow.cells[3].textContent, /Verified/);
  assert.match(firstRow.cells[3].textContent, /landed 1111111/);
  assert.match(firstRow.cells[3].textContent, /verified 2222222/);
  assert.match(firstRow.cells[3].textContent, /symbol deleted/);
  firstRow.querySelector('.sh-audit-evidence button').click();
  await settle();
  const evText = firstRow.querySelector('.sh-audit-evidence').textContent;
  assert.match(evText, /Status: Verified/);
  assert.match(evText, new RegExp(`Verified revision: ${verifiedSha}`));
  assert.match(evText, /Verification reason: symbol deleted/);

  const unvRow = pane(`tbody tr[data-pair="${rows[2].pairId}"]`);
  assert.match(unvRow.cells[3].textContent, /checked 2222222/);
  assert.doesNotMatch(unvRow.cells[3].textContent, /verified 2222222/);
  unvRow.querySelector('.sh-audit-evidence button').click();
  await settle();
  const unvEv = unvRow.querySelector('.sh-audit-evidence').textContent;
  assert.match(unvEv, /Status: Could not verify/);
  assert.match(unvEv, new RegExp(`Checked revision: ${verifiedSha}`));
  assert.match(unvEv, /Checked at: 2026-12-30T12:00:00Z/);
  assert.doesNotMatch(unvEv, /Verified (revision|at):/);

  // Filing an Open finding does not double-count Filed while the older snapshot still holds it in open.
  const openRow = {
    pairId: 'unreferenced-symbol:' + 'f'.repeat(16),
    condition: 'Unreferenced',
    cardN: 70,
    scanId: RUN,
    site: { path: 'src/open.js', startLine: 1, endLine: 2, quote: 'export function unused() {}' },
    card: { title: 'Remove open', body: 'Delete unused export.' },
    version: 'b'.repeat(64),
  };
  openRows = [openRow];
  pushSnap('fedcba987654', rows.slice(0, 1), openRows);
  pane('.vfy-tabs button:first-child').click();
  await settle();
  pane('[data-act="deadcode-check"]').click();
  pane('[data-act="deadcode-file-batch"]').click();
  w.reply = { ok: true, status: 200, text: async () => 'Batch 1 (cards 70): #99' };
  const origRows = rows, origCounts = counts;
  openRows = [];
  rows = [{ ...openRow, status: 'Filed', filedIssue: 99, landedSha: null }, ...origRows];
  counts = { ...origCounts, Filed: origCounts.Filed + 1 };
  revision = 'rev3';
  pane('[data-act="deadcode-file-batch"]').click();
  await settle();
  assert.equal(w.posts.length, 1);
  assert.equal(w.posts[0].body.action, 'deadcode-file');
  assert.equal(filedTile().querySelector('.vfy-kpi-val').textContent, '67');
  assert.match(filedTile().querySelector('.vfy-kpi-sub').textContent,
    /2 filed · 62 landed awaiting verification · 1 verified · 1 still present · 1 could not verify/);

  // Switching to another audit pill uses the same lifecycle and its own verify command.
  $(w, '.sh-audits-hub [data-audit="ssot"]').click();
  await settle();
  assert.equal($(w, '.sh-pane-ssot .vfy-kpis .vfy-kpi:nth-child(2) .vfy-kpi-sub code').textContent,
    'conveyor.sh ssot-audit verify');
});
