// SPDX-License-Identifier: Apache-2.0
// Focused jsdom view tests for Health CLI Accounts, Needs You pool alerts, the 4-CLI Sign-In Modal, removal
// conflicts, immediate code clearing, active-job cancellation, OpenCode PTY/fallback, and non-admin visibility.
import assert from 'node:assert/strict';
import { advance, cases, deliver, full, iso, next, panel, read, settle, T0 } from './dashboard-view.helpers.mjs';
import { live, showAt, two, v2 } from './dashboard-view.ct2-helpers.mjs';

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
// left the CLI Accounts inventory unloaded when opening System -> Health Status via #nav-telemetry.
test('Opening System -> Health Status from Live Floor loads deferred CLI account inventory', async () => {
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
// left the CLI Accounts inventory unloaded when opening System -> Health Status via #nav-telemetry.
test('Opening System -> Health Status from Tests loads deferred CLI account inventory', async () => {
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

// Bug it catches: Rules Option A auto-enabling newly added standby accounts, failing to save atomically via CAS
// account-policy, allowing empty pools, clobbering stale 412 saves, or breaking Cancel restore.
test('Rules Option A manages standby-to-save pool order, review preference, Codex guards, empty/stale saves, and Cancel', async () => {
  const ctlCalls = [];
  let hostCtl = {
    mode: 'run',
    account: null,
    reviewAccount: null,
    accountOrder: null,
    guard: 98,
    guard5h: null,
    codexGuard: null,
    codexGuard5h: null,
  };
  let injectConcurrentGuard = true;
  const { w } = bootAccounts({
    role: 'admin',
    route: '?tab=rules',
    list: ['rules'],
    fetchHandler: (url) => {
      if (url === '/api/accounts/list') {
        return jsonResp({
          ok: true,
          accounts: {
            claude: [
              { name: 'default', isDefault: true, configDir: '~/.claude', hasCredentials: true, state: null },
              { name: 'second', isDefault: false, configDir: '~/.claude-second', hasCredentials: true, state: null },
              { name: 'reserve', isDefault: false, configDir: '~/.claude-reserve', hasCredentials: true, state: null },
            ],
            codex: [
              { name: 'default', isDefault: true, home: '~/.codex', hasCredentials: true, state: null },
              { name: 'team-2', isDefault: false, home: '~/.codex-team-2', hasCredentials: true, state: null },
            ],
            antigravity: [],
            opencode: [],
          },
          activeJob: null,
        });
      }
      return jsonResp({ ok: false, error: 'host_error' }, 502);
    },
  });
  const origFetch = w.fetch.bind(w);
  w.fetch = async (url, opt) => {
    const u = String(url);
    if (u === 'control' || u.endsWith('/control')) {
      const body = opt?.body ? JSON.parse(opt.body) : null;
      ctlCalls.push(body);
      if (body.action === 'record') {
        return {
          ok: true,
          status: 200,
          headers: { get: (k) => (k.toLowerCase() === 'x-answered-at' ? String(Math.ceil(Date.now() / 1000)) : null) },
          text: async () => JSON.stringify(hostCtl),
          json: async () => hostCtl,
        };
      }
      if (body.action === 'account-policy') {
        if (injectConcurrentGuard) {
          injectConcurrentGuard = false;
          hostCtl = { ...hostCtl, guard: 90, guard5h: 75 };
        }
        const pol = JSON.parse(body.args[0]);
        for (const [k, want] of Object.entries(pol.expected || {})) {
          if (JSON.stringify(hostCtl[k] ?? null) !== JSON.stringify(want ?? null)) {
            return {
              ok: false,
              status: 412,
              headers: { get: () => null },
              text: async () => `conveyor: account-policy is stale (${k} changed); nothing changed`,
            };
          }
        }
        hostCtl = { ...hostCtl, ...pol.set };
        if (pol.set.accountOrder?.claude?.length) hostCtl.account = pol.set.accountOrder.claude[0];
        return {
          ok: true,
          status: 200,
          headers: { get: (k) => (k.toLowerCase() === 'x-answered-at' ? String(Math.ceil(Date.now() / 1000)) : null) },
          text: async () => JSON.stringify(hostCtl),
          json: async () => hostCtl,
        };
      }
    }
    return origFetch(url, opt);
  };

  const d = full();
  d.panels.rules.data.accounts = ['second', 'reserve'];
  d.panels.rules.data.guard = {
    at: 98,
    accounts: [
      { cli: 'claude', account: null, status: 'in use', pct: 44, email: 'primary@example.com' },
      { cli: 'claude', account: 'second', status: 'ready', pct: 18, email: 'second@example.com' },
      { cli: 'codex', account: 'codex:', status: 'in use', pct: 64 },
      { cli: 'codex', account: 'codex:team-2', status: 'ready', pct: 19 },
    ],
  };
  Object.assign(d.panels.rules.data.control, hostCtl);
  deliver(w, d);
  await settle(w);

  const rulesEl = panel(w, 'rules');
  const clList = rulesEl.querySelector('.rules-order-list[data-cli="claude"]');
  const cxList = rulesEl.querySelector('.rules-order-list[data-cli="codex"]');
  assert.ok(clList, 'Claude order list rendered');
  assert.ok(cxList, 'Codex order list rendered');
  // E2: weekly usage percentages from guard.accounts render for both Claude and Codex rows.
  assert.match(clList.querySelector('[data-account="default"]').textContent, /44% wk/);
  assert.match(clList.querySelector('[data-account="second"]').textContent, /18% wk/);
  assert.match(cxList.querySelector('[data-account="default"]').textContent, /64% wk/);
  assert.match(cxList.querySelector('[data-account="team-2"]').textContent, /19% wk/);
  assert.equal(clList.querySelector('[data-account="default"] [data-act="claude-acct-toggle-default"]').getAttribute('aria-pressed'), 'true');
  assert.equal(clList.querySelector('[data-account="second"] [data-act="claude-acct-toggle-second"]').getAttribute('aria-pressed'), 'false', 'newly added account starts Off (standby)');
  assert.equal(clList.querySelector('[data-account="reserve"] [data-act="claude-acct-toggle-reserve"]').getAttribute('aria-pressed'), 'false');
  assert.equal(clList.querySelector('[data-account="reserve"] .chip'), null, 'F1: excluded reserve row omits Standby chip to match mockup');

  // Empty pool cannot be saved.
  clList.querySelector('[data-act="claude-acct-toggle-default"]').click();
  await settle(w);
  assert.match(rulesEl.querySelector('.rules-policy-error').textContent, /empty/i);
  assert.equal(rulesEl.querySelector('[data-act="account-policy-save"]').disabled, true);
  assert.equal(ctlCalls.length, 0);

  // Cancel restores last saved snapshot.
  rulesEl.querySelector('[data-act="account-policy-cancel"]').click();
  await settle(w);
  assert.equal(rulesEl.querySelector('[data-act="claude-acct-toggle-default"]').getAttribute('aria-pressed'), 'true');
  assert.equal(rulesEl.querySelector('.rules-policy-error'), null);

  // Codex guards default to Off.
  assert.equal(rulesEl.querySelector('[data-act="policy-codexGuard-off"]').getAttribute('aria-pressed'), 'true');
  assert.equal(rulesEl.querySelector('[data-act="policy-codexGuard5h-off"]').getAttribute('aria-pressed'), 'true');

  // Enable second, move up above default, enable Codex team-2, set Codex guards, pick review default.
  rulesEl.querySelector('[data-act="claude-acct-toggle-second"]').click();
  await settle(w);
  rulesEl.querySelector('[data-act="claude-acct-up-second"]').click();
  await settle(w);
  rulesEl.querySelector('[data-act="codex-acct-toggle-team-2"]').click();
  await settle(w);
  rulesEl.querySelector('[data-act="policy-codexGuard-95"]').click();
  await settle(w);
  rulesEl.querySelector('[data-act="policy-codexGuard5h-80"]').click();
  await settle(w);
  rulesEl.querySelector('[data-act="policy-guard-95"]').click();
  await settle(w);
  const revSel = rulesEl.querySelector('[data-act="review-account"]');
  assert.deepEqual(Array.from(revSel.options, (o) => o.value), ['', 'default', 'second']);
  assert.match(revSel.options[2].textContent, /second@example\.com/, 'admin sees Claude account email in review dropdown');
  revSel.value = 'default';
  revSel.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle(w);

  // First Save fails HTTP 412 because another tab saved guard=90 and guard5h=75;
  // client fetches latest record, refreshes baseline, adopts untouched guard5h=75, and keeps edited fields.
  rulesEl.querySelector('[data-act="account-policy-save"]').click();
  await settle(w);
  assert.equal(ctlCalls[0].action, 'account-policy');
  assert.equal(JSON.parse(ctlCalls[0].args[0]).expected.guard, 98);
  assert.equal(ctlCalls[1].action, 'record');
  assert.match(rulesEl.querySelector('.rules-policy-stale').textContent, /Another save changed/i);
  assert.match(rulesEl.querySelector('.rules-policy-stale').textContent, /Claude 5-hour guard/i);
  assert.equal(rulesEl.querySelector('[data-act="policy-codexGuard-95"]').getAttribute('aria-pressed'), 'true', 'edited draft field kept after 412');
  assert.equal(rulesEl.querySelector('[data-act="policy-guard5h-75"]').getAttribute('aria-pressed'), 'true', 'E9: untouched guard5h adopts concurrent save');

  // E9: a background snapshot arriving while the stale banner shows must not silently advance baseline.guard.
  const thirdSnap = full();
  thirdSnap.panels.rules.data.accounts = ['second', 'reserve'];
  Object.assign(thirdSnap.panels.rules.data.control, { ...hostCtl, guard: 85, guard5h: 75 });
  next(w, thirdSnap);
  await settle(w);

  // Retry Save sends the 412-refreshed baseline expected.guard === 90 (not 85), does NOT touch guard5h=75, and succeeds atomically.
  rulesEl.querySelector('[data-act="account-policy-save"]').click();
  await settle(w);
  const retryCall = ctlCalls[2];
  assert.equal(retryCall.action, 'account-policy');
  const sent = JSON.parse(retryCall.args[0]);
  assert.equal(sent.expected.guard, 90, 'retry Save must use 412-refreshed baseline, not unacknowledged refresh');
  assert.equal(sent.set.guard, 95);
  assert.equal(Object.prototype.hasOwnProperty.call(sent.set, 'guard5h'), false, 'E9: retry Save must not revert untouched guard5h');
  assert.equal(hostCtl.guard5h, 75, 'concurrent save of untouched guard5h preserved on host');
  assert.deepEqual(sent.set.accountOrder, { claude: ['second', null], codex: [null, 'team-2'] });
  assert.equal(sent.set.reviewAccount, 'default');
  assert.equal(sent.set.codexGuard, 95);
  assert.equal(sent.set.codexGuard5h, 80);
  assert.match(rulesEl.querySelector('.rules-policy-saved').textContent, /Saved account policy/i);
});

// Bug it catches: non-admin members able to mutate Rules Option A account policy controls or see account emails.
test('Rules Option A renders read-only controls without emails for non-admin members', async () => {
  const { w } = bootAccounts({ role: 'member', route: '?tab=rules', list: ['rules'] });
  const d = full();
  d.panels.rules.data.accounts = ['second'];
  d.panels.rules.data.control.accountOrder = { claude: [null, 'second'], codex: [null] };
  d.panels.rules.data.guard = {
    at: 98,
    accounts: [{ cli: 'claude', account: 'second', pct: 22, email: 'hidden@example.com' }],
  };
  deliver(w, d);
  await settle(w);
  const rulesEl = panel(w, 'rules');
  assert.equal(rulesEl.querySelector('[data-act="account-policy-save"]').disabled, true);
  assert.equal(rulesEl.querySelector('[data-act="claude-acct-toggle-default"]').disabled, true);
  assert.doesNotMatch(rulesEl.textContent, /hidden@example\.com/);
  assert.match(rulesEl.textContent, /Only an admin can change account order/i);
});

// Bug it catches: legacy pre-Option-A control record with reviewAccount set and accountOrder null blocking Rules Save.
test('Rules Option A preserves legacy reviewAccount when accountOrder is null and allows Codex-only Save', async () => {
  const ctlCalls = [];
  const { w } = bootAccounts({ role: 'admin', route: '?tab=rules', list: ['rules'] });
  const origFetch = w.fetch.bind(w);
  w.fetch = async (url, opt) => {
    const u = String(url);
    if (u === 'control' || u.endsWith('/control')) {
      const body = JSON.parse(opt.body);
      ctlCalls.push(body);
      const rec = { ...d.panels.rules.data.control, codexGuard: 95 };
      return {
        ok: true,
        status: 200,
        headers: { get: () => null },
        text: async () => JSON.stringify(rec),
        json: async () => rec,
      };
    }
    return origFetch(url, opt);
  };
  const d = full();
  d.panels.rules.data.accounts = ['second'];
  Object.assign(d.panels.rules.data.control, { account: null, reviewAccount: 'second', accountOrder: null, codexGuard: null, codexGuard5h: null });
  deliver(w, d);
  await settle(w);
  const rulesEl = panel(w, 'rules');
  assert.equal(rulesEl.querySelector('.rules-policy-error'), null, 'no validation error on load for legacy reviewAccount');
  assert.equal(rulesEl.querySelector('[data-act="review-account"]').value, 'second');

  rulesEl.querySelector('[data-act="policy-codexGuard-95"]').click();
  await settle(w);
  assert.equal(rulesEl.querySelector('[data-act="account-policy-save"]').disabled, false);
  rulesEl.querySelector('[data-act="account-policy-save"]').click();
  await settle(w);
  assert.deepEqual(JSON.parse(ctlCalls[0].args[0]), { expected: { codexGuard: null }, set: { codexGuard: 95 } });

  // E4: answer had no X-Answered-At header -> a pre-save snapshot must not revert saved codexGuard=95 back to null.
  const staleSnap = full();
  staleSnap.panels.rules.data.accounts = ['second'];
  Object.assign(staleSnap.panels.rules.data.control, { account: null, reviewAccount: 'second', accountOrder: null, codexGuard: null, codexGuard5h: null });
  next(w, staleSnap);
  await settle(w);
  assert.equal(rulesEl.querySelector('[data-act="policy-codexGuard-95"]').getAttribute('aria-pressed'), 'true');
});

// Bug it catches: in-flight account-policy Save writing project alpha's record into active project beta's Rules state.
test('Rules Option A routes in-flight Save answer to original project when switched away', async () => {
  let resolveAlpha;
  const { w } = bootAccounts({ role: 'admin', route: '?tab=rules&repo=sample', list: ['rules'] });
  const origFetch = w.fetch.bind(w);
  w.fetch = async (url, opt) => {
    const u = String(url);
    if (u === 'control' || u.endsWith('/control')) {
      return new Promise((r) => { resolveAlpha = r; });
    }
    return origFetch(url, opt);
  };
  const d = two();
  const r = d.panels.rules.data;
  r.control.codexGuard = null;
  r.repos = ['sample', 'widgetshop'];
  r.others = { widgetshop: { ...JSON.parse(JSON.stringify(r)), repo: 'widgetshop', repos: undefined, others: undefined, control: { ...r.control, codexGuard: 80 } } };
  deliver(w, d);
  await settle(w);
  const rulesEl = panel(w, 'rules');
  rulesEl.querySelector('[data-act="policy-codexGuard-95"]').click();
  await settle(w);
  rulesEl.querySelector('[data-act="account-policy-save"]').click();
  await settle(w);

  // Switch to project 'widgetshop' before sample's Save resolves.
  showAt(w, 'widgetshop');
  await settle(w);
  assert.equal(panel(w, 'rules').querySelector('[data-act="policy-codexGuard-80"]').getAttribute('aria-pressed'), 'true');

  // Resolve sample's Save with codexGuard=95; 'widgetshop' must keep codexGuard=80.
  const alphaRec = { ...r.control, codexGuard: 95 };
  resolveAlpha({
    ok: true,
    status: 200,
    headers: { get: () => String(Math.ceil(Date.now() / 1000)) },
    text: async () => JSON.stringify(alphaRec),
    json: async () => alphaRec,
  });
  await settle(w);
  assert.equal(panel(w, 'rules').querySelector('[data-act="policy-codexGuard-80"]').getAttribute('aria-pressed'), 'true', 'widgetshop kept its own codexGuard');
  assert.equal(panel(w, 'rules').querySelector('[data-act="policy-codexGuard-95"]').getAttribute('aria-pressed'), 'false');
});

// Bug it catches: Card Inspector dropping persisted multi-attempt rollover timeline after worktree cleanup.
test('Card Inspector renders persisted multi-attempt rollover timeline, spend, and $0.00 paid API fallback', async () => {
  const { w } = bootAccounts({ role: 'admin', route: '?tab=live&view=active', list: ['belt'] });
  const d = full();
  const card = {
    card: 'c-rollover-1',
    repo: 'sample',
    issue: 42,
    title: 'Rollover card',
    step: 'landed',
    landed: true,
    model: 'claude-sonnet-4-5',
    usd: 1.42,
    done: { usd: 1.42 },
    track: {
      steps: [
        { name: 'Build', state: 'done', sec: 120 },
        { name: 'Review', state: 'done', sec: 30 },
        { name: 'Fix', state: 'skipped', sec: null },
        { name: 'Test', state: 'done', sec: 15 },
        { name: 'Land', state: 'done', sec: 10 },
        { name: 'Push', state: 'done', sec: 5 },
      ],
      records: [
        {
          name: 'building',
          state: 'done',
          sec: 120,
          at: iso(T0 - 60000),
          model: 'claude-sonnet-4-5',
          effort: 'medium',
          usd: 1.42,
          cli: 'claude',
          account: 'third',
          attemptAccounts: [null, 'second', 'third'],
          attemptReasons: ['Weekly limit hit', 'Sign in needed'],
          route: 'subscription',
        },
      ],
    },
  };
  d.panels.belt.data.cards = [card];
  deliver(w, d);
  await settle(w);
  const belt = panel(w, 'belt');
  const row = belt.querySelector(`li[data-key*="${card.card}"]`);
  assert.ok(row, 'belt row rendered for rollover card');
  row.querySelector('[data-act="inspect"]').click();
  await settle(w);
  const rollover = w.document.querySelector('#card-inspect .tl-rollover');
  assert.ok(rollover, 'rollover timeline rendered from persisted step record');
  assert.match(rollover.textContent, /Zero paid API spend on quota limits/);
  const items = rollover.querySelectorAll('.tl-rollover-item');
  assert.equal(items.length, 3);
  assert.match(items[0].textContent, /Build(?:ing)? \(attempt 1\)/);
  assert.match(items[0].textContent, /Claude · default/);
  assert.match(items[0].textContent, /Weekly limit hit/);
  assert.match(items[0].textContent, /Marked claude: limited in machine\/account-state\.json/);
  assert.match(items[0].textContent, /fresh session, no cross-account resume/);
  assert.match(items[1].textContent, /Claude · second/);
  assert.match(items[1].textContent, /Sign in needed/);
  assert.match(items[1].textContent, /Marked claude:second sign-in needed in machine\/account-state\.json/);
  assert.match(items[2].textContent, /Claude · third/);
  assert.match(items[2].textContent, /\$1\.42/);
  assert.match(items[2].textContent, /\$0\.00 paid API fallback/);
});

// Bug it catches (F2): after HTTP 412 clean rebase, st.stale stayed set so stateOf() ignored later snapshots from
// other tabs; and after HTTP 412 with failed record read, the banner falsely promised waiting for refresh would update baseline.
test('Rules Option A accepts later snapshots after clean 412 rebase and gives honest guidance on failed record read', async () => {
  let hostCtl = {
    mode: 'run',
    account: null,
    reviewAccount: null,
    accountOrder: null,
    guard: 98,
    guard5h: null,
    codexGuard: null,
    codexGuard5h: null,
  };
  let failRecord = false;
  let staleNextSave = true;
  const ctlCalls = [];
  const { w } = bootAccounts({ role: 'admin', route: '?tab=rules', list: ['rules'] });
  const origFetch = w.fetch.bind(w);
  w.fetch = async (url, opt) => {
    const u = String(url);
    if (u === 'control' || u.endsWith('/control')) {
      const body = JSON.parse(opt.body);
      ctlCalls.push(body);
      if (body.action === 'record') {
        if (failRecord) return { ok: false, status: 500, headers: { get: () => null }, text: async () => 'host offline' };
        return {
          ok: true,
          status: 200,
          headers: { get: (k) => (k.toLowerCase() === 'x-answered-at' ? String(Math.floor(T0 / 1000)) : null) },
          text: async () => JSON.stringify(hostCtl),
          json: async () => hostCtl,
        };
      }
      if (body.action === 'account-policy') {
        if (staleNextSave) {
          staleNextSave = false;
          hostCtl = { ...hostCtl, guard: 95 };
          return {
            ok: false,
            status: 412,
            headers: { get: () => null },
            text: async () => 'conveyor: account-policy is stale (guard changed); nothing changed',
          };
        }
        return { ok: false, status: 500, headers: { get: () => null }, text: async () => 'unexpected save' };
      }
    }
    return origFetch(url, opt);
  };

  const d = full();
  d.panels.rules.data.accounts = ['second'];
  Object.assign(d.panels.rules.data.control, hostCtl);
  deliver(w, d);
  await settle(w);
  const rulesEl = panel(w, 'rules');

  // Subcase 1: Save guard=95 hits 412 because another tab already saved guard=95 (clean rebase).
  rulesEl.querySelector('[data-act="policy-guard-95"]').click();
  await settle(w);
  rulesEl.querySelector('[data-act="account-policy-save"]').click();
  await settle(w);
  assert.equal(rulesEl.querySelector('.rules-policy-stale'), null, 'clean 412 rebase must not lock view with stale banner');
  assert.match(rulesEl.querySelector('.rules-policy-saved').textContent, /already matches your draft/i);

  // Another tab now saves guard=85 (custom value); incoming snapshot must update screen and clear the loaded banner.
  hostCtl = { ...hostCtl, guard: 85 };
  const s2 = full();
  s2.updatedAt = iso(T0 + 5000);
  s2.panels.rules.updatedAt = iso(T0 + 5000);
  s2.panels.rules.data.accounts = ['second'];
  Object.assign(s2.panels.rules.data.control, hostCtl);
  next(w, s2);
  await settle(w);
  assert.equal(rulesEl.querySelector('[data-act="policy-guard-85"]')?.getAttribute('aria-pressed'), 'true', 'F2: view accepts later save after clean 412 rebase');
  assert.equal(rulesEl.querySelector('.rules-policy-saved'), null, 'loaded banner clears when a newer remote save arrives');

  // Subcase 2: Save guard=90 hits 412 and record read fails -> banner must not promise waiting for refresh advances baseline.
  failRecord = true;
  staleNextSave = true;
  rulesEl.querySelector('[data-act="policy-guard-90"]').click();
  await settle(w);
  rulesEl.querySelector('[data-act="account-policy-save"]').click();
  await settle(w);
  const staleMsg = rulesEl.querySelector('.rules-policy-stale')?.textContent || '';
  assert.match(staleMsg, /could not be read yet/i);
  assert.match(staleMsg, /Reload saved/i);
  assert.doesNotMatch(staleMsg, /wait for refresh/i, 'F2: failed record read must not tell user waiting for refresh updates baseline');
  // Background refresh arriving while unresolved stale banner shows keeps user draft until Reload saved.
  const s3 = full();
  s3.updatedAt = iso(T0 + 10000);
  s3.panels.rules.updatedAt = iso(T0 + 10000);
  s3.panels.rules.data.accounts = ['second'];
  Object.assign(s3.panels.rules.data.control, { ...hostCtl, guard: 98 });
  next(w, s3);
  await settle(w);
  assert.equal(rulesEl.querySelector('[data-act="policy-guard-90"]').getAttribute('aria-pressed'), 'true', 'user draft preserved while stale banner is active');
  // Clicking Reload saved clears the stale lock and restores saved policy.
  rulesEl.querySelector('[data-act="account-policy-reload"]').click();
  await settle(w);
  assert.equal(rulesEl.querySelector('.rules-policy-stale'), null);
  assert.equal(rulesEl.querySelector('[data-act="policy-guard-98"]').getAttribute('aria-pressed'), 'true');
});

// Bug it catches: rules-accounts.js dropped plain-text error messages from /api/accounts/list (showing only HTTP
// status), and health-clis.js / rules-accounts.js duplicated or bypassed window.CT_CLI_SIGNIN.postJson.
test('Shared CT_CLI_SIGNIN.postJson handles JSON, plain-text, and empty errors for Health and Rules accounts', async () => {
  const mode = { kind: 'text' };
  const textResp = (body, status, ctype = 'text/plain') => ({
    ok: status >= 200 && status < 300,
    status,
    headers: { get: (k) => (k.toLowerCase() === 'content-type' ? ctype : null) },
    json: async () => { throw new SyntaxError('not json'); },
    text: async () => body,
  });
  const reply = () => {
    if (mode.kind === 'json') return jsonResp({ ok: false, error: 'denied', message: 'JSON denied detail' }, 403);
    if (mode.kind === 'text') return textResp('  Plain backend failure  ', 502, 'text/plain');
    return textResp('', 500, '');
  };
  const { w } = bootAccounts({
    role: 'admin',
    route: '?tab=overview&view=health',
    list: ['health', 'rules'],
    fetchHandler: (url) => (url === '/api/accounts/list' ? reply() : jsonResp({ ok: false, error: 'host_error' }, 502)),
  });

  assert.equal(typeof w.CT_CLI_SIGNIN.postJson, 'function', 'CT_CLI_SIGNIN exposes postJson');

  const cases = [
    ['json', 403, { ok: false, error: 'denied', message: 'JSON denied detail' }, /JSON denied detail/],
    ['text', 502, { message: 'Plain backend failure' }, /Plain backend failure/],
    ['empty', 500, null, /HTTP 500/],
  ];
  for (const [kind, status, data] of cases) {
    mode.kind = kind;
    const res = await w.CT_CLI_SIGNIN.postJson('/api/accounts/list', {});
    // Copy across the jsdom realm before deepStrictEqual compares object prototypes.
    assert.deepEqual(JSON.parse(JSON.stringify(res)), { ok: false, status, data }, `postJson ${kind} error`);
  }

  const origSignin = w.CT_CLI_SIGNIN;
  let postCalls = 0;
  try {
    w.CT_CLI_SIGNIN = Object.freeze({
      ...origSignin,
      postJson: (...args) => { postCalls += 1; return origSignin.postJson(...args); },
    });

    // Health accounts reads CT_CLI_SIGNIN.postJson at call time for JSON, plain-text, and empty errors.
    let step = 0;
    const send = async (healthHost, rulesHost) => {
      step += 1;
      const d = populatedData();
      const at = iso(T0 + step * 1000);
      d.updatedAt = at;
      d.panels.health.updatedAt = at;
      d.panels.rules.updatedAt = at;
      d.panels.health.data.host = { name: healthHost, local: false, reachable: true, error: null };
      d.panels.rules.data.host = rulesHost;
      if (step === 1) deliver(w, d);
      else next(w, d);
      await settle(w);
    };
    for (const [kind, , , want] of cases) {
      mode.kind = kind;
      await send(`health-${kind}`, `rules-${kind}`);
      assert.match(panel(w, 'health').querySelector('.acct-err')?.textContent || '', want, `Health ${kind} error`);
    }
    const afterHealth = postCalls;
    assert.ok(afterHealth >= 3, 'Health called CT_CLI_SIGNIN.postJson at call time');

    // Rules accounts reads CT_CLI_SIGNIN.postJson at call time and preserves plain-text error messages.
    w.document.querySelector('#nav-rules').click();
    await settle(w);
    for (const [kind, , , want] of cases) {
      mode.kind = kind;
      await send('health-empty', `rules-view-${kind}`);
      assert.match(panel(w, 'rules').querySelector('.banner-warn')?.textContent || '', want, `Rules ${kind} error`);
    }
    assert.ok(postCalls >= afterHealth + 3, 'Rules called CT_CLI_SIGNIN.postJson at call time');
  } finally {
    w.CT_CLI_SIGNIN = origSignin;
  }
});
