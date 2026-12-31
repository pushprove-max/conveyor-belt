// SPDX-License-Identifier: Apache-2.0
// Focused jsdom view tests for Health CLI Accounts, Needs You pool alerts, the 4-CLI Sign-In Modal, removal
// conflicts, immediate code clearing, active-job cancellation, OpenCode PTY/fallback, and non-admin visibility.
import assert from 'node:assert/strict';
import { advance, cases, deliver, full, iso, panel, read, settle, T0 } from './dashboard-view.helpers.mjs';
import { live, v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const SIGNIN_RULES = read('parts/ct-cli-signin-rules.js');
const SIGNIN_MODAL = read('parts/ct-cli-signin.js');

const jsonResp = (data, status = 200) => ({
  ok: status >= 200 && status < 300,
  status,
  headers: { get: (k) => (k.toLowerCase() === 'content-type' ? 'application/json' : null) },
  json: async () => data,
  text: async () => JSON.stringify(data),
});

function populatedData() {
  const d = full();
  const h = d.panels.health.data;
  h.host = { name: 'build-linux-01', local: false, reachable: true, error: null };
  h.accounts = { list: [
    { machine: 'build-linux-01', name: 'default', default: true, email: 'primary@example.com', usedPct: 98, fiveHourPct: 42, resetsAt: iso(T0 + 86400000), readAt: iso(T0 - 60000), cards: true, usedFor: ['cards of sample: build'] },
    { machine: 'build-linux-01', name: 'second', email: 'backup@example.com', usedPct: 34, fiveHourPct: 18, resetsAt: iso(T0 + 172800000), readAt: iso(T0 - 60000), cards: true, usedFor: ['cards of sample: build'] },
  ] };
  h.limit.codexAccounts = [
    { account: 'codex-a@example.com', sig: 'sig-cx-default', usedPct: 64, fiveHour: { usedPct: 28 }, resetsAt: iso(T0 + 86400000), readAt: iso(T0 - 60000) },
    { account: 'codex-b@example.com', sig: 'sig-cx-team2', usedPct: 19, resetsAt: iso(T0 + 172800000), readAt: iso(T0 - 60000) },
  ];
  h.records[0].guard = {
    at: 98, fiveHourAt: 80, codexAt: 95, codexFiveHourAt: null,
    accounts: [
      { cli: 'claude', account: null, status: 'at guard', pct: 98, fiveHourPct: 42, email: 'primary@example.com', uses: ['build'] },
      { cli: 'claude', account: 'second', status: 'in use', pct: 34, fiveHourPct: 18, email: 'backup@example.com', uses: ['build'] },
      { cli: 'codex', account: 'codex:', sig: 'sig-cx-default', status: 'in use', pct: 64, fiveHourPct: 28, uses: ['review'] },
      { cli: 'codex', account: 'codex:team-2', sig: 'sig-cx-team2', status: 'ready', pct: 19, uses: ['review'] },
    ],
  };
  return d;
}

function bootAccounts({ role = 'admin', route = '?tab=overview&view=health', list = ['health', 'needs', 'rules'], fetchHandler = null } = {}) {
  const calls = [];
  const w = v2({
    list,
    query: route,
    before: `window.meReply = { ok: true, status: 200, json: () => Promise.resolve({ user: 'tester', role: ${JSON.stringify(role)} }) };`,
    extra: `${SIGNIN_RULES}\n${SIGNIN_MODAL}`,
  });
  const origFetch = w.fetch.bind(w);
  w.fetch = async (url, opt) => {
    const u = String(url);
    if (u.startsWith('/api/accounts/')) {
      const body = opt?.body ? JSON.parse(opt.body) : null;
      calls.push({ url: u, body });
      if (fetchHandler) return fetchHandler(u, body, w);
      if (u === '/api/accounts/list') {
        return jsonResp({
          ok: true,
          accounts: {
            claude: [
              { name: 'default', isDefault: true, configDir: '~/.claude', hasCredentials: true, state: null },
              { name: 'second', isDefault: false, configDir: '~/.claude-second', hasCredentials: true, state: null },
            ],
            codex: [
              { name: 'default', isDefault: true, home: '~/.codex', hasCredentials: true, state: null },
              { name: 'team-2', isDefault: false, home: '~/.codex-team-2', hasCredentials: true, state: null },
            ],
            antigravity: [{ name: 'default', isDefault: true, state: null }],
            opencode: [{ name: 'default', isDefault: true, state: null }],
          },
          activeJob: null,
        });
      }
      return jsonResp({ ok: false, error: 'host_error' }, 502);
    }
    return origFetch(url, opt);
  };
  w.DASH_APP.update.setMe({ user: 'tester', role });
  return { w, calls };
}

// Bug it catches: Health missing KPI strip/host/4 groups/guard ticks, or 409 removal conflict hiding referencing projects.
test('Health renders KPI strip, 4 CLI groups, Refresh usage, two-click Remove, and 409 conflict project list', async () => {
  const { w, calls } = bootAccounts({
    role: 'admin',
    fetchHandler: (url, body) => {
      if (url === '/api/accounts/list') {
        return jsonResp({
          ok: true,
          accounts: {
            claude: [
              { name: 'default', isDefault: true, configDir: '~/.claude', hasCredentials: true, state: null },
              { name: 'second', isDefault: false, configDir: '~/.claude-second', hasCredentials: true, state: null },
            ],
            codex: [{ name: 'default', isDefault: true, home: '~/.codex', hasCredentials: true, state: null }],
            antigravity: [{ name: 'default', isDefault: true, state: null }],
            opencode: [{ name: 'default', isDefault: true, state: null }],
          },
          activeJob: null,
        });
      }
      if (url === '/api/accounts/remove') {
        assert.deepEqual(body, { cli: 'claude', account: 'second' });
        return jsonResp({
          ok: false,
          error: 'account_in_use',
          message: 'this account is referenced by one or more projects',
          affectedProjects: ['alpha-repo', 'beta-repo'],
        }, 409);
      }
      return jsonResp({ ok: false, error: 'host_error' }, 502);
    },
  });
  deliver(w, populatedData());
  await settle(w);

  const hPanel = panel(w, 'health');
  assert.ok(hPanel.querySelector('.acct-kpi-strip'), 'KPI strip rendered');
  assert.equal(hPanel.querySelectorAll('.acct-kpi-tile').length, 4);
  assert.match(hPanel.querySelector('.cli-accts').textContent, /build-linux-01/);
  assert.match(hPanel.querySelector('.cli-accts').textContent, /Build host only/);
  assert.equal(hPanel.querySelectorAll('[data-cli-group]').length, 4);
  assert.ok(hPanel.querySelector('[data-act="refresh-usage"]'));
  assert.ok(hPanel.querySelectorAll('.acct-meter-tick').length >= 2, 'guard markers rendered');
  assert.ok(hPanel.querySelector('[data-act="acct-add-claude"]'));
  assert.ok(hPanel.querySelector('[data-act="acct-add-codex"]'));
  assert.equal(hPanel.querySelector('[data-act="acct-remove-claude-default"]'), null, 'default account cannot be removed');
  assert.equal(hPanel.querySelector('[data-act="acct-remove-codex-default"]'), null, 'default Codex account normalized from codex: cannot be removed');
  assert.ok(hPanel.querySelector('[data-act="acct-remove-codex-team-2"]'), 'named Codex account normalized from codex:team-2');
  assert.equal(hPanel.querySelector('[data-acct="codex:codex:"]'), null, 'no duplicate codex: row');

  const rmBtn = hPanel.querySelector('[data-act="acct-remove-claude-second"]');
  assert.ok(rmBtn);
  rmBtn.click();
  assert.equal(calls.filter((c) => c.url === '/api/accounts/remove').length, 0, 'first click only arms Remove');
  rmBtn.click();
  await settle(w);
  assert.equal(calls.filter((c) => c.url === '/api/accounts/remove').length, 1);
  const conflict = hPanel.querySelector('.acct-conflict');
  assert.ok(conflict, '409 conflict banner rendered inline');
  assert.match(conflict.textContent, /alpha-repo/);
  assert.match(conflict.textContent, /beta-repo/);
  assert.match(conflict.textContent, /No project rules were changed/);
});

// Bug it catches: non-admin Board member seeing sign-in controls, Add/Remove buttons, OAuth links, or emails.
test('Non-admin views hide all sign-in controls, Add/Remove buttons, OAuth links, and emails', async () => {
  const { w, calls } = bootAccounts({ role: 'member' });
  const d = populatedData();
  const earlier = Math.floor((T0 + 3600000) / 1000);
  d.panels.health.data.records[0].guard.accounts = [
    { cli: 'claude', account: null, status: 'sign in needed', email: 'primary@example.com', uses: ['build'] },
    { cli: 'claude', account: 'second', status: 'limit until 18:00', until: earlier, email: 'backup@example.com', uses: ['build'] },
    { cli: 'codex', account: 'default', status: 'in use', pct: 20, uses: ['review'] },
  ];
  deliver(w, d);
  await settle(w);

  assert.equal(calls.length, 0, 'non-admin never calls /api/accounts/*');
  const hText = panel(w, 'health').textContent;
  const nText = panel(w, 'needs').textContent;
  assert.doesNotMatch(hText, /primary@example\.com|backup@example\.com|codex-a@example\.com|codex-b@example\.com/);
  assert.doesNotMatch(nText, /primary@example\.com|backup@example\.com|codex-a@example\.com|codex-b@example\.com/);
  assert.equal(panel(w, 'health').querySelector('[data-act^="acct-add-"], [data-act^="acct-reauth-"], [data-act^="acct-remove-"], [data-act^="acct-signin-"]'), null);
  assert.equal(panel(w, 'needs').querySelector('[data-act^="needs-signin-"], [data-act^="needs-add-backup-"]'), null);
  assert.ok(panel(w, 'needs').querySelector('[data-act="needs-view-accounts-claude"]'), 'View all CLI accounts link still visible');
  assert.equal(w.CT_CLI_SIGNIN.open({ cli: 'claude', intent: 'reauth' }), false, 'modal refuses non-admin');
});

// Bug it catches (E1, E4, E8, E9, E10): pasted code lingering on submit/close/tab switch, active login job not
// cancelled on switch/close/Ctrl+K, poll wiping code input, copy swallowing errors, Codex body countdown frozen,
// or fixed backend login errors missing actionable feedback.
test('Sign-in modal clears pasted codes immediately, cancels active job on tab switch/close/Ctrl+K, and handles fixed errors', async () => {
  let startCount = 0;
  let nextStartErr = null;
  let pollMode = 'waiting';
  const { w, calls } = bootAccounts({
    role: 'admin',
    fetchHandler: (url, body) => {
      if (url === '/api/accounts/login/start') {
        if (nextStartErr) {
          const code = nextStartErr;
          nextStartErr = null;
          return jsonResp({ ok: false, error: code }, 409);
        }
        startCount += 1;
        const jobId = `lg-${startCount}-abcdef12`;
        if (body.cli === 'claude') {
          return jsonResp({
            ok: true,
            flowToken: `tok_${startCount}_0123456789abcdef`,
            job: { jobId, cli: 'claude', intent: body.intent, account: body.account || null, phase: 'waiting', prompt: { url: 'https://claude.ai/oauth/authorize?code=true&client_id=abc' }, expiresAt: iso(T0 + 600000) },
          });
        }
        if (body.cli === 'codex') {
          return jsonResp({
            ok: true,
            flowToken: `tok_${startCount}_0123456789abcdef`,
            job: { jobId, cli: 'codex', intent: body.intent, account: body.account || null, phase: 'waiting', prompt: { url: 'https://auth.openai.com/codex/device', code: 'K7M4-9XP2' }, expiresAt: iso(T0 + 900000) },
          });
        }
        if (body.cli === 'antigravity') {
          return jsonResp({
            ok: true,
            flowToken: `tok_${startCount}_0123456789abcdef`,
            job: {
              jobId, cli: 'antigravity', intent: 'reauth', account: null, phase: 'failed',
              error: 'verification_required',
              verificationUrl: 'https://accounts.google.com/v3/signin/continue?sarp=1&continue=https%3A%2F%2Faccounts.google.com%2F',
              expiresAt: iso(T0 + 300000),
            },
          });
        }
        if (body.cli === 'opencode') {
          return jsonResp({
            ok: true,
            flowToken: `tok_${startCount}_0123456789abcdef`,
            job: { jobId, cli: 'opencode', intent: 'reauth', account: null, phase: 'waiting', prompt: { mode: 'pty' }, expiresAt: iso(T0 + 900000) },
          });
        }
      }
      if (url === '/api/accounts/login/code') return jsonResp({ ok: true, jobId: body.jobId, accepted: true });
      if (url === '/api/accounts/login/cancel') return jsonResp({ ok: true, job: null });
      if (url === '/api/accounts/login/poll') {
        if (pollMode === 'waiting') {
          return jsonResp({
            ok: true,
            job: { jobId: body.jobId, cli: 'claude', phase: 'waiting', prompt: { url: 'https://claude.ai/oauth/authorize?code=true&client_id=abc' }, expiresAt: iso(T0 + 600000) },
          });
        }
        return jsonResp({ ok: true, job: { jobId: body.jobId, cli: 'claude', phase: 'verifying' } });
      }
      if (url === '/api/accounts/login/ticket') return jsonResp({ ok: false, error: 'forbidden', message: 'Terminals are disabled for this session.' }, 403);
      return jsonResp({ ok: true, accounts: { claude: [], codex: [], antigravity: [], opencode: [] } });
    },
  });
  deliver(w, populatedData());
  await settle(w);

  assert.equal(w.CT_CLI_SIGNIN.open({ cli: 'claude', intent: 'add', hostName: 'build-linux-01', existingNames: { claude: ['default', 'second'] } }), true);
  const body = () => w.document.getElementById('cli-signin-body');
  const nameIn = body().querySelector('#cli-signin-name');
  nameIn.value = 'bad name!';
  nameIn.dispatchEvent(new w.Event('input'));
  assert.equal(nameIn.value, 'bad name!', 'input must never be silently rewritten');
  assert.match(body().querySelector('#cli-signin-name-err').textContent, /Spaces and symbols/);

  nameIn.value = 'third';
  nameIn.dispatchEvent(new w.Event('input'));
  body().querySelector('[data-signin-start="claude"]').click();
  await settle(w);
  assert.ok(body().querySelector('a[href^="https://claude.ai/oauth/authorize"]'));

  // E9: copy failure reports unavailability instead of pretending "Copied"
  const copyLinkBtn = body().querySelector('.cli-copy');
  assert.ok(copyLinkBtn);
  Object.defineProperty(w.navigator, 'clipboard', { configurable: true, value: { writeText: () => Promise.reject(new Error('denied')) } });
  copyLinkBtn.click();
  await settle(w);
  assert.equal(copyLinkBtn.textContent, 'Copy is not available in this browser');

  // E1: unchanged waiting poll must not wipe code being typed
  const codeIn = body().querySelector('#cli-signin-code');
  codeIn.value = 'typing-in-progress';
  advance(w, 2000);
  await settle(w);
  assert.equal(body().querySelector('#cli-signin-code'), codeIn, 'poll keeps live input node');
  assert.equal(codeIn.value, 'typing-in-progress', 'poll keeps typed code while waiting');

  // E8: immediate code clearing on tab switch + active job cancelled
  body().querySelector('[data-signin-tab="codex"]').click();
  assert.equal(codeIn.value, '', 'code input clears synchronously on tab switch');
  await settle(w);
  assert.equal(calls.filter((c) => c.url === '/api/accounts/login/cancel').length, 1);

  // Codex device code + anti-phishing confirmation + E10 both countdowns tick
  const codexName = body().querySelector('#cli-signin-name');
  codexName.value = 'review';
  codexName.dispatchEvent(new w.Event('input'));
  assert.match(body().querySelector('#cli-signin-name-err').textContent, /reserved for Codex/);
  codexName.value = 'team-3';
  codexName.dispatchEvent(new w.Event('input'));
  body().querySelector('[data-signin-start="codex"]').click();
  await settle(w);
  assert.match(body().textContent, /K7M4-9XP2/);
  assert.match(body().textContent, /Confirm host & account/);
  assert.match(body().textContent, /build-linux-01/);
  const cds = body().querySelectorAll('[data-signin-countdown]');
  assert.equal(cds.length, 2, 'header and Codex body countdowns rendered');
  const cdBefore = cds[1].textContent;
  w.clock += 5000;
  w.Date.now = () => w.clock;
  w.intervals.filter((t) => t.ms === 1000).forEach((t) => t.fn());
  assert.notEqual(cds[1].textContent, cdBefore, 'Codex body polling countdown ticks');

  // Antigravity VALIDATION_REQUIRED shows verified link + Restart button
  body().querySelector('[data-signin-tab="antigravity"]').click();
  await settle(w);
  assert.equal(calls.filter((c) => c.url === '/api/accounts/login/cancel').length, 2, 'Codex job cancelled on tab switch');
  body().querySelector('[data-signin-start="antigravity"]').click();
  await settle(w);
  assert.match(body().textContent, /VALIDATION_REQUIRED/);
  assert.ok(body().querySelector('a[href^="https://accounts.google.com/v3/signin/continue"]'));
  assert.ok(body().querySelector('[data-signin-restart="antigravity"]'));

  // E8: all fixed login errors render actionable feedback
  for (const [code, expected] of [
    ['login_expired', /timed out/i],
    ['identity_mismatch', /does not match/i],
    ['account_busy', /live card is currently using/i],
    ['host_too_old', /Update Conveyor on the build host/i],
    ['credential_store_unavailable', /keyring or file auth store/i],
  ]) {
    nextStartErr = code;
    body().querySelector('[data-signin-tab="opencode"]').click();
    await settle(w);
    body().querySelector('[data-signin-tab="antigravity"]').click();
    await settle(w);
    body().querySelector('[data-signin-start="antigravity"]').click();
    await settle(w);
    assert.match(body().querySelector('.cli-signin-error')?.textContent || '', expected, `error ${code} rendered`);
  }

  // OpenCode falls back to copyable conveyor.sh login opencode when ticket is denied
  body().querySelector('[data-signin-tab="opencode"]').click();
  await settle(w);
  body().querySelector('[data-signin-start="opencode"]').click();
  await settle(w);
  assert.match(body().textContent, /localhost/);
  assert.match(body().textContent, /conveyor\.sh login opencode/);
  const ocCancelBefore = calls.filter((c) => c.url === '/api/accounts/login/cancel').length;
  await w.CT_CLI_SIGNIN.close();
  assert.equal(w.CT_CLI_SIGNIN.isOpen(), false);
  assert.equal(calls.filter((c) => c.url === '/api/accounts/login/cancel').length, ocCancelBefore + 1, 'close() cancels active login job');

  // E8: immediate code clear on submit and close, plus E4 Ctrl+K overlay dismissal cancels active job and frees Escape
  pollMode = 'verifying';
  w.CT_CLI_SIGNIN.open({ cli: 'claude', intent: 'reauth', account: 'second', autoStart: true });
  await settle(w);
  const codeSubmitIn = body().querySelector('#cli-signin-code');
  codeSubmitIn.value = 'secret-one-time-code';
  const submitP = body().querySelector('[data-signin-submit]').click();
  assert.equal(codeSubmitIn.value, '', 'code input clears synchronously on submit');
  await submitP;
  await settle(w);
  assert.equal(calls.find((c) => c.url === '/api/accounts/login/code')?.body?.code, 'secret-one-time-code');
  await w.CT_CLI_SIGNIN.close();

  pollMode = 'waiting';
  w.CT_CLI_SIGNIN.open({ cli: 'claude', intent: 'reauth', account: 'second', autoStart: true });
  await settle(w);
  const codeCloseIn = body().querySelector('#cli-signin-code');
  codeCloseIn.value = 'secret-before-close';
  const closeCancelBefore = calls.filter((c) => c.url === '/api/accounts/login/cancel').length;
  await w.CT_CLI_SIGNIN.close();
  assert.equal(codeCloseIn.value, '', 'code input clears on close');
  assert.equal(calls.filter((c) => c.url === '/api/accounts/login/cancel').length, closeCancelBefore + 1);

  w.CT_CLI_SIGNIN.open({ cli: 'claude', intent: 'reauth', account: 'second', autoStart: true });
  await settle(w);
  const codeCmdkIn = body().querySelector('#cli-signin-code');
  codeCmdkIn.value = 'secret-before-cmdk';
  const cmdkCancelBefore = calls.filter((c) => c.url === '/api/accounts/login/cancel').length;
  w.DASH_APP.heldIssues = () => [];
  w.document.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'k', ctrlKey: true, bubbles: true, cancelable: true }));
  await settle(w);
  assert.equal(codeCmdkIn.value, '', 'Ctrl+K clears pasted code');
  assert.equal(w.CT_CLI_SIGNIN.isOpen(), false, 'Ctrl+K marks modal closed');
  assert.equal(calls.filter((c) => c.url === '/api/accounts/login/cancel').length, cmdkCancelBefore + 1, 'Ctrl+K cancels active login job');
  assert.equal(w.document.getElementById('cmdk').hidden, false);
  w.document.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
  assert.equal(w.document.getElementById('cmdk').hidden, true, 'Escape closes cmdk instead of being trapped by sign-in modal');
});

// Bug it catches: Needs You failing to redraw when /me resolves as admin after initial render, hiding sign-in buttons,
// or failing to open the modal for the affected CLI / hiding earliest recovery across mixed states.
test('Needs You pool alert displays earliest recovery and admin buttons open the sign-in modal', async () => {
  const { w } = bootAccounts({ role: 'member', route: '?tab=overview&view=active' });
  const d = populatedData();
  const earlier = Math.floor((T0 + 3600000) / 1000);
  d.panels.health.data.records[0].guard.accounts = [
    { cli: 'claude', account: null, status: 'sign in needed', uses: ['build'] },
    { cli: 'claude', account: 'second', status: 'limit until 18:00', until: earlier, uses: ['build'] },
    { cli: 'codex', account: 'default', status: 'in use', pct: 20, uses: ['review'] },
  ];
  deliver(w, d);
  await settle(w);
  assert.equal(panel(w, 'needs').querySelector('[data-act="needs-signin-claude"]'), null, 'non-admin sees no sign-in button');
  w.DASH_APP.update.setMe({ user: 'tester', role: 'admin' });
  await settle(w);
  const alert = panel(w, 'needs').querySelector('[data-pool-alert="claude"]');
  assert.ok(alert);
  assert.match(alert.textContent, /Earliest recovery:/);
  assert.match(alert.textContent, /Codex, Antigravity, OpenCode cards continue running/);
  alert.querySelector('[data-act="needs-add-backup-claude"]').click();
  const addName = w.document.querySelector('#cli-signin-name');
  addName.value = 'second';
  addName.dispatchEvent(new w.Event('input'));
  assert.match(w.document.querySelector('#cli-signin-name-err').textContent, /already exists|duplicate/i, 'E7: Needs You add backup rejects duplicate account');
  await w.CT_CLI_SIGNIN.close();

  alert.querySelector('[data-act="needs-signin-claude"]').click();
  assert.equal(w.CT_CLI_SIGNIN.isOpen(), true);
  assert.equal(w.document.querySelector('[data-signin-tab="claude"]').getAttribute('aria-selected'), 'true');
  await w.CT_CLI_SIGNIN.close();
});

// Bug it catches (E6): needsPanel omitted reads: ['health'], so live SSE health updates left Needs You pool alerts stale
// when needs stayed empty (drawnFrom() skipped same() in empty state).
test('Needs You pool alert updates on live SSE health event even when needs is empty', async () => {
  const d = populatedData();
  const emptyNeeds = d.panels.needs.data;
  emptyNeeds.cards = { blocked: [], waiting: [], asks: [], before: [], pipeline: [], farDeps: [] };
  emptyNeeds.decisions = [];
  emptyNeeds.entries = {};
  emptyNeeds.tests = [];
  emptyNeeds.engines = [];
  emptyNeeds.testRules = [];
  emptyNeeds.prices = [];
  emptyNeeds.unserved = [];
  emptyNeeds.retrying = [];
  d.panels.health.data.accounts = { list: [] };
  d.panels.health.data.limits = [];
  d.panels.health.data.records[0].guard.accounts = [
    { cli: 'codex', account: 'codex:', status: 'in use', pct: 20, uses: ['review'] },
  ];
  const w = live({ query: '?tab=overview&view=active', open: ['needs'] }, d);
  await settle(w);
  assert.equal(panel(w, 'needs').querySelector('[data-pool-alert="claude"]'), null);
  const nextHealth = structuredClone(d.panels.health);
  nextHealth.data.records[0].guard.accounts = [
    { cli: 'claude', account: null, status: 'sign in needed', uses: ['build'] },
    { cli: 'codex', account: 'codex:', status: 'in use', pct: 20, uses: ['review'] },
  ];
  w.sources[0].emit('panel', { id: 'health', part: nextHealth, rev: 99, updatedAt: d.updatedAt });
  await settle(w);
  assert.ok(panel(w, 'needs').querySelector('[data-pool-alert="claude"]'), 'SSE health update redraws empty Needs You pool alert');
});

// Bug it catches: OpenCode PTY failing to disable scrollback/auto-links/OSC52 or failing to close WS/terminal on modal close.
test('OpenCode mounts xterm with scrollback 0, linkHandler null, OSC52 swallowed, and disposes on close', async () => {
  let termOpts = null, oscResult = null, disposed = false, wsClosed = false, wsUrl = '', wsProtos = null;
  const { w } = bootAccounts({
    role: 'admin',
    fetchHandler: (url) => {
      if (url === '/api/accounts/login/start') {
        return jsonResp({ ok: true, flowToken: 'tok_oc_0123456789abcdef', job: { jobId: 'lg-9-abcdef12', cli: 'opencode', intent: 'reauth', phase: 'waiting', prompt: { mode: 'pty' }, expiresAt: iso(T0 + 900000) } });
      }
      if (url === '/api/accounts/login/ticket') {
        return jsonResp({ ok: true, ticket: 'tkt_single_use_123456', expiresIn: 15, autoLinks: false, osc52: false, scrollback: 0 });
      }
      if (url === '/api/accounts/login/poll') {
        return jsonResp({ ok: true, job: { jobId: 'lg-9-abcdef12', cli: 'opencode', intent: 'reauth', phase: 'waiting', prompt: { mode: 'pty' }, expiresAt: iso(T0 + 900000) } });
      }
      if (url === '/api/accounts/login/cancel') return jsonResp({ ok: true, job: null });
      return jsonResp({ ok: true, accounts: { claude: [], codex: [], antigravity: [], opencode: [] } });
    },
  });
  w.Terminal = class FakeTerminal {
    constructor(opts) {
      termOpts = opts;
      this.cols = 100;
      this.rows = 24;
      this.parser = { registerOscHandler: (code, fn) => { if (code === 52) oscResult = fn; } };
    }
    loadAddon() {}
    open() {}
    write() {}
    onData() {}
    dispose() { disposed = true; }
  };
  w.WebSocket = class FakeWS {
    constructor(url, protos) { wsUrl = url; wsProtos = protos; this.readyState = 1; }
    addEventListener() {}
    send() {}
    close() { wsClosed = true; }
  };
  deliver(w, populatedData());
  await settle(w);
  w.CT_CLI_SIGNIN.open({ cli: 'opencode', intent: 'reauth', autoStart: true });
  await settle(w);
  assert.equal(termOpts.scrollback, 0);
  assert.equal(termOpts.linkHandler, null);
  assert.equal(typeof oscResult, 'function');
  assert.equal(oscResult('c;YWJj'), true, 'OSC52 handler swallows payload');
  assert.match(wsUrl, /\/ws\/accounts\/login\?job=lg-9-abcdef12/);
  assert.deepEqual(Array.from(wsProtos), ['conveyor-term-v1', 'conveyor-ticket-tkt_single_use_123456']);
  const termBox = w.document.getElementById('cli-signin-term');
  advance(w, 2000);
  await settle(w);
  assert.equal(w.document.getElementById('cli-signin-term'), termBox, 'E1: waiting poll preserves mounted terminal container');
  assert.equal(disposed, false, 'E1: waiting poll does not dispose live terminal');
  assert.equal(wsClosed, false, 'E1: waiting poll does not close live WebSocket');
  await w.CT_CLI_SIGNIN.close();
  assert.equal(disposed, true);
  assert.equal(wsClosed, true);
});

// Bug it catches (E1): deferring /api/accounts/list while Health is hidden under data-ct-off on Live Floor
// left the CLI Accounts inventory unloaded when opening Telemetry -> Health Status via #nav-telemetry.
test('Opening Telemetry -> Health Status from Live Floor loads deferred CLI account inventory', async () => {
  const { w, calls } = bootAccounts({
    role: 'admin',
    route: '?tab=overview&view=active',
    list: ['health', 'needs', 'belt'],
    fetchHandler: (url) => (url === '/api/accounts/list'
      ? jsonResp({ ok: true, accounts: { claude: [{ name: 'standby-acct', isDefault: false, configDir: '~/.claude-standby', hasCredentials: true, state: null }], codex: [], antigravity: [], opencode: [] } })
      : jsonResp({ ok: false, error: 'host_error' }, 502)),
  });
  deliver(w, populatedData());
  await settle(w);
  assert.equal(calls.filter((c) => c.url === '/api/accounts/list').length, 0, 'no fetch while Health is hidden on Live Floor');
  w.document.querySelector('#nav-telemetry').click();
  await settle(w);
  assert.equal(calls.filter((c) => c.url === '/api/accounts/list').length, 1, 'inventory loads immediately on opening Health Status');
  assert.match(panel(w, 'health').textContent, /standby-acct/, 'standby account from /api/accounts/list renders');
});

// Bug it catches (E1): deferring /api/accounts/list while Health is detached on Tests
// left the CLI Accounts inventory unloaded when opening Telemetry -> Health Status via #nav-telemetry.
test('Opening Telemetry -> Health Status from Tests loads deferred CLI account inventory', async () => {
  const { w, calls } = bootAccounts({
    role: 'admin',
    route: '?tab=tests&view=explorer',
    list: ['health', 'tests'],
    fetchHandler: (url) => (url === '/api/accounts/list'
      ? jsonResp({ ok: true, accounts: { claude: [{ name: 'standby-tests', isDefault: false, configDir: '~/.claude-standby', hasCredentials: true, state: null }], codex: [], antigravity: [], opencode: [] } })
      : jsonResp({ ok: false, error: 'host_error' }, 502)),
  });
  deliver(w, populatedData());
  await settle(w);
  assert.equal(calls.filter((c) => c.url === '/api/accounts/list').length, 0, 'no fetch while Health is detached on Tests');
  w.document.querySelector('#nav-telemetry').click();
  await settle(w);
  assert.equal(calls.filter((c) => c.url === '/api/accounts/list').length, 1, 'inventory loads immediately on opening Health Status');
  assert.match(panel(w, 'health').textContent, /standby-tests/, 'standby account from /api/accounts/list renders');
});
