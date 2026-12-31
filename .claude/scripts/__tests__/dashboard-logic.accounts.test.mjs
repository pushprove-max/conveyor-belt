// SPDX-License-Identifier: Apache-2.0
// Pure unit tests for CLI account rules (parts/ct-cli-signin-rules.js and parts/health-snap.js), DOM-free.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

function loadRules() {
  const win = { TextEncoder };
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/ct-cli-signin-rules.js', import.meta.url), 'utf8'), {
    window: win,
    document: undefined,
    URL,
    URLSearchParams,
    TextEncoder,
  });
  return win.CT_CLI_SIGNIN_RULES;
}

function loadHealthSnap() {
  const parts = {};
  const win = {
    DASH_APP: { part: (name, fn) => { parts[name] = fn(); } },
    CT_SHELL: { weeklyGuard: () => 98 },
  };
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/health-snap.js', import.meta.url), 'utf8'), {
    window: win,
    Date,
    Number,
    Math,
    Set,
    Map,
    Array,
    Object,
    String,
  });
  return parts['health-snap'];
}

const R = loadRules();
const snap = loadHealthSnap();

function loadRulesAccounts() {
  const win = {};
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/rules-accounts-rules.js', import.meta.url), 'utf8'), {
    window: win,
    Number,
    Set,
    Array,
    Object,
    String,
    JSON,
  });
  return win.RULES_ACCOUNTS_RULES;
}

const RA = loadRulesAccounts();

// Bug it catches: malformed, reserved, or duplicate account names slipping through or being silently rewritten.
test('validateName: enforces strict name regex, reserves default and Codex review, and rejects duplicates without rewriting', () => {
  assert.deepEqual(JSON.parse(JSON.stringify(R.validateName('claude', 'add', 'second', ['default']))), { ok: true, name: 'second' });
  assert.deepEqual(JSON.parse(JSON.stringify(R.validateName('codex', 'add', 'team-2.ops_1', ['default']))), { ok: true, name: 'team-2.ops_1' });
  assert.equal(R.validateName('claude', 'add', '  second', []).ok, false, 'leading spaces rejected, not trimmed');
  assert.equal(R.validateName('claude', 'add', 'bad name', []).ok, false, 'spaces rejected, not stripped');
  assert.equal(R.validateName('claude', 'add', '-lead', []).ok, false, 'leading hyphen rejected');
  assert.equal(R.validateName('claude', 'add', 'a@b', []).ok, false, 'symbols rejected');
  assert.equal(R.validateName('claude', 'add', 'a'.repeat(65), []).ok, false, 'length > 64 rejected');
  assert.equal(R.validateName('claude', 'add', 'default', []).error, 'reserved_name');
  assert.equal(R.validateName('claude', 'add', 'DEFAULT', []).error, 'reserved_name');
  assert.equal(R.validateName('codex', 'add', 'default', []).error, 'reserved_name');
  assert.equal(R.validateName('codex', 'add', 'review', []).error, 'reserved_name');
  assert.equal(R.validateName('codex', 'add', 'REVIEW', []).error, 'reserved_name');
  assert.equal(R.validateName('codex', 'reauth', 'review', []).error, 'reserved_name');
  assert.equal(R.validateName('claude', 'add', 'review', []).ok, true, 'review is reserved only for Codex');
  assert.equal(R.validateName('claude', 'add', 'Second', ['second']).error, 'duplicate_name');
  assert.equal(R.validateName('antigravity', 'add', 'second', []).error, 'unsupported');
  assert.equal(R.validateName('opencode', 'add', 'second', []).error, 'unsupported');
});

// Bug it catches: loopback redirects, wrong OAuth hosts, or invalid Antigravity callback/challenge URLs being rendered as clickable links.
test('validateAuthUrl and validateChallengeUrl: allow only canonical provider OAuth and verification URLs', () => {
  assert.ok(R.validateAuthUrl('claude', 'https://claude.ai/oauth/authorize?code=true&client_id=abc'));
  assert.ok(R.validateAuthUrl('claude', 'https://claude.com/cai/oauth/authorize?code=true'));
  assert.equal(R.validateAuthUrl('claude', 'https://claude.ai/oauth/authorize?redirect_uri=http%3A%2F%2F127.0.0.1%3A9999%2Fcb'), null);
  assert.equal(R.validateAuthUrl('claude', 'https://claude.ai/oauth/authorize?redirect_uri=http%253A%252F%252Flocalhost%252Fcb'), null);
  assert.equal(R.validateAuthUrl('claude', 'https://evil.example/oauth/authorize?code=true'), null);

  assert.ok(R.validateAuthUrl('codex', 'https://auth.openai.com/codex/device'));
  assert.equal(R.validateAuthUrl('codex', 'https://auth.openai.com/codex/device?next=https://evil.example'), null);
  assert.equal(R.validateAuthUrl('codex', 'https://evil.example/codex/device'), null);

  const agOk = `https://accounts.google.com/o/oauth2/v2/auth?redirect_uri=${encodeURIComponent(R.AGY_CALLBACK)}&response_type=code`;
  assert.ok(R.validateAuthUrl('antigravity', agOk));
  assert.equal(R.validateAuthUrl('antigravity', 'https://accounts.google.com/o/oauth2/v2/auth?redirect_uri=https://evil.example/cb'), null);

  assert.ok(R.validateChallengeUrl('https://accounts.google.com/v3/signin/continue?sarp=1&continue=https%3A%2F%2Faccounts.google.com%2F'));
  assert.equal(R.validateChallengeUrl('https://accounts.google.com/v3/signin/continue?continue=https%3A%2F%2Fevil.example%2F'), null);
  assert.equal(R.validateChallengeUrl('https://accounts.google.com/v3/signin/continue?unknownParam=1'), null);
});

// Bug it catches: empty, whitespace-padded, control-char, or oversized pasted codes being forwarded, or valid Antigravity callback URLs being rejected.
test('validatePastedInput: rejects unsafe inputs and accepts Antigravity oauth-callback URLs', () => {
  assert.equal(R.validatePastedInput('claude', '').ok, false);
  assert.equal(R.validatePastedInput('claude', 'abc\n').ok, false);
  assert.equal(R.validatePastedInput('claude', 'abc def').ok, false);
  assert.equal(R.validatePastedInput('claude', 'x'.repeat(513)).ok, false);
  assert.equal(R.validatePastedInput('claude', 'valid_code-123').ok, true);
  assert.equal(R.validatePastedInput('antigravity', `${R.AGY_CALLBACK}?code=4/abc123`).ok, true);
  assert.equal(R.validatePastedInput('antigravity', 'https://evil.example/oauth-callback?code=4/abc').ok, false);
  assert.equal(R.validatePastedInput('antigravity', `${R.AGY_CALLBACK}?state=only`).ok, false);
});

// Bug it catches: fixed backend login errors losing actionable UI guidance or Antigravity restart flag.
test('errorDetail: maps fixed backend error codes to actionable feedback', () => {
  for (const code of ['login_expired', 'identity_mismatch', 'verification_required', 'account_busy', 'host_too_old', 'credential_store_unavailable', 'conflict_committing']) {
    const d = R.errorDetail(code, null, 'antigravity');
    assert.equal(d.code, code);
    assert.ok(d.title.length > 0 && d.message.length > 0 && d.hint.length > 0);
  }
  assert.equal(R.errorDetail('verification_required', 'raw', 'antigravity').canRestart, true);
  assert.match(R.errorDetail('verification_required', 'raw', 'antigravity').hint, /Restart Antigravity sign-in/);
  assert.equal(R.errorDetail('login_expired', null, 'claude').canRestart, true);
  assert.equal(R.errorDetail('unknown_code', null, 'claude').code, 'login_failed');
});

// Bug it catches: OpenCode WS URL dropping job/dimensions or using ws:// under https://.
test('opencodeWsUrl and countdownText: formats secure WS URLs and clamped TTL countdowns', () => {
  assert.equal(R.opencodeWsUrl({ protocol: 'https:', host: 'board.example' }, 'lg-1-abcdef12', 120, 40), 'wss://board.example/ws/accounts/login?job=lg-1-abcdef12&cols=120&rows=40');
  assert.equal(R.opencodeWsUrl({ protocol: 'http:', host: '127.0.0.1:8787' }, 'lg-1-abcdef12', 5, 999), 'ws://127.0.0.1:8787/ws/accounts/login?job=lg-1-abcdef12&cols=20&rows=200');
  assert.equal(R.countdownText('2026-12-30T12:05:00Z', Date.parse('2026-12-30T12:03:55Z')), '1:05');
  assert.equal(R.countdownText('2026-12-30T12:00:00Z', Date.parse('2026-12-30T12:00:10Z')), 'Expired');
});

// Bug it catches: non-admin view leaking emails or admin actions, or Health missing KPI strip / 4 CLI groups / guard ticks.
test('cliAccountsView: builds KPI strip and 4 CLI groups and strips emails and actions for non-admins', () => {
  const health = {
    host: { name: 'build-linux-01', local: false },
    accounts: { list: [
      { machine: 'build-linux-01', name: 'default', default: true, email: 'primary@example.com', usedPct: 98, fiveHourPct: 42, readAt: '2026-12-30T12:00:00Z' },
      { machine: 'build-linux-01', name: 'second', email: 'backup@example.com', usedPct: 34, fiveHourPct: 18, readAt: '2026-12-30T12:00:00Z' },
    ] },
    limits: [],
    limit: { codexAccounts: [{ account: 'codex-a@example.com', sig: 'sig-a', usedPct: 64, fiveHour: { usedPct: 28 }, readAt: '2026-12-30T12:00:00Z' }] },
    records: [{ repo: 'demo', guard: { at: 98, fiveHourAt: 80, codexAt: 95, codexFiveHourAt: null, accounts: [
      { cli: 'claude', account: null, status: 'at guard', pct: 98, fiveHourPct: 42, email: 'primary@example.com', uses: ['build'] },
      { cli: 'claude', account: 'second', status: 'in use', pct: 34, fiveHourPct: 18, email: 'backup@example.com', uses: ['build'] },
      { cli: 'codex', account: 'codex:', sig: 'sig-a', status: 'in use', pct: 64, fiveHourPct: 28, uses: ['review'] },
    ] } }],
  };
  const projects = [{ repo: 'demo', guard: 98 }];
  const adminView = snap.cliAccountsView(health, projects, null, { isAdmin: true });
  assert.equal(adminView.hostLabel, 'build-linux-01');
  assert.equal(adminView.hostKind, 'SSH');
  assert.equal(adminView.kpis.length, 4);
  assert.deepEqual(Array.from(adminView.groups, (g) => g.cli), ['claude', 'codex', 'antigravity', 'opencode']);
  assert.equal(adminView.groups[0].rows[0].email, 'primary@example.com');
  assert.equal(adminView.groups[0].rows[0].guard, 98);
  assert.equal(adminView.groups[0].rows[1].canRemove, true);
  assert.equal(adminView.groups[0].rows[0].canRemove, false);
  assert.equal(adminView.groups[1].rows[0].name, 'default', 'codex: normalizes to default');
  assert.equal(adminView.groups[1].rows[0].isDefault, true);
  assert.equal(adminView.groups[1].rows[0].canRemove, false);
  assert.equal(adminView.groups[1].rows[0].email, 'codex-a@example.com');

  const memberView = snap.cliAccountsView(health, projects, null, { isAdmin: false });
  for (const g of memberView.groups) {
    for (const r of g.rows) {
      assert.equal(r.email, null, 'non-admin row must never expose email');
      assert.equal(r.canSignIn, false);
      assert.equal(r.canRemove, false);
    }
  }
  assert.doesNotMatch(JSON.stringify(memberView), /codex-a@example\.com|primary@example\.com|backup@example\.com/);
});

// Bug it catches (E2, E3, E5): codexAccounts email treated as host alias, codex: prefix kept on guard.accounts,
// cliCards leaking Codex emails to non-admins, and guard.at (from codexGuard) applied as Claude weekly guard.
test('cliAccountsView and cliCards: normalize codex: prefixes, isolate Codex emails, and use project weeklyGuard for Claude', () => {
  const health = {
    host: { name: 'build-linux-01', local: false },
    accounts: { list: [
      { machine: 'build-linux-01', name: 'default', default: true, email: 'c@example.com', usedPct: 85, readAt: '2026-12-30T12:00:00Z' },
    ] },
    limits: [],
    limit: { codexAccounts: [
      { account: 'codex-1@example.com', sig: 's1', usedPct: 40, readAt: '2026-12-30T12:00:00Z' },
      { account: 'codex-2@example.com', sig: 's2', usedPct: 20, readAt: '2026-12-30T12:00:00Z' },
      { account: 'unmatched@example.com', usedPct: 10, readAt: '2026-12-30T12:00:00Z' },
    ] },
    records: [{ repo: 'codex-only', guard: { at: 80, codexAt: 80, accounts: [
      { cli: 'codex', account: 'codex:', sig: 's1', status: 'in use', uses: ['review'] },
      { cli: 'codex', account: 'codex:second', sig: 's2', status: 'ready', uses: ['review'] },
    ] } }],
  };
  const win = {
    DASH_APP: { part: (name, fn) => { if (name === 'health-snap') snapNoGuard = fn(); } },
    CT_SHELL: { weeklyGuard: () => null },
  };
  let snapNoGuard = null;
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/health-snap.js', import.meta.url), 'utf8'), {
    window: win, Date, Number, Math, Set, Map, Array, Object, String,
  });
  const v = snapNoGuard.cliAccountsView(health, [{ repo: 'codex-only', guard: null }], null, { isAdmin: false });
  assert.equal(v.groups[0].rows[0].guard, null, 'Claude weekly guard ignores guard.at derived from codexGuard');
  assert.notEqual(v.groups[0].rows[0].chip.kind, 'guard', '85% Claude account must not show At guard when project guard is null');
  const cxRows = v.groups[1].rows;
  assert.deepEqual(cxRows.map((r) => [r.name, r.isDefault, r.dir]), [
    ['default', true, '~/.codex'],
    ['second', false, '~/.codex-second'],
    ['codex-reading-1', false, null],
  ]);
  assert.doesNotMatch(JSON.stringify(v), /codex-1@example\.com|codex-2@example\.com|unmatched@example\.com/);

  const maskedCards = snapNoGuard.cliCards([
    { cli: 'codex', account: 'codex-1@example.com', week: { pct: 40 } },
    { cli: 'codex', account: 'codex-2@example.com', week: { pct: 20 } },
  ], false);
  assert.deepEqual(maskedCards.map((c) => c.title), ['Codex limit (account 1)', 'Codex limit (account 2)']);
});

// Bug it catches: cliAccountsView() dropping ent.sig when merging /api/accounts/list inventory entries,
// causing Codex usage readings to miss host accounts absent from guard.accounts and render a duplicate unmapped row.
test('cliAccountsView: keeps inventory ent.sig so Codex usage matches accounts absent from guard.accounts', () => {
  const health = {
    host: { name: 'build-linux-01', local: false },
    accounts: { list: [] },
    limits: [],
    limit: { codexAccounts: [
      { account: 'default@example.com', sig: '1111222233334444', usedPct: 42, fiveHour: { usedPct: 18 }, resetsAt: '2026-12-31T18:00:00Z', readAt: '2026-12-30T12:00:00Z' },
    ] },
    records: [],
  };
  const inv = {
    claude: [],
    codex: [
      { name: 'default', isDefault: true, home: '~/.codex', hasCredentials: true, sig: '1111222233334444', state: null },
      { name: 'second', isDefault: false, home: '~/.codex-second', hasCredentials: true, sig: '5555666677778888', state: null },
    ],
    antigravity: [],
    opencode: [],
  };
  const view = snap.cliAccountsView(health, [], inv, { isAdmin: true });
  const cxRows = view.groups[1].rows;
  assert.deepEqual(cxRows.map((r) => r.name), ['default', 'second']);
  assert.equal(cxRows[0].sig, '1111222233334444');
  assert.equal(cxRows[0].weeklyPct, 42);
  assert.equal(cxRows[0].fiveHourPct, 18);
  assert.equal(cxRows[0].resetsAt, '2026-12-31T18:00:00Z');
  assert.equal(cxRows[0].email, 'default@example.com');
  assert.equal(cxRows[0].unmapped, false);
  assert.equal(cxRows[1].sig, '5555666677778888');
  assert.equal(cxRows[1].weeklyPct, null);
  assert.equal(cxRows[1].fiveHourPct, null);
  assert.equal(cxRows[1].email, null);
  assert.equal(cxRows[1].unmapped, false);
});

// Bug it catches: mixed login + limit pool failing to compute earliest recovery or claiming wrong running CLIs.
test('poolAlerts and removeConflictView: computes earliest recovery across mixed states and formats conflict projects', () => {
  const later = Date.UTC(2026, 11, 30, 20, 0, 0) / 1000;
  const earlier = Date.UTC(2026, 11, 30, 18, 0, 0) / 1000;
  const health = {
    host: { name: 'build-linux-01', local: false },
    accounts: { list: [] },
    limits: [],
    limit: { codex: { usedPct: 30, readAt: '2026-12-30T12:00:00Z' } },
    records: [{ repo: 'demo', guard: { accounts: [
      { cli: 'claude', account: null, status: 'sign in needed', email: 'secret@example.com', uses: ['build'] },
      { cli: 'claude', account: 'second', status: `limit until ${snap.formatUntil(earlier)}`, until: earlier, uses: ['build'] },
      { cli: 'claude', account: 'third', status: `limit until ${snap.formatUntil(later)}`, until: later, uses: ['build'] },
      { cli: 'codex', account: 'default', status: 'in use', pct: 30, uses: ['review'] },
    ] } }],
  };
  const alerts = snap.poolAlerts(health, { isAdmin: false });
  assert.equal(alerts.length, 1);
  assert.equal(alerts[0].cli, 'claude');
  assert.equal(alerts[0].signInAccount, 'default');
  assert.equal(alerts[0].earliestRecovery, snap.formatUntil(earlier));
  assert.deepEqual(Array.from(alerts[0].runningClis), ['Codex', 'Antigravity', 'OpenCode']);
  assert.doesNotMatch(JSON.stringify(alerts[0]), /secret@example\.com/);

  const conflict = snap.removeConflictView({
    error: 'account_in_use',
    message: 'this account is referenced by one or more projects',
    affectedProjects: ['alpha', 'beta'],
    uninspectableProjects: [{ repo: 'gamma', error: 'inspection_failed' }],
  }, 'claude', 'second');
  assert.deepEqual(conflict.affectedProjects, ['alpha', 'beta']);
  assert.deepEqual(conflict.uninspectableProjects, ['gamma']);
});

// Bug it catches: newly added accounts auto-enabling into project spend instead of staying Off (standby),
// empty pools or out-of-pool reviewAccount passing validation, or stale/incomplete CAS payloads.
test('RULES_ACCOUNTS_RULES: standby defaults, reorder/toggle, review options, Codex guards off by default, and atomic CAS payload', () => {
  const ctl = { account: null, reviewAccount: null, accountOrder: null, guard: 98, guard5h: null, codexGuard: null, codexGuard5h: null };
  const base = RA.snapshotPolicy(ctl, { claude: ['second', 'reserve'], codex: ['team-2'] }, ['second', 'reserve']);
  assert.deepEqual(Array.from(base.accountOrder.claude), [null]);
  assert.deepEqual(Array.from(base.excluded.claude), ['second', 'reserve']);
  assert.deepEqual(Array.from(base.accountOrder.codex), [null]);
  assert.deepEqual(Array.from(base.excluded.codex), ['team-2']);
  assert.equal(base.codexGuard, null);
  assert.equal(base.codexGuard5h, null);

  let draft = RA.togglePoolItem(base, 'claude', 'second');
  assert.deepEqual(Array.from(draft.accountOrder.claude), [null, 'second']);
  draft = RA.movePoolItem(draft, 'claude', 'second', -1);
  assert.deepEqual(Array.from(draft.accountOrder.claude), ['second', null]);
  assert.equal(draft.account, 'second');

  const opts = RA.reviewOptions(draft.accountOrder.claude, { second: 'backup@example.com' });
  assert.deepEqual(Array.from(opts, (o) => o.value), ['', 'default', 'second']);
  assert.match(opts[0].label, /Follow Claude order/);
  assert.match(opts[1].label, /Default \(native ~\/\.claude\)/);
  assert.match(opts[2].label, /second \(backup@example\.com\)/);

  // Turning off selected reviewAccount clears it to Follow Claude order with a visible note.
  draft.reviewAccount = 'second';
  draft = RA.togglePoolItem(draft, 'claude', 'second');
  assert.equal(draft.reviewAccount, null);
  assert.match(draft.reviewResetNote, /Follow Claude order/);

  // Turning off remaining account yields empty pool rejected by validatePolicyDraft.
  const emptyDraft = RA.togglePoolItem(draft, 'claude', null);
  assert.equal(emptyDraft.accountOrder.claude.length, 0);
  assert.equal(RA.validatePolicyDraft(emptyDraft).ok, false);

  // Re-enable second, set Codex guard, build minimal CAS payload.
  let ready = RA.togglePoolItem(RA.togglePoolItem(base, 'claude', 'second'), 'codex', 'team-2');
  ready.codexGuard = 95;
  ready.codexGuard5h = 80;
  ready.reviewAccount = 'default';
  const payload = RA.buildPolicyPayload(base, ready);
  assert.deepEqual(payload.expected.codexGuard, null);
  assert.deepEqual(payload.set.codexGuard, 95);
  assert.deepEqual(payload.set.codexGuard5h, 80);
  assert.deepEqual(Array.from(payload.set.accountOrder.claude), [null, 'second']);
  assert.deepEqual(Array.from(payload.set.accountOrder.codex), [null, 'team-2']);
  assert.equal(payload.set.reviewAccount, 'default');
  assert.equal(RA.buildPolicyPayload(base, base), null);

  assert.equal(RA.guardChoices('codexGuard', null).find((o) => o.active).label, 'Off');
  assert.equal(RA.guardChoices('codexGuard5h', null).find((o) => o.active).label, 'Off');
});

// Bug it catches: legacy pre-Option-A control record with reviewAccount set and accountOrder null failing validation
// on load, dropping reviewAccount from the Claude pool/dropdown, and blocking unrelated Codex edits.
test('buildPoolState: preserves legacy reviewAccount in Claude pool when accountOrder is null', () => {
  const s1 = RA.snapshotPolicy({ account: null, reviewAccount: 'second', accountOrder: null }, { claude: ['second', 'reserve'], codex: ['team-2'] });
  assert.deepEqual(Array.from(s1.accountOrder.claude), [null, 'second']);
  assert.deepEqual(Array.from(s1.excluded.claude), ['reserve']);
  assert.equal(RA.validatePolicyDraft(s1).ok, true);
  assert.deepEqual(Array.from(RA.reviewOptions(s1.accountOrder.claude), (o) => o.value), ['', 'default', 'second']);

  const draft = RA.clonePolicy(s1);
  draft.codexGuard = 95;
  assert.deepEqual(JSON.parse(JSON.stringify(RA.buildPolicyPayload(s1, draft))), {
    expected: { codexGuard: null },
    set: { codexGuard: 95 },
  });

  const s2 = RA.snapshotPolicy({ account: 'first', reviewAccount: 'default', accountOrder: null }, { claude: ['first'] });
  assert.deepEqual(Array.from(s2.accountOrder.claude), ['first', null]);
  assert.equal(RA.validatePolicyDraft(s2).ok, true);

  const s3 = RA.snapshotPolicy({ account: 'second', reviewAccount: 'second', accountOrder: null }, { claude: ['second'] });
  assert.deepEqual(Array.from(s3.accountOrder.claude), ['second']);
});

// Bug it catches (E9): stale-save (HTTP 412) rebase kept untouched draft fields from the old baseline so retrying Save
// silently reverted another tab's changes to untouched fields.
test('rebasePolicy: preserves edited fields and adopts latest baseline for untouched fields after 412', () => {
  const oldBase = RA.snapshotPolicy({ account: null, reviewAccount: null, accountOrder: null, guard: 98, guard5h: null, codexGuard: null, codexGuard5h: null }, { claude: ['second'], codex: ['team-2'] });
  const draft = Object.assign(RA.clonePolicy(oldBase), { guard: 95 });
  const newBase = RA.snapshotPolicy({ account: null, reviewAccount: null, accountOrder: null, guard: 90, guard5h: null, codexGuard: 80, codexGuard5h: null }, { claude: ['second'], codex: ['team-2'] });
  const res = RA.rebasePolicy(oldBase, draft, newBase, { claude: ['second'], codex: ['team-2'] });
  assert.equal(res.baseline.guard, 90);
  assert.equal(res.baseline.codexGuard, 80);
  assert.equal(res.draft.guard, 95, 'user-edited guard stays in draft');
  assert.equal(res.draft.codexGuard, 80, 'untouched codexGuard adopts other tab save');
  assert.deepEqual(Array.from(res.adopted), ['Codex weekly guard']);
  assert.deepEqual(JSON.parse(JSON.stringify(RA.buildPolicyPayload(res.baseline, res.draft))), {
    expected: { guard: 90 },
    set: { guard: 95 },
  });

  // When the user dropped an account that another tab picked as reviewAccount, reviewAccount resets to Follow order.
  const o2 = RA.snapshotPolicy({ account: null, reviewAccount: null, accountOrder: { claude: [null, 'second'], codex: [null] } }, { claude: ['second'] });
  const d2 = RA.togglePoolItem(o2, 'claude', 'second');
  const n2 = RA.snapshotPolicy({ account: null, reviewAccount: 'second', accountOrder: { claude: [null, 'second'], codex: [null] } }, { claude: ['second'] });
  const r2 = RA.rebasePolicy(o2, d2, n2, { claude: ['second'] });
  assert.deepEqual(Array.from(r2.draft.accountOrder.claude), [null]);
  assert.equal(r2.draft.reviewAccount, null);
  assert.match(r2.draft.reviewResetNote, /second/);
});

// Bug it catches (E10): Card Inspector losing per-attempt CLI/account history, distinct rollover reasons, account-state
// detail, fresh-session continuation, combined spend, or misreporting $0.00 paid API fallback when proxy route ran.
test('rolloverView: renders multi-attempt rollover timeline with per-attempt reasons and honest paid API fallback text', () => {
  const rv = RA.rolloverView({
    name: 'building',
    state: 'done',
    cli: 'claude',
    account: 'second',
    attemptAccounts: [null, 'second'],
    attemptReasons: ['Weekly limit hit'],
    usd: 1.42,
    route: 'subscription',
  });
  assert.equal(rv.single, false);
  assert.equal(rv.zeroPaidApi, true);
  assert.equal(rv.attempts.length, 2);
  assert.equal(rv.attempts[0].chipText, 'Claude · default');
  assert.equal(rv.attempts[0].status.label, 'Weekly limit hit');
  assert.match(rv.attempts[0].note, /Marked claude: limited in machine\/account-state\.json/);
  assert.equal(rv.attempts[1].chipText, 'Claude · second');
  assert.match(rv.attempts[0].note, /fresh session, no cross-account resume/);
  assert.match(rv.attempts[1].note, /\$1\.42/);
  assert.match(rv.attempts[1].note, /\$0\.00 paid API fallback/);

  const multi = RA.rolloverView({
    name: 'building',
    state: 'done',
    cli: 'claude',
    account: 'third',
    attemptAccounts: [null, 'second', 'third'],
    attemptReasons: ['Weekly limit hit', 'Sign in needed'],
    usd: 2.0,
    route: 'subscription',
  });
  assert.equal(multi.attempts[0].status.label, 'Weekly limit hit');
  assert.match(multi.attempts[0].note, /Marked claude: limited in machine\/account-state\.json/);
  assert.equal(multi.attempts[1].status.label, 'Sign in needed');
  assert.match(multi.attempts[1].note, /Marked claude:second sign-in needed in machine\/account-state\.json/);
  assert.equal(multi.attempts[2].chipText, 'Claude · third');
  assert.equal(multi.attempts[2].status.label, 'Done');

  const legacyRv = RA.rolloverView({
    name: 'building',
    state: 'done',
    cli: 'claude',
    account: 'second',
    attemptAccounts: [null, 'second'],
    usd: 1.1,
    route: 'subscription',
  });
  assert.equal(legacyRv.attempts[0].status.label, 'Rolled over');
  assert.doesNotMatch(legacyRv.attempts[0].note, /Marked claude:/);

  const proxyRv = RA.rolloverView({
    name: 'building',
    state: 'done',
    cli: 'claude',
    account: 'second',
    attemptAccounts: [null, 'second'],
    attemptReasons: ['Sign in needed'],
    usd: 2.1,
    route: 'proxy',
  });
  assert.equal(proxyRv.zeroPaidApi, false);
  assert.equal(proxyRv.attempts[0].status.label, 'Sign in needed');
  assert.doesNotMatch(proxyRv.paidFallbackText, /\$0\.00/);
});
