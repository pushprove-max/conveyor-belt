// SPDX-License-Identifier: Apache-2.0
// jsdom view tests for Rules -> Schedules & Automations (?tab=rules&view=automations, parts/rules-automations.js),
// its Rules subview wiring (parts/rules-studio.js, parts/ct-shell-rules.js), and Open findings in Plan handoff
// (parts/plan-start.js, parts/plan-page.js).
import assert from 'node:assert/strict';
import { cases, full, deliver, refresh, settle, act } from './dashboard-view.helpers.mjs';
import { v2, $, two } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

const PRESETS = [
  {
    id: 'recent-commits',
    name: 'Recent commits',
    description: 'Run when commits landed in the last 24 hours.',
    gateCmd: 'test -n "$(git log --since=24h --oneline)"',
  },
];

const SAMPLE_AUTOMATIONS = [
  {
    id: 'flaky-sweep',
    name: 'Flaky test sweep',
    cadence: 'weekly',
    day: 'mon',
    time: '09:00',
    timezone: 'UTC',
    cli: 'codex',
    model: 'gpt-6-codex',
    effort: 'medium',
    gateCmd: 'test "$(jq length state/flaky.json)" -gt 0',
    gateTimeoutSec: 60,
    budgetUsd: 2.5,
    action: 'plan',
    prompt: 'Investigate flaky tests and summarize root causes.',
    enabled: true,
    gatePreset: null,
    state: { lastRunId: 'r1', lastStatus: 'findings', lastUsd: 0.38, lastSpendKnown: true },
  },
  {
    id: 'docs-drift',
    name: 'Docs & README drift check',
    cadence: 'daily',
    day: null,
    time: '07:00',
    timezone: 'UTC',
    cli: 'claude',
    model: null,
    effort: null,
    gateCmd: 'exit 1',
    gateTimeoutSec: 60,
    budgetUsd: null,
    action: 'held-issue',
    prompt: 'Check docs drift.',
    enabled: true,
    gatePreset: null,
    state: { lastRunId: 'r2', lastStatus: 'skipped', lastUsd: 0, lastSpendKnown: true },
  },
  {
    id: 'bundle-perf',
    name: 'Bundle & perf regression',
    cadence: 'weekly',
    day: 'fri',
    time: '16:00',
    timezone: 'UTC',
    cli: 'codex',
    model: null,
    effort: null,
    gateCmd: 'exit 2',
    gateTimeoutSec: 60,
    budgetUsd: null,
    action: 'plan',
    prompt: 'Check bundle size.',
    enabled: false,
    gatePreset: null,
    state: { lastRunId: 'r3', lastStatus: 'gate-failed', lastUsd: 0, lastSpendKnown: true, gateExit: 2 },
  },
];

const SAMPLE_RUNS = {
  'flaky-sweep': [
    {
      id: 'r1',
      automationId: 'flaky-sweep',
      status: 'findings',
      trigger: 'scheduled',
      gateExit: 0,
      usd: 0.38,
      spendKnown: true,
      durationSec: 18,
      sha: 'abcdef1234567890',
      action: 'plan',
      planReady: true,
      startedAt: '2026-12-28T09:00:00Z',
      findingsSummary: 'Found 2 intermittent timeout cases in tests/checkout.test.mjs caused by shared port 4110.',
      findingsMarkdown: '## Checkout timeout\n\nFound 2 intermittent timeout cases in tests/checkout.test.mjs caused by shared port 4110.',
    },
    {
      id: 'r1-skip',
      automationId: 'flaky-sweep',
      status: 'skipped',
      trigger: 'scheduled',
      gateExit: 1,
      usd: 0,
      spendKnown: true,
      durationSec: 1,
      action: 'plan',
      planReady: false,
      startedAt: '2026-12-21T09:00:00Z',
    },
    {
      id: 'r1-fail',
      automationId: 'flaky-sweep',
      status: 'gate-failed',
      trigger: 'manual',
      gateExit: 2,
      usd: 0,
      spendKnown: true,
      durationSec: 1,
      action: 'plan',
      planReady: false,
      gateStderr: 'jq: state/flaky.json not found',
      startedAt: '2026-12-20T09:00:00Z',
    },
  ],
};

function jsonRes(status, data) {
  return Promise.resolve({
    ok: status >= 200 && status < 300,
    status,
    headers: { get: () => null },
    text: () => Promise.resolve(JSON.stringify(data)),
    json: () => Promise.resolve(data),
  });
}

function root(w) { return $(w, '#rules-automations'); }

async function bootAutomations({ role = 'admin', items = [], runs = {}, query = '?tab=rules&view=automations', handlers = {}, snapshot = full(), plans = [] } = {}) {
  const user = role === 'admin' ? 'alice' : 'bob';
  const before = `window.meReply = { ok: true, status: 200, json: () => Promise.resolve({ user: ${JSON.stringify(user)}, role: ${JSON.stringify(role)} }) };`;
  const calls = [];
  const w = v2({ query, before });
  const orig = w.fetch;
  let store = items.map((x) => ({ ...x }));
  const runStore = new Map(Object.entries(runs).map(([k, v]) => [k, v.slice()]));

  w.fetch = (url, opts) => {
    const o = opts || {};
    const u = String(url);
    const method = (o.method || 'GET').toUpperCase();
    const parsed = new URL(u, 'http://localhost');
    const path = parsed.pathname;
    if (path === '/me' || path === 'me') {
      return jsonRes(200, { user, role });
    }
    if (path.startsWith('/api/plans')) {
      calls.push({ method, path, url: u, body: o.body ? JSON.parse(o.body) : null });
      if (method === 'GET') return jsonRes(200, plans);
      return jsonRes(500, { error: 'unexpected plans mutation' });
    }
    if (path === '/api/automations' || path.startsWith('/api/automations/')) {
      const body = o.body ? JSON.parse(o.body) : null;
      calls.push({ method, path, url: u, query: parsed.searchParams.toString(), body });
      const key = `${method} ${path}`;
      if (handlers[key]) return handlers[key](parsed, body, store, runStore);
      if (method === 'GET' && path === '/api/automations') {
        return jsonRes(200, { repo: parsed.searchParams.get('repo'), automations: store, presets: PRESETS });
      }
      const mRuns = /^\/api\/automations\/([^/]+)\/runs$/.exec(path);
      if (method === 'GET' && mRuns) {
        const id = decodeURIComponent(mRuns[1]);
        return jsonRes(200, { repo: parsed.searchParams.get('repo'), automationId: id, runs: runStore.get(id) || [] });
      }
      if (method === 'POST' && path === '/api/automations') {
        const idx = store.findIndex((x) => x.id === body.id);
        const saved = { ...body, state: idx >= 0 ? store[idx].state : null, gatePreset: null };
        if (idx >= 0) store[idx] = saved;
        else store.push(saved);
        return jsonRes(idx >= 0 ? 200 : 201, { repo: body.repo, mode: idx >= 0 ? 'updated' : 'created', automation: saved });
      }
      const mToggle = /^\/api\/automations\/([^/]+)\/toggle$/.exec(path);
      if (method === 'POST' && mToggle) {
        const id = decodeURIComponent(mToggle[1]);
        const target = store.find((x) => x.id === id);
        target.enabled = body.enabled;
        return jsonRes(200, { repo: body.repo, automation: target });
      }
      const mRun = /^\/api\/automations\/([^/]+)\/run$/.exec(path);
      if (method === 'POST' && mRun) {
        const id = decodeURIComponent(mRun[1]);
        const rec = {
          id: 'r-manual-1',
          automationId: id,
          status: 'skipped',
          trigger: 'manual',
          gateExit: 1,
          usd: 0,
          spendKnown: true,
          durationSec: 1,
          action: 'plan',
          planReady: false,
          startedAt: '2026-12-31T01:00:00Z',
        };
        const prev = runStore.get(id) || [];
        runStore.set(id, [rec, ...prev]);
        return jsonRes(200, { repo: body.repo, status: 'skipped', badge: { label: 'Skipped', tone: 'muted' }, run: rec });
      }
      const mDel = /^\/api\/automations\/([^/]+)$/.exec(path);
      if (method === 'DELETE' && mDel) {
        const id = decodeURIComponent(mDel[1]);
        store = store.filter((x) => x.id !== id);
        runStore.delete(id);
        return jsonRes(200, { repo: parsed.searchParams.get('repo'), deleted: id });
      }
      return jsonRes(404, { error: `unmocked ${key}` });
    }
    return orig ? orig(url, opts) : jsonRes(404, {});
  };

  deliver(w, snapshot);
  await settle(); await settle(); await settle();
  return { w, calls };
}

function setInput(el, value) {
  el.value = value;
  el.dispatchEvent(new el.ownerDocument.defaultView.Event('input', { bubbles: true }));
}

function setSelect(el, value) {
  el.value = value;
  el.dispatchEvent(new el.ownerDocument.defaultView.Event('change', { bubbles: true }));
}

// Bug it catches: empty automations view showing blank space or missing admin create button.
test('Rules Schedules empty state shows New schedule for admins and hides Rules panels', async () => {
  const { w } = await bootAutomations({ role: 'admin', items: [] });
  const el = root(w);
  assert.equal(el.hidden, false);
  assert.equal($(w, '#grid').dataset.rulesView, 'automations');
  assert.equal($(w, '#sub-automations')?.getAttribute('aria-selected'), 'true');
  assert.match(el.textContent, /No schedules yet\./);
  assert.ok(act(el, 'auto-new'), 'admin sees New schedule button');
  assert.equal($(w, '#panel-rules').dataset.viewOff, 'true');
});

// Bug it catches: list or run history dropping Findings, Skipped · $0, or Gate failed chips or gate stderr.
test('Rules Schedules populated view renders Findings, Skipped · $0, and Gate failed chips', async () => {
  const { w } = await bootAutomations({ role: 'admin', items: SAMPLE_AUTOMATIONS, runs: SAMPLE_RUNS });
  const el = root(w);
  const text = el.textContent;
  assert.match(text, /Findings · \$0\.38/);
  assert.match(text, /Skipped · \$0\.00/);
  assert.match(text, /Gate failed · \$0\.00/);
  assert.match(text, /Gate exited 2/);
  assert.match(text, /Paused/);
  // Run history chips for the selected schedule
  assert.match(text, /Skipped · \$0/);
  assert.match(text, /Gate failed · \$0/);
  assert.match(text, /Found 2 intermittent timeout cases/);
  assert.ok(act(el, 'auto-open-plan'));
});

// Bug it catches: create/edit form failing to send edited gate command or output action (plan vs held-issue).
test('admin creates a schedule with gate command and held-issue action, then edits back to plan', async () => {
  const { w, calls } = await bootAutomations({ role: 'admin', items: [] });
  const el = root(w);
  act(el, 'auto-new').click();
  setInput(act(el, 'auto-name'), 'Nightly audit');
  assert.equal(act(el, 'auto-id').value, 'nightly-audit');
  setSelect(act(el, 'auto-cadence'), 'daily');
  setInput(act(el, 'auto-time'), '06:30');
  setInput(act(el, 'auto-gate'), 'git diff --quiet HEAD~1 HEAD && exit 1 || exit 0');
  setInput(act(el, 'auto-prompt'), 'Review recent changes for drift.');
  setSelect(act(el, 'auto-action'), 'held-issue');
  act(el, 'auto-save').click();
  await settle(); await settle();

  const createCall = calls.find((c) => c.method === 'POST' && c.path === '/api/automations');
  assert.ok(createCall, 'sent POST /api/automations');
  assert.equal(createCall.body.id, 'nightly-audit');
  assert.equal(createCall.body.cadence, 'daily');
  assert.equal(createCall.body.action, 'held-issue');
  assert.equal(createCall.body.gateCmd, 'git diff --quiet HEAD~1 HEAD && exit 1 || exit 0');
  assert.equal(createCall.body.day, undefined);

  // Edit gate command and switch output action to plan.
  setInput(act(el, 'auto-gate'), 'exit 0');
  setSelect(act(el, 'auto-action'), 'plan');
  act(el, 'auto-save').click();
  await settle(); await settle();

  const posts = calls.filter((c) => c.method === 'POST' && c.path === '/api/automations');
  assert.equal(posts.length, 2);
  assert.equal(posts[1].body.gateCmd, 'exit 0');
  assert.equal(posts[1].body.action, 'plan');
});

// Bug it catches: Run now, Pause/Resume, or 2-click Delete issuing wrong API calls or deleting on first click.
test('admin triggers Run now, Pause/Resume, and 2-click Delete', async () => {
  const { w, calls } = await bootAutomations({ role: 'admin', items: [SAMPLE_AUTOMATIONS[0]], runs: SAMPLE_RUNS });
  const el = root(w);

  act(el, 'auto-run').click();
  await settle(); await settle(); await settle();
  const runCall = calls.find((c) => c.method === 'POST' && c.path === '/api/automations/flaky-sweep/run');
  assert.ok(runCall, 'Run now called /run');
  assert.match(el.textContent, /Run finished: Skipped · \$0\.00/);

  act(el, 'auto-toggle').click();
  await settle(); await settle();
  const pauseCall = calls.find((c) => c.method === 'POST' && c.path === '/api/automations/flaky-sweep/toggle');
  assert.equal(pauseCall.body.enabled, false);
  assert.equal(act(el, 'auto-toggle').textContent, 'Resume');

  // First Delete click only arms confirmation; no DELETE is sent yet.
  act(el, 'auto-delete').click();
  assert.equal(act(el, 'auto-delete').textContent, 'Confirm delete?');
  assert.equal(calls.filter((c) => c.method === 'DELETE').length, 0);

  // Second click deletes.
  act(el, 'auto-delete').click();
  await settle(); await settle();
  const delCall = calls.find((c) => c.method === 'DELETE' && c.path === '/api/automations/flaky-sweep');
  assert.ok(delCall, 'second click sent DELETE');
  assert.match(delCall.query, /repo=/);
  assert.match(el.textContent, /No schedules yet\./);
});

// Bug it catches: non-admin viewers seeing create, edit, save, run, pause, or delete mutation controls.
test('non-admin viewer sees read-only schedules and findings with no mutation controls', async () => {
  const { w } = await bootAutomations({ role: 'member', items: SAMPLE_AUTOMATIONS, runs: SAMPLE_RUNS });
  const el = root(w);
  assert.match(el.textContent, /Read-only view/);
  assert.match(el.textContent, /Flaky test sweep/);
  assert.match(el.textContent, /Found 2 intermittent timeout cases/);
  for (const forbidden of ['auto-new', 'auto-save', 'auto-run', 'auto-toggle', 'auto-delete', 'auto-gate-preset']) {
    assert.equal(act(el, forbidden), null, `non-admin must not see ${forbidden}`);
  }
  assert.equal(act(el, 'auto-gate').disabled, true);
  assert.equal(act(el, 'auto-action').disabled, true);
  assert.ok(act(el, 'auto-open-plan'), 'Open findings in Plan remains read-only safe');
});

// Bug it catches: Open findings in Plan dropping report markdown, filing an issue, or skipping redraw after Plan visited.
test('Open findings in Plan prefills the Plan brief composer without filing an issue', async () => {
  const { w, calls } = await bootAutomations({ role: 'admin', items: [SAMPLE_AUTOMATIONS[0]], runs: SAMPLE_RUNS });
  const el = root(w);
  act(el, 'auto-open-plan').click();
  await settle(); await settle();

  assert.equal(w.DASH_APP.tab, 'plan');
  const brief = $(w, '#plan-brief');
  assert.ok(brief, 'Plan brief textarea is mounted');
  assert.match(brief.value, /## Checkout timeout/);
  assert.match(brief.value, /shared port 4110/);
  assert.equal(calls.filter((c) => c.path.startsWith('/api/plans') && c.method !== 'GET').length, 0, 'never POSTs to /api/plans');
});

// Bug it catches: background snapshot redraw overwriting unsaved gate command draft or resetting selected schedule.
test('background refresh preserves selected schedule and unsaved gate edit', async () => {
  const { w } = await bootAutomations({ role: 'admin', items: SAMPLE_AUTOMATIONS, runs: SAMPLE_RUNS });
  const el = root(w);
  act(el, 'auto-pick-docs-drift').click();
  await settle(); await settle();
  setInput(act(el, 'auto-gate'), 'test -f custom-flag');

  const d2 = full();
  d2.panels.rules.readAt = '2026-12-31T01:05:00Z';
  refresh(w);
  deliver(w, d2);
  await settle(); await settle();

  assert.equal(act(el, 'auto-pick-docs-drift').getAttribute('aria-pressed'), 'true');
  assert.equal(act(el, 'auto-gate').value, 'test -f custom-flag');
});

// Bug it catches: server save error swallowed silently instead of shown inline.
test('server error on Save surfaces inline alert and keeps draft', async () => {
  const { w } = await bootAutomations({
    role: 'admin',
    items: [SAMPLE_AUTOMATIONS[0]],
    runs: SAMPLE_RUNS,
    handlers: {
      'POST /api/automations': () => jsonRes(400, { error: 'invalid timezone "Mars/Phobos"' }),
    },
  });
  const el = root(w);
  setInput(act(el, 'auto-timezone'), 'Mars/Phobos');
  act(el, 'auto-save').click();
  await settle(); await settle();
  assert.match(el.textContent, /invalid timezone "Mars\/Phobos"/);
  assert.equal(act(el, 'auto-timezone').value, 'Mars/Phobos');
});

// Bug it catches: Open findings in Plan opening the previously visited Plan stage (2. Decisions) instead of the brief composer.
test('Open findings in Plan opens the brief composer even after visiting 2. Decisions', async () => {
  const savedPlan = {
    id: '0123456789ab',
    planRev: 1,
    cli: 'claude',
    model: 'claude-opus-5-5',
    effort: 'high',
    planusd: 5,
    state: 'done',
    run: 1,
    created: '2026-12-08T05:00:00Z',
    updated: '2026-12-08T05:01:00Z',
    reason: '',
    spent: 0.12,
  };
  const { w } = await bootAutomations({
    role: 'admin',
    items: [SAMPLE_AUTOMATIONS[0]],
    runs: SAMPLE_RUNS,
    query: '?tab=plan',
    plans: [savedPlan],
  });
  $(w, '#plan-stage-2').click();
  await settle(); await settle();
  assert.equal($(w, '#page-title').textContent, '2. Decisions');

  $(w, '#nav-rules').click();
  await settle();
  $(w, '#sub-automations').click();
  await settle(); await settle();

  act(root(w), 'auto-open-plan').click();
  await settle(); await settle();

  assert.equal(w.DASH_APP.tab, 'plan');
  assert.notEqual($(w, '#page-title').textContent, '2. Decisions');
  const brief = $(w, '#plan-brief');
  assert.ok(brief, 'Plan brief textarea is mounted');
  assert.match(brief.value, /## Checkout timeout/);
});

// Bug it catches: multi-project Boards hiding #page-scope on Rules -> Schedules under "All projects".
test('Schedules shows project switcher on multi-project Boards and reloads when steered', async () => {
  const d = two();
  const r = d.panels.rules.data;
  r.repos = ['sample', 'widgetshop'];
  r.others = { widgetshop: { ...JSON.parse(JSON.stringify(r)), repo: 'widgetshop', repos: undefined, others: undefined } };
  const { w, calls } = await bootAutomations({
    role: 'admin',
    items: SAMPLE_AUTOMATIONS,
    runs: SAMPLE_RUNS,
    snapshot: d,
    handlers: {
      'GET /api/automations': (parsed) => {
        const repo = parsed.searchParams.get('repo');
        const list = repo === 'widgetshop'
          ? [{ ...SAMPLE_AUTOMATIONS[1], id: 'ws-check', name: 'Widgetshop check' }]
          : SAMPLE_AUTOMATIONS;
        return jsonRes(200, { repo, automations: list, presets: PRESETS });
      },
    },
  });
  const chip = $(w, '#page-scope');
  assert.equal(chip.hidden, false);
  assert.equal(chip.textContent, 'sample');
  chip.click();
  $(w, '#steer [data-project="widgetshop"]').click();
  await settle(); await settle();
  assert.equal(chip.textContent, 'widgetshop');
  assert.ok(calls.some((c) => c.method === 'GET' && c.path === '/api/automations' && c.query === 'repo=widgetshop'));
  assert.match(root(w).textContent, /Widgetshop check/);
});

// Bug it catches: Run now overwriting another schedule's run history when switched mid-run or firing duplicate /runs fetches.
test('Run now avoids duplicate /runs fetch and does not overwrite another schedule run list', async () => {
  const runsByAuto = {
    'flaky-sweep': SAMPLE_RUNS['flaky-sweep'],
    'docs-drift': [{
      id: 'r-docs-1',
      automationId: 'docs-drift',
      status: 'skipped',
      trigger: 'scheduled',
      gateExit: 1,
      usd: 0,
      spendKnown: true,
      durationSec: 1,
      action: 'held-issue',
      planReady: false,
      findingsSummary: 'Docs schedule run marker.',
      startedAt: '2026-12-29T07:00:00Z',
    }],
  };
  let resolveRun;
  const { w, calls } = await bootAutomations({
    role: 'admin',
    items: SAMPLE_AUTOMATIONS.slice(0, 2),
    runs: runsByAuto,
    handlers: {
      'POST /api/automations/flaky-sweep/run': () => new Promise((res) => { resolveRun = res; }),
    },
  });
  const el = root(w);

  // Staying on flaky-sweep: exactly one GET /runs for flaky-sweep after POST /run resolves.
  const beforeCalls = calls.length;
  act(el, 'auto-run').click();
  await settle();
  resolveRun(jsonRes(200, {
    repo: 'sample',
    status: 'skipped',
    badge: { label: 'Skipped', tone: 'muted' },
    run: { id: 'r-flaky-new', automationId: 'flaky-sweep', status: 'skipped', gateExit: 1, usd: 0, spendKnown: true, startedAt: '2026-12-31T01:00:00Z' },
  }));
  await settle(); await settle(); await settle();
  const afterCalls = calls.slice(beforeCalls);
  assert.equal(afterCalls.filter((c) => c.method === 'GET' && c.path === '/api/automations/flaky-sweep/runs').length, 1);

  // Switching to docs-drift while flaky-sweep fails with data.run: docs-drift run list stays intact.
  act(el, 'auto-run').click();
  await settle();
  act(el, 'auto-pick-docs-drift').click();
  await settle(); await settle();
  resolveRun(jsonRes(502, {
    error: 'lane ask exited 1',
    status: 'failed',
    run: { id: 'r-flaky-err', automationId: 'flaky-sweep', status: 'failed', error: 'flaky error leak', startedAt: '2026-12-31T01:05:00Z' },
  }));
  await settle(); await settle();
  assert.match(el.textContent, /Docs schedule run marker\./);
  assert.doesNotMatch(el.textContent, /flaky error leak/);

  // Switching to docs-drift while flaky-sweep succeeds: docs-drift run list stays intact.
  act(el, 'auto-pick-flaky-sweep').click();
  await settle(); await settle();
  act(el, 'auto-run').click();
  await settle();
  act(el, 'auto-pick-docs-drift').click();
  await settle(); await settle();
  resolveRun(jsonRes(200, {
    repo: 'sample',
    status: 'skipped',
    badge: { label: 'Skipped', tone: 'muted' },
    run: { id: 'r-flaky-ok-2', automationId: 'flaky-sweep', status: 'skipped', gateExit: 1, usd: 0, spendKnown: true, startedAt: '2026-12-31T01:06:00Z' },
  }));
  await settle(); await settle(); await settle();
  assert.match(el.textContent, /Docs schedule run marker\./);
  assert.doesNotMatch(el.textContent, /Found 2 intermittent timeout cases/);
});

// Bug it catches: typing a custom gate command leaving auto-gate-preset stuck on the old preset so re-selecting fires no change.
test('editing Gate command clears Gate preset select so re-selecting it restores the preset command', async () => {
  const { w } = await bootAutomations({ role: 'admin', items: [SAMPLE_AUTOMATIONS[0]], runs: SAMPLE_RUNS });
  const el = root(w);
  const preset = act(el, 'auto-gate-preset');
  const gate = act(el, 'auto-gate');
  setSelect(preset, 'recent-commits');
  assert.equal(gate.value, PRESETS[0].gateCmd);

  setInput(gate, 'test -f custom.flag');
  assert.equal(preset.value, '');

  setSelect(preset, 'recent-commits');
  assert.equal(gate.value, PRESETS[0].gateCmd);
});
