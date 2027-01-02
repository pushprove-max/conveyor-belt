// SPDX-License-Identifier: Apache-2.0
// Unified Code Audits hub (parts/heals-audits-hub.js, parts/ct-shell-heals.js, parts/ct-shell-rules.js,
// parts/ct-shell-heals-keys.js, parts/heals-codeaudit.js, parts/heals-audit-actions.js; issue 4673):
// verifies 6 subribbon tabs, summed/LIVE badge, pill switching preserving drafts/filters/selections,
// legacy ?view=ssot|fallbacks|guards deep-link redirects, visible search focus on '/', dynamic registry
// extensibility without pool leakage, toast Show routing back to the active scanner, and configurable
// impactLabel plus checked/mismatch/effect callouts (tests-mutation.js *-audit stop routing is in
// dashboard-logic.tests-mutation.test.mjs).
import assert from 'node:assert/strict';
import { advance, cases, cssAt, full, settle, tick, STUB_RO } from './dashboard-view.helpers.mjs';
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

// Bug it catches (#4971): four newer P3 Exact copy findings showed before an older P1 Diverged finding, and a
// >50-row paged store buried an older urgent row off page 1 or lost/duplicated IDs during Select all matching.
test('SSOT Drift shows older P1 first across initial, refreshed, filtered and >50-row paged results', async () => {
  const oldAt = '2026-12-01T00:00:00Z';
  const newAt = '2026-12-09T00:00:00Z';
  const ssotPrios = { Diverged: 1, Bypass: 2, 'Exact copy': 3 };
  const make = (n, condition, writtenAt, prefix = condition === 'Diverged' ? 'diverged-contract' : 'duplicate-helper') => ({
    ...ssotFinding(n),
    pairId: `${prefix}:${String(n).padStart(16, '0')}`,
    condition,
    writtenAt,
    version: 'v1',
  });
  const p3s = [1, 2, 3, 4].map(n => make(n, 'Exact copy', newAt));
  const p1 = make(99, 'Diverged', oldAt);
  const w = live({ query: '?tab=selfheals&view=audits&audit=ssot&project=sample' },
    makeSnap({ ssot: { run: { id: RUN, state: 'done' }, open: [...p3s, p1], priorities: ssotPrios, dismissed: [], filed: [] } }));
  const pane = sel => $(w, '.sh-pane-ssot ' + sel);
  const ids = () => Array.from(w.document.querySelectorAll('.sh-pane-ssot [data-pair]'), el => el.dataset.pair);

  // Initial unpaged result puts the older P1 first.
  assert.deepEqual(ids(), [p1.pairId, ...p3s.map(r => r.pairId)]);

  // Keep an explicit card edit intact across refresh, and preserve priority order after refresh.
  pane('[data-act="ssot-open"]').click();
  const titleIn = pane('[data-act="ssot-edit-title"]');
  titleIn.value = 'Urgent edited title';
  titleIn.dispatchEvent(new w.Event('input'));
  const refreshedP3 = make(5, 'Exact copy', '2026-12-10T00:00:00Z');
  snap(w, makeSnap({ ssot: { run: { id: RUN, state: 'done' }, open: [refreshedP3, ...p3s, p1], priorities: ssotPrios, dismissed: [], filed: [] } }));
  assert.deepEqual(ids(), [p1.pairId, refreshedP3.pairId, ...p3s.map(r => r.pairId)]);
  assert.equal(pane('[data-act="ssot-edit-title"]').value, 'Urgent edited title');

  // Filtering keeps the matching items in priority/recency order.
  pane('[data-cond="Exact copy"]').click();
  assert.deepEqual(ids(), [refreshedP3.pairId, ...p3s.map(r => r.pairId)]);
  pane('[data-cond="Diverged"]').click();
  assert.deepEqual(ids(), [p1.pairId]);
  pane('[data-cond="all"]').click();

  // >50 rows paged via api/audit-findings: older P1 stays on page 1; paging and Select all matching yield every ID once.
  const many = Array.from({ length: 54 }, (_, i) => make(i + 1, 'Exact copy', newAt));
  const urgent = make(55, 'Diverged', oldAt);
  const ordered = [urgent, ...many];
  const fetch = w.fetch;
  w.fetch = async (url, opts) => {
    if (!url.startsWith('api/audit-findings?')) return fetch(url, opts);
    const q = new URL(url, w.location.href).searchParams;
    const status = q.get('status');
    if (status === 'filed' || status === 'dismissed') {
      const list = status === 'filed' ? [make(200, 'Exact copy', newAt), make(201, 'Diverged', oldAt)]
        : [make(300, 'Exact copy', newAt), make(301, 'Diverged', oldAt)];
      return { ok: true, json: async () => ({ page: 1, revision: 'rev55', total: 2, totals: { open: 55, filed: 2, dismissed: 2 },
        rows: list, conditions: { Diverged: 1, 'Exact copy': 54 }, signalCounts: { disputed: 0 } }) };
    }
    const cond = q.get('condition');
    const matched = ordered.filter(r => !cond || r.condition === cond);
    const page = Number(q.get('page'));
    return { ok: true, json: async () => ({ page, revision: 'rev55', total: matched.length,
      totals: { open: ordered.length, filed: 2, dismissed: 2 },
      rows: matched.slice((page - 1) * 50, page * 50),
      conditions: { Diverged: 1, 'Exact copy': 54 }, signalCounts: { disputed: 0 } }) };
  };
  snap(w, makeSnap({ ssot: { run: { id: RUN, state: 'done' }, open: ordered.slice(0, 50), openTotal: 55,
    priorities: ssotPrios, findingsRev: 'rev55', dismissed: [], filed: [] } }));
  await settle();
  const p1Ids = ids();
  assert.equal(p1Ids.length, 50);
  assert.equal(p1Ids[0], urgent.pairId);

  pane('.sh-audit-pages button:last-child').click();
  await settle();
  const p2Ids = ids();
  assert.equal(p2Ids.length, 5);
  assert.equal(new Set([...p1Ids, ...p2Ids]).size, 55);

  pane('[data-act="ssot-pick-matching"]').click();
  await settle();
  assert.equal(pane('.sh-bar-n').textContent, '55 selected');
  assert.deepEqual(new Set([...p1Ids, ...p2Ids]), new Set(ordered.map(r => r.pairId)));

  // Historical tabs keep chronological order returned by the server.
  pane('.vfy-tabs button:nth-child(2)').click();
  await settle();
  assert.deepEqual(ids(), ['duplicate-helper:0000000000000200', 'diverged-contract:0000000000000201']);
  pane('.vfy-tabs button:nth-child(3)').click();
  await settle();
  assert.deepEqual(ids(), ['duplicate-helper:0000000000000300', 'diverged-contract:0000000000000301']);
});

// Bug it catches (#4971 E1, E2, E3): Show all projects left another project's older P1 off page 1; paging did not
// reject a changed revision after profile expiry; missing snapshot priorities silently used cfg.conditions[].priority.
test('all-projects paging ranks P1 on page 1, expired page transition asks to reload, missing priorities warns', async () => {
  const oldAt = '2026-12-01T00:00:00Z';
  const newAt = '2026-12-09T00:00:00Z';
  const ssotPrios = { Diverged: 1, Bypass: 2, 'Exact copy': 3 };
  const make = (n, condition, writtenAt, prefix = condition === 'Diverged' ? 'diverged-contract' : 'duplicate-helper') => ({
    ...ssotFinding(n),
    pairId: `${prefix}:${String(n).padStart(16, '0')}`,
    condition,
    writtenAt,
    version: 'v1',
  });
  // E1: project alpha has 50 unpaged P3s; project beta has 1 older P1 -> beta's P1 appears on page 1.
  const alphaOpen = Array.from({ length: 50 }, (_, i) => make(i + 1, 'Exact copy', newAt));
  const betaP1 = make(99, 'Diverged', oldAt);
  const wAll = live({ query: '?tab=selfheals&view=audits&audit=ssot' }, {
    ...makeSnap({ ssot: { run: { id: RUN, state: 'done' }, open: alphaOpen, priorities: ssotPrios, dismissed: [], filed: [] } }),
  });
  const both = makeSnap({ ssot: { run: { id: RUN, state: 'done' }, open: alphaOpen, priorities: ssotPrios, dismissed: [], filed: [] } });
  both.panels.declined.data.heals = [
    { repo: 'alpha', entries: [], dropped: [], areas: [],
      ssot: { run: { id: RUN, state: 'done' }, open: alphaOpen, priorities: ssotPrios, dismissed: [], filed: [] } },
    { repo: 'beta', entries: [], dropped: [], areas: [],
      ssot: { run: { id: RUN, state: 'done' }, open: [betaP1], priorities: ssotPrios, dismissed: [], filed: [] } },
  ];
  snap(wAll, both);
  const allIds = () => Array.from(wAll.document.querySelectorAll('.sh-pane-ssot [data-pair]'), el => el.dataset.pair);
  assert.equal(allIds().length, 50);
  assert.equal(allIds()[0], betaP1.pairId, 'older P1 from second project must render first on page 1');
  assert.ok(!allIds().includes(alphaOpen[49].pairId), '50th P3 from first project shifts to page 2');

  // E6: when a project is paged (separate mode), beta's older P1 still renders above alpha's four newer P3s.
  const fourP3 = alphaOpen.slice(0, 4);
  const wAllPaged = live({ query: '?tab=selfheals&view=audits&audit=ssot' }, {
    ...makeSnap({ ssot: { run: { id: RUN, state: 'done' }, open: fourP3, openTotal: 4, priorities: ssotPrios, findingsRev: 'alpha-rev', dismissed: [], filed: [] } }),
  });
  const origAllFetch = wAllPaged.fetch;
  wAllPaged.fetch = async (url, opts) => {
    if (!url.startsWith('api/audit-findings?')) return origAllFetch(url, opts);
    return { ok: true, json: async () => ({ page: 1, revision: 'alpha-rev', total: 4, totals: { open: 4, filed: 0, dismissed: 0 },
      rows: fourP3, conditions: { 'Exact copy': 4 }, signalCounts: { disputed: 0 } }) };
  };
  const bothPaged = makeSnap({ ssot: { run: { id: RUN, state: 'done' }, open: fourP3, priorities: ssotPrios, dismissed: [], filed: [] } });
  bothPaged.panels.declined.data.heals = [
    { repo: 'alpha', entries: [], dropped: [], areas: [],
      ssot: { run: { id: RUN, state: 'done' }, open: fourP3, openTotal: 4, priorities: ssotPrios, findingsRev: 'alpha-rev', dismissed: [], filed: [] } },
    { repo: 'beta', entries: [], dropped: [], areas: [],
      ssot: { run: { id: RUN, state: 'done' }, open: [betaP1], priorities: ssotPrios, dismissed: [], filed: [] } },
  ];
  snap(wAllPaged, bothPaged);
  await settle();
  assert.deepEqual(Array.from(wAllPaged.document.querySelectorAll('.sh-pane-ssot [data-pair]'), el => el.dataset.pair),
    [betaP1.pairId, ...fourP3.map(r => r.pairId)]);

  // E6 (cross-page) + P2 focus: alpha has 4 newer P3s; beta has 51 P1s (server-paged).
  // Page 1 must show only beta's 50 newest P1s (no P3s). Page 2 must show beta's oldest P1 before alpha's 4 P3s,
  // and focus after Next must land on that first finding, not on Previous.
  const betaP1s = Array.from({ length: 50 }, (_, i) => make(100 + i, 'Diverged', newAt));
  const betaOldP1 = make(199, 'Diverged', oldAt);
  const betaOrdered = [...betaP1s, betaOldP1];
  let betaRev = 'beta-rev-1';
  let betaOffline = false;
  const betaSeen = [];
  const wAllMerge = live({ query: '?tab=selfheals&view=audits&audit=ssot' }, {
    ...makeSnap({ ssot: { run: { id: RUN, state: 'done' }, open: fourP3, priorities: ssotPrios, dismissed: [], filed: [] } }),
  });
  const origMergeFetch = wAllMerge.fetch;
  wAllMerge.fetch = async (url, opts) => {
    if (!url.startsWith('api/audit-findings?')) return origMergeFetch(url, opts);
    const q = new URL(url, wAllMerge.location.href).searchParams;
    betaSeen.push([q.get('repo'), q.get('page'), q.get('revision')]);
    if (betaOffline) return { ok: false, status: 503, text: async () => 'unavailable' };
    if (q.get('revision') && q.get('revision') !== betaRev) {
      return { ok: false, status: 409, text: async () => 'Audit results changed. Reload the findings and try again.' };
    }
    const page = Number(q.get('page'));
    return { ok: true, json: async () => ({ page, revision: betaRev, total: 51, totals: { open: 51, filed: 0, dismissed: 0 },
      rows: betaOrdered.slice((page - 1) * 50, page * 50), conditions: { Diverged: 51 }, signalCounts: { disputed: 0 } }) };
  };
  const bothMerge = makeSnap({ ssot: { run: { id: RUN, state: 'done' }, open: fourP3, priorities: ssotPrios, dismissed: [], filed: [] } });
  bothMerge.panels.declined.data.heals = [
    { repo: 'alpha', entries: [], dropped: [], areas: [],
      ssot: { run: { id: RUN, state: 'done' }, open: fourP3, priorities: ssotPrios, dismissed: [], filed: [] } },
    { repo: 'beta', entries: [], dropped: [], areas: [],
      ssot: { run: { id: RUN, state: 'done' }, open: betaOrdered.slice(0, 50), openTotal: 51, priorities: ssotPrios,
        findingsRev: 'beta-rev-1', dismissed: [], filed: [] } },
  ];
  snap(wAllMerge, bothMerge);
  await settle();
  const mergeIds = () => Array.from(wAllMerge.document.querySelectorAll('.sh-pane-ssot [data-pair]'), el => el.dataset.pair);
  assert.deepEqual(mergeIds(), betaP1s.map(r => r.pairId), 'page 1 must contain only beta 50 newest P1s');
  assert.match($(wAllMerge, '.sh-pane-ssot .sh-audit-pages').textContent, /1–50 of 55/);
  assert.deepEqual(betaSeen, [['beta', '1', null]]);
  // Temporary error loading page 2 keeps Retry and pins the same beta revision.
  betaOffline = true;
  $(wAllMerge, '.sh-pane-ssot .sh-audit-pages button:last-child').click();
  await settle();
  assert.match($(wAllMerge, '.sh-pane-ssot .sh-audit-pages').textContent, /unavailable/);
  assert.equal($(wAllMerge, '.sh-pane-ssot .sh-audit-pages button').textContent, 'Retry');
  betaOffline = false;
  $(wAllMerge, '.sh-pane-ssot .sh-audit-pages button').click();
  await settle();
  assert.deepEqual(betaSeen.at(-1), ['beta', '2', 'beta-rev-1']);
  assert.deepEqual(mergeIds(), [betaOldP1.pairId, ...fourP3.map(r => r.pairId)]);
  assert.equal(wAllMerge.document.activeElement?.dataset?.pair, betaOldP1.pairId,
    'focus after Next in All Projects must land on the first finding on page 2, not Previous');
  // Changing beta revision while on page 2 asks to reload page 1.
  betaRev = 'beta-rev-2';
  const bothMergeChanged = structuredClone(bothMerge);
  bothMergeChanged.panels.declined.data.heals[1].ssot.findingsRev = 'beta-rev-2';
  snap(wAllMerge, bothMergeChanged);
  await settle();
  assert.match($(wAllMerge, '.sh-pane-ssot .sh-audit-pages').textContent, /Audit results changed/);
  assert.equal($(wAllMerge, '.sh-pane-ssot .sh-audit-pages button').textContent, 'Reload page 1');
  $(wAllMerge, '.sh-pane-ssot .sh-audit-pages button').click();
  await settle();
  assert.deepEqual(mergeIds(), betaP1s.map(r => r.pairId));

  // Unpaged All Projects Next also focuses the first finding on page 2, not Previous.
  $(wAll, '.sh-pane-ssot .sh-audit-pages button:last-child').click();
  assert.equal(wAll.document.activeElement?.dataset?.pair, alphaOpen[49].pairId);

  // E2: paging across a changed revision stops and offers Reload page 1 instead of repeating/skipping rows.
  const hot = { pairId: 'late-limit:0000000000000001', condition: 'Large input', writtenAt: oldAt, version: 'v1',
    measured: { state: 'hot', text: '500 ms CPU', freshUntil: '2099-01-01T00:00:00Z' }, profileState: 'fresh', summary: 'Hot' };
  const repeated = Array.from({ length: 50 }, (_, i) => ({
    pairId: `quadratic-lookup:${String(i + 1).padStart(16, '0')}`, condition: 'Repeated work', writtenAt: newAt,
    version: 'v1', profileState: 'none', summary: `RW ${i + 1}`,
  }));
  let rev = 'rev-fresh';
  let perfOffline = false;
  const wPerf = live({ query: '?tab=selfheals&view=audits&audit=perf&project=sample' },
    makeSnap({ perf: { run: { id: RUN, state: 'done' }, open: [], dismissed: [], filed: [] } }));
  const origFetch = wPerf.fetch;
  const seenRevs = [];
  wPerf.fetch = async (url, opts) => {
    if (!url.startsWith('api/audit-findings?')) return origFetch(url, opts);
    const q = new URL(url, wPerf.location.href).searchParams;
    seenRevs.push([q.get('page'), q.get('revision')]);
    if (perfOffline) throw new TypeError('offline');
    if (q.get('revision') && q.get('revision') !== rev) {
      return { ok: false, status: 409, text: async () => 'Audit results changed. Reload the findings and try again.' };
    }
    const list = rev === 'rev-fresh' ? [hot, ...repeated] : [...repeated, { ...hot, profileState: 'stale', measured: { state: 'stale' } }];
    const page = Number(q.get('page'));
    return { ok: true, json: async () => ({ page, revision: rev, total: 51, totals: { open: 51, filed: 0, dismissed: 0 },
      rows: list.slice((page - 1) * 50, page * 50), resourceCounts: {}, signalCounts: { hot: rev === 'rev-fresh' ? 1 : 0, stale: rev === 'rev-fresh' ? 0 : 1, disputed: 0 } }) };
  };
  snap(wPerf, makeSnap({ perf: { run: { id: RUN, state: 'done' }, open: [hot, ...repeated.slice(0, 49)], openTotal: 51,
    priorities: { 'Measured hot': 1, 'Repeated work': 2, 'Startup work': 2, 'Large input': 3 },
    findingsRev: 'rev-snap', dismissed: [], filed: [] } }));
  await settle();
  const perfIds = () => Array.from(wPerf.document.querySelectorAll('.sh-pane-perf [data-pair]'), el => el.dataset.pair);
  assert.equal(perfIds()[0], hot.pairId);
  // Temporary error loading page 2 keeps Retry and preserves expectedRevision.
  perfOffline = true;
  $(wPerf, '.sh-pane-perf .sh-audit-pages button:last-child').click();
  await settle();
  assert.match($(wPerf, '.sh-pane-perf .sh-audit-pages').textContent, /offline/);
  assert.equal($(wPerf, '.sh-pane-perf .sh-audit-pages button').textContent, 'Retry');
  perfOffline = false;
  $(wPerf, '.sh-pane-perf .sh-audit-pages button').click();
  await settle();
  assert.deepEqual(seenRevs.at(-1), ['2', 'rev-fresh']);
  assert.deepEqual(perfIds(), [repeated[49].pairId]);
  $(wPerf, '.sh-pane-perf .sh-audit-pages button').click();
  await settle();
  rev = 'rev-expired';
  $(wPerf, '.sh-pane-perf .sh-audit-pages button:last-child').click();
  await settle();
  assert.deepEqual(seenRevs.at(-1), ['2', 'rev-fresh']);
  assert.match($(wPerf, '.sh-pane-perf .sh-audit-pages').textContent, /Audit results changed/);
  assert.equal($(wPerf, '.sh-pane-perf .sh-audit-pages button').textContent, 'Reload page 1');
  $(wPerf, '.sh-pane-perf .sh-audit-pages button').click();
  await settle();
  assert.deepEqual(seenRevs.at(-1), ['1', null]);
  assert.deepEqual(perfIds(), repeated.map(r => r.pairId));
  // Previous from page 2 still checks the displayed revision before returning to page 1.
  $(wPerf, '.sh-pane-perf .sh-audit-pages button:last-child').click();
  await settle();
  rev = 'rev-expired-2';
  $(wPerf, '.sh-pane-perf .sh-audit-pages button').click();
  await settle();
  assert.deepEqual(seenRevs.at(-1), ['1', 'rev-expired']);
  assert.match($(wPerf, '.sh-pane-perf .sh-audit-pages').textContent, /Audit results changed/);
  assert.equal($(wPerf, '.sh-pane-perf .sh-audit-pages button').textContent, 'Reload page 1');

  // E7: while viewing page 2, a live snapshot with a new revision must NOT silently reload page 2 against the shifted order.
  rev = 'rev-fresh';
  const wPerfLive = live({ query: '?tab=selfheals&view=audits&audit=perf&project=sample' },
    makeSnap({ perf: { run: { id: RUN, state: 'done' }, open: [], dismissed: [], filed: [] } }));
  const origLiveFetch = wPerfLive.fetch;
  const liveRevs = [];
  let holdPrev = null;
  let releasePrev = null;
  wPerfLive.fetch = async (url, opts) => {
    if (!url.startsWith('api/audit-findings?')) return origLiveFetch(url, opts);
    const q = new URL(url, wPerfLive.location.href).searchParams;
    liveRevs.push([q.get('page'), q.get('revision')]);
    if (holdPrev && q.get('page') === '1' && q.get('revision')) {
      const gate = holdPrev;
      holdPrev = null;
      await gate;
    }
    if (q.get('revision') && q.get('revision') !== rev) {
      return { ok: false, status: 409, text: async () => 'Audit results changed. Reload the findings and try again.' };
    }
    const list = rev === 'rev-fresh' ? [hot, ...repeated] : [...repeated, { ...hot, profileState: 'stale', measured: { state: 'stale' } }];
    const page = Number(q.get('page'));
    return { ok: true, json: async () => ({ page, revision: rev, total: 51, totals: { open: 51, filed: 0, dismissed: 0 },
      rows: list.slice((page - 1) * 50, page * 50), resourceCounts: {}, signalCounts: { hot: rev === 'rev-fresh' ? 1 : 0, stale: rev === 'rev-fresh' ? 0 : 1, disputed: 0 } }) };
  };
  snap(wPerfLive, makeSnap({ perf: { run: { id: RUN, state: 'done' }, open: [hot, ...repeated.slice(0, 49)], openTotal: 51,
    priorities: { 'Measured hot': 1, 'Repeated work': 2, 'Startup work': 2, 'Large input': 3 },
    findingsRev: 'rev-snap-1', dismissed: [], filed: [] } }));
  await settle();
  $(wPerfLive, '.sh-pane-perf .sh-audit-pages button:last-child').click();
  await settle();
  assert.deepEqual(Array.from(wPerfLive.document.querySelectorAll('.sh-pane-perf [data-pair]'), el => el.dataset.pair),
    [repeated[49].pairId]);
  rev = 'rev-expired';
  snap(wPerfLive, makeSnap({ perf: { run: { id: RUN, state: 'done' }, open: repeated.slice(0, 50), openTotal: 51,
    priorities: { 'Measured hot': 1, 'Repeated work': 2, 'Startup work': 2, 'Large input': 3 },
    findingsRev: 'rev-snap-2', dismissed: [], filed: [] } }));
  await settle();
  assert.deepEqual(liveRevs.at(-1), ['2', 'rev-fresh']);
  assert.match($(wPerfLive, '.sh-pane-perf .sh-audit-pages').textContent, /Audit results changed/);
  assert.equal($(wPerfLive, '.sh-pane-perf .sh-audit-pages button').textContent, 'Reload page 1');
  $(wPerfLive, '.sh-pane-perf .sh-audit-pages button').click();
  await settle();
  assert.deepEqual(liveRevs.at(-1), ['1', null]);
  assert.deepEqual(Array.from(wPerfLive.document.querySelectorAll('.sh-pane-perf [data-pair]'), el => el.dataset.pair),
    repeated.map(r => r.pairId));
  // Live update arriving while Previous from page 2 is in flight must keep expectedRevision instead of loading the changed page 1.
  $(wPerfLive, '.sh-pane-perf .sh-audit-pages button:last-child').click();
  await settle();
  rev = 'rev-dismissed';
  holdPrev = new Promise(resolve => { releasePrev = resolve; });
  $(wPerfLive, '.sh-pane-perf .sh-audit-pages button').click();
  snap(wPerfLive, makeSnap({ perf: { run: { id: RUN, state: 'done' }, open: repeated.slice(0, 50), openTotal: 51,
    priorities: { 'Measured hot': 1, 'Repeated work': 2, 'Startup work': 2, 'Large input': 3 },
    findingsRev: 'rev-snap-3', dismissed: [], filed: [] } }));
  releasePrev();
  await settle();
  assert.deepEqual(liveRevs.at(-1), ['1', 'rev-expired']);
  assert.match($(wPerfLive, '.sh-pane-perf .sh-audit-pages').textContent, /Audit results changed/);
  assert.equal($(wPerfLive, '.sh-pane-perf .sh-audit-pages button').textContent, 'Reload page 1');
  $(wPerfLive, '.sh-pane-perf .sh-audit-pages button').click();
  await settle();
  assert.deepEqual(liveRevs.at(-1), ['1', null]);
  // After Previous completes successfully onto page 1, a later live update refreshes page 1 normally without carrying revision.
  $(wPerfLive, '.sh-pane-perf .sh-audit-pages button:last-child').click();
  await settle();
  $(wPerfLive, '.sh-pane-perf .sh-audit-pages button').click();
  await settle();
  assert.deepEqual(liveRevs.at(-1), ['1', 'rev-dismissed']);
  rev = 'rev-dismissed-2';
  snap(wPerfLive, makeSnap({ perf: { run: { id: RUN, state: 'done' }, open: repeated.slice(0, 50), openTotal: 51,
    priorities: { 'Measured hot': 1, 'Repeated work': 2, 'Startup work': 2, 'Large input': 3 },
    findingsRev: 'rev-snap-4', dismissed: [], filed: [] } }));
  await settle();
  assert.deepEqual(liveRevs.at(-1), ['1', null]);
  assert.doesNotMatch($(wPerfLive, '.sh-pane-perf .sh-audit-pages').textContent, /Audit results changed/);
  // Dropping from server-paged to unpaged during an in-flight Previous from page 2 must also require Reload page 1.
  $(wPerfLive, '.sh-pane-perf .sh-audit-pages button:last-child').click();
  await settle();
  holdPrev = new Promise(resolve => { releasePrev = resolve; });
  $(wPerfLive, '.sh-pane-perf .sh-audit-pages button').click();
  snap(wPerfLive, makeSnap({ perf: { run: { id: RUN, state: 'done' }, open: repeated.slice(0, 50),
    priorities: { 'Measured hot': 1, 'Repeated work': 2, 'Startup work': 2, 'Large input': 3 },
    dismissed: [], filed: [] } }));
  releasePrev();
  await settle();
  assert.match($(wPerfLive, '.sh-pane-perf .sh-audit-pages').textContent, /Audit results changed/);
  assert.equal($(wPerfLive, '.sh-pane-perf .sh-audit-pages button').textContent, 'Reload page 1');
  // Returning to server-paged before clicking Reload page 1 must not clear the prompt or fetch page 1 unchecked.
  const revsBeforeReturn = liveRevs.length;
  rev = 'rev-restored';
  snap(wPerfLive, makeSnap({ perf: { run: { id: RUN, state: 'done' }, open: repeated.slice(0, 50), openTotal: 51,
    priorities: { 'Measured hot': 1, 'Repeated work': 2, 'Startup work': 2, 'Large input': 3 },
    findingsRev: 'rev-snap-5', dismissed: [], filed: [] } }));
  await settle();
  assert.equal(liveRevs.length, revsBeforeReturn);
  assert.match($(wPerfLive, '.sh-pane-perf .sh-audit-pages').textContent, /Audit results changed/);
  assert.equal($(wPerfLive, '.sh-pane-perf .sh-audit-pages button').textContent, 'Reload page 1');

  // E7 (local/unpaged): when all 51 rows fit in the snapshot (no findingsRev) and the profile expires while
  // viewing page 2, the Board must stop and ask to reload page 1 instead of repeating the former hot finding.
  const perfPrios = { 'Measured hot': 1, 'Repeated work': 2, 'Startup work': 2, 'Large input': 3 };
  const wPerfLocal = live({ query: '?tab=selfheals&view=audits&audit=perf&project=sample' },
    makeSnap({ perf: { run: { id: RUN, state: 'done' }, open: [hot, ...repeated], priorities: perfPrios, dismissed: [], filed: [] } }));
  const localIds = () => Array.from(wPerfLocal.document.querySelectorAll('.sh-pane-perf [data-pair]'), el => el.dataset.pair);
  assert.equal(localIds()[0], hot.pairId);
  $(wPerfLocal, '.sh-pane-perf .sh-audit-pages button:last-child').click();
  assert.deepEqual(localIds(), [repeated[49].pairId]);
  const staleHot = { ...hot, profileState: 'stale', measured: { state: 'stale' } };
  snap(wPerfLocal, makeSnap({ perf: { run: { id: RUN, state: 'done' }, open: [...repeated, staleHot], priorities: perfPrios, dismissed: [], filed: [] } }));
  assert.match($(wPerfLocal, '.sh-pane-perf .sh-audit-pages').textContent, /Audit results changed/);
  assert.equal($(wPerfLocal, '.sh-pane-perf .sh-audit-pages button').textContent, 'Reload page 1');
  $(wPerfLocal, '.sh-pane-perf .sh-audit-pages button').click();
  assert.deepEqual(localIds(), repeated.map(r => r.pairId));
  $(wPerfLocal, '.sh-pane-perf .sh-audit-pages button:last-child').click();
  assert.deepEqual(localIds(), [staleHot.pairId]);

  // E10: in All Projects, expiring a local project's single Measured hot finding while another project is
  // server-paged (unchanged findingsRev) must demote it off page 1 on refresh, and ask to reload page 1 when on page 2.
  const repeated51 = Array.from({ length: 51 }, (_, i) => ({
    pairId: `quadratic-lookup:${String(i + 1).padStart(16, '0')}`, condition: 'Repeated work', writtenAt: newAt,
    version: 'v1', profileState: 'none', summary: `RW ${i + 1}`,
  }));
  const makeBetaPaged = (alphaFinding) => {
    const w = live({ query: '?tab=selfheals&view=audits&audit=perf' },
      makeSnap({ perf: { run: { id: RUN, state: 'done' }, open: [alphaFinding], priorities: perfPrios, dismissed: [], filed: [] } }));
    const orig = w.fetch;
    w.fetch = async (url, opts) => {
      if (!url.startsWith('api/audit-findings?')) return orig(url, opts);
      const page = Number(new URL(url, w.location.href).searchParams.get('page'));
      return { ok: true, json: async () => ({ page, revision: 'beta-perf-rev', total: 51,
        totals: { open: 51, filed: 0, dismissed: 0 },
        rows: repeated51.slice((page - 1) * 50, page * 50),
        resourceCounts: {}, signalCounts: { hot: 0, disputed: 0 } }) };
    };
    return w;
  };
  const wAllExp = makeBetaPaged(hot);
  const makeAllExp = (alphaFinding) => {
    const s = makeSnap({ perf: { run: { id: RUN, state: 'done' }, open: [], dismissed: [], filed: [] } });
    s.panels.declined.data.heals = [
      { repo: 'alpha', entries: [], dropped: [], areas: [],
        perf: { run: { id: RUN, state: 'done' }, open: [alphaFinding], priorities: perfPrios, dismissed: [], filed: [] } },
      { repo: 'beta', entries: [], dropped: [], areas: [],
        perf: { run: { id: RUN, state: 'done' }, open: repeated51.slice(0, 50), openTotal: 51,
          priorities: perfPrios, findingsRev: 'beta-perf-rev', dismissed: [], filed: [] } },
    ];
    return s;
  };
  snap(wAllExp, makeAllExp(hot));
  await settle();
  const expIds = () => Array.from(wAllExp.document.querySelectorAll('.sh-pane-perf [data-pair]'), el => el.dataset.pair);
  assert.equal(expIds()[0], hot.pairId, 'fresh local Measured hot renders above server-paged P2s on page 1');
  snap(wAllExp, makeAllExp(staleHot));
  await settle();
  assert.deepEqual(expIds(), repeated51.slice(0, 50).map(r => r.pairId),
    'expired local finding must drop off page 1 even when its ID and beta findingsRev are unchanged');
  $(wAllExp, '.sh-pane-perf .sh-audit-pages button:last-child').click();
  await settle();
  assert.deepEqual(expIds(), [repeated51[50].pairId, staleHot.pairId]);
  // Reverse: while viewing page 2 with hot fresh, expiring alpha's single finding must ask to reload page 1.
  const wAllExpP2 = makeBetaPaged(hot);
  snap(wAllExpP2, makeAllExp(hot));
  await settle();
  $(wAllExpP2, '.sh-pane-perf .sh-audit-pages button:last-child').click();
  await settle();
  assert.deepEqual(Array.from(wAllExpP2.document.querySelectorAll('.sh-pane-perf [data-pair]'), el => el.dataset.pair),
    repeated51.slice(49, 51).map(r => r.pairId));
  snap(wAllExpP2, makeAllExp(staleHot));
  await settle();
  assert.match($(wAllExpP2, '.sh-pane-perf .sh-audit-pages').textContent, /Audit results changed/);
  assert.equal($(wAllExpP2, '.sh-pane-perf .sh-audit-pages button').textContent, 'Reload page 1');

  // Follow-up: when a local project's non-hot Performance finding expires alongside a server-paged project, its ID,
  // rank, and recency stay the same. All Projects must refresh the row instead of keeping the expired measurement.
  const ctxFresh = { ...hot, condition: 'Repeated work', summary: 'Context',
    measured: { state: 'context', text: '12 ms CPU', freshUntil: '2099-01-01T00:00:00Z' } };
  const ctxStale = { ...ctxFresh, profileState: 'stale', measured: { state: 'stale' } };
  const wAllCtxP2 = makeBetaPaged(ctxFresh);
  snap(wAllCtxP2, makeAllExp(ctxFresh));
  await settle();
  $(wAllCtxP2, '.sh-pane-perf .sh-audit-pages button:last-child').click();
  await settle();
  const ctxCard = () => $(wAllCtxP2, `.sh-pane-perf [data-pair="${ctxFresh.pairId}"]`);
  assert.match(ctxCard().textContent, /12 ms CPU/);
  snap(wAllCtxP2, makeAllExp(ctxStale));
  await settle();
  assert.doesNotMatch(ctxCard().textContent, /12 ms CPU/);
  assert.match(ctxCard().textContent, /Profile is out of date/);
  assert.doesNotMatch($(wAllCtxP2, '.sh-pane-perf .sh-audit-pages').textContent, /Audit results changed/);

  // E11: in All Projects, when the last server-paged project falls below the snapshot cap while advancing to page 2
  // (or grows back over the cap while on page 2), the Board must ask to reload page 1 instead of skipping rows.
  const alpha201 = Array.from({ length: 201 }, (_, i) => make(i + 1, 'Diverged', newAt));
  const betaLow = make(999, 'Exact copy', oldAt);
  const wCapFlip = live({ query: '?tab=selfheals&view=audits&audit=ssot' }, {
    ...makeSnap({ ssot: { run: { id: RUN, state: 'done' }, open: [betaLow], priorities: ssotPrios, dismissed: [], filed: [] } }),
  });
  const origCapFetch = wCapFlip.fetch;
  wCapFlip.fetch = async (url, opts) => {
    if (!url.startsWith('api/audit-findings?')) return origCapFetch(url, opts);
    const q = new URL(url, wCapFlip.location.href).searchParams;
    const page = Number(q.get('page'));
    return { ok: true, json: async () => ({ page, revision: 'cap-rev-1', total: alpha201.length,
      totals: { open: alpha201.length, filed: 0, dismissed: 0 },
      rows: alpha201.slice((page - 1) * 50, page * 50),
      conditions: { Diverged: alpha201.length }, signalCounts: { disputed: 0 } }) };
  };
  const makeCapSnap = (alphaRows, rev) => {
    const s = makeSnap({ ssot: { run: { id: RUN, state: 'done' }, open: [], dismissed: [], filed: [] } });
    const ssotA = { run: { id: RUN, state: 'done' }, open: alphaRows.slice(0, 200),
      openTotal: alphaRows.length, priorities: ssotPrios, dismissed: [], filed: [] };
    if (rev) ssotA.findingsRev = rev;
    s.panels.declined.data.heals = [
      { repo: 'alpha', entries: [], dropped: [], areas: [], ssot: ssotA },
      { repo: 'beta', entries: [], dropped: [], areas: [],
        ssot: { run: { id: RUN, state: 'done' }, open: [betaLow], priorities: ssotPrios, dismissed: [], filed: [] } },
    ];
    return s;
  };
  snap(wCapFlip, makeCapSnap(alpha201, 'cap-rev-1'));
  await settle();
  const capIds = () => Array.from(wCapFlip.document.querySelectorAll('.sh-pane-ssot [data-pair]'), el => el.dataset.pair);
  assert.deepEqual(capIds(), alpha201.slice(0, 50).map(r => r.pairId));
  // Click Next to advance to page 2 while dismissing item 0 in another session so alpha fits locally (200 rows).
  const alpha200 = alpha201.slice(1);
  $(wCapFlip, '.sh-pane-ssot .sh-audit-pages button:last-child').click();
  snap(wCapFlip, makeCapSnap(alpha200, ''));
  await settle();
  assert.match($(wCapFlip, '.sh-pane-ssot .sh-audit-pages').textContent, /Audit results changed/);
  assert.equal($(wCapFlip, '.sh-pane-ssot .sh-audit-pages button').textContent, 'Reload page 1');
  $(wCapFlip, '.sh-pane-ssot .sh-audit-pages button').click();
  await settle();
  assert.deepEqual(capIds(), alpha200.slice(0, 50).map(r => r.pairId),
    'Reload page 1 must include the former 51st finding that moved onto page 1');
  // Reverse flip: while on page 2 locally (200 rows), growing back to 201 (server-paged) asks to reload page 1.
  $(wCapFlip, '.sh-pane-ssot .sh-audit-pages button:last-child').click();
  await settle();
  assert.deepEqual(capIds(), alpha200.slice(50, 100).map(r => r.pairId));
  snap(wCapFlip, makeCapSnap(alpha201, 'cap-rev-2'));
  await settle();
  assert.match($(wCapFlip, '.sh-pane-ssot .sh-audit-pages').textContent, /Audit results changed/);
  assert.equal($(wCapFlip, '.sh-pane-ssot .sh-audit-pages button').textContent, 'Reload page 1');

  // E13: in local/unpaged Open paging, shrinking from 51 to 50 (either removing the sole page-2 finding while the first
  // 50 IDs stay unchanged, or removing the first finding) must ask to reload page 1 before clamping back to page 1.
  const ssot51 = Array.from({ length: 51 }, (_, i) => make(i + 1, 'Exact copy', newAt));
  const wShrink = live({ query: '?tab=selfheals&view=audits&audit=ssot&project=sample' },
    makeSnap({ ssot: { run: { id: RUN, state: 'done' }, open: ssot51, priorities: ssotPrios, dismissed: [], filed: [] } }));
  const shrinkIds = () => Array.from(wShrink.document.querySelectorAll('.sh-pane-ssot [data-pair]'), el => el.dataset.pair);
  $(wShrink, '.sh-pane-ssot .sh-audit-pages button:last-child').click();
  assert.deepEqual(shrinkIds(), [ssot51[50].pairId]);
  snap(wShrink, makeSnap({ ssot: { run: { id: RUN, state: 'done' }, open: ssot51.slice(0, 50), priorities: ssotPrios, dismissed: [], filed: [] } }));
  assert.match($(wShrink, '.sh-pane-ssot .sh-audit-pages').textContent, /Audit results changed/);
  assert.equal($(wShrink, '.sh-pane-ssot .sh-audit-pages button').textContent, 'Reload page 1');
  $(wShrink, '.sh-pane-ssot .sh-audit-pages button').click();
  assert.deepEqual(shrinkIds(), ssot51.slice(0, 50).map(r => r.pairId));
  snap(wShrink, makeSnap({ ssot: { run: { id: RUN, state: 'done' }, open: ssot51, priorities: ssotPrios, dismissed: [], filed: [] } }));
  $(wShrink, '.sh-pane-ssot .sh-audit-pages button:last-child').click();
  assert.deepEqual(shrinkIds(), [ssot51[50].pairId]);
  snap(wShrink, makeSnap({ ssot: { run: { id: RUN, state: 'done' }, open: ssot51.slice(1), priorities: ssotPrios, dismissed: [], filed: [] } }));
  assert.match($(wShrink, '.sh-pane-ssot .sh-audit-pages').textContent, /Audit results changed/);
  assert.equal($(wShrink, '.sh-pane-ssot .sh-audit-pages button').textContent, 'Reload page 1');
  $(wShrink, '.sh-pane-ssot .sh-audit-pages button').click();
  assert.deepEqual(shrinkIds(), ssot51.slice(1).map(r => r.pairId));

  // E14: on Filed & Landed and Dismissed tabs, an Open revision change before clicking Next must not send revision
  // or trigger HTTP 409 / Reload page 1 on unchanged historical pages.
  const histFiled = Array.from({ length: 51 }, (_, i) => ({
    pairId: `quadratic-lookup:${String(i + 201).padStart(16, '0')}`, condition: 'Repeated work',
    status: 'Filed', filedIssue: i + 1, writtenAt: newAt, version: 'v1', summary: `F ${i + 1}`,
  }));
  const histDismissed = Array.from({ length: 51 }, (_, i) => ({
    pairId: `quadratic-lookup:${String(i + 301).padStart(16, '0')}`, condition: 'Repeated work',
    writtenAt: newAt, version: 'v1', summary: `D ${i + 1}`, reason: 'intentional',
  }));
  let histRev = 'hist-rev-1';
  const histSeen = [];
  const wHist = live({ query: '?tab=selfheals&view=audits&audit=perf&project=sample' },
    makeSnap({ perf: { run: { id: RUN, state: 'done' }, open: [], dismissed: [], filed: [] } }));
  const origHistFetch = wHist.fetch;
  wHist.fetch = async (url, opts) => {
    if (!url.startsWith('api/audit-findings?')) return origHistFetch(url, opts);
    const q = new URL(url, wHist.location.href).searchParams;
    histSeen.push([q.get('status'), q.get('page'), q.get('revision')]);
    if (q.get('revision') && q.get('revision') !== histRev) {
      return { ok: false, status: 409, text: async () => 'Audit results changed. Reload the findings and try again.' };
    }
    const list = q.get('status') === 'filed' ? histFiled : histDismissed;
    const page = Number(q.get('page'));
    return { ok: true, json: async () => ({ page, revision: histRev, total: 51,
      totals: { open: 51, filed: 51, dismissed: 51 },
      rows: list.slice((page - 1) * 50, page * 50),
      resourceCounts: {}, signalCounts: { hot: 0, disputed: 0 } }) };
  };
  snap(wHist, makeSnap({ perf: { run: { id: RUN, state: 'done' }, open: [hot], openTotal: 51,
    priorities: perfPrios, findingsRev: 'hist-snap-1', dismissed: [], filed: [], filedTotal: 51, dismissedTotal: 51 } }));
  // Check Filed & Landed Next across an Open revision bump.
  $(wHist, '.sh-pane-perf .vfy-tabs button:nth-child(2)').click();
  await settle();
  assert.equal(wHist.document.querySelectorAll('.sh-pane-perf tbody tr[data-pair]').length, 50);
  histRev = 'hist-rev-2';
  $(wHist, '.sh-pane-perf .sh-audit-pages button:last-child').click();
  await settle();
  assert.deepEqual(histSeen.at(-1), ['filed', '2', null]);
  assert.deepEqual(Array.from(wHist.document.querySelectorAll('.sh-pane-perf tbody tr[data-pair]'), el => el.dataset.pair),
    [histFiled[50].pairId]);
  // Check Dismissed Next across another Open revision bump.
  $(wHist, '.sh-pane-perf .vfy-tabs button:nth-child(3)').click();
  await settle();
  assert.equal(wHist.document.querySelectorAll('.sh-pane-perf [data-pair]').length, 50);
  histRev = 'hist-rev-3';
  $(wHist, '.sh-pane-perf .sh-audit-pages button:last-child').click();
  await settle();
  assert.deepEqual(histSeen.at(-1), ['dismissed', '2', null]);
  assert.deepEqual(Array.from(wHist.document.querySelectorAll('.sh-pane-perf [data-pair]'), el => el.dataset.pair),
    [histDismissed[50].pairId]);

  // E3: missing priorities in an unpaged snapshot shows a notice and orders by recency instead of cfg.conditions[].priority.
  const gBreak = { pairId: 'guard-blocks-feature:0000000000000001', condition: 'Breaks feature', writtenAt: oldAt,
    summary: 'Blocks', guard: { path: 'a.js', startLine: 1, endLine: 1, quote: 'q' }, conflict: { path: 'b.js', startLine: 1, endLine: 1, quote: 'c' } };
  const gContra = { pairId: 'guard-contradiction:0000000000000002', condition: 'Contradicts guard', writtenAt: newAt,
    summary: 'Contra', guard: { path: 'a.js', startLine: 2, endLine: 2, quote: 'q' }, conflict: { path: 'b.js', startLine: 2, endLine: 2, quote: 'c' } };
  const wGuard = live({ query: '?tab=selfheals&view=audits&audit=guards&project=sample' },
    makeSnap({ guards: { run: { id: RUN, state: 'done' }, open: [gBreak, gContra], dismissed: [], filed: [] } }));
  assert.match($(wGuard, '.sh-pane-guards [data-key="prio-missing"]').textContent, /Priority rules are missing/);
  assert.deepEqual(Array.from(wGuard.document.querySelectorAll('.sh-pane-guards [data-pair]'), el => el.dataset.pair),
    [gContra.pairId, gBreak.pairId]);
});

// Bug it catches (#4974): on narrow screens .sh-audits-hub wrapped all 10 audit pills into a tall vertical column
// with "left to right" guidance, no overflow fade cue, no active-pill centering on deep links/keyboard/resize, and
// no guard against long labels or multi-digit counts pushing past the viewport.
test('Code Audits hub stays a compact scrollable row at 390 and 660 px with fade cues, centering, and intact desktop wrap', () => {
  const expectedOrder = ['security', 'deadcode', 'ssot', 'contracts', 'concurrency', 'fallbacks', 'leaks', 'guards', 'perf', 'patterns'];
  const longLabel = 'Very Long Custom Audit Scanner Label For Overflow Verification';
  const extra = `
    ${STUB_RO}
    window.DASH_APP.codeAudits[3] = { ...window.DASH_APP.codeAudits[3], label: ${JSON.stringify(longLabel)} };
  `;
  const data = makeSnap({
    security: { run: { id: RUN, state: 'done' }, open: [], openTotal: 1234, dismissed: [], filed: [] },
    contracts: { run: { id: RUN, state: 'done' }, open: [], openTotal: 5678, dismissed: [], filed: [] },
    patternScan: { running: null, latest: { patterns: [] }, patterns: [] },
  });
  const w = live({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample', width: 390, extra }, data);
  const style = w.document.createElement('style');
  w.document.head.append(style);
  const setWidth = (width) => {
    resizeTo(w, width, 844);
    style.textContent = cssAt(width);
  };
  const pane = $(w, '.sh-pane-audits');
  const bar = $(w, '.sh-audits-hub');
  const pills = () => Array.from(bar.querySelectorAll('[data-audit]'));

  // Orientation-independent guidance, recommended order preserved, no native dropdown.
  assert.match($(w, '.sh-pane-audits > .sh-hint').textContent, /Recommended order, first to last\./);
  assert.doesNotMatch($(w, '.sh-pane-audits > .sh-hint').textContent, /left to right/i);
  assert.deepEqual(pills().map((b) => b.dataset.audit), expectedOrder);
  assert.equal(bar.querySelector('select'), null);
  assert.equal($(w, '.sh-audits-hub [data-audit="security"] .chip').textContent, '1234');
  assert.equal($(w, '.sh-audits-hub [data-audit="contracts"] .chip').textContent, '5678');

  // Verify responsive CSS at 390, 660, and 1280 px.
  for (const width of [390, 660]) {
    setWidth(width);
    const barStyle = w.getComputedStyle(bar);
    const paneStyle = w.getComputedStyle(pane);
    const pillStyle = w.getComputedStyle(pills()[3]);
    const chipStyle = w.getComputedStyle(pills()[3].querySelector('.chip'));
    assert.equal(paneStyle.minWidth, '0px', `${width}px pane allows shrink`);
    assert.equal(barStyle.flexWrap, 'nowrap', `${width}px bar stays on one row`);
    assert.equal(barStyle.overflowX, 'auto', `${width}px bar scrolls horizontally`);
    assert.equal(barStyle.minWidth, '0px', `${width}px bar allows shrink`);
    assert.equal(barStyle.maxWidth, '100%', `${width}px bar prevents document overflow`);
    assert.equal(barStyle.scrollPaddingInline, '24px', `${width}px bar clears fade mask on focus`);
    assert.equal(barStyle.overscrollBehaviorX, 'contain', `${width}px bar contains horizontal overscroll`);
    assert.equal(pillStyle.whiteSpace, 'nowrap', `${width}px pills stay single-line`);
    assert.equal(pillStyle.flexGrow, '0', `${width}px pills do not grow`);
    assert.equal(pillStyle.flexShrink, '0', `${width}px pills do not shrink`);
    assert.equal(chipStyle.flexShrink, '0', `${width}px chips do not shrink`);
    assert.equal(chipStyle.whiteSpace, 'nowrap', `${width}px chips stay intact`);
  }
  setWidth(1280);
  const deskBar = w.getComputedStyle(bar);
  const deskPill = w.getComputedStyle(pills()[3]);
  assert.equal(deskBar.flexWrap, 'wrap', '1280px desktop keeps wrapped layout');
  assert.equal(deskBar.maxWidth, '100%', '1280px bar prevents document overflow');
  assert.equal(deskPill.maxWidth, '100%', '1280px long pill label stays within container');

  // Wire layout geometry for direct-link centering, fade cues, live badge ticks, keyboard selection, and resize.
  setWidth(390);
  let clientWidth = 374;
  const pillW = 128, gap = 6;
  let patternsExtra = 40;
  const pillWidthOf = (el) => pillW + (el?.querySelector?.('.sh-audit-dot-live') ? (el.dataset.audit === 'patterns' ? patternsExtra : 40) : 0);
  const pillWidths = () => expectedOrder.map((k) => pillWidthOf(bar.querySelector(`[data-audit="${k}"]`)));
  const scrollWidthOf = () => {
    const ws = pillWidths();
    return 16 + ws.reduce((sum, n) => sum + n, 0) + (ws.length - 1) * gap;
  };
  let scrollLeft = 0;
  Object.defineProperty(bar, 'scrollLeft', {
    configurable: true,
    get: () => scrollLeft,
    set: (v) => { scrollLeft = Math.max(0, Math.min(Math.max(0, scrollWidthOf() - clientWidth), Number(v) || 0)); },
  });
  Object.defineProperty(bar, 'clientWidth', { configurable: true, get: () => clientWidth });
  Object.defineProperty(bar, 'scrollWidth', { configurable: true, get: () => scrollWidthOf() });
  const origRect = w.Element.prototype.getBoundingClientRect;
  w.Element.prototype.getBoundingClientRect = function () {
    if (this === bar) return { left: 8, top: 0, right: 8 + clientWidth, bottom: 48, width: clientWidth, height: 48 };
    const idx = expectedOrder.indexOf(this?.dataset?.audit);
    if (idx >= 0) {
      const ws = pillWidths();
      const left = 8 + 8 + ws.slice(0, idx).reduce((sum, n) => sum + n + gap, 0) - scrollLeft;
      return { left, top: 8, right: left + ws[idx], bottom: 40, width: ws[idx], height: 32 };
    }
    return origRect.call(this);
  };
  const barObs = w.observers.find((o) => o.on.includes(bar));
  assert.ok(barObs, '.sh-audits-hub is observed by ResizeObserver');

  // Direct link to the last audit (?audit=patterns) centers it into view and fades left edge only.
  barObs.fn([]);
  const maxScroll = scrollWidthOf() - clientWidth;
  assert.equal(scrollLeft, maxScroll, 'direct link to last audit scrolls strip to show it');
  assert.equal(bar.getAttribute('data-fade'), 'left', 'scrolled end fades left edge only');
  assert.equal(w.getComputedStyle(bar).getPropertyValue('--nav-fade').trim(), '22px', 'bar defines shared --nav-fade mask width');
  assert.match(w.getComputedStyle(bar).getPropertyValue('mask-image'), /linear-gradient\(.*\b22px\b/, 'data-fade mask resolves --nav-fade');
  assert.equal(pills()[9].getAttribute('aria-selected'), 'true');
  assert.ok(pills()[9].classList.contains('active'));

  // User manual scroll updates fade to both; LIVE badge + tick update preserves manual scroll and focus.
  // Because guards (before patterns) widens by liveExtra, compute the new maxScroll only after updating.
  scrollLeft = 220;
  bar.dispatchEvent(new w.Event('scroll'));
  assert.equal(bar.getAttribute('data-fade'), 'both', 'middle scroll fades both edges');
  advance(w, 400);  // let the capture-phase scroll hold expire before emitting the snapshot update
  const activeBeforeTick = pills()[9];
  activeBeforeTick.focus();
  assert.equal(w.document.activeElement, activeBeforeTick);
  snap(w, makeSnap({
    security: { run: { id: RUN, state: 'done' }, open: [], openTotal: 1234, dismissed: [], filed: [] },
    contracts: { run: { id: RUN, state: 'done' }, open: [], openTotal: 5678, dismissed: [], filed: [] },
    guards: { run: { id: 'abcdef012345', state: 'running' }, open: [guardFinding(1)], dismissed: [], filed: [] },
    patternScan: { running: null, latest: { patterns: [] }, patterns: [] },
  }));
  w.DASH_APP.redrawAuditPills();
  assert.equal(scrollLeft, 220, 'live badge update preserves manual scroll position');
  assert.equal(w.document.activeElement, activeBeforeTick, 'progress tick never steals focus');
  assert.equal($(w, '.sh-audits-hub [data-audit="guards"] .chip').textContent, 'LIVE');
  assert.ok($(w, '.sh-audits-hub [data-audit="guards"] .sh-audit-dot-live'));
  assert.equal(bar.getAttribute('data-fade'), 'both');

  // Keyboard navigation (Home, ArrowRight, End, ArrowLeft) centers newly active pill and keeps quiet focus on it.
  const dispatchTabKey = (target, name) => target.dispatchEvent(new w.KeyboardEvent('keydown', { key: name, bubbles: true, cancelable: true }));
  dispatchTabKey(pills()[9], 'Home');
  assert.equal(w.document.activeElement, pills()[0]);
  assert.equal(scrollLeft, 0, 'Home scrolls strip back to first audit');
  assert.equal(bar.getAttribute('data-fade'), 'right', 'start position fades right edge only');

  // Home on already-selected first audit after manual swipe right brings focus back into view (E2).
  scrollLeft = 400;
  bar.dispatchEvent(new w.Event('scroll'));
  dispatchTabKey(pills()[0], 'Home');
  assert.equal(w.document.activeElement, pills()[0]);
  assert.equal(scrollLeft, 0, 'Home re-centers already-selected first audit after manual swipe');
  assert.equal(bar.getAttribute('data-fade'), 'right');

  dispatchTabKey(pills()[0], 'ArrowRight');
  assert.equal(w.document.activeElement, pills()[1]);
  assert.equal(pills()[1].getAttribute('aria-selected'), 'true');

  dispatchTabKey(pills()[1], 'End');
  assert.equal(w.document.activeElement, pills()[9]);
  assert.equal(scrollLeft, scrollWidthOf() - clientWidth, 'End scrolls strip to last audit');
  assert.equal(bar.getAttribute('data-fade'), 'left');

  // End on already-selected last audit after manual swipe left brings focus back into view (E2).
  scrollLeft = 0;
  bar.dispatchEvent(new w.Event('scroll'));
  dispatchTabKey(pills()[9], 'End');
  assert.equal(w.document.activeElement, pills()[9]);
  assert.equal(scrollLeft, scrollWidthOf() - clientWidth, 'End re-centers already-selected last audit after manual swipe');
  assert.equal(bar.getAttribute('data-fade'), 'left');

  // Live scan widening the active last audit keeps its LIVE badge unclipped (E3), including shrink-then-grow and small growth.
  const emitPatterns = (running) => {
    advance(w, 400);
    snap(w, makeSnap({
      security: { run: { id: RUN, state: 'done' }, open: [], openTotal: 1234, dismissed: [], filed: [] },
      contracts: { run: { id: RUN, state: 'done' }, open: [], openTotal: 5678, dismissed: [], filed: [] },
      guards: { run: { id: 'abcdef012345', state: 'running' }, open: [guardFinding(1)], dismissed: [], filed: [] },
      patternScan: { running, latest: { patterns: [] }, patterns: [] },
    }));
    w.DASH_APP.redrawAuditPills();
  };
  emitPatterns({ id: 'pat001234567', state: 'running' });
  assert.equal($(w, '.sh-audits-hub [data-audit="patterns"] .chip').textContent, 'LIVE');
  assert.ok($(w, '.sh-audits-hub [data-audit="patterns"] .sh-audit-dot-live'));
  assert.equal(scrollLeft, scrollWidthOf() - clientWidth, 'LIVE badge on last audit scrolls to keep badge unclipped');
  assert.ok(pills()[9].getBoundingClientRect().right <= bar.getBoundingClientRect().right);
  assert.equal(bar.getAttribute('data-fade'), 'left');
  // Stop scan (shrinks and clamps scrollLeft), then restart with small 8px growth that would sit under the --nav-fade mask.
  emitPatterns(null);
  scrollLeft = Math.min(scrollLeft, scrollWidthOf() - clientWidth);
  const clampedScroll = scrollLeft;
  patternsExtra = 8;
  bar.style.setProperty('--nav-fade', '0px');
  emitPatterns({ id: 'pat002234567', state: 'running' });
  assert.equal(scrollLeft, clampedScroll, 'activeInView reads --nav-fade from CSS rather than a hardcoded width');
  emitPatterns(null);
  scrollLeft = Math.min(scrollLeft, scrollWidthOf() - clientWidth);
  bar.style.removeProperty('--nav-fade');
  emitPatterns({ id: 'pat003234567', state: 'running' });
  assert.equal(scrollLeft, scrollWidthOf() - clientWidth, 'small LIVE growth clears right fade mask on last audit');
  assert.equal(bar.getAttribute('data-fade'), 'left');
  patternsExtra = 40;
  emitPatterns(null);
  scrollLeft = Math.min(scrollLeft, scrollWidthOf() - clientWidth);

  dispatchTabKey(pills()[9], 'ArrowLeft');
  assert.equal(w.document.activeElement, pills()[8]);
  assert.equal(pills()[8].getAttribute('aria-selected'), 'true');
  const scrollAtPerf = scrollLeft;

  // ResizeObserver re-centers active pill on width change, even after a manual scroll (E1), and clears fade at 1280 px.
  clientWidth = 644;
  barObs.fn([]);
  assert.notEqual(scrollLeft, scrollAtPerf, 'ResizeObserver re-centers active pill when width changes at barSet');
  assert.equal(scrollLeft, scrollWidthOf() - clientWidth, '660px resize keeps near-end active pill visible');
  scrollLeft = 0;
  bar.dispatchEvent(new w.Event('scroll'));
  clientWidth = 374;
  barObs.fn([]);
  const barBox390 = bar.getBoundingClientRect();
  const perfBox390 = pills()[8].getBoundingClientRect();
  assert.ok(perfBox390.left >= barBox390.left && perfBox390.right <= barBox390.right, 'resizing from 660px to 390px after manual scroll brings active audit back into view');
  setWidth(1280);
  clientWidth = scrollWidthOf();
  barObs.fn([]);
  assert.equal(scrollLeft, 0, 'fitting desktop layout resets scrollLeft');
  assert.equal(bar.getAttribute('data-fade'), null, 'fitting desktop layout clears data-fade');
});
